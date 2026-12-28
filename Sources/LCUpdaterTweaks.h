// LCAppUpdater — Tweaks takeover: scan, enable/disable, delete, rename,
// sign, update sources, check/install updates, import.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// LiveContainer's tweak system is file-based (verified against
// LCTweaksView.swift + TweakLoader.m): Documents/Tweaks/ holds global
// .dylib/.framework files, subfolders are per-app tweak folders, and
// enable/disable is only a rename adding/removing a ".disabled" suffix.
// This manager reuses the self-update pipeline (GitHub Releases, Mach-O
// validation, atomic replace, ZSign, rollback) for arbitrary tweaks.

#import <Foundation/Foundation.h>
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterTweakState.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterTweakSourcesDefaultsKey; // LCAppUpdaterTweakSources
/// Posted (main queue) whenever cached tweak update results change, so
/// the entry badge can recount (1.5.21, Issue #26).
FOUNDATION_EXPORT NSString * const LCUpdaterTweakUpdatesDidChangeNotification;
/// Posted (main queue) when orphan-binding transfer prompts are
/// queued by the background orphan check, so the Tweaks page can
/// present them without waiting for the next viewWillAppear.
FOUNDATION_EXPORT NSString * const LCUpdaterOrphanTransfersDidChangeNotification;

@interface LCUpdaterTweakItem : NSObject
@property (nonatomic, copy) NSString *relativePath; // "Foo.dylib" or "Folder/Bar.dylib"
@property (nonatomic, copy) NSString *fileName;     // on-disk name, incl. ".disabled"
@property (nonatomic, copy) NSString *displayName;  // file name without ".disabled"
@property (nonatomic, copy) NSString *fullPath;
@property (nonatomic, assign) BOOL isEnabled;
@property (nonatomic, assign) BOOL isFolder;
@property (nonatomic, assign) BOOL isFramework;
@property (nonatomic, assign) BOOL isTweakLoader; // TweakLoader.dylib: no toggle, no update
@property (nonatomic, assign) BOOL isSelfPlugin;  // LCAppUpdater.dylib itself (#34): official source, fixed
@property (nonatomic, strong, nullable) NSNumber *size;
@property (nonatomic, strong, nullable) NSDate *modificationDate;
- (BOOL)isGlobal; // relativePath has no "/"
@end

/// Result of one update check. For github, `releaseInfo` carries the Release.
/// For direct/deb, `downloadedData` (and `extractedDylibPaths` for deb) hold
/// the already-fetched bytes so installing does not download twice.
@interface LCUpdaterTweakUpdateInfo : NSObject
@property (nonatomic, assign) BOOL available;
@property (nonatomic, assign) BOOL unknownInstalled;
@property (nonatomic, copy, nullable) NSString *version;
@property (nonatomic, copy, nullable) NSString *sha256;
@property (nonatomic, strong, nullable) NSNumber *size;
@property (nonatomic, strong, nullable) NSURL *downloadURL;
@property (nonatomic, copy, nullable) NSString *notes;
@property (nonatomic, strong, nullable) NSData *downloadedData;
@property (nonatomic, strong, nullable) NSArray<NSString *> *extractedDylibPaths;
/// Temp dir holding extractedDylibPaths (deb only). The owner of the
/// cached result deletes this when the result is replaced or discarded.
@property (nonatomic, copy, nullable) NSString *extractionTempDir;
/// Identity of the source this check ran against (kind + repo/url + asset).
/// An install must refuse a result whose fingerprint no longer matches
/// the tweak's current source.
@property (nonatomic, copy, nullable) NSString *sourceFingerprint;
@property (nonatomic, strong, nullable) LCUpdaterSelfUpdateInfo *releaseInfo;
@end

