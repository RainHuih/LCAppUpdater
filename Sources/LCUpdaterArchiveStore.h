// LCAppUpdater — provenance-bound archive lookup, verification, and commit.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterPreferenceStorage.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterArchiveStoreErrorDomain;
typedef NS_ENUM(NSInteger, LCUpdaterArchiveStoreErrorCode) {
    LCUpdaterArchiveStoreErrorGeneric = 1,
    /// Destination is still protected by an unexpired install handoff;
    /// commit refused without touching the existing archive or its record.
    LCUpdaterArchiveStoreErrorDestinationProtected = 2,
    /// Declared SHA-256 does not match the archive bytes.
    LCUpdaterArchiveStoreErrorSHAMismatch = 3,
    /// The caller's abort checker fired during commit; the
    /// previous slot archive and its index record were
    /// restored (or, with no previous archive, nothing was
    /// published). The staged file is left for the caller.
    LCUpdaterArchiveStoreErrorCancelled = 4
};

typedef NS_ENUM(NSInteger, LCUpdaterArchiveStoreLookupStatus) {
    LCUpdaterArchiveStoreLookupMiss = 0,
    LCUpdaterArchiveStoreLookupReusable,
    LCUpdaterArchiveStoreLookupContentConflict,
    LCUpdaterArchiveStoreLookupUnsafePath
};

@interface LCUpdaterArchiveLookupResult : NSObject
@property (nonatomic, assign) LCUpdaterArchiveStoreLookupStatus status;
/// YES for every non-reusable result. The download manager uses this as the
/// provenance-miss signal; a provenance miss must never become deletion or a
/// provenance-matched verification failure.
@property (nonatomic, readonly) BOOL provenanceMiss;
@property (nonatomic, strong, nullable) NSURL *fileURL;
@property (nonatomic, strong, nullable) LCUpdaterArchiveRecord *record;
@property (nonatomic, assign) LCUpdaterArchiveProvenanceMatch provenanceMatch;
@end

/// Foundation-only filesystem/index core. It never enumerates tuple filenames
/// as automatic cache candidates and never deletes a file because provenance
/// is missing or mismatched.
///
/// B09 thread contract: NOT thread-safe. Index read-modify-write
/// and commit must be serialized by the caller (the download
/// manager's serial queue in production). Synchronous only; no
/// completions, no queue hops.
@interface LCUpdaterArchiveStore : NSObject
@property (nonatomic, copy, readonly) NSString *archiveDirectory;
@property (nonatomic, strong, readonly) id<LCUpdaterPreferenceStorage> storage;
@property (nonatomic, copy, readonly) NSString *indexDefaultsKey;
/// Consulted immediately before the commit rename. Return YES when the
/// destination path is protected by an unexpired install handoff.
@property (nonatomic, copy, nullable) BOOL (^destinationProtectionChecker)(NSString *destinationPath);

- (instancetype)initWithArchiveDirectory:(NSString *)archiveDirectory
                                 storage:(id<LCUpdaterPreferenceStorage>)storage
                         indexDefaultsKey:(NSString *)indexDefaultsKey NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Strict request-bound lookup. No filename/tuple fallback exists.
- (LCUpdaterArchiveLookupResult *)lookupReusableArchiveForIdentity:(LCUpdaterArchiveIdentity *)identity
                                                      expectedSize:(nullable NSNumber *)expectedSize
                                                    expectedSHA256:(nullable NSString *)expectedSHA256;

/// Verify a provenance-matched queued/local archive against its recorded
/// actual digest and the current declared facts. A provenance miss is never
/// converted into deletion or replacement.
- (BOOL)verifyQueuedArchiveForIdentity:(LCUpdaterArchiveIdentity *)identity
                          expectedSize:(nullable NSNumber *)expectedSize
                        expectedSHA256:(nullable NSString *)expectedSHA256
                              fileURL:(NSURL * _Nullable * _Nullable)outFileURL
                                error:(NSError * _Nullable * _Nullable)error;

