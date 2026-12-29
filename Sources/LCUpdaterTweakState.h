// LCAppUpdater — Foundation-only state for tweak update sources and backups.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One registered update source for a tweak, stored in NSUserDefaults under
/// LCAppUpdaterTweakSources, keyed by the tweak's path relative to the
/// Tweaks root. kind is "github", "direct" or "deb".
@interface LCUpdaterTweakSource : NSObject
@property (nonatomic, copy) NSString *kind;
@property (nonatomic, copy, nullable) NSString *repo;       // github: "owner/repo"
@property (nonatomic, copy, nullable) NSString *urlString;  // direct/deb: download URL
@property (nonatomic, copy, nullable) NSString *assetName;  // github: .dylib asset, optional
@property (nonatomic, copy) NSString *installedVersion;     // "" = unknown
@property (nonatomic, copy) NSString *installedSHA256;      // "" = unknown
/// 1.5.16: HEAD baseline for direct/.deb sources — the ETag, Last-Modified
/// and Content-Length seen on the last check. When the next HEAD matches,
/// the file is unchanged and the full download is skipped.
@property (nonatomic, copy, nullable) NSString *headETag;
@property (nonatomic, copy, nullable) NSString *headLastModified;
@property (nonatomic, strong, nullable) NSNumber *headContentLength;
/// Manage-page Follow/Ignore (parity with app Manage):
/// ignored updates leave the badge/notification set;
/// followed updates stay in it even when ignored or
/// the tweak is disabled (follow wins, like apps).
@property (nonatomic, assign) BOOL followed;
@property (nonatomic, assign) BOOL ignored;
+ (instancetype)sourceWithKind:(NSString *)kind;
- (NSDictionary *)dictionaryValue;
+ (nullable instancetype)fromDictionary:(id)dict;

/// Stable identity of the update target (kind + repo/URL + asset), independent
/// of installed-file state such as version, payload SHA and HEAD metadata.
/// Equivalent spellings are one identity: repo/asset letter case, a pasted
/// github.com repo URL, URL scheme/host case, default port, fragment,
/// trailing slash and "%7E" vs "~" never read as a re-point.
- (NSString *)identityFingerprint;
- (BOOL)hasSameIdentityAsSource:(nullable LCUpdaterTweakSource *)other;

/// Clears installed version, payload SHA and direct/.deb HEAD baseline.
- (void)resetInstalledState;
@end

/// Reconciles a source assembled by the editor with the stored source:
/// - no stored source: leaves the candidate intact and returns YES;
/// - same identity: preserves stored installed/HEAD state and returns YES;
/// - different identity: clears target-derived state and returns NO.
///
/// The return value says whether a missing installed SHA may be backfilled
/// from local payload history or the on-disk file. It must be NO after an
/// identity change so stale data is not immediately written back.
FOUNDATION_EXPORT BOOL LCUpdaterPrepareTweakSourceForSave(
    LCUpdaterTweakSource *source,
    LCUpdaterTweakSource * _Nullable existing);

/// YES when saving a direct/.deb source may record the downloaded payload SHA
/// as installed. If the file's original payload hash is known and differs,
/// the remote bytes are an update and must not overwrite that baseline.
FOUNDATION_EXPORT BOOL LCUpdaterTweakAutoMatchShouldRecordRemoteSHA(
    NSString * _Nullable installedPayloadSHA,
    NSString * _Nullable remotePayloadSHA);

/// Registry key for a Tweaks-relative path: the exact key when
/// present, else a case/NFC variant (the file was renamed with
/// only letter case changed, on a case-insensitive filesystem),
/// else nil. Exact wins so a conflict pair's enabled/disabled
/// keys never collapse into each other. A case/NFC double-key
/// with identical values resolves deterministically (one
/// binding spelled twice); divergent values return nil. Pure.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterRegistryKeyForPath(
    NSDictionary * _Nullable registry,
    NSString * _Nullable relativePath);

/// Deletes every case/normalization variant of relativePath
/// from a mutable registry except the exact spelling
/// (ambiguous variants included: LCUpdaterRegistryKeyForPath
/// refuses to guess among them, which used to leave ghost
/// entries beside the new exact one that resurrected on the
/// next read/sync). Returns YES when anything was removed.
/// Pure dictionary logic; nil/empty inputs remove nothing.
FOUNDATION_EXPORT BOOL LCUpdaterDeleteRegistryPathVariants(
    NSMutableDictionary * _Nullable registry,
    NSString * _Nullable relativePath);

/// Test-only: orphan-rebind guard spec; production binding path does not call it yet.
/// Unique basename match for a manually moved tweak: the file
/// was moved outside the app (root/global/UIAddOns/folder), so
/// its path key misses but exactly one registry entry carries
/// the same file name (case/normalization-insensitive, a
/// .disabled suffix on either side ignored). Multiple same-name
/// entries never guess. Pure; the caller must still confirm the
/// old location is gone before migrating the key.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterRegistryUniqueBasenameKey(
    NSDictionary * _Nullable registry,
    NSString * _Nullable relativePath);

/// All same-basename registry keys for a path (sorted),
/// empty when the exact path is bound. Case/NFC variants of
/// the path itself are excluded (that is this file's own
/// binding, not an orphan). Candidates for an orphan-binding
/// transfer prompt: same name in several folders is
/// legitimate, so the user picks — never an automatic
/// filename claim. Pure.
FOUNDATION_EXPORT NSArray<NSString *> *
LCUpdaterRegistryBasenameKeys(
    NSDictionary * _Nullable registry,
    NSString * _Nullable relativePath);