/// A prepared .deb import: extracted, matched against the target
/// folder, not yet installed. Lets the UI show the duplicate /
/// conflict-pair card after extraction (inner names are unknown
/// before download) and only then install — or discard, which
/// removes the extraction temp dir. Installing consumes the plan.
@interface LCUpdaterDebImportPlan : NSObject
/// Existing copies the install would replace (matched by inner
/// name or by update-source binding, incl. a renamed bound
/// tweak), enabled copies preferred in a conflict pair.
@property (nonatomic, copy, readonly) NSArray<LCUpdaterTweakItem *> *existingItems;
/// Disabled copies sitting beside an enabled copy this install
/// replaces: named on the card, left in place unless the user
/// chooses Delete Disabled Copy and Replace.
@property (nonatomic, copy, readonly) NSArray<LCUpdaterTweakItem *> *conflictDisabledItems;
/// Enabled copies of a .deb member (same inner name, or bound
/// to the importing source as the same member) in an
/// overlapping injection scope — beside a renamed bound
/// target, or across scopes (global/ copy vs per-app target
/// and the reverse): installing while one of these stays
/// enabled would load the same tweak twice. installDebPlan:
/// refuses unless the caller passes deleteDisabledCopies:YES
/// (the explicit delete-duplicates choice), which deletes
/// these together with the disabled conflict copies after a
/// successful install. The card must name these as enabled
/// copies that will be deleted.
@property (nonatomic, copy, readonly) NSArray<LCUpdaterTweakItem *> *duplicateEnabledItems;
@property (nonatomic, readonly) BOOL hasExistingCopies;
@property (nonatomic, readonly) BOOL hasConflictPair;
/// Root names that appeared more than once inside the .deb
/// (same-basename twins the extractor renamed "-2", ...).
/// The plan keeps and installs only one copy of each; the
/// duplicate card prompts for them via hasExistingCopies /
/// existingDisplayNames.
@property (nonatomic, copy, readonly) NSArray<NSString *> *duplicateMemberNames;
/// Unique display names of existingItems (plus any
/// duplicateMemberNames not already listed), for the card
/// message.
@property (nonatomic, copy, readonly) NSArray<NSString *> *existingDisplayNames;
- (void)discard;
@end

/// B09 thread contract: completions run on the main queue
/// unless a method doc says otherwise. Methods marked
/// "Main queue only" must be called on the main queue; the
/// lock-guarded snapshot/error accessors below are safe from
/// any queue. Synchronous file operations run on the caller's
/// queue — call them off the main thread for large trees.
@interface LCUpdaterTweakManager : NSObject
+ (instancetype)sharedManager;

/// Update-check results shared by every Tweaks controller (root + folder
/// drill-downs), keyed by relative path. B01: this is an immutable
/// snapshot copy taken under the manager lock — the live mutable
/// dictionary never escapes, so reads are safe from any queue and
/// cannot mutate (or be mutated under) the cache.
@property (nonatomic, copy, readonly) NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *sharedUpdateResults;
/// Immutable snapshot for UI reads (thread-safe); same as the property.
- (NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)sharedUpdateResultsSnapshot;

/// Stable identity of a source (kind + repo/url + asset), used to detect
/// a cached check result that predates a source change.
+ (NSString *)fingerprintForSource:(nullable LCUpdaterTweakSource *)source;

/// Last update-check failure per tweak, shared by every Tweaks
/// controller and surviving a UI rebuild (language switch): the
/// row warning must not vanish because the page was recreated.
/// Entries carry the source fingerprint they failed against and
/// prune themselves when the source changes or is removed.
/// Access is lock-guarded (B01); safe from any queue.
- (nullable NSError *)sourceErrorForRelativePath:(NSString *)relativePath;
- (void)recordSourceError:(NSError *)error
        forRelativePath:(NSString *)relativePath;
- (void)clearSourceErrorForRelativePath:(NSString *)relativePath;
- (void)pruneStaleSourceErrors;

/// Pin a check result while a confirm dialog or install holds it, so a
/// recheck cannot delete its .deb extraction dir mid-flow (#7).
- (void)pinUpdateResult:(LCUpdaterTweakUpdateInfo *)info;
- (void)unpinUpdateResult:(LCUpdaterTweakUpdateInfo *)info;
/// Removes cached results for a path (and, for folders, everything
/// underneath it), deleting extraction temp dirs unless pinned (#6).
- (void)discardCachedUpdateResultsForRelativePath:(NSString *)relativePath;
/// Stores a fresh check result in the shared cache, discarding (pin-aware)
/// whatever it replaces (#8).
- (void)storeUpdateResult:(LCUpdaterTweakUpdateInfo *)info forRelativePath:(NSString *)relativePath;
/// Drops cached results whose source was removed or re-identified
/// (delete/rename/restore), so badges never count a ghost update.
- (void)pruneStaleUpdateResults;
/// Config restore replaced the tweak-source registry: drop the
/// persisted/restored last-check result so it cannot count
/// updates (or mark the leg completed) against pre-restore
/// sources.
- (void)invalidateRestoredCheckResult;

