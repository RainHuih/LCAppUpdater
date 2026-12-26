// LCAppUpdater — provenance-bound archive lookup, verification, and commit.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterArchiveStore.h"
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterFileHashPolicy.h"
#import <errno.h>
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

static NSDictionary *LCUpdaterArchiveStoreSanitizedIndexEntry(NSDictionary *entry) {
    NSMutableDictionary *copy = [entry mutableCopy];
    for (NSString *key in @[@"canonicalSourceURL", @"canonicalDownloadURL",
                            @"sourceURL", @"downloadURL", @"url",
                            @"assetKey"]) {
        id value = copy[key];
        if ([value isKindOfClass:[NSString class]] && [(NSString *)value length]) {
            NSString *canonical =
                LCUpdaterCanonicalArchiveURLStringFromString((NSString *)value);
            if (canonical.length) {
                copy[key] = canonical;
            } else {
                [copy removeObjectForKey:key];
            }
        }
    }
    id sourceKey = copy[@"sourceKey"];
    if (sourceKey) {
        NSString *normalized =
            [sourceKey isKindOfClass:[NSString class]]
            ? LCUpdaterNormalizedSourceKey((NSString *)sourceKey)
            : nil;
        if (normalized.length) {
            copy[@"sourceKey"] = normalized;
        } else {
            [copy removeObjectForKey:@"sourceKey"];
        }
    }
    for (NSString *key in @[@"declaredVersion", @"declaredBuild",
                            @"actualBundleIdentifier",
                            @"actualVersion", @"actualBuild"]) {
        id value = copy[key];
        if (value &&
            (![value isKindOfClass:[NSString class]] ||
             [(NSString *)value length] == 0 ||
             [(NSString *)value length] > 512)) {
            [copy removeObjectForKey:key];
        }
    }
    NSNumber *declaredSize = LCUpdaterNormalizedDeclaredSize(copy[@"declaredSize"]);
    if (declaredSize) {
        copy[@"declaredSize"] = declaredSize;
        copy[@"size"] = declaredSize;
    } else {
        [copy removeObjectForKey:@"declaredSize"];
        // `size` is only a compatibility projection of declaredSize in
        // schema-2 records; legacy entries keep their own size field.
        if (copy[LCUpdaterArchiveIndexSchemaKey]) {
            [copy removeObjectForKey:@"size"];
        }
    }
    NSString *declaredSHA = LCUpdaterNormalizedDeclaredSHA256(copy[@"declaredSHA256"]);
    if (declaredSHA.length) {
        copy[@"declaredSHA256"] = declaredSHA;
        copy[@"sha256"] = declaredSHA;
    } else {
        [copy removeObjectForKey:@"declaredSHA256"];
        if (copy[LCUpdaterArchiveIndexSchemaKey]) {
            [copy removeObjectForKey:@"sha256"];
        }
    }
    return copy;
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
        return @[];
    }
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (id item in (NSArray *)stored) {
        if ([item isKindOfClass:[NSDictionary class]]) {
            [out addObject:LCUpdaterArchiveStoreSanitizedIndexEntry((NSDictionary *)item)];
        }
    }
    return out;
}

- (nullable NSDictionary *)indexEntryForFileName:(NSString *)fileName {
    if (fileName.length == 0) {
        return nil;
    }
    for (NSDictionary *entry in [self indexEntries]) {
        id file = entry[@"file"];
        if ([file isKindOfClass:[NSString class]] && [(NSString *)file isEqualToString:fileName]) {
            return entry;
        }
    }
    return nil;
}

- (void)setIndexEntries:(NSArray<NSDictionary *> *)entries {
    // Write cap: the index is one defaults value rewritten
    // whole; a restored/corrupted store must not grow it
    // without bound. Newest entries sit at the end (put
    // appends), so the tail survives; a dropped entry only
    // orphans its archive file (listing is directory-
    // authoritative, provenance miss never deletes).
    if (entries.count > 2000) {
        entries = [entries subarrayWithRange:
            NSMakeRange(entries.count - 2000, 2000)];
    }
    NSMutableArray<NSDictionary *> *sanitized = [NSMutableArray arrayWithCapacity:entries.count];
    for (NSDictionary *entry in entries) {
        [sanitized addObject:LCUpdaterArchiveStoreSanitizedIndexEntry(entry)];
    }
    [self.storage setObject:sanitized forKey:self.indexDefaultsKey];
}

- (void)sanitizePersistedIndexEntries {
    NSArray *stored = LCUpdaterStorageArray(self.storage,
                                            self.indexDefaultsKey);
    if (!stored) {
        return;
    }
    NSArray<NSDictionary *> *sanitized = [self indexEntries];
    if (![sanitized isEqualToArray:(NSArray *)stored]) {
        [self.storage setObject:sanitized forKey:self.indexDefaultsKey];
    }
}