/// Verify staged bytes, compute their actual SHA-256, publish only to the
/// identity's own origin slot, and update that slot's versioned index record.
- (BOOL)commitStagedFileAtPath:(NSString *)stagedPath
                      identity:(LCUpdaterArchiveIdentity *)identity
                  declaredSize:(nullable NSNumber *)declaredSize
                declaredSHA256:(nullable NSString *)declaredSHA256
                     finalURL:(NSURL * _Nullable * _Nullable)outFinalURL
                        error:(NSError * _Nullable * _Nullable)error;

/// As above, with an abort checker consulted after the staged
/// hash and again after the new index record lands but before
/// the previous slot's commit-backup is dropped. Returning YES
/// rolls the commit back to the exact previous slot bytes and
/// index record (LCUpdaterArchiveStoreErrorCancelled): a cancel
/// landing during the commit SHA must not delete the archive
/// that existed before the download started. The checker runs
/// on the caller's serialized queue and must be cheap and
/// non-blocking (a flag read).
- (BOOL)commitStagedFileAtPath:(NSString *)stagedPath
                      identity:(LCUpdaterArchiveIdentity *)identity
                  declaredSize:(nullable NSNumber *)declaredSize
                declaredSHA256:(nullable NSString *)declaredSHA256
                 abortChecker:(nullable BOOL (^)(void))abortChecker
                     finalURL:(NSURL * _Nullable * _Nullable)outFinalURL
                        error:(NSError * _Nullable * _Nullable)error;

/// Settle every leftover `<slot>.<UUID>.commit-backup` in the
/// archive root (crash / cleanup failure during a commit):
/// the same recovery a same-slot lookup/commit runs, applied
/// to all slots so residue cannot leak a whole IPA forever
/// when that slot is never touched again. Ambiguous backups
/// (no index record describing either side) are left alone,
/// exactly as in the per-slot recovery.
- (void)recoverAllCommitBackups;

/// Explicit Downloads-page selections have no automatic provenance lookup.
/// Verify only the record's own saved/current expected facts and contain the
/// path under the archive root.
- (BOOL)verifyExplicitArchiveAtPath:(NSString *)path
                       expectedSize:(nullable NSNumber *)expectedSize
                     expectedSHA256:(nullable NSString *)expectedSHA256
                              error:(NSError * _Nullable * _Nullable)error;

/// Persisted index access for directory-authoritative listing and cleanup.
/// Legacy entries are returned unchanged and never synthesized into records.
- (NSArray<NSDictionary *> *)indexEntries;
/// Rewrite persisted index entries with credential-free canonical URL
/// fields. Safe migration: archives themselves are never touched.
- (void)sanitizePersistedIndexEntries;
- (nullable NSDictionary *)indexEntryForFileName:(NSString *)fileName;
- (void)removeIndexEntryForFileName:(NSString *)fileName;
/// Batch removal in one index rewrite (prune/clean delete
/// many archives per round; one rewrite each was O(N^2)).
- (void)removeIndexEntriesForFileNames:(NSSet<NSString *> *)fileNames;
/// Merge `fields` into the existing index entry for `fileName` and
/// drop `removingKeys`, preserving every provenance field. Returns
/// NO when no entry exists — metadata is never synthesized for an
/// unindexed archive (e.g. a pre-update backup flag can only mark
/// an archive whose bundle identity the index already carries).
- (BOOL)updateIndexEntryForFileName:(NSString *)fileName
                             fields:(NSDictionary *)fields
                       removingKeys:(NSArray<NSString *> *)removingKeys;
- (void)putIndexEntry:(NSDictionary *)entry;

/// Streaming SHA-256 over an existing contained regular file.
- (nullable NSString *)SHA256OfContainedFileAtPath:(NSString *)path;
@end

NS_ASSUME_NONNULL_END