/// Documents/Tweaks (or the App Group LiveContainer/Tweaks fallback).
- (nullable NSString *)tweaksRootPath;

/// Root page items. Old LC: tweaks, frameworks and
/// subfolders directly under the root. New LC (host tab
/// API present): global/ contents (relativePath
/// "global/…") plus unmigrated root strays, and
/// subfolders except global itself — root strays
/// auto-migrate into global/ before the scan, since
/// new LC never loads root dylibs.
- (NSArray<LCUpdaterTweakItem *> *)scanRootItems;
/// Items inside one subfolder (relative path, e.g. @"YouTube").
- (NSArray<LCUpdaterTweakItem *> *)scanFolderItems:(NSString *)relativeFolderPath;

/// The registered source, or — for LCAppUpdater's own dylib (#34) —
/// a synthesized official source (github RainHuih/LCAppUpdater,
/// installed version = the running build). The synthesized source
/// is never written to the registry; save/remove for the self
/// path are no-ops, so it cannot be unbound or re-pointed.
- (nullable LCUpdaterTweakSource *)sourceForRelativePath:(NSString *)relativePath;
/// Orphan bindings awaiting a user decision: same-name
/// unbound file found, old location gone. Each entry:
/// @{@"orphan": oldKey, @"target": relativePath}, plus
/// @"hashMatch": @"1" when the target's content hash equals
/// the orphan's recorded payload hash. A hash match is NOT
/// auto-claimed: a pre-existing identical copy cannot be
/// told apart from a moved file, so every candidate queues
/// for the user. Same name in several folders is legitimate,
/// so transfer is never guessed by filename either.
/// Entries whose pair no longer validates (target gone or
/// bound meanwhile, orphan file back) are pruned on read.
- (NSArray<NSDictionary<NSString *, NSString *> *> *)
    pendingOrphanBindingTransfers;
/// User confirmed: move binding (+Follow/Ignore inside
/// it, original payload hash) orphan -> target.
- (BOOL)transferOrphanBindingFrom:(NSString *)orphanKey
                               to:(NSString *)relativePath;
/// User declined: remember the pair, never prompt again.
- (void)dismissOrphanBindingFrom:(NSString *)orphanKey
                               to:(NSString *)relativePath;
/// YES when the path is LCAppUpdater's own dylib (#34).
- (BOOL)isSelfPluginRelativePath:(NSString *)relativePath;
/// The self-update check's current offer as a tweak update result
/// (#34), or nil when no self check has finished yet. Lets the
/// Tweaks row/Manage share the Settings self-update status
/// without a second network check.
- (nullable LCUpdaterTweakUpdateInfo *)selfPluginUpdateInfo;
/// NO when refused (self path, public HTTP, secondary
/// instance, or the file is no longer at that path).
- (BOOL)saveSource:(LCUpdaterTweakSource *)source forRelativePath:(NSString *)relativePath;
/// The .deb member file name (e.g. @"Foo.dylib") the tweak at
/// `relativePath` was installed from, recorded at .deb install
/// time, or nil when unknown (bound by hand, installed before
/// recording existed, or not a .deb install). Lets conflict
/// detection tell a renamed second copy of one member from a
/// legit multi-dylib sibling: same source + same member name
/// is a duplicate, same source + different member is not.
- (nullable NSString *)debMemberNameForRelativePath:(NSString *)relativePath;
/// Snapshot of every recorded .deb member name, keyed by
/// relative path (see debMemberNameForRelativePath:).
- (NSDictionary<NSString *, NSString *> *)debMemberNamesSnapshot;
/// Same as saveSource:, with control over whether an empty installedSHA256 may
/// be inferred from the original-payload cache or the on-disk file. Pass NO
/// after resetting installed state (rollback, source change) so stale hashes
/// cannot be written straight back.
- (BOOL)saveSource:(LCUpdaterTweakSource *)source
    forRelativePath:(NSString *)relativePath
    fillMissingSHA:(BOOL)fillMissingSHA;