/// Stable dismiss key for one orphan->target pair, so a
/// declined transfer prompt is not shown again for the
/// same combination. Pure.
FOUNDATION_EXPORT NSString *LCUpdaterOrphanTransferDismissKey(
    NSString * _Nullable orphanKey,
    NSString * _Nullable relativePath);

/// Normalizes a Tweaks-relative path into a backup key. A disabled .dylib
/// shares the enabled file's backup; folder paths are left unchanged.
/// Invalid relative paths return an empty string.
FOUNDATION_EXPORT NSString *LCUpdaterTweakBackupKey(
    NSString * _Nullable relativePath,
    BOOL isFolder);

/// Moves or merges the backup directory for a renamed tweak/folder.
/// Existing destination backups are preserved rather than overwritten.
/// Returns YES when there was nothing to move or migration succeeded.
/// On failure the merge journal is replayed so backups stay under
/// the old key, including when the merge landed but the old
/// directory could not be removed.
FOUNDATION_EXPORT BOOL LCUpdaterMoveTweakBackups(
    NSString * _Nullable backupsRoot,
    NSString * _Nullable oldRelativePath,
    NSString * _Nullable newRelativePath,
    BOOL isFolder);

/// In-use protection for tweak backups: while an update, rollback,
/// or backup creation for a tweak is in flight, its backup
/// directory is marked in use (refcounted) so storage cleanup
/// keeps those backups. Mark/unmark must pair. Matching is
/// case/NFC- and /private-spelling-insensitive, so a case-only
/// rename does not drop the protection.
FOUNDATION_EXPORT void LCUpdaterTweakBackupMarkInUse(
    NSString * _Nullable backupsRoot,
    NSString * _Nullable relativePath);
/// Returns NO on underflow (unmark without a matching mark):
/// the count is left at zero and a diagnostic is logged, so an
/// unbalanced pair is visible instead of silently absorbed.
FOUNDATION_EXPORT BOOL LCUpdaterTweakBackupUnmarkInUse(
    NSString * _Nullable backupsRoot,
    NSString * _Nullable relativePath);
/// Standardized backup directories currently in use.
FOUNDATION_EXPORT NSSet<NSString *> *LCUpdaterTweakBackupInUseDirectories(void);
/// YES when `path` is inside an in-use backup directory.
FOUNDATION_EXPORT BOOL LCUpdaterTweakBackupPathIsInUse(
    NSString * _Nullable path);

/// Deletes the backup directory for a deleted tweak, or the whole backup tree
/// for a deleted folder. Returns YES when nothing existed or cleanup succeeded.
FOUNDATION_EXPORT BOOL LCUpdaterRemoveTweakBackups(
    NSString * _Nullable backupsRoot,
    NSString * _Nullable relativePath,
    BOOL isFolder);

/// Copies a regular source file to a timestamped backup file under
/// backupsRoot/<normalized key>. Every component below the canonical trusted
/// backup root is opened/created with O_NOFOLLOW directory-fd operations;
/// existing entries (including dangling symlinks) count as name collisions.
/// New files use yyyyMMdd-HHmmss.dylib, then -2.dylib, -3.dylib, ... on
/// collisions. The copy is fsynced (file, then directory) before
/// regular backups are pruned to keep the newest keepCount
/// entries. Returns YES when a backup file was created;
/// outFileName optionally receives the new file's name.
FOUNDATION_EXPORT BOOL LCUpdaterTweakCreateBackup(
    NSString * _Nullable backupsRoot,
    NSString * _Nullable relativePath,
    NSString * _Nullable sourcePath,
    NSDate * _Nullable date,
    NSUInteger keepCount,
    NSString * _Nullable * _Nullable outFileName);

/// Test-only: production prunes via the tweak manager; kept as the tested entry over file-static fd helpers.
/// Prunes regular backup files inside backupsRoot/<normalized key>, retaining
/// the newest keepCount timestamp-named regular files. Symlinks and other
/// non-regular entries are ignored and never followed or unlinked. A missing
/// root or backup directory is a no-op returning YES; unsafe paths return NO.
FOUNDATION_EXPORT BOOL LCUpdaterTweakPruneBackups(
    NSString * _Nullable backupsRoot,
    NSString * _Nullable relativePath,
    NSUInteger keepCount);

/// Returns the canonical full path of the newest regular backup file for a
/// tweak, or nil when none exists or any path component below the trusted
/// root is a symlink/non-directory. The newest timestamp-named candidate must
/// itself be a regular non-symlink file; otherwise lookup fails closed.
/// Stamps that are not real calendar dates are not backup
/// candidates; future-dated stamps (beyond 48h) never shadow
/// a real backup as latest.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterTweakLatestBackupPath(
    NSString * _Nullable backupsRoot,
    NSString * _Nullable relativePath);

/// Reads the newest regular backup file for a tweak using a no-follow
/// directory walk and O_NOFOLLOW/O_NONBLOCK open, returning nil when no safe
/// regular backup exists or reading fails. outFileName is set only when a
/// newest regular candidate was identified (even if opening/reading it then
/// fails). Symlinked directories or backup-file entries fail closed.
FOUNDATION_EXPORT NSData * _Nullable LCUpdaterTweakReadLatestBackupData(
    NSString * _Nullable backupsRoot,
    NSString * _Nullable relativePath,
    NSString * _Nullable * _Nullable outFileName);

NS_ASSUME_NONNULL_END