- (void)removeIndexEntryForFileName:(NSString *)fileName {
    if (fileName.length == 0) {
        return;
    }
    NSMutableArray *kept = [NSMutableArray array];
    BOOL changed = NO;
    for (NSDictionary *entry in [self indexEntries]) {
        id file = entry[@"file"];
        if ([file isKindOfClass:[NSString class]] && [(NSString *)file isEqualToString:fileName]) {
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
    if (fileName.length == 0) {
        return NO;
    }
    NSMutableArray<NSDictionary *> *next = [NSMutableArray array];
    BOOL found = NO;
    for (NSDictionary *old in [self indexEntries]) {
        id oldFile = old[@"file"];
        if (!found && [oldFile isKindOfClass:[NSString class]] &&
            [(NSString *)oldFile isEqualToString:fileName]) {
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
                ]];
            });
            for (NSString *key in removingKeys ?: @[]) {
                if (![provenanceKeys containsObject:key]) {
                    [merged removeObjectForKey:key];
                }
            }
            for (NSString *key in fields ?: @{}) {
                if (![provenanceKeys containsObject:key]) {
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
    NSString *file = entry[@"file"];
    NSMutableArray *next = [NSMutableArray array];
    for (NSDictionary *old in [self indexEntries]) {
        id oldFile = old[@"file"];
        if (![oldFile isKindOfClass:[NSString class]] ||
            ![(NSString *)oldFile isEqualToString:file]) {
            [next addObject:old];
        }
    }
    [next addObject:entry];
    [self setIndexEntries:next];
}

- (nullable NSString *)SHA256OfContainedFileAtPath:(NSString *)path {
    if (!LCUpdaterPathIsContainedInDirectory(path, self.archiveDirectory, YES)) {
        return nil;
    }
    return LCSHA256HexOfFileAtPath(path);
}

- (LCUpdaterArchiveLookupResult *)lookupReusableArchiveForIdentity:(LCUpdaterArchiveIdentity *)identity
                                                      expectedSize:(NSNumber *)expectedSize
                                                    expectedSHA256:(NSString *)expectedSHA256 {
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
    // 2026-12-26).
    NSString *actualSHA = [self SHA256OfContainedFileAtPath:path];
    if (!actualSHA.length ||
        [actualSHA caseInsensitiveCompare:record.actualSHA256] !=
            NSOrderedSame) {
        result.status = LCUpdaterArchiveStoreLookupContentConflict;
        return result;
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
                                expectedSHA256:expectedSHA256];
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
    // (no-follow component walk), so a swapped path
    // component cannot redirect the commit either.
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
    int rootFd = open(standardRoot.fileSystemRepresentation,
                      O_RDONLY | O_DIRECTORY | O_NOFOLLOW |
                          O_CLOEXEC);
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
                 O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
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
    close(stagedFd);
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
    struct stat existing;
    memset(&existing, 0, sizeof(existing));
    if (fstatat(rootFd, slot.fileSystemRepresentation,
                &existing, AT_SYMLINK_NOFOLLOW) == 0 &&
        !S_ISREG(existing.st_mode)) {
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
    // Final inode recheck on the parent fd, immediately
    // before the rename it authorizes.
    memset(&leafStat, 0, sizeof(leafStat));
    if (fstatat(parentFd, leaf.fileSystemRepresentation,
                &leafStat, AT_SYMLINK_NOFOLLOW) != 0 ||
        !S_ISREG(leafStat.st_mode) ||
        leafStat.st_dev != info.st_dev ||
        leafStat.st_ino != info.st_ino) {
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"staged archive changed while being verified");
        }
        return NO;
    }
    if (renameat(parentFd, leaf.fileSystemRepresentation,
                 rootFd, slot.fileSystemRepresentation) != 0) {
        int savedErrno = errno;
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:savedErrno userInfo:nil];
        }
        return NO;
    }
    if (!parentIsRoot) { close(parentFd); }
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
        published.st_size == info.st_size;
    if (!publishedIsHashed) {
        struct stat trashCheck;
        memset(&trashCheck, 0, sizeof(trashCheck));
        if (fstatat(rootFd, slot.fileSystemRepresentation,
                    &trashCheck, AT_SYMLINK_NOFOLLOW) == 0 &&
            trashCheck.st_dev == published.st_dev &&
            trashCheck.st_ino == published.st_ino &&
            !(trashCheck.st_dev == info.st_dev &&
              trashCheck.st_ino == info.st_ino)) {
            unlinkat(rootFd, slot.fileSystemRepresentation, 0);
        }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"published archive failed verification and was discarded");
        }
        return NO;
    }
    close(rootFd);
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
    [self putIndexEntry:[record dictionaryValue]];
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