- (void)removeSourceForRelativePath:(NSString *)relativePath;
/// Unlink only if the bound source still matches
/// `expectedFingerprint` (a rebind while the confirm card
/// was up must not be deleted). Returns YES when removed.
- (BOOL)removeSourceForRelativePath:(NSString *)relativePath
              expectedFingerprint:(nullable NSString *)expectedFingerprint;
/// Atomically set Follow/Ignore on the currently bound
/// source (mutually exclusive; follow wins), refusing when
/// the binding was removed or rebound since
/// `expectedFingerprint` was captured. Returns the updated
/// source, or nil when nothing was written.
- (nullable LCUpdaterTweakSource *)
    setFollowed:(BOOL)followed
        ignored:(BOOL)ignored
    forRelativePath:(NSString *)relativePath
    expectedFingerprint:(nullable NSString *)expectedFingerprint;

/// Enable/disable = rename adding/removing ".disabled". NO for TweakLoader.
- (BOOL)setItem:(LCUpdaterTweakItem *)item enabled:(BOOL)enabled error:(NSError **)error;
- (BOOL)deleteItem:(LCUpdaterTweakItem *)item error:(NSError **)error;
/// Confirmed self disable/delete (UIAddOns copy): caller
/// must have warned that the Update tab disappears on
/// restart. Plain variants above still refuse self.
- (BOOL)setItem:(LCUpdaterTweakItem *)item
        enabled:(BOOL)enabled
      allowSelf:(BOOL)allowSelf
          error:(NSError **)error;
- (BOOL)deleteItem:(LCUpdaterTweakItem *)item
         allowSelf:(BOOL)allowSelf
             error:(NSError **)error;
/// Renames a tweak/framework/folder. For files the new name must keep the
/// same suffix (.dylib/.framework); the enabled state is preserved and any
/// registered source moves to the new path. Returns the new item or nil.
- (nullable LCUpdaterTweakItem *)renameItem:(LCUpdaterTweakItem *)item
                                     toName:(NSString *)name
                                      error:(NSError **)error;

/// Creates a top-level per-app folder under the Tweaks root (1.5.1).
/// Validates the name (non-empty, no "/", no leading "." or "..") and
/// rejects collisions (case-insensitive). Returns the new item or nil.
- (nullable LCUpdaterTweakItem *)createFolderWithName:(NSString *)name
                                               error:(NSError **)error;

/// Moves a tweak/framework to another folder (nil/empty =
/// Tweaks root; pass @"global" for Global on new LC).
/// Same-name conflicts (incl. .disabled) are refused, never
/// overwritten. Bindings/Follow/Ignore/backups migrate with it.
- (nullable LCUpdaterTweakItem *)moveItem:(LCUpdaterTweakItem *)item
                                 toFolder:(nullable NSString *)folder
                                    error:(NSError **)error;

/// Signs every enabled .dylib directly in the folder
/// (nil = root page: root on old LC, global/ + root
/// strays on new LC).
- (void)signAllInFolder:(nullable NSString *)relativeFolderPath
             completion:(void (^)(BOOL success, NSString * _Nullable message))completion;

- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item
                completion:(void (^)(LCUpdaterTweakUpdateInfo * _Nullable info, NSError * _Nullable error))completion;
/// Checks every checkable item (skips frameworks, TweakLoader and tweaks
/// without a registered source). Results and per-tweak failures keyed by
/// relativePath, so a dead source does not look like "up to date".
- (void)checkAllUpdatesForItems:(NSArray<LCUpdaterTweakItem *> *)items
                     completion:(void (^)(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results,
                                          NSDictionary<NSString *, NSError *> *errors))completion;

/// Number of managed tweaks whose cached check says an update is
/// available, excluding LCAppUpdater itself (its update is counted
/// separately by the self-update check). Main queue only (1.5.21).
- (NSUInteger)availableTweakUpdateCount;
/// Stable identifiers ("tweak:<path>|<version>|<sha256>", path
/// with ".disabled" stripped) for the same set
/// availableTweakUpdateCount counts, for notification dedupe.
/// Disabled tweaks are excluded unless followed.
- (NSArray<NSString *> *)availableTweakUpdateIdentifiers;
/// Advisory background-check state for notification coalescing:
/// running now, and whether the last finished background check
/// succeeded (no errors; "nothing checkable" is authoritatively
/// empty; a persisted result restored after relaunch counts, an
/// interval-skip without one does not). Main queue only.
@property (nonatomic, readonly) BOOL backgroundUpdateCheckRunning;
@property (nonatomic, readonly) BOOL backgroundUpdateCheckCompleted;
/// Background check of every registered tweak (root + folders) for the
/// entry badge (1.5.21, Issue #26). Throttled by the
/// Settings auto-check interval (manual = no automatic run) and never
/// overlapping; results land in sharedUpdateResults
/// exactly like a manual "check all", so the Tweaks tab shows them too.
/// Call on the main queue.
- (void)checkAllTweakUpdatesInBackgroundIfNeeded;
/// Same background check, bypassing the auto-check interval (after an
/// install handoff / foreground return, so the badge is not stale).
/// Still never overlaps a running check. Main queue only.
- (void)checkAllTweakUpdatesInBackgroundForced;
/// Downloads + verifies a GitHub tweak update into info.downloadedData
/// without installing, so the UI can confirm after the download and
/// before replacing the file. No-op success for direct/deb (their
/// payload already arrived with the update check) and when data is
/// already present. Cancel keeps downloadedData for the next attempt.
- (void)prepareUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                  completion:(void (^)(BOOL success, NSString * _Nullable message))completion;
/// Reinstall variant: a not-available (up-to-date) result is
/// installable, and direct/.deb payloads the check discarded
/// as unchanged are downloaded again. Without this the
/// Manage Reinstall row always failed in the core.
- (void)prepareUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                   reinstall:(BOOL)reinstall
                  completion:(void (^)(BOOL success, NSString * _Nullable message))completion;

/// Installs an available update (github/direct/deb, incl. multi-dylib debs).
/// On success the registry is updated. `needsRestart` in the completion is
/// YES for global tweaks (restart LiveContainer) and NO for folder tweaks
/// (effective at the next launch of the app using that folder).
- (void)installUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                  completion:(void (^)(BOOL success, NSString *message, BOOL needsRestart))completion;
/// Reinstall variant of the above (see prepare…reinstall:).
/// A self-plugin reinstall only installs the same version,
/// never a downgrade.
- (void)installUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                   reinstall:(BOOL)reinstall
                  completion:(void (^)(BOOL success, NSString *message, BOOL needsRestart))completion;

/// Persistent update backups (1.5.16, Livebox idea): before a tweak dylib
/// is replaced, the current file is copied aside; the last 3 per tweak are
/// kept. A backup is best-effort — it must never block the update itself.
/// Backups live next to the Tweaks root (LCAppUpdaterTweakBackups), never
/// inside it, so they are never listed as tweaks.
- (nullable NSString *)tweakBackupsRootPath;
/// Date of the newest backup for a tweak, or nil when none exists.
/// The file name is a yyyyMMdd-HHmmss timestamp, so the newest file is
/// the newest backup.
- (nullable NSDate *)latestBackupDateForRelativePath:(NSString *)relativePath;
/// Sidecar metadata for the newest backup (version /
/// source / date recorded when the backup was made),
/// nil for backups predating metadata. Keys: version,
/// source, date (NSDate).
- (nullable NSDictionary<NSString *, id> *)
    latestBackupMetadataForRelativePath:(NSString *)relativePath;
/// Copies the dylib at `destination` aside as a backup (keyed by its path
/// relative to the Tweaks root, ".disabled" stripped), then prunes older
/// backups to the last 3. Returns YES when a backup of the current bytes
/// exists afterwards — including the dedupe case where the newest backup
/// is already identical and no new copy is created. NO when the
/// destination is not under the Tweaks root or the copy fails.
- (BOOL)backupDylibAtDestination:(NSString *)destination;
/// Mark/unmark the backups of the tweak at `destination` in use
/// for the whole replace/sign duration (storage cleanup keeps
/// them). Must pair; a destination outside the Tweaks root is a
/// no-op both ways.
- (void)beginBackupUseForDestination:(NSString *)destination;
- (void)endBackupUseForDestination:(NSString *)destination;
/// Reinstalls the newest backup for a tweak through the same sign flow as
/// an update (which first backs up the current file, so a rollback is
/// itself reversible). On success the registry's recorded version/SHA and
/// direct/.deb HEAD baseline are cleared, and the stashed original payload
/// hash is removed — the backup's version/hash are unknown, so the next check
/// offers the update again instead of reporting "up to date". Completion runs
/// on the main queue.
- (void)rollbackItem:(LCUpdaterTweakItem *)item
          completion:(void (^)(BOOL success, NSString * _Nullable message, BOOL needsRestart))completion;

/// Records a plugin self-update in the tweak registry (1.5.10). The
/// self-update replaces LCAppUpdater.dylib directly, bypassing the Tweaks
/// tab's installs, so without this the registry keeps the old
/// installedVersion and the Tweaks tab keeps showing the old version and
/// prompting an update. Updates the recorded version + payload SHA for the
/// plugin's own file (destination must be the file the self-update just
/// wrote) and discards any cached update result for it. Safe to call when
/// no source is bound for the plugin — the payload hash is still noted so
/// a source bound later gets the right hash. May be called from any queue.
- (void)recordPluginSelfUpdateToVersion:(nullable NSString *)version
                                sha256:(nullable NSString *)sha256
                           destination:(nullable NSString *)destination;

/// Downloads a direct/.deb update source once and records the downloaded
/// payload's SHA as the installed SHA (1.5.11, "auto-match SHA"). Binding
/// a URL otherwise records the on-disk file's hash, which was rpath-patched
/// and re-signed at import, so the next check reports a phantom update and
/// the user must reinstall the same version to make the SHA match. The SHA
/// is computed exactly like the update check does (direct: the downloaded
/// .dylib; deb: the extracted .dylib matching the installed file name).
/// On failure nothing is changed. Completion runs on the main queue.
- (void)autoMatchSHAForItem:(LCUpdaterTweakItem *)item
                 completion:(void (^)(BOOL success, NSString * _Nullable message))completion;

/// Imports one validated .dylib into a folder (nil/empty =
/// Global: global/ on new LC, root on old LC): rpath patch is
/// attempted, then the file is signed. Returns the new item; a signing
/// failure still returns the item together with an error.
- (void)importDylibData:(NSData *)data
               fileName:(NSString *)fileName
             intoFolder:(nullable NSString *)relativeFolderPath
             completion:(void (^)(LCUpdaterTweakItem * _Nullable item, NSError * _Nullable error))completion;

/// Installs the .dylib(s) extracted from .deb data into a folder
/// (nil/empty = Global, as above). Used by the unified GitHub import for a .deb
/// Release asset, whose bytes arrive through the token-aware
/// GitHub download instead of a plain URL fetch.
- (void)importDebData:(NSData *)data
           intoFolder:(nullable NSString *)relativeFolderPath
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> * _Nullable items, NSError * _Nullable error))completion;

/// Prepares a .deb import without installing: extracts and
/// matches every inner .dylib against the folder (inner name, or
/// the bound copy for `source` / `targetItem`, incl. a renamed
/// bound tweak). `source` is the known importing source (GitHub
/// repo + .deb asset, or a .deb URL; nil for a local file, where
/// a copy bound to a same-named .deb asset still matches);
/// `version` / `assetSHA256` are its Release version and .deb
/// digest when known. Completion on the main queue; on error no
/// plan is returned and nothing was installed.
- (void)prepareDebData:(NSData *)data
            intoFolder:(nullable NSString *)relativeFolderPath
            targetItem:(nullable LCUpdaterTweakItem *)targetItem
                source:(nullable LCUpdaterTweakSource *)source
               version:(nullable NSString *)version
           assetSHA256:(nullable NSString *)assetSHA256
             assetName:(nullable NSString *)assetName
            completion:(void (^)(LCUpdaterDebImportPlan * _Nullable plan, NSError * _Nullable error))completion;
/// Installs a prepared plan: each matched copy is replaced in
/// place (filename and enabled/disabled state preserved; a
/// conflict pair replaces the enabled copy), unmatched dylibs
/// import as new. Bound copies' registry entries are updated
/// from the plan's known source (version/SHA/asset), or, for a
/// local file, their installed SHA is refreshed and the HEAD
/// baseline cleared — never a fabricated version. Unbound copies
/// are not auto-bound; the save-source offer still decides.
/// `deleteDisabledCopies` first deletes the plan's conflict
/// disabled copies. Consumes the plan either way.
- (void)installDebPlan:(LCUpdaterDebImportPlan *)plan
  deleteDisabledCopies:(BOOL)deleteDisabledCopies
            completion:(void (^)(NSArray<LCUpdaterTweakItem *> * _Nullable items, NSError * _Nullable error))completion;

/// Downloads a .dylib or .deb from a URL and installs it into a folder.
/// detectedKind is @"direct" or @"deb".
- (void)importFromURL:(NSURL *)url
           intoFolder:(nullable NSString *)relativeFolderPath
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> * _Nullable items, NSString * _Nullable detectedKind, NSError * _Nullable error))completion;

/// Replaces an already-imported .dylib (enabled or disabled copy,
/// state preserved) with new bytes through the backup/sign/
/// rollback pipeline, instead of failing with "already exists"
/// or creating an enabled/disabled conflict pair. Falls back to
/// a plain import when no copy exists.
- (void)replaceDylibData:(NSData *)data
                fileName:(NSString *)fileName
              intoFolder:(nullable NSString *)relativeFolderPath
              completion:(void (^)(LCUpdaterTweakItem * _Nullable item, NSError * _Nullable error))completion;

/// Replaces the actual matched copy (`targetItem`, e.g. a renamed
/// tweak bound to this asset) in place: its filename and
/// enabled/disabled state are preserved, never a twin under the
/// asset name. `source` is the known importing source (GitHub /
/// direct URL; nil for a local file): a bound copy's registry
/// entry is updated to it with `version` / `sha256` when known
/// (payload SHA otherwise); a local replace refreshes the bound
/// entry's installed SHA and clears its HEAD baseline, keeping
/// its version. An unbound copy is not auto-bound.
- (void)replaceDylibData:(NSData *)data
              targetItem:(LCUpdaterTweakItem *)targetItem
    conflictDisabledItem:(nullable LCUpdaterTweakItem *)conflictDisabledItem
                  source:(nullable LCUpdaterTweakSource *)source
                 version:(nullable NSString *)version
                  sha256:(nullable NSString *)sha256
              completion:(void (^)(LCUpdaterTweakItem * _Nullable item, NSError * _Nullable error))completion;

/// importFromURL with an explicit replace-existing choice for a
/// direct .dylib whose name is already imported.
- (void)importFromURL:(NSURL *)url
           intoFolder:(nullable NSString *)relativeFolderPath
      replaceExisting:(BOOL)replaceExisting
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> * _Nullable items, NSString * _Nullable detectedKind, NSError * _Nullable error))completion;

/// importFromURL replacing the actual matched copy (renamed /
/// disabled / conflict pair) for a direct .dylib; the bound
/// copy's registry entry is updated to this URL + payload SHA.
/// A .deb URL installs through a prepared plan with no card —
/// the UI uses prepareDebData: directly when it must ask first.
- (void)importFromURL:(NSURL *)url
           intoFolder:(nullable NSString *)relativeFolderPath
           targetItem:(nullable LCUpdaterTweakItem *)targetItem
      replaceExisting:(BOOL)replaceExisting
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> * _Nullable items, NSString * _Nullable detectedKind, NSError * _Nullable error))completion;

/// Imports a local .dylib or .deb file (e.g. from the document picker).
/// detectedKind is @"direct" or @"deb".
- (void)importLocalFileAtURL:(NSURL *)fileURL
                  intoFolder:(nullable NSString *)relativeFolderPath
                  completion:(void (^)(NSArray<LCUpdaterTweakItem *> * _Nullable items, NSString * _Nullable detectedKind, NSError * _Nullable error))completion;
@end

NS_ASSUME_NONNULL_END
