// LCAppUpdater — Browse tab UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - Browse tab

@interface LCUpdaterBrowseViewController ()
- (void)configureListCell:(LCUpdaterAppCell *)cell
              atIndexPath:(NSIndexPath *)indexPath;
- (void)configureGridCell:(LCUpdaterBrowseGridCell *)cell
              atIndexPath:(NSIndexPath *)indexPath;
- (void)retryFailedSources:(NSArray<LCSourceStatus *> *)failed
                     index:(NSUInteger)index
                generation:(NSUInteger)generation;
- (LCSourceStatus *)selectedSourceStatus;
- (NSString *)sourcesFooterMetaForStatus:(LCSourceStatus *)status;
@end

static NSString *LCUpdaterBrowseShortAgo(NSDate *date);

/// The Browse "+" opens a menu (Add Source / Download IPA
/// from URL), so its accessibility label names both
/// actions instead of a generic "Add".
static NSString *LCUpdaterBrowsePlusAccessibilityLabel(void) {
    return [NSString stringWithFormat:@"%@ / %@ / %@",
        LCLocalized(@"Add Source"),
        LCLocalized(@"Download IPA from URL"),
        LCLocalized(@"Import IPA from File")];
}

static void LCUpdaterFlushBrowseCellTiming(void);
static void LCUpdaterRecordBrowseCellTiming(double ms, NSUInteger entries,
                                            BOOL isGrid);

/// Failure detail for a batch addSourceEntries: result
/// ({added, duplicates, invalid, truncated}): the batch
/// API reports counts, not per-entry errors, so the
/// sheet/alert lists the non-zero buckets instead of the
/// old per-entry failure lines.
static NSArray<NSString *> *LCUpdaterBatchAddFailureLines(
    NSDictionary<NSString *, NSNumber *> *result) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSUInteger duplicates =
        result[@"duplicates"].unsignedIntegerValue;
    NSUInteger invalid = result[@"invalid"].unsignedIntegerValue;
    NSUInteger truncated =
        result[@"truncated"].unsignedIntegerValue;
    if (duplicates) {
        [lines addObject:LCLocalizedFormat(
            @"Duplicate sources: %lu",
            (unsigned long)duplicates)];
    }
    if (invalid) {
        [lines addObject:LCLocalizedFormat(
            @"Invalid entries: %lu", (unsigned long)invalid)];
    }
    if (truncated) {
        [lines addObject:LCLocalizedFormat(
            @"Skipped over limit: %lu",
            (unsigned long)truncated)];
    }
    return lines;
}


/// Developer segment is noise when it just repeats the app
/// name ("AddRepo x CyPwn" under AddRepo) or is a filename
/// leaked into metadata. Compare alphanumeric-only lowercase.
static BOOL LCUpdaterDeveloperRepeatsName(NSString *developer,
                                          NSString *name) {
    if (!developer.length) { return YES; }
    NSString *lower = developer.lowercaseString;
    if ([lower hasSuffix:@".ipa"] || [lower containsString:@"_"]) {
        return YES;
    }
    NSCharacterSet *keep =
        [NSCharacterSet alphanumericCharacterSet];
    NSString *devKey = [[lower componentsSeparatedByCharactersInSet:
        keep.invertedSet] componentsJoinedByString:@""];
    NSString *nameKey = [[name.lowercaseString
        componentsSeparatedByCharactersInSet:keep.invertedSet]
        componentsJoinedByString:@""];
    if (!devKey.length) { return YES; }
    return nameKey.length &&
        ([devKey containsString:nameKey] ||
         [nameKey containsString:devKey]);
}

/// Lazy per-entry cell view model (8000-app lists): every
/// string/identity/resolution a Browse cell renders,
/// computed once on first display or prefetch and reused
/// on every dequeue, instead of recomputing per cell and
/// caching match/installed/resolution in three separate
/// pointer dictionaries. Browse keeps VMs in a sparse
/// dictionary keyed by entry index — no 8000-entry
/// precompute or slot array; only visited/prefetched rows
/// ever build one, and the dictionary is swapped out
/// wholesale by clearBrowseCellCaches (snapshot
/// apply, filter dispatch/install, language or state-
/// generation change on viewWillAppear, display-map or
/// source-selection change). A built-count cap bounds
/// retention on a full 8000-row scroll: past the cap the
/// dictionary resets and visible rows rebuild lazily.
/// Grid-only fields build on first grid use, so list-only
/// browsing never pays for them (and vice versa the list
/// fields are the shared core both surfaces need).
@interface LCUpdaterBrowseCellVM : NSObject
@property (nonatomic, strong) LCSourceApp *app;
@property (nonatomic, strong) LCAppUpdateMatch *match;
@property (nonatomic, strong) LCInstalledApp *installed;
@property (nonatomic, strong) LCUpdaterTargetResolution *resolution;
@property (nonatomic, strong) NSArray<LCSourceApp *> *group;
@property (nonatomic, strong)
    LCUpdaterSourceDisplayIdentity *identity;
@property (nonatomic, assign) BOOL showSourceName;
@property (nonatomic, strong) LCSourceVersion *target;
@property (nonatomic, copy) NSString *versionTo;
@property (nonatomic, copy) NSString *listVersion;
@property (nonatomic, copy) NSString *secondary;
@property (nonatomic, copy) NSString *sourceLabel;
@property (nonatomic, copy) NSString *actionTitle;
@property (nonatomic, assign) LCPillStyle actionStyle;
@property (nonatomic, assign) BOOL needsUnlock;
@property (nonatomic, strong) LCSourceApp *unlockApp;
@property (nonatomic, assign) BOOL beta;
@property (nonatomic, copy) NSString *actionAccessibilityLabel;
@property (nonatomic, copy) NSString *accessibilityLabel;
@property (nonatomic, copy) NSString *effectiveBundle;
// List meta attributed string, built on first apply and
// reused on every dequeue (cell-config was rebuilding it
// per cell during scroll). Keyed by content size
// category so Dynamic Type changes rebuild it.
@property (nonatomic, strong)
    NSAttributedString *listMetaAttributed;
@property (nonatomic, copy) NSString *listMetaCategory;
// Grid fields, built lazily by LCUpdaterBrowseCellVMGrid.
@property (nonatomic, assign) BOOL gridBuilt;
@property (nonatomic, copy) NSString *gridMeta;
@property (nonatomic, assign) NSInteger gridMetaColorKind;
@property (nonatomic, assign) BOOL gridUpdate;
@property (nonatomic, copy) NSString *gridAccessibilityLabel;
@end

@implementation LCUpdaterBrowseCellVM
@end

/// hasCachedMatchInstalled distinguishes "Browse already
/// resolved match/installed for this cell (either may be
/// nil)" from "not provided, look them up here" (the
/// Sources page wrapper below). Group is Browse's merged
/// group for the entry (nil in single-source/Sources).
static LCUpdaterBrowseCellVM *LCUpdaterBuildBrowseCellVM(
    LCSourceApp *app, LCUpdaterSnapshot *snapshot,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
    BOOL showSourceName,
    LCUpdaterTargetResolution *cachedResolution,
    NSString * _Nullable sourceLabelOverride,
    LCAppUpdateMatch * _Nullable cachedMatch,
    LCInstalledApp * _Nullable cachedInstalled,
    BOOL hasCachedMatchInstalled,
    NSArray<LCSourceApp *> * _Nullable group) {
    // Each lookup once per VM: match/installed come from
    // the caller when provided, and the uncached-
    // resolution fallback resolves from the same installed
    // app instead of LCUpdaterResolutionForSourceApp
    // re-running match/installed internally (identical
    // inputs: target source from app + installed bundle/
    // version/build).
    LCAppUpdateMatch *match = hasCachedMatchInstalled
        ? cachedMatch : LCUpdaterMatchForSourceApp(snapshot, app);
    LCInstalledApp *installed = hasCachedMatchInstalled
        ? cachedInstalled
        : (match.installed ?:
            LCUpdaterInstalledAppForSourceApp(snapshot, app));
    LCUpdaterTargetResolution *resolution = cachedResolution ?:
        LCUpdaterResolveSourceTargetForInstalledBundle(
            LCUpdaterTargetSourceFromSourceApp(app),
            installed.bundleIdentifier, installed.version,
            installed.buildVersion);
    // Identity is needed even with showSourceName=NO: the
    // install accessibility label and the download flow
    // carry it. Computed once per VM (per generation:
    // Browse drops VMs when the display map changes).
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(app, displayMap);
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    // displayVersion is a computed, allocating property:
    // evaluate the latest version's once and share it as
    // the fallback for both version strings.
    NSString *latestDisplayVersion =
        app.latestVersion.displayVersion ?:
            LCLocalized(@"No Version Available");
    NSString *versionTo = LCUpdaterResolutionVersionString(
        resolution, latestDisplayVersion);
    // Row label only: Current rows name the actual version
    // with its tag; accessibility/action text keep versionTo
    // (the reinstall target) plus the header status, which
    // already carries the actual (tag) form. Non-Current
    // list text is exactly versionTo (same helper, same
    // fallback), so only Current pays the second helper.
    NSString *listVersion =
        resolution.state == LCUpdaterTargetStateCurrent
            ? LCUpdaterResolutionListVersionString(
                  resolution, installed, latestDisplayVersion)
            : versionTo;
    // In the merged All view the representative may not be the
    // locked member; the match preserves that identity.
    LCSourceApp *unlockApp = LCUpdaterAppNeedsUnlock(app) ? app
        : (showSourceName && LCUpdaterAppNeedsUnlock(match.lockedSourceApp)
            ? match.lockedSourceApp : nil);
    BOOL needsUnlock = !resolution.hasAllowedDownload && unlockApp != nil;
    NSString *actionTitle = needsUnlock ? LCLocalized(@"Unlock")
        : LCUpdaterResolutionActionTitle(resolution);
    // Meta line parts after the version: status (when it
    // matters), developer, size. Source name is appended by
    // the cell when showSourceName.
    NSMutableArray<NSString *> *metaParts = [NSMutableArray array];
    // Size right after the version so it is never truncated
    // away; source name stays last (cell appends it).
    NSString *sizeText = LCFormatSize(target.size ?: target.displaySize);
    if (sizeText.length) { [metaParts addObject:sizeText]; }
    if (!actionTitle.length) {
        NSString *status =
            LCUpdaterResolutionHeaderStatus(resolution, installed);
        if (status.length) { [metaParts addObject:status]; }
    } else if (needsUnlock) {
        [metaParts addObject:LCLocalized(@"Locked")];
    }
    NSString *developer = resolution.metadataDeveloperName.length
        ? resolution.metadataDeveloperName : app.developerName;
    if (!LCUpdaterDeveloperRepeatsName(developer, app.name)) {
        [metaParts addObject:developer];
    }
    LCUpdaterBrowseCellVM *vm = [[LCUpdaterBrowseCellVM alloc] init];
    vm.app = app;
    vm.match = match;
    vm.installed = installed;
    vm.resolution = resolution;
    vm.group = group;
    vm.identity = identity;
    vm.showSourceName = showSourceName;
    vm.target = target;
    vm.versionTo = versionTo;
    vm.listVersion = listVersion;
    vm.secondary = metaParts.count
        ? [metaParts componentsJoinedByString:@" · "] : nil;
    vm.sourceLabel = showSourceName
        ? (sourceLabelOverride.length
            ? sourceLabelOverride : identity.wideDisplayName)
        : nil;
    vm.actionTitle = actionTitle;
    // Shared pill semantics: Update solid blue,
    // Install light blue, Reinstall light orange;
    // Unlock stays solid blue.
    vm.actionStyle = needsUnlock ? LCPillStylePrimary
        : LCUpdaterResolutionActionStyle(resolution);
    vm.needsUnlock = needsUnlock;
    vm.unlockApp = unlockApp;
    vm.beta = target.prerelease || app.latestVersion.prerelease;
    vm.actionAccessibilityLabel = needsUnlock
        ? LCLocalizedFormat(@"Unlock %@", app.name)
        : LCUpdaterInstallAccessibilityLabel(resolution, app.name, versionTo, identity);
    vm.accessibilityLabel = LCUpdaterDetailsAccessibilityLabel(
        app.name, versionTo, resolution, installed, nil,
        showSourceName ? identity : nil);
    vm.effectiveBundle =
        LCUpdaterEffectiveBundleForSourceApp(app, installed);
    return vm;
}

/// Grid-only fields, computed on first grid display/
/// prefetch and cached in the VM. Meta color is a kind,
/// not a UIColor, so a stored VM never freezes an
/// appearance-resolved color.
static void LCUpdaterBrowseCellVMEnsureGrid(
    LCUpdaterBrowseCellVM *vm) {
    if (vm.gridBuilt) {
        return;
    }
    vm.gridBuilt = YES;
    LCSourceApp *app = vm.app;
    LCUpdaterTargetResolution *resolution = vm.resolution;
    LCInstalledApp *installed = vm.installed;
    NSString *version = vm.versionTo;
    // One meta line: status wins when it matters, else
    // "vX · size". Update gets blue meta + icon dot.
    // Plain version and size are computed inside the
    // branches that render them (Unlock/error metas use
    // neither; size only appears on Install).
    BOOL gridUnlock = !resolution.hasAllowedDownload &&
        (LCUpdaterAppNeedsUnlock(app) ||
         (vm.showSourceName &&
          LCUpdaterAppNeedsUnlock(vm.match.lockedSourceApp)));
    NSString *gridMeta;
    NSInteger colorKind = 0; // 0 default, 1 orange, 2 blue
    BOOL gridUpdate = NO;
    if (gridUnlock) {
        gridMeta = LCLocalized(@"Unlock");
        colorKind = 1;
    } else if (resolution.state == LCUpdaterTargetStateUpdate) {
        NSString *plain =
            LCUpdaterGridPlainVersion(resolution, installed, version);
        gridMeta = [NSString stringWithFormat:@"→ %@", plain];
        colorKind = 2;
        gridUpdate = YES;
    } else if (resolution.state == LCUpdaterTargetStateCurrent) {
        NSString *plain =
            LCUpdaterGridPlainVersion(resolution, installed, version);
        gridMeta = [plain hasPrefix:@"v"] ? plain
            : [NSString stringWithFormat:@"v%@", plain];
    } else if (resolution.state == LCUpdaterTargetStateInstall) {
        NSString *plain =
            LCUpdaterGridPlainVersion(resolution, installed, version);
        LCSourceVersion *gridTarget =
            LCUpdaterTargetVersionForResolution(resolution);
        NSString *gridSize =
            LCFormatSize(gridTarget.size ?: gridTarget.displaySize);
        gridMeta = gridSize.length
            ? [NSString stringWithFormat:@"v%@ · %@", plain, gridSize]
            : [NSString stringWithFormat:@"v%@", plain];
    } else {
        gridMeta = LCUpdaterResolutionGridStatus(resolution, installed);
    }
    vm.gridMeta = gridMeta;
    vm.gridMetaColorKind = colorKind;
    vm.gridUpdate = gridUpdate;
    vm.gridAccessibilityLabel =
        LCUpdaterDetailsAccessibilityLabel(
            app.name, version, resolution, installed, nil,
            vm.showSourceName ? vm.identity : nil);
}

static void LCUpdaterApplyBrowseCellVM(
    LCUpdaterAppCell *cell, LCUpdaterBrowseCellVM *vm,
    UIViewController *controller) {
    LCSourceApp *app = vm.app;
    if (vm.installed.icon) {
        [cell applyIcon:vm.installed.icon];
    } else {
        [cell applyIconURL:app.iconURL];
    }
    [cell applyInstalledListStyle:NO];
    NSString *category = cell.traitCollection
        .preferredContentSizeCategory;
    if (![vm.listMetaCategory isEqualToString:category]) {
        vm.listMetaCategory = category;
        // Empty attributed string, not nil, for a meta-less
        // row: nil failed the gate above on every dequeue
        // and rebuilt the (empty) meta per cell forever.
        vm.listMetaAttributed = LCUpdaterAppCellMetaAttributed(
            vm.resolution.state == LCUpdaterTargetStateUpdate
                ? (vm.installed.version ?: @"?") : nil,
            vm.listVersion,
            vm.resolution.state == LCUpdaterTargetStateUpdate,
            vm.secondary, vm.sourceLabel)
            ?: [[NSAttributedString alloc] init];
    }
    [cell configureTitle:app.name
        metaAttributed:vm.listMetaAttributed
           actionTitle:vm.actionTitle
           actionStyle:vm.actionStyle];
    [cell setBetaBadgeVisible:vm.beta];
    [cell setActionAccessibilityLabel:vm.actionAccessibilityLabel];
    __weak UIViewController *weakController = controller;
    // Download branch only runs when !needsUnlock, where
    // actionTitle is exactly the resolution action title.
    cell.actionHandler = vm.needsUnlock
        ? ^{
            UIViewController *host = weakController;
            if (!host) { return; }
            LCUpdaterPresentUnlock(host, vm.unlockApp ?: app,
                vm.installed.version, vm.effectiveBundle,
                app.iconURL, vm.installed.icon, vm.target);
        }
        : (vm.resolution.hasAllowedDownload
        ? ^{
            UIViewController *host = weakController;
            if (!host || !vm.target) { return; }
            LCUpdaterDownloadThenInstallWithSourceIdentity(
                host,
                app.name ?: @"",
                vm.installed.version,
                LCUpdaterResolutionVersionString(vm.resolution, nil),
                vm.target,
                vm.effectiveBundle,
                vm.actionTitle,
                vm.identity, app.iconURL, vm.installed.icon);
        } : nil);
    cell.accessibilityLabel = vm.accessibilityLabel;
    cell.accessibilityHint = LCLocalized(@"Shows version history and app details");
}

/// Pending placeholder (match index/claims still building
/// off-main for a large list): name + declared version +
/// icon only. No action pill (nil title hides/disables
/// it), handler nil, no source/status claim the lookup
/// has not verified yet. The ready notification
/// reconfigures visible cells in place.
static void LCUpdaterConfigurePendingListCell(
    LCUpdaterAppCell *cell, LCSourceApp *app) {
    [cell applyInstalledListStyle:NO];
    [cell applyIconURL:app.iconURL];
    [cell configureTitle:app.name
             versionFrom:nil
               versionTo:app.latestVersion.displayVersion ?:
                   LCLocalized(@"No Version Available")
           emphasizeNew:NO
              secondary:nil
                 source:nil
            actionTitle:nil
            actionStyle:LCPillStyleNeutral];
    [cell setBetaBadgeVisible:app.latestVersion.prerelease];
    [cell setActionAccessibilityLabel:nil];
    cell.actionHandler = nil;
    cell.accessibilityLabel = app.name;
    cell.accessibilityHint = nil;
}

static void LCUpdaterConfigurePendingGridCell(
    LCUpdaterBrowseGridCell *cell, LCSourceApp *app) {
    [cell configureName:app.name
                   meta:app.latestVersion.displayVersion ?:
                       LCLocalized(@"No Version Available")
              metaColor:nil
            updateBadge:NO
           currentBadge:NO
                iconURL:app.iconURL
                   icon:nil];
    [cell setDetailsAccessibilityLabel:app.name];
    cell.detailsHandler = nil;
}

LCUpdaterBrowseCellVM *LCUpdaterBuildSourceAppCellVM(
    LCSourceApp *app, LCUpdaterSnapshot *snapshot,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
    BOOL *outPending) {
    if (outPending) { *outPending = NO; }
    if (!app) { return nil; }
    LCAppUpdateMatch *match = nil;
    LCInstalledApp *installed = nil;
    if (snapshot.library.count >= 1500) {
        // Same non-blocking gate as Browse cells: never build
        // the whole match index on the main thread for one row.
        LCUpdaterMatchLookupState state =
            LCUpdaterMatchAndInstalledForSourceAppIfReady(
                snapshot, app, &match, &installed);
        if (state == LCUpdaterMatchLookupStatePending) {
            if (outPending) { *outPending = YES; }
            return nil;
        }
    } else {
        LCUpdaterMatchAndInstalledForSourceApp(
            snapshot, app, &match, &installed);
    }
    LCUpdaterTargetResolution *resolution =
        LCUpdaterResolveSourceTargetForInstalledBundle(
            LCUpdaterTargetSourceFromSourceApp(app),
            installed.bundleIdentifier, installed.version,
            installed.buildVersion);
    return LCUpdaterBuildBrowseCellVM(
        app, snapshot, displayMap ?: @{}, NO, resolution,
        nil, match, installed, YES, nil);
}
void LCUpdaterApplySourceAppCellVM(LCUpdaterAppCell *cell,
                                   LCUpdaterBrowseCellVM *vm,
                                   UIViewController *controller) {
    if (cell && vm) {
        LCUpdaterApplyBrowseCellVM(cell, vm, controller);
    }
}
void LCUpdaterConfigurePendingSourceAppCell(LCUpdaterAppCell *cell,
                                            LCSourceApp *app) {
    if (cell && app) {
        LCUpdaterConfigurePendingListCell(cell, app);
    }
}
void LCUpdaterConfigureSourceAppCell(LCUpdaterAppCell *cell,
                                            LCSourceApp *app,
                                            LCUpdaterSnapshot *snapshot,
                                            NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
                                            UIViewController *controller,
                                            BOOL showSourceName,
                                            LCUpdaterTargetResolution *cachedResolution) {
    // Sources page: transient VM, same builder/apply as
    // Browse's cached VMs so the two surfaces cannot drift.
    LCUpdaterApplyBrowseCellVM(cell,
        LCUpdaterBuildBrowseCellVM(app, snapshot,
            displayMap ?: @{}, showSourceName, cachedResolution,
            nil, nil, nil, NO, nil),
        controller);
}
NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus *status) {
    if (status.isGitHub) {
        return LCUpdaterGitHubSourceKey(status.gitHubFullName) ?: @"";
    }
    return LCUpdaterCanonicalArchiveURLString(status.url) ?: status.name ?: @"";
}

/// Source filter is a UIMenu dropdown on the summary row (Hui
/// 2026-12-25: the capsule pill row is gone); entries show as a
/// list (default) or 3/4-column grids, sorted by default order /
/// recently updated / name. Layout and sort persist; the source
/// selection does not (all sources on each open).

// Browse menu buttons are configuration-based; setting
// titleLabel.font directly is overwritten whenever the configuration is
// reassigned (menu title refresh), silently
// falling back to the configuration's default font. Route the font
// through the configuration's text-attributes transformer instead.
// Fixed 13pt semibold, single line.
static NSString *LCUpdaterBrowseEntryStableKey(LCSourceApp *app) {
    if (!app) {
        return @"";
    }
    return [NSString stringWithFormat:@"%@\n%@\n%@",
            LCUpdaterTargetSourceKeyForSourceApp(app) ?: @"",
            LCTrimmedBundleIdentifier(app.bundleIdentifier) ?: @"",
            app.name ?: @""];
}


/// C08 diffing key: stable identity per entry, occurrence-suffixed
/// so duplicate listings stay distinct. Same key sequence = same
/// rows in same order, so only visible cells need reconfiguring.
static NSArray<NSString *> *LCUpdaterBrowseEntryKeys(
    NSArray<LCSourceApp *> *entries) {
    NSMutableArray<NSString *> *keys =
        [NSMutableArray arrayWithCapacity:entries.count];
    NSMutableDictionary<NSString *, NSNumber *> *seen =
        [NSMutableDictionary dictionary];
    for (LCSourceApp *app in entries) {
        NSString *base = [NSString stringWithFormat:@"%@|%@|%@|%@",
            app.sourceURL.absoluteString ?: @"",
            app.gitHubFullName ?: @"",
            app.bundleIdentifier ?: @"", app.name ?: @""];
        NSUInteger n = seen[base].unsignedIntegerValue;
        seen[base] = @(n + 1);
        [keys addObject:[NSString stringWithFormat:@"%@#%lu", base,
            (unsigned long)n]];
    }
    return keys;
}

/// Compact hash of every version's target-relevant fields
/// (see Installed): resolution may target a non-latest
/// version, so latest-only keying deduped its correction.
/// Allocation-free: the old per-version stringWithFormat
/// ran on the main thread for every entry (and merged
/// member) on each publish/keystroke under the sync
/// threshold, so a source with hundreds of versions per
/// app paid hundreds of thousands of formats per round.
static NSUInteger LCUpdaterBrowseMixHashString(
    NSUInteger hash, NSString *string) {
    NSUInteger length = string.length;
    hash ^= length + 0x9e3779b97f4a7c15ULL;
    hash *= 1099511628211ULL;
    for (NSUInteger i = 0; i < length; i++) {
        hash ^= [string characterAtIndex:i];
        hash *= 1099511628211ULL;
    }
    hash ^= (NSUInteger)'|';
    hash *= 1099511628211ULL;
    return hash;
}
static NSUInteger LCUpdaterBrowseVersionsTargetHash(
    NSArray<LCSourceVersion *> *versions) {
    NSUInteger hash = 1469598103934665603ULL;
    for (LCSourceVersion *version in versions ?: @[]) {
        hash = LCUpdaterBrowseMixHashString(
            hash, version.version);
        hash = LCUpdaterBrowseMixHashString(
            hash, version.buildVersion);
        hash = LCUpdaterBrowseMixHashString(
            hash, version.displayVersion);
        hash = LCUpdaterBrowseMixHashString(
            hash, version.downloadURL.absoluteString);
        hash ^= (NSUInteger)(version.size
            ?: version.displaySize).unsignedLongLongValue;
        hash *= 1099511628211ULL;
        hash ^= version.prerelease ? 1 : 0;
        hash *= 1099511628211ULL;
        // llround to int64 first: casting a negative
        // (pre-2001) interval straight to NSUInteger is
        // UB, and truncation dropped sub-second changes
        // (batch5 MINOR-6). Nil date reads 0.
        hash ^= (NSUInteger)llround(
            [version.releaseDate
                timeIntervalSinceReferenceDate]);
        hash *= 1099511628211ULL;
        hash = LCUpdaterBrowseMixHashString(
            hash, version.assetSHA256);
        hash ^= (NSUInteger)';';
        hash *= 1099511628211ULL;
    }
    return hash;
}

/// Content counterpart to the identity keys: name/version/icon/
/// size/state a cell actually renders. Identity+content unchanged
/// (progressive partial from another source) -> skip the reload
/// entirely; identity same but content changed -> visible cells
/// only. Metrics category rides along so a Dynamic Type change
/// never dedupes away.
static NSArray<NSString *> *LCUpdaterBrowseEntryContentKeys(
    NSArray<LCSourceApp *> *entries,
    NSDictionary<NSString *, NSArray<LCSourceApp *> *> *mergedGroups,
    NSString *metrics,
    NSArray<LCInstalledApp *> *installedApps,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap) {
    NSMutableArray<NSString *> *keys =
        [NSMutableArray arrayWithCapacity:entries.count + 2];
    [keys addObject:metrics ?: @""];
    // Installed state drives Update/Current/Reinstall and
    // the rendered installed version: an install landing
    // with unchanged source data must not dedupe away.
    NSMutableString *installedKey = [NSMutableString string];
    for (LCInstalledApp *installed in installedApps ?: @[]) {
        // Icon presence: the installed icon wins over the
        // remote one in both cell types, so an icon landing
        // on rescan must not dedupe away.
        [installedKey appendFormat:@"%@=%@/%@/%d;",
            installed.bundleIdentifier.lowercaseString ?: @"",
            installed.version ?: @"",
            installed.buildVersion ?: @"",
            installed.hasIcon];
    }
    [keys addObject:installedKey];
    for (LCSourceApp *app in entries) {
        LCSourceVersion *latest = app.latestVersion;
        NSMutableString *key = [NSMutableString stringWithFormat:
            @"%@|%@|%@|%@|%@|%@|%@|%d|%d|%lu",
            app.name ?: @"", latest.displayVersion ?: @"",
            latest.buildVersion ?: @"",
            app.iconURL.absoluteString ?: @"",
            latest.size ?: latest.displaySize ?: @"",
            app.sourceName ?: @"", app.developerName ?: @"",
            app.locked, latest.prerelease,
            (unsigned long)app.versions.count];
        [key appendFormat:@"|%@|%@|%@|%lu",
            latest.downloadURL.absoluteString ?: @"",
            latest.version ?: @"",
            latest.releaseDate ?: @"",
            (unsigned long)LCUpdaterBrowseVersionsTargetHash(
                app.versions)];
        // Resolved display identity, not just app.sourceName:
        // a collision marker appearing/disappearing (another
        // source added/removed/renamed, measured head changed)
        // rewrites the rendered source label + accessibility
        // text while every raw field above stays identical, so
        // keying the raw name deduped the repaint away.
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForSourceApp(app, displayMap);
        [key appendFormat:@"|%@|%@|%@|%@",
            identity.wideDisplayName ?: @"",
            identity.gridDisplayName ?: @"",
            identity.accessibleLabel ?: @"",
            identity.marker ?: @""];
        NSString *bundle =
            LCTrimmedBundleIdentifier(app.bundleIdentifier)
                .lowercaseString;
        for (LCSourceApp *member in
                 (bundle.length ? mergedGroups[bundle] : nil) ?: @[]) {
            // Aggregate resolution reads every member's
            // locked flag, developer, and target build /
            // prerelease / link — not just the
            // representative's — so all of them key here.
            LCUpdaterSourceDisplayIdentity *memberIdentity =
                LCUpdaterDisplayIdentityForSourceApp(member, displayMap);
            [key appendFormat:@"|%@:%@:%@:%d:%d:%@:%@:%lu",
                member.sourceName ?: @"",
                member.latestVersion.displayVersion ?: @"",
                member.latestVersion.buildVersion ?: @"",
                member.locked,
                member.latestVersion.prerelease,
                member.developerName ?: @"",
                memberIdentity.wideDisplayName ?: @"",
                (unsigned long)LCUpdaterBrowseVersionsTargetHash(
                    member.versions)];
        }
        [keys addObject:key];
    }
    return keys;
}

/// Order-sensitive hash of a key sequence (count + each
/// key's length and characters), computed where the keys
/// are built (background filter queue for large lists) so
/// apply compares hashes instead of walking two O(N)
/// string arrays on the main thread. A collision only
/// downgrades a full reload to a visible-rows reload /
/// skip; visible rows repaint from current entries on
/// the visible path, and the next differing publish
/// full-reloads.
static NSUInteger LCUpdaterBrowseKeysHash(
    NSArray<NSString *> *keys) {
    uint64_t hash = 1469598103934665603ULL;
    hash ^= (uint64_t)keys.count;
    hash *= 1099511628211ULL;
    for (NSString *key in keys ?: @[]) {
        hash ^= (uint64_t)key.length;
        hash *= 1099511628211ULL;
        for (NSUInteger i = 0; i < key.length; i++) {
            hash ^= [key characterAtIndex:i];
            hash *= 1099511628211ULL;
        }
    }
    return (NSUInteger)hash;
}

@implementation LCUpdaterBrowseViewController {
    LCUpdaterSnapshot *_snapshot;
    NSArray<LCSourceStatus *> *_sources;
    NSArray<NSArray<LCSourceApp *> *> *_nameSortedAppsBySource;
    NSArray<LCSourceApp *> *_entries;
    /// All view only: lowercase bundle ID -> every source app with
    /// that bundle ID (one merged entry per bundle ID).
    NSDictionary<NSString *, NSArray<LCSourceApp *> *> *_mergedGroups;
    NSString *_selectedSourceKey;
    LCUpdaterBrowseLayout _layout;
    LCUpdaterBrowseSort _sort;
    id<LCUpdaterPreferenceStorage> _preferenceStorage;
    UISearchController *_search;
    UISearchBar *_searchBar;
    UISearchBar *_embeddedSearchBar;
    UIView *_headerContainer;
    UIView *_pageHeader;
    NSString *_lastWarningHeaderSignature;
    NSString *_lastWarningToastText;
    NSDate *_lastWarningToastAt;
    NSUInteger _warningToastGeneration;
    NSUInteger _warningToastOffWindowRetries;
    NSString *_applyTrigger;
    UIButton *_sourceMenuButton;
    UIButton *_addButton;
    /// Menu model rebuilt with each snapshot: dicts with
    /// key ("" = All), title, count.
    NSArray<NSDictionary<NSString *, id> *> *_sourceMenuItems;
    UIView *_errorContainer;
    UILabel *_errorLabel;
    UIButton *_errorRetryButton;
    LCUpdaterSortLayoutControl *_sortLayoutControl;
    UIActivityIndicatorView *_sortSpinner;
    BOOL _sortFeedbackPending;
    NSUInteger _sortFeedbackGeneration;
    UITableView *_tableView;
    UICollectionView *_collectionView;
    UIRefreshControl *_tableRefresh;
    UIRefreshControl *_collectionRefresh;
    NSUInteger _searchGeneration;
    NSUInteger _applyFilterGeneration;
    CGFloat _lastLayoutWidth;
    LCUpdaterTopBarCollapser *_topCollapser;
    LCUpdaterBrowseStateResolution *_browseState;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    NSString *_displayMapSignature;
    NSString *_lastDisplaySignature;
    NSUInteger _snapshotGeneration;
    // Lazy cell VMs keyed by entry index. Replaces the
    // match/installed/resolution
    // pointer dictionaries: one VM per visited entry holds
    // all three plus the rendered strings. Generation
    // stamp fields validate the VMs against display map /
    // selection / language / state generation.
    // Sparse: only built VMs retained, keyed by entry
    // index. No O(N) NSNull fill/reset over 8000 rows.
    NSMutableDictionary<NSNumber *, LCUpdaterBrowseCellVM *> *_cellVMs;
    NSUInteger _cellVMBuiltCount;
    NSUInteger _cellVMEntriesCount;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *>
        *_cellVMDisplayMap;
    BOOL _cellVMShowSource;
    NSString *_cellVMLanguage;
    NSUInteger _cellVMStateGeneration;
    BOOL _cellVMGenerationValid;
    /// Burst cache for the language token: the VM hit path
    /// re-derives it per dequeue (defaults read + locale +
    /// format), 8000-row scrolling included. Refreshed at
    /// most once a second and forced on appearance, where
    /// a backup-restore/Gist language change is detected.
    NSString *_cachedLanguageToken;
    NSTimeInterval _cachedLanguageTokenAt;
    /// Language the page chrome (title/menus/search/Retry)
    /// was last rendered in; a backup-restore/Gist change
    /// while covered moves it without rebuilding the page.
    NSString *_chromeLanguageToken;
    NSString *_lastSourceMenuSignature;
    /// Hidden surface skipped its reloadData in
    /// applyComputed; reload it when it becomes visible
    /// (layout switch / visibility flip) before layout.
    BOOL _tableReloadPending;
    BOOL _collectionReloadPending;
    BOOL _retrying;
    NSString *_retrySourceKey;
    NSUInteger _retryGeneration;
    // C08 reload identity/content as hashes (see
    // LCUpdaterBrowseKeysHash); valid=NO forces full reload.
    NSUInteger _lastReloadedEntryKeysHash;
    NSUInteger _lastReloadedEntryContentKeysHash;
    NSUInteger _lastReloadedEntryCount;
    BOOL _lastReloadedKeysValid;
    BOOL _scrollToTopOnNextReload;
    BOOL _contentLoadInFlight;
    /// Showing an unpublished disk-cache paint (cold race:
    /// refresh already in flight, so loadCachedSnapshot
    /// could not publish). Display only — no badge or
    /// decisions from it — replaced by the first publish.
    BOOL _provisionalSnapshot;
    BOOL _manualRefreshInFlight;
    NSUInteger _manualRefreshGeneration;
    /// Set when a refresh control actually ends (manual
    /// completion, watchdog expiry, deferred final snapshot);
    /// the next settled overscroll clamp animates instead of
    /// jumping, standing in for the endRefreshing snap-back
    /// that applyFilter's exact offset restore cancels.
    BOOL _refreshJustEnded;
    BOOL _clampingOverscroll; // re-entry guard (layout pass)
    NSDate *_lastContentLoadCompletion;
    LCUpdaterSnapshotApplyGate _snapshotGate;
    NSDictionary *_pendingComputedFilter;
    NSUInteger _pendingComputedGeneration;
    NSString *_pendingComputedQuery;
    NSString *_pendingComputedFocusedKey;
    BOOL _pendingComputedScheduled;
    BOOL _pendingFlushDeferredScheduled;
    CGFloat _cachedRowHeight;
    NSString *_cachedRowHeightCategory;
    /// Discover prototype tail: Add Source grid cell +
    /// Sources footer, both only while browsing (no
    /// search query, entries present).
    BOOL _browseQueryEmpty;
    BOOL _showsAddSourceCell;
    BOOL _lastReloadedShowsAddCell;
    NSString *_sourcesFooterSignature;
    CGFloat _sourcesFooterHeight;
}
- (void)loadView {
    self.view = [[LCUpdaterExpandedHitRootView alloc] initWithFrame:UIScreen.mainScreen.bounds];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    // Catalog page title. Source-management strings below
    // (Add Source, Import Sources, "Sources are empty", ...)
    // stay source concepts; only this page is Browse.
    self.title = LCUpdaterIsNativeEmbedded(self)
        ? nil : LCLocalized(@"Browse");
    if (_scoped) {
        // Level-2 page: nav title names the scope so the
        // back button / secondary header read correctly.
        self.title = _scopedSourceKey.length
            ? (_scopedSourceName.length
                   ? _scopedSourceName
                   : LCLocalized(@"Source"))
            : LCLocalized(@"All Apps");
        _selectedSourceKey = [_scopedSourceKey copy];
    }
    self.view.backgroundColor = LCUpdaterPaperColor();
    if (!LCUpdaterIsNativeEmbedded(self) && !_scoped) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    }
    // 1.5.1: "+" shortcut for adding a source (same flow as 源管理);
    // the refresh after adding reaches this tab via the snapshot
    // notification, so no extra wiring is needed.
    BOOL nativeEmbedded = LCUpdaterIsNativeEmbedded(self);
    if (!nativeEmbedded) {
        self.navigationItem.rightBarButtonItems = @[
            LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"Refresh"), self, @selector(manualRefresh)),
            [self plusBarItem]
        ];
    }
    // Local temps: out-params are __autoreleasing, ivars are
    // __strong; passing &_search directly is an ARC error.
    UISearchController *search = nil;
    UISearchBar *embeddedSearchBar = nil;
    UISearchBar *searchBar = nil;
    LCUpdaterInstallSearch(self, nativeEmbedded, &search,
                           &embeddedSearchBar, &searchBar);
    _search = search;
    _embeddedSearchBar = embeddedSearchBar;
    _searchBar = searchBar;
    if (_scoped) {
        _searchBar.placeholder = _scopedSourceKey.length
            ? LCLocalizedFormat(@"Search in %@",
                                _scopedSourceName.length
                                    ? _scopedSourceName
                                    : LCLocalized(@"Source"))
            : LCLocalized(@"Search all apps");
        if (_initialSearchQuery.length) {
            _searchBar.text = _initialSearchQuery;
            _browseQueryEmpty = NO;
        }
    }
    // Search bar and inline title stay fixed: the native large-title/
    // search collapse (hidesSearchBarWhenScrolling + content scroll
    // view) reappeared over content on pull-down refresh, ghosting
    // a double header. Only the search row collapses;
    // summary row stays (LCUpdaterTopBarCollapser).
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.definesPresentationContext = YES;

    _preferenceStorage =
        [[LCUpdaterUserDefaultsStorage alloc] initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
    _layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    _sort = LCUpdaterLoadBrowseSort(_preferenceStorage);
    _sources = @[];
    _entries = @[];
    _sourceMenuItems = @[];
    _displayMap = @{};
    _cellVMs = [NSMutableDictionary dictionary];

    _headerContainer = [[UIView alloc] init];
    _headerContainer.translatesAutoresizingMaskIntoConstraints = NO;
    _browseQueryEmpty = !_initialSearchQuery.length;
    _pageHeader = LCUpdaterPageHeaderView(
        nil, _scoped ? self.title : LCLocalized(@"Discover"),
        [self discoverHeaderMeta]);
    _pageHeader.translatesAutoresizingMaskIntoConstraints = NO;

    _errorLabel = [[UILabel alloc] init];
    _errorLabel.font = LCScaledFont(12, UIFontWeightRegular);
    _errorLabel.textColor = LCUpdaterTileOrangeColor();
    _errorLabel.numberOfLines = 0;
    _errorLabel.lineBreakMode = NSLineBreakByWordWrapping;
    _errorLabel.adjustsFontForContentSizeCategory = YES;
    _errorLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_errorLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                 forAxis:UILayoutConstraintAxisHorizontal];
    [_errorLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                   forAxis:UILayoutConstraintAxisHorizontal];
    [_errorLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisVertical];
    // Expanded hit button: the pill is 36pt tall visually, but
    // touches land in the 44pt region like the other compact
    // controls (the root view reroutes plain-area touches).
    _errorRetryButton =
        [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
    _errorRetryButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *retryConfig = [UIButtonConfiguration filledButtonConfiguration];
    retryConfig.baseBackgroundColor = LCUpdaterNeutralFillColor();
    retryConfig.baseForegroundColor = LCUpdaterInkColor();
    retryConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    retryConfig.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
    retryConfig.title = LCLocalized(@"Retry");
    retryConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *
        (NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated =
                [attributes mutableCopy];
            // Capped: the pill height is pinned at 36pt
            // (hit-expansion geometry), so AX sizes must
            // not scale the line height past the insets.
            updated[NSFontAttributeName] =
                [[UIFontMetrics
                    metricsForTextStyle:UIFontTextStyleBody]
                    scaledFontForFont:
                        [UIFont systemFontOfSize:13
                                          weight:UIFontWeightSemibold]
                    maximumPointSize:19];
            return updated;
        };
    _errorRetryButton.configuration = retryConfig;
    [_errorRetryButton addTarget:self
                          action:@selector(retrySelectedSource)
                forControlEvents:UIControlEventTouchUpInside];
    // Compact content-sized pill pinned right: the button hugs
    // its title and the error text takes the remaining width.
    // Without required hugging, the horizontal stack stretched
    // Retry into a half-screen capsule beside a squeezed label.
    [_errorRetryButton setContentHuggingPriority:UILayoutPriorityRequired
                                         forAxis:UILayoutConstraintAxisHorizontal];
    [_errorRetryButton setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                       forAxis:UILayoutConstraintAxisHorizontal];
    [_errorRetryButton setContentHuggingPriority:UILayoutPriorityRequired
                                         forAxis:UILayoutConstraintAxisVertical];
    [NSLayoutConstraint activateConstraints:@[
        [_errorRetryButton.widthAnchor constraintGreaterThanOrEqualToConstant:64],
        // Pinned, not a range: the 44pt hit expansion math
        // (LCUpdaterHitPolicy) assumes exactly this height.
        [_errorRetryButton.heightAnchor
            constraintEqualToConstant:
                LCUpdaterSourcesErrorRetryHeight]
    ]];
    _errorContainer = [[UIView alloc] init];
    _errorContainer.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *errorRow = [[UIStackView alloc] initWithArrangedSubviews:@[
        _errorLabel, _errorRetryButton
    ]];
    errorRow.axis = UILayoutConstraintAxisHorizontal;
    errorRow.alignment = UIStackViewAlignmentCenter;
    errorRow.spacing = 8;
    errorRow.translatesAutoresizingMaskIntoConstraints = NO;
    [_errorContainer addSubview:errorRow];
    [NSLayoutConstraint activateConstraints:@[
        [errorRow.leadingAnchor constraintEqualToAnchor:_errorContainer.leadingAnchor constant:16],
        [errorRow.trailingAnchor constraintEqualToAnchor:_errorContainer.trailingAnchor constant:-16],
        // Padding sized so Retry's expanded 44pt hit region
        // lands in plain area clear of the sort segment's
        // expansion above and the scrollable list below
        // (geometry in LCUpdaterHitPolicy).
        [errorRow.topAnchor constraintEqualToAnchor:_errorContainer.topAnchor
                                           constant:LCUpdaterSourcesErrorTopPadding],
        [errorRow.bottomAnchor constraintEqualToAnchor:_errorContainer.bottomAnchor
                                              constant:-LCUpdaterSourcesErrorBottomPadding]
    ]];
    _errorContainer.hidden = YES;

    // Source-filter dropdown + sort/layout control live on the
    // search row (Hui 2026-12-25); the counts line is gone —
    // per-source counts are in the dropdown menu. Modal mode
    // (search in the nav bar) keeps a controls-only row.
    _sourceMenuButton = LCUpdaterMakeAppListMenuButton(
        LCLocalized(@"Sources and Sort"),
        LCLocalized(@"Opens source and sort options"));
    _sortLayoutControl = [[LCUpdaterSortLayoutControl alloc] init];
    _sortSpinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:
            UIActivityIndicatorViewStyleMedium];
    _sortSpinner.hidesWhenStopped = YES;
    _sortSpinner.userInteractionEnabled = NO;
    _sortSpinner.translatesAutoresizingMaskIntoConstraints = NO;
    [_sortLayoutControl addSubview:_sortSpinner];
    [NSLayoutConstraint activateConstraints:@[
        [_sortSpinner.centerXAnchor
            constraintEqualToAnchor:_sortLayoutControl.centerXAnchor],
        [_sortSpinner.centerYAnchor
            constraintEqualToAnchor:_sortLayoutControl.centerYAnchor],
    ]];
    [self refreshSourceMenu];
    UIButton *addButton = nil;
    // "+" (Add Source / import) is a level-1 entry:
    // scoped level-2 pages get none (prototype A2,
    // Hui 2026-12-31).
    if (nativeEmbedded && !_scoped) {
        // Search + Add in the header area; navigation bar is
        // hidden in native mode, so "+" must live here.
        addButton = LCUpdaterMakeGroupedPlusButton(
            LCUpdaterBrowsePlusAccessibilityLabel());
        _addButton = addButton;
        addButton.menu = [self plusMenu];
        addButton.showsMenuAsPrimaryAction = YES;
    }
    // Local temps: out-params are __autoreleasing, ivars are
    // __strong; passing &_tableView directly is an ARC error.
    UIStackView *topStack = nil;
    LCUpdaterTopBarCollapser *topCollapser = nil;
    LCUpdaterInstallAppListTopStack(self, nativeEmbedded, _searchBar,
        _sourceMenuButton, _sortLayoutControl, addButton,
        _headerContainer, _errorContainer, _pageHeader, 4,
        &topStack, &topCollapser);
    _topCollapser = topCollapser;
    UITableView *tableView = nil;
    UICollectionView *collectionView = nil;
    UIRefreshControl *tableRefresh = nil;
    UIRefreshControl *collectionRefresh = nil;
    LCUpdaterInstallAppListSurfaces(self, topStack, 64, 12,
        &tableView, &collectionView,
        &tableRefresh, &collectionRefresh);
    _tableView = tableView;
    _collectionView = collectionView;
    [_collectionView registerClass:[UICollectionReusableView class]
        forSupplementaryViewOfKind:
            UICollectionElementKindSectionFooter
               withReuseIdentifier:@"sourcesFooter"];
    _tableRefresh = tableRefresh;
    _collectionRefresh = collectionRefresh;
    [self refreshControlMenus];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    // Overlay header: floats above content, which scrolls under it.
    // Registered after applySnapshot so the header height (and thus
    // the content inset) is known before first layout/display.
    [self.view bringSubviewToFront:topStack];
    [self.view layoutIfNeeded];
    [_topCollapser registerScrollView:_tableView];
    [_topCollapser registerScrollView:_collectionView];
    _chromeLanguageToken =
        [self refreshBrowseCellVMLanguageToken];
    [self ensureContentLoaded];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(matchIndexDidBecomeReady:) name:LCUpdaterMatchIndexDidBecomeReadyNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
    // Language changed while this page is visible
    // (background Gist sync): viewWillAppear never runs,
    // so chrome stayed stale until the next appear
    // (batch5 MINOR-5).
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(defaultsDidChange:)
                                                 name:NSUserDefaultsDidChangeNotification
                                               object:[NSUserDefaults standardUserDefaults]];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

/// Defaults writes are frequent and may land off the
/// main thread; hop to main, then only a visible page
/// with a moved language token re-renders (covered
/// pages keep the viewWillAppear path). Token updates
/// before the refresh so a defaults write inside it
/// cannot loop.
- (void)defaultsDidChange:(__unused NSNotification *)note {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.isViewLoaded ||
            !strongSelf.view.window) {
            return;
        }
        NSString *languageToken =
            [strongSelf refreshBrowseCellVMLanguageToken];
        if (!strongSelf->_chromeLanguageToken ||
            [languageToken isEqualToString:
                strongSelf->_chromeLanguageToken]) {
            return;
        }
        strongSelf->_chromeLanguageToken = languageToken;
        [strongSelf refreshLocalizedChrome];
    });
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    // Root Browse hides the empty nav bar; a scoped
    // level-2 page (source / All Apps pushed from
    // Discover) must show it for the system back
    // button -- hiding it here left no way back
    // (Hui 2026-12-31). Same pattern as Settings
    // subpages (_settingsPage == 0 hides, else shows).
    LCUpdaterSyncRootNavigationBar(self, !_scoped, animated);
    if (_scoped) {
        self.navigationItem.hidesBackButton = NO;
        self.navigationController
            .interactivePopGestureRecognizer.enabled = YES;
    }
    [_topCollapser expandAnimated:NO];
    // Pick up layout/sort restored from a config backup while this page
    // already existed.
    LCUpdaterBrowseLayout layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    LCUpdaterBrowseSort sort = LCUpdaterLoadBrowseSort(_preferenceStorage);
    if (layout != _layout || sort != _sort) {
        BOOL layoutChanged = layout != _layout;
        _layout = layout;
        _sort = sort;
        // Layout/sort changed on the sibling page (or via
        // backup restore) while this page was covered. Swap
        // the visible surface to the new layout NOW, with
        // the current entries: applyFilter computes async
        // for large lists and applyComputedFilter only
        // swaps table/collection visibility when it lands,
        // so without this the page first painted the OLD
        // layout for ~0.5s, then flipped (Hui video
        // 2026-12-26). Entries do not depend on layout, so
        // the incoming surface is already correct; the
        // async apply then reloads the same layout.
        // Scroll to top like the on-page menu change.
        _scrollToTopOnNextReload = YES;
        [UIView performWithoutAnimation:^{
            [self refreshControlMenus];
            if (layoutChanged) {
                [self updateGridItemSize];
                [self rebuildSourceMenu];
                [_collectionView.collectionViewLayout
                    invalidateLayout];
                _lastReloadedKeysValid = NO;
                [self updateContentVisibility];
                // Incoming surface may have skipped its
                // reloadData while hidden; catch it up to
                // the current entries before first display.
                [self flushPendingSurfaceReloadForLayout:layout];
            }
            _tableView.contentOffset = CGPointMake(
                0, -_tableView.adjustedContentInset.top);
            _collectionView.contentOffset = CGPointMake(
                0, -_collectionView.adjustedContentInset.top);
            // Forced layout only when the surface swapped:
            // a sort-only change keeps the same surface and
            // entries, so laying out here just configured
            // visible cells inside the appearance frame
            // before applyFilter's reload reconfigured them.
            // The system layout pass paints the first frame.
            if (layoutChanged) {
                if (!_tableView.hidden) {
                    [_tableView layoutIfNeeded];
                } else {
                    [_collectionView layoutIfNeeded];
                }
            }
        }];
        [self applyFilter];
    }
    // Language / state-generation check: VMs bake in
    // localized strings and binding/alias attribution, so
    // a language switch or a binding/alias/ignore change
    // made while this page was covered drops them all;
    // visible cells reconfigure in place (no reload).
    // Force the token read here: the burst cache must not
    // mask a backup-restore/Gist language change.
    NSString *languageToken =
        [self refreshBrowseCellVMLanguageToken];
    BOOL languageChanged = _chromeLanguageToken &&
        ![languageToken isEqualToString:_chromeLanguageToken];
    if (_cellVMGenerationValid &&
        ![self browseCellVMGenerationIsCurrent]) {
        [self clearBrowseCellCaches];
        if (_entries.count > 0) {
            [self matchIndexDidBecomeReady:
                [NSNotification notificationWithName:
                    LCUpdaterMatchIndexDidBecomeReadyNotification
                                              object:_snapshot]];
        }
    }
    if (languageChanged) {
        // Chrome (title/nav/menus/search/Retry/empty state)
        // was rendered in the old language and no cell
        // reconfigure touches it; without this the page
        // mixed old chrome with new-language rows. The
        // picker path rebuilds the manager and never lands
        // here; this is the restore/sync path.
        _chromeLanguageToken = languageToken;
        [self refreshLocalizedChrome];
    }
    [self ensureContentLoaded];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Push / tab switch / close: the search keyboard must
    // not ride over the next page. Query and (modal)
    // active search stay; only first responder goes.
    [_searchBar resignFirstResponder];
    LCUpdaterSyncRootNavigationBar(self, NO, animated);
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (_initialSearchQuery.length) {
        // Global-search hand-off: keep typing in place.
        _initialSearchQuery = nil;
        [_searchBar becomeFirstResponder];
    }
    // Snapshot applies deferred while covered / in a
    // transition flush now that the page has settled — but
    // on the NEXT runloop turn, not inside the appearance
    // frame: landing the pending snapshot/filter reload
    // synchronously here stacked it on top of the tab-switch
    // install + layout in the same frame (the switch hitch).
    // The flushes keep their own covered/scroll gates, so a
    // switch away before the turn runs just re-stashes.
    if ((_snapshotGate.pending || _pendingComputedFilter) &&
        !_pendingFlushDeferredScheduled) {
        _pendingFlushDeferredScheduled = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterBrowseViewController *controller = weakSelf;
            if (!controller) { return; }
            controller->_pendingFlushDeferredScheduled = NO;
            [controller flushPendingSnapshotApply];
            [controller flushPendingComputedFilter];
        });
    }
}
/// Fixed itemSize: every grid item is the same size, so the
/// per-item delegate made flow layout ask 8000 times on
/// every invalidate/reload. Columns always come from the
/// Grid layout: the collection only ever renders the grid,
/// and sizing by the active layout cached 1-column huge
/// cards while List was up, which then stuck on switching
/// to Grid (no width change, so no recompute). Height
/// follows Dynamic Type, so metrics changes re-run this too.
- (void)updateGridItemSize {
    CGFloat width = self.view.bounds.size.width;
    if (width < 1.0 || !_collectionView) {
        return;
    }
    UICollectionViewFlowLayout *flow =
        (UICollectionViewFlowLayout *)_collectionView.collectionViewLayout;
    CGFloat available = width - 32;
    NSUInteger columns = LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayoutGrid);
    CGFloat spacing = 12 * (CGFloat)(columns - 1);
    CGFloat itemWidth = floor((available - spacing) / (CGFloat)columns);
    flow.itemSize = CGSizeMake(MAX(itemWidth, 1),
        LCUpdaterGridCellHeightLocked(MAX(itemWidth, 1)));
    if (_sourcesFooterHeight > 0) {
        flow.footerReferenceSize =
            CGSizeMake(width, _sourcesFooterHeight);
    }
    UIView *tableFooter = _tableView.tableFooterView;
    if (tableFooter &&
        fabs(tableFooter.frame.size.width - width) > 0.5) {
        tableFooter.frame = CGRectMake(0, 0, width,
                                       _sourcesFooterHeight);
        _tableView.tableFooterView = tableFooter;
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [_topCollapser refreshMetrics];
    CGFloat width = self.view.bounds.size.width;
    if (width >= 1.0 && fabs(width - _lastLayoutWidth) > 0.5) {
        _lastLayoutWidth = width;
        [self updateGridItemSize];
        [self refreshWarningHeader];
        [self rebuildSourceMenu];
        [self refreshControlMenus];
        [self applyFilter];
        [_collectionView.collectionViewLayout invalidateLayout];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    boldChanged = previousTraitCollection.legibilityWeight !=
        self.traitCollection.legibilityWeight;
    if (categoryChanged || boldChanged) {
        [self handleMetricsChange];
    }
}

- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    [self handleMetricsChange];
}

- (void)handleMetricsChange {
    if (!self.isViewLoaded) {
        return;
    }
    [self updateGridItemSize];
    [self refreshWarningHeader];
    [self rebuildSourceMenu];
    [self refreshControlMenus];
    [self applyFilter];
    [_collectionView.collectionViewLayout invalidateLayout];
}

- (NSString *)layoutTitle:(LCUpdaterBrowseLayout)layout {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid: return LCLocalized(@"Grid");
        case LCUpdaterBrowseLayoutList:
        default: return LCLocalized(@"List");
    }
}

- (NSString *)sortTitle:(LCUpdaterBrowseSort)sort {
    switch (sort) {
        case LCUpdaterBrowseSortRecent: return LCLocalized(@"Recently Updated");
        case LCUpdaterBrowseSortName: return LCLocalized(@"Name A–Z");
        case LCUpdaterBrowseSortDefault:
        default: return LCLocalized(@"Default Order");
    }
}

- (void)refreshControlMenus {
    // Plan D: Layout is a one-tap toggle here; Sort moved
    // into the Source menu (refreshSourceMenu).
    __weak typeof(self) weakSelf = self;
    BOOL grid = _layout == LCUpdaterBrowseLayoutGrid;
    [_sortLayoutControl
        setLayoutSymbol:grid ? @"square.grid.4x3.fill"
                             : @"list.bullet"
                  value:[self layoutTitle:_layout]
          toggleHandler:^{
        [weakSelf selectLayout:grid
            ? LCUpdaterBrowseLayoutList
            : LCUpdaterBrowseLayoutGrid];
    }];
}
/// Re-render every localized chrome element after a
/// language change that did not rebuild the page
/// (backup restore / Gist sync while covered). Cells are
/// covered by the VM generation drop + applyFilter's
/// language-keyed content hash (visible rows repaint,
/// the empty state full-reloads); this covers the rest.
- (void)refreshLocalizedChrome {
    BOOL nativeEmbedded = LCUpdaterIsNativeEmbedded(self);
    self.title = _scoped
        ? (_scopedSourceKey.length
               ? (_scopedSourceName.length
                      ? _scopedSourceName
                      : LCLocalized(@"Source"))
               : LCLocalized(@"All Apps"))
        : (nativeEmbedded ? nil : LCLocalized(@"Browse"));
    if (!nativeEmbedded && !_scoped) {
        self.navigationItem.leftBarButtonItem =
            LCSymbolBarItem(@"xmark", LCLocalized(@"Close"),
                            self, @selector(close));
        self.navigationItem.rightBarButtonItems = @[
            LCSymbolBarItem(@"arrow.clockwise",
                            LCLocalized(@"Refresh"), self,
                            @selector(manualRefresh)),
            [self plusBarItem]
        ];
    }
    _sourceMenuButton.accessibilityLabel =
        LCLocalized(@"Sources and Sort");
    _sourceMenuButton.accessibilityHint =
        LCLocalized(@"Opens source and sort options");
    _addButton.accessibilityLabel =
        LCUpdaterBrowsePlusAccessibilityLabel();
    _addButton.menu = [self plusMenu];
    _searchBar.placeholder = _scoped
        ? (_scopedSourceKey.length
               ? LCLocalizedFormat(@"Search in %@",
                                   _scopedSourceName.length
                                       ? _scopedSourceName
                                       : LCLocalized(@"Source"))
               : LCLocalized(@"Search all apps"))
        : LCLocalized(@"Search apps, bundle IDs, or sources");
    @try {
        [_searchBar setValue:LCLocalized(@"Cancel")
                      forKey:@"cancelButtonText"];
    } @catch (__unused NSException *exception) {
    }
    [self refreshDiscoverHeader];
    _sourcesFooterSignature = nil;
    [self refreshSourcesFooter];
    [self rebuildSourceMenu];
    [self refreshControlMenus];
    [self refreshWarningHeader];
    // Error bar + Retry title + empty state + sort menu
    // titles all re-derive in applyComputedFilter.
    [self applyFilter];
}
/// Large lists recompute async in applyFilter; without
/// feedback the old surface/order/filter sits ~0.5s
/// looking like the tap did nothing. Dim + spinner until
/// the compute lands (generation-guarded clear in
/// applyComputedFilter, 3s safety in applyFilter).
/// Small lists apply synchronously, no feedback.
/// Compute cost scales with versions as well as apps
/// (content keys hash every version of every entry and
/// merged member): 1499 apps carrying hundreds of
/// versions each used to compute synchronously on the
/// main thread per publish/keystroke. Either dimension
/// crossing its bound sends the compute to the serial
/// background queue. Early-exits once a bound is crossed,
/// so the count itself stays cheap on huge sources.
- (BOOL)browseComputeIsLarge {
    NSUInteger totalApps = 0;
    NSUInteger totalVersions = 0;
    for (LCSourceStatus *status in _sources) {
        totalApps += status.apps.count;
        if (totalApps >= 1500) {
            return YES;
        }
        for (LCSourceApp *app in status.apps) {
            totalVersions += app.versions.count;
            if (totalVersions >= 15000) {
                return YES;
            }
        }
    }
    return NO;
}
- (void)beginAsyncFilterFeedbackIfNeeded {
    if ([self browseComputeIsLarge]) {
        _sortFeedbackPending = YES;
        _tableView.alpha = 0.6;
        _collectionView.alpha = 0.6;
        [_sortSpinner startAnimating];
    }
}
- (void)selectLayout:(LCUpdaterBrowseLayout)layout {
    if (layout == _layout) {
        return;
    }
    _layout = layout;
    [self beginAsyncFilterFeedbackIfNeeded];
    LCUpdaterSaveBrowseLayout(_preferenceStorage, layout);
    LCUpdaterLightHaptic();
    // Instant swap: menu glass morph + animated reload
    // crossfaded old/new cells (ghosting). No animation,
    // scroll to top.
    _scrollToTopOnNextReload = YES;
    [UIView performWithoutAnimation:^{
        [_topCollapser expandAnimated:NO];
        [self updateGridItemSize];
        [self refreshControlMenus];
        [self refreshSourceMenu];
        [self rebuildSourceMenu];
        // Invalidate + full reload BEFORE the swap is visible:
        // identical-keys fast path only reloads visible items and
        // would keep stale layout attributes for the first frame.
        [_collectionView.collectionViewLayout invalidateLayout];
        _lastReloadedKeysValid = NO;
        [self applyFilter];
        // Catch the incoming surface up if it skipped its
        // reloadData while hidden. Synchronous applyFilter
        // already full-reloaded it (no-op here); async
        // compute lands later and full-reloads it then, but
        // its count must match _entries before any layout.
        [self flushPendingSurfaceReloadForLayout:layout];
        // Only the surface now visible: laying out the
        // hidden one configures cells nobody sees (and its
        // count may be pending the next switch reload).
        // Synchronous applyFilter already swapped visibility;
        // async still shows the old surface until it lands.
        if (!_tableView.hidden) {
            [_tableView layoutIfNeeded];
        } else {
            [_collectionView layoutIfNeeded];
        }
    }];
}

- (void)selectSort:(LCUpdaterBrowseSort)sort {
    if (sort == _sort) {
        return;
    }
    _sort = sort;
    LCUpdaterSaveBrowseSort(_preferenceStorage, sort);
    LCUpdaterLightHaptic();
    _scrollToTopOnNextReload = YES;
    [self beginAsyncFilterFeedbackIfNeeded];
    [UIView performWithoutAnimation:^{
        [self refreshSourceMenu];
        [self applyFilter];
    }];
}

- (void)close {
    [[LCUpdaterUI sharedUI] closeManagerFromController:self];
}

/// 1.5.1: same Add Source flow as 源管理 (LCUpdaterPresentAddSource).
- (void)addSource {
    LCUpdaterPresentAddSource(self);
}

/// "+" menu shared by the native search-row capsule and the
/// modal navigation bar: Add Source, or download an IPA
/// straight from a pasted link (batch 7).
- (UIMenu *)plusMenu {
    __weak typeof(self) weakSelf = self;
    return [UIMenu menuWithTitle:@"" children:@[
        [UIAction actionWithTitle:LCLocalized(@"Add Source")
                            image:[UIImage systemImageNamed:
                                       @"folder.badge.plus"]
                       identifier:nil
                          handler:^(__unused UIAction *action) {
            // Let the menu dismissal finish before the
            // sheet rises: presenting in the same runloop
            // left a one-frame menu ghost over the card
            // (Hui 2026-12-28 video).
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                [weakSelf addSource];
            });
        }],
        [UIAction actionWithTitle:
                      LCLocalized(@"Download IPA from URL")
                            image:[UIImage systemImageNamed:
                                       @"arrow.down"]
                       identifier:nil
                          handler:^(__unused UIAction *action) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                LCUpdaterBrowseViewController *controller =
                    weakSelf;
                if (controller) {
                    LCUpdaterPresentDirectIPADownloadPrompt(
                        controller);
                }
            });
        }],
        [UIAction actionWithTitle:
                      LCLocalized(@"Import IPA from File")
                            image:[UIImage systemImageNamed:
                                       @"folder"]
                       identifier:nil
                          handler:^(__unused UIAction *action) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                LCUpdaterBrowseViewController *controller =
                    weakSelf;
                if (controller) {
                    LCUpdaterPresentLocalIPAImport(controller);
                }
            });
        }],
    ]];
}
- (UIBarButtonItem *)plusBarItem {
    UIBarButtonItem *item = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"plus"]
                 menu:[self plusMenu]];
    item.accessibilityLabel =
        LCUpdaterBrowsePlusAccessibilityLabel();
    return item;
}

- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        _applyTrigger = @"notification";
        [self applySnapshot:note.object];
    }
}

/// Failed/cached-source warning as a toast: debounced so
/// progressive publishes merge into one toast per refresh,
/// and the same text never re-toasts.
- (void)scheduleSourceWarningToast {
    NSString *text = LCUpdaterSourceWarningText(_snapshot, _displayMap);
    if (!text.length) {
        // Warning recovered: forget the last text so the same
        // warning re-toasts if it comes back, instead of
        // staying suppressed for the page's lifetime.
        _lastWarningToastText = nil;
        return;
    }
    if ([text isEqualToString:_lastWarningToastText]) {
        return;
    }
    // Cooldown: progressive publishes can alternate the
    // warning text (count/names flip as sources land), and
    // text-equality alone re-toasted on every flip
    // (2026-12-25 video). One warning toast per 30 s — but
    // a warning arriving inside the cooldown is retried at
    // expiry with the then-latest text, not swallowed.
    NSTimeInterval cooldownLeft = _lastWarningToastAt
        ? 30 - (-[_lastWarningToastAt timeIntervalSinceNow]) : 0;
    NSTimeInterval delay = cooldownLeft > 0 ? cooldownLeft + 0.1 : 1.5;
    NSUInteger generation = ++_warningToastGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf ||
            generation != strongSelf->_warningToastGeneration) {
            return;
        }
        if ([LCUpdaterService sharedService].refreshInFlight) {
            [strongSelf scheduleSourceWarningToast];
            return;
        }
        NSString *current =
            LCUpdaterSourceWarningText(strongSelf->_snapshot, strongSelf->_displayMap);
        if (!current.length) {
            strongSelf->_lastWarningToastText = nil;
            return;
        }
        if ([current isEqualToString:strongSelf->_lastWarningToastText]) {
            return;
        }
        if (!strongSelf.view.window) {
            // Covered/off-window: retry shortly instead of
            // dropping unseen, bounded so a page left on
            // another tab does not timer-loop forever; the
            // next header refresh re-schedules anyway.
            if (++strongSelf->_warningToastOffWindowRetries <= 20) {
                [strongSelf scheduleSourceWarningToast];
            }
            return;
        }
        // Bookkeeping only once actually shown: recording
        // before the toast queued/blocked/dropped marked
        // an unseen warning as warned (same text then
        // suppressed for the page's lifetime). Dropped:
        // retry, bounded like the off-window path.
        NSString *shownText = [current copy];
        LCUpdaterShowToastWithAction(
            strongSelf.view, current, LCUpdaterToastStyleWarning,
            LCLocalized(@"Retry"), ^{
                [weakSelf manualRefresh];
            }, ^(BOOL shown) {
            typeof(self) page = weakSelf;
            if (!page) { return; }
            if (shown) {
                page->_warningToastOffWindowRetries = 0;
                page->_lastWarningToastText = shownText;
                page->_lastWarningToastAt = [NSDate date];
            } else if (++page->_warningToastOffWindowRetries <= 20) {
                [page scheduleSourceWarningToast];
            }
        });
    });
}
- (void)refreshWarningHeader {
    // Header counts/meta single-sourced in
    // refreshDiscoverHeader: this used to overwrite it
    // with _entries.count (0 before first filter) and
    // meta "Browse" only (Hui 2026-12-31: "0 APPS").
    [self refreshDiscoverHeader];
    [self scheduleSourceWarningToast];
    CGFloat width = MAX(self.view.bounds.size.width, 1.0);
    // Same-value skip: every apply tore the header down
    // and rebuilt it even when nothing it renders moved.
    // Signature = the builder's rendered inputs (width,
    // warning text, category/legibility/language).
    NSString *signature = [NSString stringWithFormat:
        @"%.0f|%@|%@|%ld|%d", width,
        LCUpdaterSourceWarningText(_snapshot, _displayMap) ?: @"",
        self.traitCollection.preferredContentSizeCategory ?: @"",
        (long)self.traitCollection.legibilityWeight,
        LCUpdaterUsesEnglish()];
    if ([signature isEqualToString:
            _lastWarningHeaderSignature] &&
        (_headerContainer.hidden ||
         _headerContainer.subviews.count)) {
        return;
    }
    _lastWarningHeaderSignature = signature;
    for (UIView *subview in [_headerContainer.subviews copy]) {
        [subview removeFromSuperview];
    }
    __weak typeof(self) weakSelf = self;
    UIView *header = LCMakeTabHeader(width, _snapshot, _displayMap,
        ^(LCSourceStatus *status) { LCUpdaterOpenSourceDetail(LCUpdaterPluginContainer(weakSelf), status); },
        NO);
    if (!header) {
        _headerContainer.hidden = YES;
        return;
    }
    _headerContainer.hidden = NO;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerContainer addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:_headerContainer.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:_headerContainer.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:_headerContainer.topAnchor],
        [header.bottomAnchor constraintEqualToAnchor:_headerContainer.bottomAnchor]
    ]];
    [self.view setNeedsLayout];
}

/// The pull-to-refresh spinner is owned by manualRefresh:
/// only its completion (or watchdog) may end it. An
/// intermediate snapshot (cached paint, badge poll, another
/// caller's refresh) landing mid-manual-refresh must not
/// stop the spinner while the forced build is still running.
- (void)endRefreshingUnlessManualRefreshInFlight {
    if (_manualRefreshInFlight) { return; }
    if (_tableRefresh.isRefreshing ||
        _collectionRefresh.isRefreshing) {
        _refreshJustEnded = YES;
    }
    [_tableRefresh endRefreshing];
    [_collectionRefresh endRefreshing];
}

/// Pull-refresh blank gap: applyFilter restores the exact
/// captured offset, overscroll included, inside
/// performWithoutAnimation. Mid-refresh that holds the list
/// under the spinner, but on the final apply it re-applies
/// the overscroll position after endRefreshing and cancels
/// UIKit's snap-back, stranding a blank band between the
/// summary row and the list (worse when the final snapshot was
/// deferred: the restore lands mid-snap-back and freezes
/// it). Once settled — no manual refresh, no provisional
/// paint, neither control refreshing, finger off the list —
/// clamp both scroll views to the resting top. Animated
/// when a refresh control just ended (the snap-back the
/// restore cancelled); instant for a stale gap found later
/// and for the hidden/off-window view, where nobody sees a
/// jump. Short content needs no special case: its resting
/// offset is the same -adjustedContentInset.top. Scroll-to-
/// top already lands exactly there, so this is a no-op for
/// filter/sort/layout changes, and the collapser only counts
/// travel above the resting top, so the animated return
/// moves the header exactly as a natural bounce-back would.
- (void)clampOverscrollIfSettled {
    if (_clampingOverscroll || !self.isViewLoaded ||
        !_tableView || !_collectionView ||
        _manualRefreshInFlight || _provisionalSnapshot ||
        _tableRefresh.isRefreshing ||
        _collectionRefresh.isRefreshing) {
        return;
    }
    _clampingOverscroll = YES;
    if (_refreshJustEnded) {
        // Settle the header height / top inset first: the
        // warning row may have just changed height,
        // and the collapser normalises a refresh-inflated
        // inset only on a layout pass. A width change
        // re-enters applyFilter; the guard above keeps that
        // from recursing into here, and this outer call
        // clamps after it returns. Skipped otherwise so
        // first paint in viewDidLoad never forces layout.
        [self.view layoutIfNeeded];
    }
    BOOL animate = _refreshJustEnded;
    BOOL heldByFinger = NO;
    for (UIScrollView *scrollView in
             @[_tableView, _collectionView]) {
        CGFloat minY = -scrollView.adjustedContentInset.top;
        if (scrollView.contentOffset.y >= minY - 0.5) {
            continue;
        }
        if (scrollView.isDragging || scrollView.isTracking) {
            // Finger still down (refresh finished mid-pull):
            // never fight the pull. Keep _refreshJustEnded so
            // the first apply after release still animates;
            // the natural bounce-back may settle it first.
            heldByFinger = YES;
            continue;
        }
        if (scrollView.isDecelerating && !animate) {
            continue; // bounce-back already returning to top
        }
        CGPoint target = CGPointMake(scrollView.contentOffset.x,
                                     minY);
        if (animate && !scrollView.hidden && scrollView.window) {
            [scrollView setContentOffset:target animated:YES];
        } else {
            scrollView.contentOffset = target;
        }
    }
    if (!heldByFinger) {
        _refreshJustEnded = NO;
    }
    _clampingOverscroll = NO;
}

- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    [self applySnapshot:snapshot provisional:NO];
}
/// Explicit provisional paint for the disk-cache snapshot
/// when nothing is published yet. Without this the cold
/// race (Core's refresh already in flight) refused the
/// cache paint entirely and Browse sat empty until the
/// network build landed.
- (void)applyProvisionalSnapshot:(LCUpdaterSnapshot *)snapshot {
    if (!snapshot || (_snapshot && !_provisionalSnapshot)) {
        return;
    }
    [self applySnapshot:snapshot provisional:YES];
}

/// Snapshot-apply gate: shared implementation in
/// LCUpdaterUI.m (LCUpdaterSnapshotGate*); this page only
/// supplies its busy inputs and apply action.
- (BOOL)snapshotApplyCanRun {
    return LCUpdaterSnapshotApplyCanRun(self);
}
- (void)scheduleSnapshotApplyFlushAfter:(NSTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    LCUpdaterSnapshotGateScheduleFlush(self, &_snapshotGate, delay, ^{
        [weakSelf flushPendingSnapshotApply];
    });
}
- (void)flushPendingSnapshotApply {
    __weak typeof(self) weakSelf = self;
    LCUpdaterSnapshotGateFlush(self, &_snapshotGate,
        _manualRefreshInFlight ||
            _tableView.isDragging || _tableView.isDecelerating ||
            _tableView.isTracking ||
            _collectionView.isDragging ||
            _collectionView.isDecelerating ||
            _collectionView.isTracking,
        NO,
        ^(LCUpdaterSnapshot *pending, BOOL provisional) {
            _applyTrigger = @"pending-flush";
            [self applySnapshot:pending provisional:provisional];
        }, ^{
            [weakSelf flushPendingSnapshotApply];
        });
}
/// Returns YES when the snapshot was stashed for later.
- (BOOL)deferSnapshotApplyIfNeeded:(LCUpdaterSnapshot *)snapshot
                       provisional:(BOOL)provisional {
    __weak typeof(self) weakSelf = self;
    BOOL scrolling = _tableView.isDragging ||
        _tableView.isDecelerating || _tableView.isTracking ||
        _collectionView.isDragging ||
        _collectionView.isDecelerating || _collectionView.isTracking;
    return LCUpdaterSnapshotGateDefer(self, &_snapshotGate,
        snapshot, provisional, _snapshot != nil,
        _manualRefreshInFlight, scrolling, NO,
        ^{ [self endRefreshingUnlessManualRefreshInFlight]; },
        ^{ [weakSelf flushPendingSnapshotApply]; });
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot
          provisional:(BOOL)provisional {
    if ([self deferSnapshotApplyIfNeeded:snapshot
                             provisional:provisional]) {
        return;
    }
    // Only the published snapshot may be shown: a completion
    // can hold an unpublished disk-cache paint, an
    // early-released base, or a snapshot a newer publish
    // already superseded, and applying it regressed Browse
    // (and, via the old re-posts, every page). Substitute
    // the published snapshot; with nothing published yet,
    // keep the current page, still end the spinner, and
    // let the publish broadcast paint when it lands.
    // Callers clear their manual/content/retry flags before
    // landing here, so ending refreshing is always safe.
    LCUpdaterSnapshot *latest =
        [LCUpdaterService sharedService].latestSnapshot;
    if (provisional && latest) {
        // A publish landed first: it wins, provisional is moot.
        provisional = NO;
        snapshot = latest;
    }
    if (!provisional &&
        !LCUpdaterSnapshotIsPublished(snapshot, latest)) {
        if (!latest) {
            [self endRefreshingUnlessManualRefreshInFlight];
            [self applyFilter];
            return;
        }
        snapshot = latest;
    }
    // This apply substitutes the latest published snapshot,
    // so any stashed progressive is superseded.
    _snapshotGate.pending = nil;
    NSString *trigger = _applyTrigger ?: @"direct";
    _applyTrigger = nil;
    // Same published object re-applied via the second path
    // (publish broadcast + completion): never rebuild.
    if (!_retrying && !provisional && !_provisionalSnapshot &&
        snapshot && snapshot == _snapshot) {
        LCLogDebug(@"Browse apply dedupe identity trigger=%@ "
                     @"library=%lu entries=%lu",
                     trigger,
                     (unsigned long)snapshot.library.count,
                     (unsigned long)_entries.count);
        [self endRefreshingUnlessManualRefreshInFlight];
        if (_entries.count == 0 && !_contentLoadInFlight &&
            !_manualRefreshInFlight) {
            [self applyFilter];
        }
        [self clampOverscrollIfSettled];
        return;
    }
    BOOL wasProvisional = _provisionalSnapshot;
    _provisionalSnapshot = provisional;
    NSString *signature = LCUpdaterSnapshotDisplaySignatureCached(snapshot);
    // A published snapshot must replace a provisional
    // cache paint even with an identical signature: the
    // displayed objects (and identity checks against
    // them) still describe the cache paint until the swap.
    if (!_retrying && LCUpdaterSnapshotApplyShouldDedupe(
            wasProvisional, provisional, signature,
            _lastDisplaySignature)) {
        LCLogDebug(@"Browse apply dedupe signature trigger=%@ "
                     @"sig=%@ library=%lu entries=%lu",
                     trigger, signature,
                     (unsigned long)snapshot.library.count,
                     (unsigned long)_entries.count);
        [self endRefreshingUnlessManualRefreshInFlight];
        // Empty-state unstick: ensureContentLoaded /
        // manualRefresh set the Loading empty state via
        // applyFilter while their load was in flight, then
        // clear the in-flight flag and land here when the
        // completion snapshot's signature is unchanged
        // (no sources, all disabled, cache paint identical
        // to the result). Without recomputing, _browseState
        // stayed Loading forever. Recompute once when no
        // local load is in flight; applyFilter itself still
        // honours the service refresh flag, and it never
        // calls back into applySnapshot/ensureContentLoaded,
        // so this cannot loop.
        if (_entries.count == 0 &&
            !_contentLoadInFlight &&
            !_manualRefreshInFlight) {
            [self applyFilter];
        }
        // Deduped final snapshot (refresh changed nothing):
        // no reload/restore runs, so clamp here or the
        // overscroll gap survives the refresh that ended
        // above. No-op when applyFilter already clamped.
        [self clampOverscrollIfSettled];
        return; // badge-poll tick with no display change
    }
    _lastDisplaySignature = signature;
    NSString *previousKey = [_selectedSourceKey copy];
    BOOL wasRetrying = _retrying;
    id focusedBefore = UIAccessibilityFocusedElement(
        UIAccessibilityNotificationVoiceOverIdentifier);
    BOOL retryWasRemovedSource = wasRetrying && previousKey.length &&
        [previousKey isEqualToString:_retrySourceKey];
    _snapshot = snapshot;
    _snapshotGeneration++;
    // _displayMapSignature deliberately kept: rebuildSourceMenu
    // signatures the display inputs themselves, so a publish
    // that changed no source identity reuses the measured map
    // (and the cell VMs keyed to it) instead of re-measuring
    // every source head on every progressive publish.
    // Cell VMs are NOT cleared here: applyComputedFilter
    // clears them only once a reload is confirmed; a
    // skip-reload publish keeps them warm for scrolling
    // (clearing here cold-built every visible row).
    [_topCollapser refreshMetrics];
    NSArray *allSources = [(_snapshot.jsonStatuses ?: @[]) arrayByAddingObjectsFromArray:_snapshot.gitHubStatuses ?: @[]];
    NSMutableArray<LCSourceStatus *> *enabledSources = [NSMutableArray array];
    for (LCSourceStatus *status in allSources) {
        if (status.enabled) { [enabledSources addObject:status]; }
    }
    // Source order only (tens of sources, menu needs it
    // synchronously below). The per-source app name sort
    // (thousands of localizedStandardCompare per source)
    // no longer runs here on the main thread: invalidate
    // the cache and let computeFilter rebuild
    // _nameSortedAppsBySource on the filter queue (large
    // lists) under the apply-filter generation guard;
    // applyComputed installs it only for the sources it
    // was built from. Small lists still compute
    // synchronously in applyFilter, sort included — that
    // path is bounded by the same <1500-app threshold.
    _sources = [enabledSources sortedArrayUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    _nameSortedAppsBySource = nil;
    NSMutableArray<NSString *> *availableKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        [availableKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    // Scoped level-2 keeps its key even when the source
    // is absent from a provisional/partial snapshot (or
    // was just removed): falling back to All would
    // silently change the page's scope.
    BOOL selectedRemoved = !_scoped && previousKey.length && ![availableKeys containsObject:previousKey];
    if (selectedRemoved) {
        _selectedSourceKey = nil;
    }
    if (_retrySourceKey.length && ![availableKeys containsObject:_retrySourceKey]) {
        _retrying = NO;
        _retrySourceKey = nil;
        _retryGeneration++;
    }
    BOOL focusWasRemoved = selectedRemoved &&
        ((wasRetrying && focusedBefore == _errorRetryButton) ||
         (retryWasRemovedSource && [focusedBefore isKindOfClass:[UIButton class]]));
    // No unmeasured display map here: rebuildSourceMenu builds
    // the measured map (or reuses the cached one) and must run
    // before the warning header reads it. Building both maps
    // per apply also churned the VM generation pointer twice.
    [self refreshDiscoverHeader];
    [self rebuildSourceMenu];
    [self refreshWarningHeader];
    [self applyFilter];
    LCLogInfo(@"Browse snapshot applied: %lu entries, "
                 @"manualRefresh=%d trigger=%@ sig=%@ library=%lu",
                 (unsigned long)_entries.count,
                 _manualRefreshInFlight, trigger, signature,
                 (unsigned long)snapshot.library.count);
    // End the spinner AFTER the reload: ending it first
    // started the contentOffset bounce-back, and the reload
    // + exact offset restore in applyFilter fought the
    // animation (row ghosting on rebound).
    [self endRefreshingUnlessManualRefreshInFlight];
    [self clampOverscrollIfSettled];
    if (selectedRemoved) {
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
                                        LCLocalized(@"Source removed. Showing all sources."));
        if (focusWasRemoved && UIAccessibilityIsVoiceOverRunning()) {
            UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification,
                                            _sourceMenuButton);
        }
    }
}

/// Cache-first load mirroring Installed (beta.2): Browse
/// only applied latestSnapshot, so cold open / an empty
/// timed-out snapshot sat on All (0) / "Sources are empty"
/// until a manual pull finished a full forced refresh.
- (void)ensureContentLoaded {
    if (_contentLoadInFlight || _manualRefreshInFlight) { return; }
    NSUInteger savedCount =
        [[LCUpdaterService sharedService] jsonSourceURLs].count +
        [[LCUpdaterService sharedService] gitHubRepos].count;
    // Count every status in the snapshot, disabled included:
    // _sources is enabled-only, so an all-disabled snapshot
    // read as "not loaded" and re-ran this load on every
    // appearance past the throttle. A snapshot accounting
    // for every saved source is loaded, whatever its mix of
    // enabled/disabled/failed; a partial one (disk-cache
    // subset) still falls through and gets filled.
    NSUInteger snapshotStatusCount = _snapshot
        ? _snapshot.jsonStatuses.count +
              _snapshot.gitHubStatuses.count
        : 0;
    if (_snapshot && snapshotStatusCount >= savedCount) {
        // Complete is not the same as usable: partial
        // failure used to satisfy this check forever —
        // one enabled source erroring (or never refreshed,
        // or past the cache TTL) while the rest succeeded
        // read as loaded, so Browse never auto-retried it
        // until a manual pull. Any enabled source in error
        // or stale falls through to the throttled load
        // below. All-disabled (no enabled statuses) stays
        // loaded: there is nothing to fetch. TTL 0 means
        // always refresh, so any age counts as stale; the
        // 60 s throttle below still bounds the retry rate.
        NSTimeInterval ttl = LCUpdaterSourceCacheTTL();
        NSDate *now = [NSDate date];
        BOOL needsRetry = NO;
        for (LCSourceStatus *status in
             [(_snapshot.jsonStatuses ?: @[])
                 arrayByAddingObjectsFromArray:
                     _snapshot.gitHubStatuses ?: @[]]) {
            if (!status.enabled) {
                continue;
            }
            if (status.errorMessage.length ||
                !status.lastRefresh || ttl <= 0 ||
                [now timeIntervalSinceDate:status.lastRefresh] >=
                    ttl) {
                needsRetry = YES;
                break;
            }
        }
        if (!needsRetry) {
            return;
        }
    }
    // Throttle from the previous load's completion, and
    // throttle a nil/empty result too: stamping the attempt
    // let a load longer than the window re-fire on the next
    // appearance, and requiring a snapshot let a nil result
    // retry on every appearance with no window at all.
    if (_lastContentLoadCompletion &&
        [[NSDate date] timeIntervalSinceDate:_lastContentLoadCompletion] < 60) {
        return;
    }
    _contentLoadInFlight = YES;
    [self applyFilter];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService]
        loadCachedSnapshotWithCompletion:^(LCUpdaterSnapshot *cached) {
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (cached && (cached.jsonStatuses.count +
                       cached.gitHubStatuses.count) > 0) {
            [controller applyProvisionalSnapshot:cached];
        }
        [[LCUpdaterService sharedService]
            refreshAllIfNeededWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            LCUpdaterBrowseViewController *inner = weakSelf;
            if (inner) {
                inner->_contentLoadInFlight = NO;
                inner->_lastContentLoadCompletion = [NSDate date];
            }
            if (snapshot ==
                [LCUpdaterService sharedService].latestSnapshot) {
                [[LCUpdaterUI sharedUI]
                    updateBadgeWithSnapshot:snapshot];
            }
            [inner applySnapshot:snapshot];
        }];
    }];
}

/// Watchdog: never strand the refresh control spinning,
/// but never kill it mid-refresh either. One build is
/// bounded at 75 s, yet a manual refresh can chain builds
/// (join a weaker build, then the pending forced one; stale
/// rebuilds), so a flat 90 s expiry fired while the service
/// was still refreshing — spinner stopped and the empty
/// state flipped from Loading to "Sources are empty" under
/// a live refresh. Re-arm while the service reports a
/// refresh in flight, capped at 90 s total so a truly lost
/// completion still releases the control. One 2 s grace
/// recheck before expiring on a quiet service: between two
/// chained builds refreshInFlight flips NO then YES on the
/// refresh queue, and expiring inside that gap (or while
/// the completion is still queued on main) would stop the
/// spinner a beat before the real completion lands.
- (void)armManualRefreshWatchdogGeneration:(NSUInteger)generation
                                 startedAt:(NSDate *)startedAt
                                     delay:(NSTimeInterval)delay
                           graceRechecked:(BOOL)graceRechecked {
    __weak typeof(self) weakSelf = self;
    LCUpdaterArmManualRefreshWatchdog(self,
        &_manualRefreshInFlight, &_manualRefreshGeneration,
        generation, startedAt, delay, graceRechecked,
        ^BOOL { return [LCUpdaterService sharedService].refreshInFlight; },
        ^{
            LCUpdaterBrowseViewController *controller = weakSelf;
            if (!controller) { return; }
            if (controller->_snapshotGate.pending) {
                // Progressive snapshots were stashed during the
                // refresh; apply the latest once (it ends the
                // spinner after reloading).
                [controller flushPendingSnapshotApply];
                return;
            }
            if (controller->_tableRefresh.isRefreshing ||
                controller->_collectionRefresh.isRefreshing) {
                controller->_refreshJustEnded = YES;
            }
            [controller->_tableRefresh endRefreshing];
            [controller->_collectionRefresh endRefreshing];
            [controller applyFilter];
        },
        ^(NSTimeInterval rearmDelay, BOOL rearmGraceRechecked) {
            [weakSelf armManualRefreshWatchdogGeneration:generation
                                               startedAt:startedAt
                                                   delay:rearmDelay
                                         graceRechecked:rearmGraceRechecked];
        });
}

- (void)manualRefresh {
    if (_layout == LCUpdaterBrowseLayoutList || _entries.count == 0) {
        [_tableRefresh beginRefreshing];
    } else {
        [_collectionRefresh beginRefreshing];
    }
    _manualRefreshInFlight = YES;
    NSUInteger generation = ++_manualRefreshGeneration;
    // Only the empty state needs the Loading flip; with
    // content on screen applyFilter here regrouped/resolved
    // every entry and reloaded rows at the exact moment the
    // finger was pulling, before any new data existed.
    if (_entries.count == 0) {
        [self applyFilter];
    }
    [self armManualRefreshWatchdogGeneration:generation
                                   startedAt:[NSDate date]
                                       delay:60
                             graceRechecked:NO];
    __weak typeof(self) weakSelf = self;
    // Settled: an early-released base must not end the
    // spinner (or flip the empty state) while the rebuild
    // that actually re-fetches is still running.
    [[LCUpdaterService sharedService] refreshAllSettledWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller) { return; }
        if (controller->_manualRefreshGeneration == generation) {
            controller->_manualRefreshInFlight = NO;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        LCUpdaterShowRefreshResultToast(controller, snapshot);
    }];
}

/// All per-entry cell state shares one lifetime: the lazy
/// VM dictionary is cleared on snapshot apply, on
/// applyFilter dispatch, and again when a computed filter
/// installs (cells configuring against the old entries
/// during the async window refill it). Sparse, keyed by
/// entry index; the generation stamp
/// (display map identity, source selection, UI language,
/// service state generation) is captured at clear time
/// and revalidated on VM misses and viewWillAppear: a
/// change drops every VM, because identity strings,
/// localized text, and binding/alias attribution baked
/// into a VM must not outlive the state they came from.
- (NSString *)browseCellVMLanguageToken {
    NSTimeInterval now =
        [NSDate timeIntervalSinceReferenceDate];
    if (_cachedLanguageToken &&
        now - _cachedLanguageTokenAt < 1.0) {
        return _cachedLanguageToken;
    }
    return [self refreshBrowseCellVMLanguageToken];
}
- (NSString *)refreshBrowseCellVMLanguageToken {
    _cachedLanguageToken = [NSString stringWithFormat:@"%@|%@",
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
        LCUpdaterUILocale().localeIdentifier ?: @""];
    _cachedLanguageTokenAt =
        [NSDate timeIntervalSinceReferenceDate];
    return _cachedLanguageToken;
}
- (void)stampBrowseCellVMGeneration {
    _cellVMDisplayMap = _displayMap;
    _cellVMShowSource = _selectedSourceKey == nil;
    _cellVMLanguage = [self browseCellVMLanguageToken];
    _cellVMStateGeneration =
        [[LCUpdaterService sharedService] stateGeneration];
    _cellVMGenerationValid = YES;
}
- (void)clearBrowseCellCaches {
    // Swap, don't walk: releasing up to 2000 VMs (strings,
    // resolutions) on the main thread landed inside apply
    // / appearance frames. The old dictionary releases on
    // a utility queue; a fresh sparse one takes over.
    NSMutableDictionary *old = _cellVMs;
    _cellVMs = [NSMutableDictionary dictionary];
    _cellVMBuiltCount = 0;
    _cellVMEntriesCount = _entries.count;
    [self stampBrowseCellVMGeneration];
    if (old.count) {
        dispatch_async(dispatch_get_global_queue(
            QOS_CLASS_UTILITY, 0), ^{ (void)old; });
    }
}
- (BOOL)browseCellVMGenerationIsCurrent {
    return _cellVMGenerationValid &&
        _cellVMDisplayMap == _displayMap &&
        _cellVMShowSource == (_selectedSourceKey == nil) &&
        [_cellVMLanguage isEqualToString:
            [self browseCellVMLanguageToken]] &&
        _cellVMStateGeneration ==
            [[LCUpdaterService sharedService] stateGeneration];
}
/// VM for an entry index, built lazily on first use
/// (cell or prefetch). Pending (large list, match index/
/// claims still building off-main): returns nil with
/// *outPending YES and caches nothing — no slot is
/// stored, never a cached nil match — so the ready
/// notification's visible-cell reconfigure builds it.
/// Small lists (<1500 library apps, the same threshold
/// applyFilter computes synchronously under) resolve
/// synchronously here: the index build is bounded by
/// that threshold, and placeholder flicker on every
/// small source would be worse than the bounded cost.
/// The synchronous scope is exactly this VM build
/// (match/installed/resolution/strings for one entry);
/// snapshot apply, filter compute, and signature are
/// already off-main or sealed at any size.
- (LCUpdaterBrowseCellVM *)browseCellVMAtIndex:(NSUInteger)index
                                      pending:(BOOL *)outPending {
    if (outPending) { *outPending = NO; }
    if (index >= _entries.count) {
        return nil;
    }
    if (_cellVMEntriesCount != _entries.count) {
        // Entries swapped without a clear (defensive; the
        // apply paths clear): index-keyed VMs no longer
        // describe these rows.
        [self clearBrowseCellCaches];
    }
    LCUpdaterBrowseCellVM *slot = _cellVMs[@(index)];
    if (slot) {
        // Hit path validates the full generation stamp
        // (display map, selection, language, state
        // generation), same as the miss path: a language
        // switch or ignore/bind/unlock while this page sat
        // covered does not always rebuild it first, and a
        // pointer-only hit served the stale VM until some
        // miss happened to clear the cache.
        if ([self browseCellVMGenerationIsCurrent]) {
            return slot;
        }
        [self clearBrowseCellCaches];
        return [self browseCellVMAtIndex:index pending:outPending];
    }
    if (![self browseCellVMGenerationIsCurrent]) {
        [self clearBrowseCellCaches];
        return [self browseCellVMAtIndex:index pending:outPending];
    }
    LCSourceApp *app = _entries[index];
    BOOL showSource = _selectedSourceKey == nil;
    NSArray<LCSourceApp *> *group = [self mergedGroupForApp:app];
    LCAppUpdateMatch *match = nil;
    LCInstalledApp *installed = nil;
    if (_snapshot.library.count >= 1500) {
        LCUpdaterMatchLookupState state =
            LCUpdaterMatchAndInstalledForSourceAppIfReady(
                _snapshot, app, &match, &installed);
        if (state == LCUpdaterMatchLookupStatePending) {
            if (outPending) { *outPending = YES; }
            return nil;
        }
        // Unavailable (no snapshot) falls through with nil
        // match/installed: the VM still renders the listing.
    } else {
        LCUpdaterMatchAndInstalledForSourceApp(
            _snapshot, app, &match, &installed);
    }
    LCUpdaterTargetResolution *resolution;
    if (group) {
        NSMutableArray<LCUpdaterTargetSource *> *sources = [NSMutableArray array];
        for (LCSourceApp *member in group) {
            [sources addObject:LCUpdaterTargetSourceFromSourceApp(member)];
        }
        resolution = LCUpdaterResolveAggregateTargetForInstalledBundle(
            sources, installed.bundleIdentifier,
            installed.version, installed.buildVersion);
    } else {
        resolution = LCUpdaterResolveSourceTargetForInstalledBundle(
            LCUpdaterTargetSourceFromSourceApp(app),
            installed.bundleIdentifier, installed.version,
            installed.buildVersion);
    }
    LCUpdaterBrowseCellVM *vm = LCUpdaterBuildBrowseCellVM(
        app, _snapshot, _displayMap ?: @{}, showSource,
        resolution,
        group ? LCLocalizedFormat(@"%lu sources",
                                 (unsigned long)group.count)
              : nil,
        match, installed, YES, group);
    // Retention cap: scrolling all 8000 rows would retain
    // 8000 VMs (strings + resolutions) until the next
    // snapshot. Past 2000 built, reset the array; visible
    // rows keep their rendered content and rebuild lazily
    // on next dequeue, so the cap costs a few rebuilds
    // per 2000 rows instead of unbounded retention.
    if (_cellVMBuiltCount >= 2000) {
        NSMutableDictionary *old = _cellVMs;
        _cellVMs = [NSMutableDictionary dictionary];
        _cellVMBuiltCount = 0;
        dispatch_async(dispatch_get_global_queue(
            QOS_CLASS_UTILITY, 0), ^{ (void)old; });
    }
    _cellVMs[@(index)] = vm;
    _cellVMBuiltCount++;
    return vm;
}
/// Match index/claims finished building off-main:
/// reconfigure the visible cells in place (no reloadData,
/// no row reload — offsets and heights stay put). Cells
/// whose VM was already built re-apply from cache.
- (void)matchIndexDidBecomeReady:(NSNotification *)note {
    if (note.object != _snapshot || !self.isViewLoaded) {
        return;
    }
    if (!_tableView.hidden) {
        for (NSIndexPath *indexPath in
             _tableView.indexPathsForVisibleRows ?: @[]) {
            UITableViewCell *cell =
                [_tableView cellForRowAtIndexPath:indexPath];
            if ([cell isKindOfClass:[LCUpdaterAppCell class]] &&
                indexPath.row < (NSInteger)_entries.count) {
                [self configureListCell:(LCUpdaterAppCell *)cell
                            atIndexPath:indexPath];
            }
        }
    }
    if (!_collectionView.hidden) {
        for (NSIndexPath *indexPath in
             _collectionView.indexPathsForVisibleItems ?: @[]) {
            UICollectionViewCell *cell =
                [_collectionView cellForItemAtIndexPath:indexPath];
            if ([cell isKindOfClass:
                    [LCUpdaterBrowseGridCell class]] &&
                indexPath.item < (NSInteger)_entries.count) {
                [self configureGridCell:
                    (LCUpdaterBrowseGridCell *)cell
                            atIndexPath:indexPath];
            }
        }
    }
}
/// Switch fallback for a surface whose reloadData was
/// skipped while hidden: reload the surface that is about
/// to become visible (for the given layout and the current
/// entries) so its internal count/content match _entries
/// before any layout pass dequeues from it.
- (void)flushPendingSurfaceReloadForLayout:(LCUpdaterBrowseLayout)layout {
    BOOL showTable = layout == LCUpdaterBrowseLayoutList ||
        _entries.count == 0;
    if (showTable && _tableReloadPending) {
        _tableReloadPending = NO;
        [_tableView reloadData];
    } else if (!showTable && _collectionReloadPending) {
        _collectionReloadPending = NO;
        [_collectionView.collectionViewLayout invalidateLayout];
        [_collectionView reloadData];
    }
}

- (NSArray<LCSourceApp *> *)mergedGroupForApp:(LCSourceApp *)app {
    if (_selectedSourceKey || !app) {
        return nil;
    }
    // Direct dictionary lookup, no cache: the VM holds the
    // group for cell use; this stays for detail-page open.
    NSString *bundle =
        LCTrimmedBundleIdentifier(app.bundleIdentifier).lowercaseString;
    NSArray<LCSourceApp *> *group = bundle.length
        ? _mergedGroups[bundle] : nil;
    return group.count > 1 ? group : nil;
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)
measuredSourceHeadsForCurrentSurfacesWithViewport:(CGFloat)viewport {
    if (!_snapshot) {
        return @[];
    }
    CGFloat safeViewport = MAX(viewport, 1.0);
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *surfaces = [NSMutableArray array];
    BOOL accessibilitySize =
        UIContentSizeCategoryIsAccessibilityCategory(
            self.traitCollection.preferredContentSizeCategory);
    if (accessibilitySize) {
        CGFloat maxPillWidth = MAX(44.0, safeViewport - 32.0);
        [surfaces addObject:
            LCUpdaterMeasuredSourceHeads(_snapshot,
                                         LCScaledFont(13, UIFontWeightSemibold),
                                         MAX(20.0, MIN(maxPillWidth - 28.0, safeViewport)))];
    }
    if (_layout == LCUpdaterBrowseLayoutList) {
        CGFloat cellWidth = MAX(safeViewport - 32.0, 1.0);
        // Fixed 68x30 action pill: no all-apps traversal to measure titles.
        CGFloat textWidth = MAX(40.0, cellWidth - kCellMargin - kAppIconSize - kIconTextGap -
                                      kTextButtonGap - kActionPillWidth - kCellMargin);
        [surfaces addObject:
            LCUpdaterMeasuredSourceHeads(_snapshot,
                                         LCScaledFont(12, UIFontWeightRegular),
                                         textWidth)];
    } else if (_layout == LCUpdaterBrowseLayoutGrid) {
        CGFloat available = MAX(safeViewport - 32.0, 1.0);
        // Collection only ever displays the grid; sizing by
    // _layout cached 1-column huge cards while List was
    // active (hidden collection still reloads), which then
    // flashed on switching to Grid.
    NSUInteger columns = LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayoutGrid);
        CGFloat spacing = 10.0 * (CGFloat)(columns - 1);
        CGFloat cellWidth = floor((available - spacing) / (CGFloat)columns);
        CGFloat textWidth = MAX(cellWidth - 8.0, 1.0) * 2.0;
        [surfaces addObject:
            LCUpdaterMeasuredSourceHeads(_snapshot,
                                         LCScaledFont(11, UIFontWeightRegular),
                                         textWidth)];
    }
    return surfaces;
}

- (NSDictionary<NSString *, NSNumber *> *)gridMarkerBudgetsForCurrentViewport:(CGFloat)viewport {
    NSMutableDictionary<NSString *, NSNumber *> *budgets = [NSMutableDictionary dictionary];
    if (!_snapshot || _layout != LCUpdaterBrowseLayoutGrid) {
        return budgets;
    }
    CGFloat safeViewport = MAX(viewport, 1.0);
    CGFloat available = MAX(safeViewport - 32.0, 1.0);
    NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
    CGFloat spacing = 10.0 * (CGFloat)(columns - 1);
    CGFloat cellWidth = floor((available - spacing) / (CGFloat)columns);
    CGFloat textWidth = MAX(cellWidth - 8.0, 1.0);
    NSUInteger budget = LCUpdaterMeasuredGridMarkerBudget(
        LCScaledFont(11, UIFontWeightRegular), textWidth, 2);
    if (budget == 0) {
        return budgets;
    }
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(_snapshot)) {
        NSString *key = LCUpdaterSourceKeyForStatus(status);
        if (key.length) {
            budgets[key] = @(budget);
        }
    }
    return budgets;
}

- (void)rebuildSourceMenu {
    CGFloat viewport = self.view.bounds.size.width;
    if (viewport < 1.0) {
        viewport = UIScreen.mainScreen.bounds.size.width;
    }
    // Signature over the measured map's actual inputs (every
    // status identity field + surface metrics + language),
    // not the snapshot generation: progressive publishes that
    // only add apps reuse the cached map instead of
    // re-measuring all source heads each time.
    NSMutableString *signature = [NSMutableString stringWithFormat:
        @"%ld|%.2f|%@|%d|%@|%@",
        (long)_layout, viewport,
        self.traitCollection.preferredContentSizeCategory ?: @"",
        UIAccessibilityIsBoldTextEnabled() ? 1 : 0,
        LCLocalized(@"Unnamed Source"), LCLocalized(@"Source")];
    for (LCSourceStatus *status in
             LCUpdaterAllSourceStatuses(_snapshot)) {
        [signature appendFormat:@"\n%@\t%@\t%@\t%d\t%@",
            LCUpdaterSourceKeyForStatus(status) ?: @"",
            status.name ?: @"",
            status.url.absoluteString ?: @"",
            status.isGitHub,
            status.gitHubFullName ?: @""];
    }
    if (![signature isEqualToString:_displayMapSignature]) {
        _displayMapSignature = signature;
        _displayMap = LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
            _snapshot, [self measuredSourceHeadsForCurrentSurfacesWithViewport:viewport],
            [self gridMarkerBudgetsForCurrentViewport:viewport]);
    }
    NSUInteger totalApps = 0;
    for (LCSourceStatus *status in _sources) {
        totalApps += status.apps.count;
    }
    NSMutableArray<NSDictionary<NSString *, id> *> *items =
        [NSMutableArray arrayWithCapacity:_sources.count + 1];
    [items addObject:@{@"key": @"", @"title": LCLocalized(@"All"),
                       @"count": @(totalApps)}];
    NSMutableSet<NSString *> *seenKeys = [NSMutableSet setWithObject:@""];
    for (LCSourceStatus *status in _sources) {
        NSString *key = LCUpdaterSourceKeyForStatus(status);
        if ([seenKeys containsObject:key ?: @""]) {
            continue; // duplicate source identity: one menu row
        }
        [seenKeys addObject:key ?: @""];
        NSString *title = nil;
        LCUpdaterSourceDisplayIdentity *identity = _displayMap[key];
        if (status.isGitHub) {
            // Menu shows the repo name only ("CarCanvas"), not
            // "CarCanvas · owner/CarCanvas". Owner is added back
            // only when another source has the same repo name.
            NSString *full = status.gitHubFullName.length
                ? status.gitHubFullName : status.name;
            NSArray<NSString *> *parts =
                [full componentsSeparatedByString:@"/"];
            NSString *repo = parts.lastObject.length
                ? parts.lastObject : full;
            NSUInteger sameRepo = 0;
            for (LCSourceStatus *other in _sources) {
                if (!other.isGitHub) {
                    continue;
                }
                NSString *otherFull = other.gitHubFullName.length
                    ? other.gitHubFullName : other.name;
                if ([otherFull.lastPathComponent
                        caseInsensitiveCompare:repo] == NSOrderedSame) {
                    sameRepo++;
                }
            }
            title = (sameRepo > 1 && parts.count >= 2)
                ? [NSString stringWithFormat:@"%@ · %@",
                   repo, parts[parts.count - 2]]
                : repo;
        } else {
            title = identity.wideDisplayName.length
                ? identity.wideDisplayName : status.name;
        }
        if (!title.length) {
            continue;
        }
        [items addObject:@{@"key": key ?: @"", @"title": title,
                           @"count": @(status.apps.count)}];
    }
    _sourceMenuItems = items;
    [self refreshSourceMenu];
}

/// Button title = current filter name + chevron; menu lists
/// All + every source with app counts, current item checked.
/// 20+ sources: UIMenu scrolls natively.
- (void)refreshSourceMenu {
    if (!_sourceMenuButton) {
        return;
    }
    NSString *selectedKey = _selectedSourceKey ?: @"";
    // Signature guard: applyComputed calls this on every
    // progressive publish, but the menu model (keys/titles/
    // counts), the selection, and the localized chrome
    // usually did not change — rebuilding the UIMenu +
    // button configuration each time was pure main-thread
    // churn. Dynamic system colors in the configuration
    // resolve at render time, so appearance changes do not
    // need a rebuild; anything that alters the rendered
    // menu or button is in the signature.
    NSMutableString *signature = [NSMutableString stringWithFormat:
        @"%@\n%ld\n%ld\n%d\n%@\n%@\n%@\n%@\n%@\n%@\n%@\n%@\n%@", selectedKey,
        (long)_sort, (long)_layout, _scoped, LCLocalized(@"All"),
        LCLocalized(@"Sources"), LCLocalized(@"Sort"),
        [self sortTitle:LCUpdaterBrowseSortDefault],
        [self sortTitle:LCUpdaterBrowseSortRecent],
        [self sortTitle:LCUpdaterBrowseSortName],
        LCLocalized(@"Layout"), LCLocalized(@"List"),
        LCLocalized(@"Grid")];
    for (NSDictionary<NSString *, id> *item in _sourceMenuItems) {
        [signature appendFormat:@"\n%@\t%@\t%lu",
            item[@"key"] ?: @"", item[@"title"] ?: @"",
            (unsigned long)[item[@"count"] unsignedIntegerValue]];
    }
    if (_sourceMenuButton.menu &&
        _sourceMenuButton.configuration &&
        [signature isEqualToString:_lastSourceMenuSignature]) {
        return;
    }
    _lastSourceMenuSignature = [signature copy];
    NSString *currentTitle = LCLocalized(@"All");
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *actions =
        [NSMutableArray arrayWithCapacity:_sourceMenuItems.count];
    for (NSDictionary<NSString *, id> *item in _sourceMenuItems) {
        NSString *key = item[@"key"];
        NSString *title = item[@"title"];
        NSUInteger count = [item[@"count"] unsignedIntegerValue];
        BOOL selected = [key isEqualToString:selectedKey];
        if (selected) {
            currentTitle = title;
        }
        UIAction *action = [UIAction
            actionWithTitle:LCLocalizedFormat(@"%@ (%lu)", title,
                                              (unsigned long)count)
                      image:nil
                 identifier:nil
                    handler:^(__unused UIAction *a) {
            [weakSelf selectSourceKey:key.length ? key : nil];
        }];
        action.state = selected ? UIMenuElementStateOn
                                : UIMenuElementStateOff;
        [actions addObject:action];
    }
    // Plan D: Sort is data organization like the source
    // filter, so both live in this menu; Layout got its
    // own toggle.
    NSMutableArray<UIMenuElement *> *sortActions =
        [NSMutableArray array];
    NSArray<NSNumber *> *sorts = @[
        @(LCUpdaterBrowseSortDefault),
        @(LCUpdaterBrowseSortRecent),
        @(LCUpdaterBrowseSortName)];
    NSArray<NSString *> *sortSymbols = @[
        @"arrow.up.arrow.down", @"clock", @"textformat.abc"];
    for (NSUInteger i = 0; i < sorts.count; i++) {
        LCUpdaterBrowseSort sort =
            (LCUpdaterBrowseSort)sorts[i].integerValue;
        UIAction *action = [UIAction
            actionWithTitle:[self sortTitle:sort]
                      image:[UIImage
                          systemImageNamed:sortSymbols[i]]
                 identifier:nil
                    handler:^(__unused UIAction *a) {
            [weakSelf selectSort:sort];
        }];
        action.state = sort == _sort
            ? UIMenuElementStateOn : UIMenuElementStateOff;
        [sortActions addObject:action];
    }
    UIMenu *sourceMenu = [UIMenu
        menuWithTitle:LCLocalized(@"Sources")
                image:nil identifier:nil
              options:UIMenuOptionsDisplayInline
             children:actions];
    UIMenu *sortMenu = [UIMenu
        menuWithTitle:LCLocalized(@"Sort")
                image:nil identifier:nil
              options:UIMenuOptionsDisplayInline
             children:sortActions];
    NSMutableArray<UIMenuElement *> *layoutActions =
        [NSMutableArray array];
    for (NSInteger i = 0; i < 2; i++) {
        LCUpdaterBrowseLayout layout =
            i == 0 ? LCUpdaterBrowseLayoutList
                   : LCUpdaterBrowseLayoutGrid;
        UIAction *action = [UIAction
            actionWithTitle:[self layoutTitle:layout]
                      image:[UIImage systemImageNamed:
                          layout == LCUpdaterBrowseLayoutGrid
                              ? @"square.grid.4x3.fill"
                              : @"list.bullet"]
                 identifier:nil
                    handler:^(__unused UIAction *a) {
            [weakSelf selectLayout:layout];
        }];
        action.state = layout == _layout
            ? UIMenuElementStateOn : UIMenuElementStateOff;
        [layoutActions addObject:action];
    }
    UIMenu *layoutMenu = [UIMenu
        menuWithTitle:LCLocalized(@"Layout")
                image:nil identifier:nil
              options:UIMenuOptionsDisplayInline
             children:layoutActions];
    // Scoped level-2: source switching lives on the
    // Discover list; funnel keeps Sort + Layout only.
    _sourceMenuButton.menu = [UIMenu menuWithTitle:@""
        children:_scoped
            ? @[sortMenu, layoutMenu]
            : @[sourceMenu, sortMenu, layoutMenu]];
    // Funnel icon only: accent tint when a source filter or
    // a non-default sort is active so neither is forgotten.
    BOOL filtering = (!_scoped && selectedKey.length > 0) ||
        _sort != LCUpdaterBrowseSortDefault;
    UIButtonConfiguration *config =
        [UIButtonConfiguration plainButtonConfiguration];
    // Inside the search field: clear when inactive, accent
    // fill when filtering so the state stays visible.
    config.background.backgroundColor = filtering
        ? LCUpdaterAccentFillColor()
        : [UIColor clearColor];
    config.background.cornerRadius = 12;
    config.baseForegroundColor = filtering
        ? LCUpdaterAccentColor() : LCUpdaterInkColor();
    config.image = [UIImage systemImageNamed:
        @"line.3.horizontal.decrease"
        withConfiguration:[UIImageSymbolConfiguration
            configurationWithPointSize:14
                                weight:UIImageSymbolWeightSemibold]];
    config.contentInsets = NSDirectionalEdgeInsetsMake(4, 6, 4, 6);
    _sourceMenuButton.configuration = config;
    _sourceMenuButton.accessibilityValue =
        LCLocalizedFormat(@"%@, %@", currentTitle,
                          [self sortTitle:_sort]);
}

/// Prototype Discover header meta: "Browse · Add Source ·
/// Import IPA" (existing localized pieces joined).
- (NSString *)discoverHeaderMeta {
    if (_scoped && _scopedSourceKey.length) {
        LCSourceStatus *status = [self selectedSourceStatus];
        if (status) {
            return [self sourcesFooterMetaForStatus:status];
        }
        return LCLocalized(@"Source");
    }
    if (_scoped) {
        return LCLocalized(@"all sources");
    }
    return [@[LCLocalized(@"Browse"),
              LCLocalized(@"Add Source"),
              LCLocalized(@"Import IPA from File")]
        componentsJoinedByString:@" · "];
}

/// Prototype kicker: "193 apps · 7 sources" over enabled
/// sources; title Discover, meta above.
- (void)refreshDiscoverHeader {
    if (!_pageHeader) {
        return;
    }
    NSUInteger apps = 0;
    for (LCSourceStatus *status in _sources) {
        apps += status.apps.count ?: status.appCount;
    }
    NSString *kicker = _sources.count
        ? [NSString stringWithFormat:@"%@ · %@",
              LCLocalizedFormat(@"%lu apps",
                                (unsigned long)apps),
              LCLocalizedFormat(@"%lu sources",
                                (unsigned long)_sources.count)]
        : nil;
    if (_scoped && _scopedSourceKey.length) {
        // A2 source head: SOURCE kicker, source name,
        // "N apps · ago" meta (prototype).
        LCUpdaterUpdatePageHeader(_pageHeader,
            LCLocalized(@"Source"),
            _scopedSourceName.length
                ? _scopedSourceName
                : LCLocalized(@"Source"),
            [self discoverHeaderMeta]);
        return;
    }
    if (_scoped) {
        LCUpdaterUpdatePageHeader(_pageHeader, kicker,
            LCLocalized(@"All Apps"),
            [self discoverHeaderMeta]);
        return;
    }
    LCUpdaterUpdatePageHeader(_pageHeader, kicker,
        LCLocalized(@"Discover"), [self discoverHeaderMeta]);
}

/// Compact relative time for footer rows: 2m / 3h / 5d.
static NSString *LCUpdaterBrowseShortAgo(NSDate *date) {
    if (!date) { return nil; }
    NSTimeInterval elapsed =
        MAX(0, [[NSDate date] timeIntervalSinceDate:date]);
    if (elapsed < 3600) {
        return LCLocalizedFormat(@"%lum ago",
            (unsigned long)MAX(1, elapsed / 60));
    }
    if (elapsed < 86400) {
        return LCLocalizedFormat(@"%luh ago",
            (unsigned long)(elapsed / 3600));
    }
    return LCLocalizedFormat(@"%lud ago",
        (unsigned long)(elapsed / 86400));
}

/// Footer row meta, same rules as Sources Manage rows:
/// abnormal state leads, then apps + last-success ago.
- (NSString *)sourcesFooterMetaForStatus:(LCSourceStatus *)status {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (!status.enabled) {
        [parts addObject:LCLocalized(@"Disabled")];
    } else if (status.usedCache) {
        [parts addObject:LCLocalized(@"Using Cache")];
    } else if (status.errorMessage.length) {
        [parts addObject:LCLocalized(@"Failed to Load")];
    }
    [parts addObject:LCLocalizedFormat(@"%lu apps",
        (unsigned long)(status.apps.count ?: status.appCount))];
    NSString *ago = LCUpdaterBrowseShortAgo(status.lastSuccessAt);
    if (ago.length) {
        [parts addObject:ago];
    }
    return [parts componentsJoinedByString:@" · "];
}

- (BOOL)sourcesFooterVisible {
    // Level-1 Discover list replaces the footer.
    return !_scoped && _entries.count > 0 &&
        _browseQueryEmpty && _sources.count > 0;
}

/// Prototype Sources section below the grid/list: sec
/// header (Sources + Manage) and one 60pt row per enabled
/// source (44 tile, name 16, meta 12, soft chevron 36).
/// Row tap filters to that source (existing selection);
/// Manage opens source management. Built fresh per call:
/// table footer and collection footer each own an instance.
- (UIView *)buildSourcesFooterView {
    UIView *footer = [[UIView alloc] init];
    footer.backgroundColor = LCUpdaterPaperColor();
    UILabel *title = [[UILabel alloc] init];
    title.text = LCLocalized(@"Sources");
    title.font = [UIFont systemFontOfSize:16
                                   weight:UIFontWeightBold];
    title.textColor = LCUpdaterInkColor();
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    UIButton *manage =
        [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeCustom];
    manage.translatesAutoresizingMaskIntoConstraints = NO;
    [manage setTitle:LCLocalized(@"Manage")
            forState:UIControlStateNormal];
    [manage setTitleColor:LCUpdaterSecondaryTextColor()
                 forState:UIControlStateNormal];
    manage.titleLabel.font =
        [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    [manage addTarget:self
               action:@selector(sourcesFooterManageTapped)
     forControlEvents:UIControlEventTouchUpInside];
    [footer addSubview:title];
    [footer addSubview:manage];
    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor
            constraintEqualToAnchor:footer.leadingAnchor
                           constant:16],
        [title.topAnchor
            constraintEqualToAnchor:footer.topAnchor
                           constant:0],
        [manage.trailingAnchor
            constraintEqualToAnchor:footer.trailingAnchor
                           constant:-16],
        [manage.centerYAnchor
            constraintEqualToAnchor:title.centerYAnchor],
    ]];
    UIView *previous = title;
    CGFloat previousBottom = 4;
    for (NSUInteger i = 0; i < _sources.count; i++) {
        LCSourceStatus *status = _sources[i];
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForStatus(status, _displayMap);
        NSString *name = identity.wideDisplayName.length
            ? identity.wideDisplayName : status.name;
        UIButton *row =
            [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeCustom];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        row.tag = (NSInteger)i;
        [row addTarget:self
                action:@selector(sourcesFooterRowTapped:)
      forControlEvents:UIControlEventTouchUpInside];
        UIImageView *icon = LCMakeAppIconView();
        icon.layer.cornerRadius = 12;
        UILabel *letter = [[UILabel alloc] init];
        letter.font = [UIFont systemFontOfSize:17
                                        weight:UIFontWeightHeavy];
        letter.textAlignment = NSTextAlignmentCenter;
        letter.translatesAutoresizingMaskIntoConstraints = NO;
        NSString *initial = @"?";
        if (name.length) {
            NSRange first =
                [name rangeOfComposedCharacterSequenceAtIndex:0];
            initial = [[name substringWithRange:first]
                uppercaseString];
        }
        letter.text = initial;
        if (status.isGitHub) {
            icon.backgroundColor = LCUpdaterAccentFillColor();
            letter.textColor = LCUpdaterAccentColor();
        } else {
            icon.backgroundColor = LCUpdaterTileBlueColor();
            letter.textColor = [UIColor whiteColor];
        }
        if (status.iconURL) {
            __weak UIImageView *weakIcon = icon;
            __weak UILabel *weakLetter = letter;
            [[LCUpdaterIconLoader sharedLoader]
                loadIconURL:status.iconURL
                 completion:^(UIImage *image) {
                UIImageView *strongIcon = weakIcon;
                if (strongIcon && image) {
                    weakLetter.hidden = YES;
                    LCApplyIcon(strongIcon, image);
                }
            }];
        }
        UILabel *nameLabel = [[UILabel alloc] init];
        nameLabel.text = name;
        nameLabel.font = LCScaledFont(kLCDensityLargeName,
                                      UIFontWeightSemibold);
        nameLabel.textColor =
            [LCUpdaterSourceKeyForStatus(status)
                isEqualToString:_selectedSourceKey ?: @""]
                ? LCUpdaterAccentColor() : LCUpdaterInkColor();
        nameLabel.numberOfLines = 1;
        nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *metaLabel = [[UILabel alloc] init];
        metaLabel.text = [self sourcesFooterMetaForStatus:status];
        metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
        metaLabel.textColor =
            (status.errorMessage.length || status.usedCache)
                ? LCUpdaterTileOrangeColor()
                : LCUpdaterSecondaryTextColor();
        metaLabel.numberOfLines = 1;
        metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        UIStackView *text = [[UIStackView alloc]
            initWithArrangedSubviews:@[nameLabel, metaLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.alignment = UIStackViewAlignmentLeading;
        text.spacing = 4;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        text.userInteractionEnabled = NO;
        UIView *chevronDisc = [[UIView alloc] init];
        chevronDisc.backgroundColor = LCUpdaterNeutralFillColor();
        chevronDisc.layer.cornerRadius = kLCDensityLargeRound / 2;
        chevronDisc.layer.cornerCurve = kCACornerCurveContinuous;
        chevronDisc.translatesAutoresizingMaskIntoConstraints = NO;
        chevronDisc.userInteractionEnabled = NO;
        UIImageView *chevron = [[UIImageView alloc]
            initWithImage:[UIImage systemImageNamed:@"chevron.right"
                withConfiguration:[UIImageSymbolConfiguration
                    configurationWithPointSize:13
                                        weight:UIImageSymbolWeightSemibold]]];
        chevron.tintColor = LCUpdaterSecondaryTextColor();
        chevron.contentMode = UIViewContentModeCenter;
        chevron.translatesAutoresizingMaskIntoConstraints = NO;
        [chevronDisc addSubview:chevron];
        UIView *separator = [[UIView alloc] init];
        separator.backgroundColor = LCUpdaterSeparatorColor();
        separator.translatesAutoresizingMaskIntoConstraints = NO;
        separator.userInteractionEnabled = NO;
        [row addSubview:icon];
        [row addSubview:letter];
        [row addSubview:text];
        [row addSubview:chevronDisc];
        [row addSubview:separator];
        [footer addSubview:row];
        row.accessibilityLabel = [NSString stringWithFormat:
            @"%@, %@", name, metaLabel.text ?: @""];
        [NSLayoutConstraint activateConstraints:@[
            [row.leadingAnchor
                constraintEqualToAnchor:footer.leadingAnchor],
            [row.trailingAnchor
                constraintEqualToAnchor:footer.trailingAnchor],
            [row.topAnchor
                constraintEqualToAnchor:previous.bottomAnchor
                               constant:previousBottom],
            [row.heightAnchor
                constraintEqualToConstant:kLCDensityLargeRow],
            [icon.leadingAnchor
                constraintEqualToAnchor:row.leadingAnchor
                               constant:16],
            [icon.centerYAnchor
                constraintEqualToAnchor:row.centerYAnchor],
            [icon.widthAnchor
                constraintEqualToConstant:kLCDensityLargeIcon],
            [icon.heightAnchor
                constraintEqualToConstant:kLCDensityLargeIcon],
            [letter.centerXAnchor
                constraintEqualToAnchor:icon.centerXAnchor],
            [letter.centerYAnchor
                constraintEqualToAnchor:icon.centerYAnchor],
            [text.leadingAnchor
                constraintEqualToAnchor:icon.trailingAnchor
                               constant:12],
            [text.centerYAnchor
                constraintEqualToAnchor:row.centerYAnchor],
            [text.trailingAnchor
                constraintLessThanOrEqualToAnchor:
                    chevronDisc.leadingAnchor constant:-8],
            [chevronDisc.trailingAnchor
                constraintEqualToAnchor:row.trailingAnchor
                               constant:-16],
            [chevronDisc.centerYAnchor
                constraintEqualToAnchor:row.centerYAnchor],
            [chevronDisc.widthAnchor
                constraintEqualToConstant:kLCDensityLargeRound],
            [chevronDisc.heightAnchor
                constraintEqualToConstant:kLCDensityLargeRound],
            [chevron.centerXAnchor
                constraintEqualToAnchor:chevronDisc.centerXAnchor],
            [chevron.centerYAnchor
                constraintEqualToAnchor:chevronDisc.centerYAnchor],
            [separator.leadingAnchor
                constraintEqualToAnchor:row.leadingAnchor
                               constant:16],
            [separator.trailingAnchor
                constraintEqualToAnchor:row.trailingAnchor
                               constant:-16],
            [separator.bottomAnchor
                constraintEqualToAnchor:row.bottomAnchor],
            [separator.heightAnchor
                constraintEqualToConstant:1],
        ]];
        previous = row;
        previousBottom = 0;
    }
    [previous.bottomAnchor
        constraintEqualToAnchor:footer.bottomAnchor
                       constant:-16].active = YES;
    return footer;
}

/// Title ~20 + 4 + rows 60 + bottom 16 (top gap is the
/// surface inset: grid 16, list section footer 12).
- (CGFloat)sourcesFooterHeight {
    if (![self sourcesFooterVisible]) {
        return 0;
    }
    return 20 + 4 +
        kLCDensityLargeRow * (CGFloat)_sources.count + 16;
}

/// Install/refresh both surfaces' Sources footer.
/// Signature-guarded: progressive publishes that change
/// no source identity/count/health skip the rebuild.
- (void)refreshSourcesFooter {
    if (!_tableView || !_collectionView) {
        return;
    }
    NSMutableString *signature = [NSMutableString stringWithFormat:
        @"%d|%@|%@", [self sourcesFooterVisible],
        _selectedSourceKey ?: @"", _chromeLanguageToken ?: @""];
    if ([self sourcesFooterVisible]) {
        for (LCSourceStatus *status in _sources) {
            [signature appendFormat:@"\n%@|%@|%lu|%d|%d|%@",
                LCUpdaterSourceKeyForStatus(status),
                status.name ?: @"",
                (unsigned long)(status.apps.count ?:
                                status.appCount),
                status.usedCache,
                status.errorMessage.length > 0,
                [self sourcesFooterMetaForStatus:status]];
        }
    }
    CGFloat height = [self sourcesFooterHeight];
    BOOL heightChanged = fabs(height - _sourcesFooterHeight) > 0.5;
    _sourcesFooterHeight = height;
    UICollectionViewFlowLayout *flow =
        (UICollectionViewFlowLayout *)
            _collectionView.collectionViewLayout;
    CGFloat width = self.view.bounds.size.width;
    CGSize footerSize = height > 0 && width > 0
        ? CGSizeMake(width, height) : CGSizeZero;
    if (!CGSizeEqualToSize(flow.footerReferenceSize,
                           footerSize)) {
        flow.footerReferenceSize = footerSize;
    }
    if ([signature isEqualToString:_sourcesFooterSignature] &&
        !heightChanged) {
        return;
    }
    _sourcesFooterSignature = [signature copy];
    if (height > 0) {
        UIView *footer = [self buildSourcesFooterView];
        footer.frame = CGRectMake(0, 0,
            MAX(width, 320), height);
        _tableView.tableFooterView = footer;
    } else {
        _tableView.tableFooterView = nil;
    }
    [_collectionView.collectionViewLayout invalidateLayout];
}

- (void)sourcesFooterRowTapped:(UIButton *)sender {
    if (sender.tag < 0 ||
        sender.tag >= (NSInteger)_sources.count) {
        return;
    }
    NSString *key =
        LCUpdaterSourceKeyForStatus(_sources[(NSUInteger)sender.tag]);
    // Tapping the selected source again clears the filter.
    [self selectSourceKey:
        [key isEqualToString:_selectedSourceKey] ? nil : key];
    _sourcesFooterSignature = nil;
    [self refreshSourcesFooter];
}

- (void)sourcesFooterManageTapped {
    LCUpdaterLightHaptic();
    LCUpdaterOpenSourceManagement(
        LCUpdaterPluginContainer(self));
}

- (UICollectionReusableView *)collectionView:
        (UICollectionView *)collectionView
    viewForSupplementaryElementOfKind:(NSString *)kind
                           atIndexPath:(NSIndexPath *)indexPath {
    UICollectionReusableView *footer = [collectionView
        dequeueReusableSupplementaryViewOfKind:kind
                           withReuseIdentifier:@"sourcesFooter"
                                  forIndexPath:indexPath];
    for (UIView *subview in
         [footer.subviews copy]) {
        [subview removeFromSuperview];
    }
    if ([kind isEqualToString:
            UICollectionElementKindSectionFooter] &&
        [self sourcesFooterVisible]) {
        UIView *content = [self buildSourcesFooterView];
        content.translatesAutoresizingMaskIntoConstraints = NO;
        [footer addSubview:content];
        [NSLayoutConstraint activateConstraints:@[
            [content.leadingAnchor
                constraintEqualToAnchor:footer.leadingAnchor],
            [content.trailingAnchor
                constraintEqualToAnchor:footer.trailingAnchor],
            [content.topAnchor
                constraintEqualToAnchor:footer.topAnchor],
            [content.bottomAnchor
                constraintEqualToAnchor:footer.bottomAnchor],
        ]];
    }
    return footer;
}

- (void)selectSourceKey:(NSString *)key {
    if ((key == nil && _selectedSourceKey == nil) ||
        [key isEqualToString:_selectedSourceKey]) {
        return;
    }
    _selectedSourceKey = [key copy];
    LCUpdaterLightHaptic();
    _scrollToTopOnNextReload = YES;
    [self beginAsyncFilterFeedbackIfNeeded];
    [UIView performWithoutAnimation:^{
        [self applyFilter];
    }];
    [self refreshSourceMenu];
}

- (LCSourceStatus *)selectedSourceStatus {
    if (!_selectedSourceKey) {
        return nil;
    }
    for (LCSourceStatus *status in _sources) {
        if ([LCUpdaterSourceKeyForStatus(status) isEqualToString:_selectedSourceKey]) {
            return status;
        }
    }
    return nil;
}

- (NSString *)browseEntryKeyForCell:(UIView *)cell {
    if ([cell isKindOfClass:[UITableViewCell class]]) {
        NSIndexPath *indexPath = [_tableView indexPathForCell:(UITableViewCell *)cell];
        if (indexPath && indexPath.row < (NSInteger)_entries.count) {
            return LCUpdaterBrowseEntryStableKey(_entries[indexPath.row]);
        }
    } else if ([cell isKindOfClass:[UICollectionViewCell class]]) {
        NSIndexPath *indexPath = [_collectionView indexPathForCell:(UICollectionViewCell *)cell];
        if (indexPath && indexPath.item < (NSInteger)_entries.count) {
            return LCUpdaterBrowseEntryStableKey(_entries[indexPath.item]);
        }
    }
    return nil;
}

- (NSString *)focusedInstallEntryKeyForElement:(id)focused {
    if (!focused) {
        return nil;
    }
    for (UITableViewCell *cell in _tableView.visibleCells) {
        if (![cell isKindOfClass:[LCUpdaterAppCell class]]) {
            continue;
        }
        LCUpdaterAppCell *appCell = (LCUpdaterAppCell *)cell;
        if ((id)appCell.actionButton == focused) {
            return [self browseEntryKeyForCell:cell];
        }
    }
    return nil;
}

- (UIButton *)visibleInstallControlForEntryKey:(NSString *)entryKey {
    if (entryKey.length == 0) {
        return nil;
    }
    for (UITableViewCell *cell in _tableView.visibleCells) {
        if (![cell isKindOfClass:[LCUpdaterAppCell class]] ||
            ![entryKey isEqualToString:[self browseEntryKeyForCell:cell] ?: @""]) {
            continue;
        }
        UIButton *button = ((LCUpdaterAppCell *)cell).actionButton;
        if (button && !button.hidden && !button.accessibilityElementsHidden) {
            return button;
        }
    }
    return nil;
}

- (UIView *)visibleDetailsTargetForEntryKey:(NSString *)entryKey {
    if (entryKey.length == 0) {
        return nil;
    }
    for (UITableViewCell *cell in _tableView.visibleCells) {
        if ([cell isKindOfClass:[LCUpdaterAppCell class]] &&
            [entryKey isEqualToString:[self browseEntryKeyForCell:cell] ?: @""]) {
            return cell;
        }
    }
    for (UICollectionViewCell *cell in _collectionView.visibleCells) {
        if (![entryKey isEqualToString:[self browseEntryKeyForCell:cell] ?: @""]) {
            continue;
        }
        if ([cell isKindOfClass:[LCUpdaterBrowseGridCell class]]) {
            return ((LCUpdaterBrowseGridCell *)cell).detailsControl;
        }
    }
    return nil;
}

- (void)applyFilter {
    // Search/filter/selection changes can change which group a
    // row resolves over; a merged resolution cached under the old
    // filter must not install from a now-excluded source.
    // But clearing at dispatch cold-built scrolling cells
    // even when the computed result then skip-reloaded:
    // clear now only when the VM generation itself moved
    // (language/state/map/selection); otherwise
    // applyComputedFilter clears on confirmed reload and
    // restamps on skip.
    // Display-map pointer alone does not clear: a rebuilt
    // map with identical identities skip-reloads below
    // and restamps; changed identities move the content
    // hash and clear on the confirmed reload.
    if (_cellVMGenerationValid &&
        (_cellVMShowSource != (_selectedSourceKey == nil) ||
         ![_cellVMLanguage isEqualToString:
             [self browseCellVMLanguageToken]] ||
         _cellVMStateGeneration !=
             [[LCUpdaterService sharedService]
                 stateGeneration])) {
        [self clearBrowseCellCaches];
    }
    id focusedBefore = UIAccessibilityIsVoiceOverRunning()
        ? UIAccessibilityFocusedElement(UIAccessibilityNotificationVoiceOverIdentifier) : nil;
    NSString *focusedInstallKey = [self focusedInstallEntryKeyForElement:focusedBefore];
    NSMutableArray<NSString *> *availableKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        [availableKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    if (!_scoped) {
        _selectedSourceKey = LCUpdaterBrowseEffectiveSourceKey(_selectedSourceKey, availableKeys);
    }
    NSString *query = LCUpdaterNormalizeBrowseQuery(_searchBar.text);
    NSString *metricsKey =
        self.traitCollection.preferredContentSizeCategory ?: @"";
    metricsKey = [metricsKey stringByAppendingFormat:@"|%ld",
        (long)self.traitCollection.legibilityWeight];
    // Content-key header inputs beyond metrics: state
    // generation (bindings / ignored / aliases / unlock
    // state drive resolution + action title with identical
    // entry data), language (localized pill/meta), layout
    // + viewport (display-map source labels are measured
    // per surface/width), and the source selection
    // (showSourceName). Without these the reload skip
    // stranded stale visible cells on a state-only change.
    metricsKey = [metricsKey stringByAppendingFormat:
        @"|%lu|%@|%ld|%.0f|%@",
        (unsigned long)[[LCUpdaterService sharedService]
            stateGeneration],
        [self browseCellVMLanguageToken],
        (long)_layout, self.view.bounds.size.width,
        _selectedSourceKey ?: @""];
    // Compute (query match + bundle grouping + representative
    // resolution + sort + entry/content keys) is O(N) to
    // O(N log N) over every app in every source: at ~8000
    // apps (Link source) running it on the main thread on
    // every progressive publish / keystroke froze scrolling.
    // Large lists compute on a serial background queue and
    // only apply on main (generation-guarded) — including
    // the per-source name sort computeFilter rebuilds when
    // _nameSortedAppsBySource was invalidated by a snapshot
    // apply. Small lists (<1500 apps and <15000 versions,
    // see browseComputeIsLarge) stay synchronous on the
    // main thread, name sort included, so behavior is
    // unchanged there; the sort cost is bounded by the
    // same threshold.
    NSArray<LCSourceStatus *> *sources = _sources;
    NSArray<NSArray<LCSourceApp *> *> *nameSorted = _nameSortedAppsBySource;
    NSString *selectedKey = _selectedSourceKey;
    LCUpdaterSnapshot *snapshot = _snapshot;
    LCUpdaterBrowseSort sort = _sort;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *>
        *displayMap = _displayMap;
    if (![self browseComputeIsLarge]) {
        // Invalidate any in-flight background compute: without
        // the bump its generation still matches and the stale
        // large-list result would overwrite this synchronous
        // apply when it lands.
        NSUInteger syncGeneration = __atomic_add_fetch(
            &_applyFilterGeneration, 1, __ATOMIC_RELAXED);
        NSDictionary *computed = [self computeFilterWithSources:sources
            nameSorted:nameSorted selectedKey:selectedKey query:query
            sort:sort snapshot:snapshot metricsKey:metricsKey
            displayMap:_displayMap
            generation:syncGeneration];
        if (computed) {
            [self applyComputedFilter:computed query:query
                focusedInstallKey:focusedInstallKey];
        }
        [self clearSortFeedback];
        return;
    }
    // No main-thread claims prewarm: building the match index
    // walks the whole library (8000 apps x versions, URL
    // policy per candidate) and guaranteed a main-thread
    // hitch on every progressive publish. The index is
    // lock-guarded, so the background compute builds/reads
    // it safely; a main-thread cell lookup during that build
    // waits on the lock instead of paying the whole build.
    NSUInteger generation = __atomic_add_fetch(
        &_applyFilterGeneration, 1, __ATOMIC_RELAXED);
    if (_sortFeedbackPending) {
        _sortFeedbackPending = NO;
        _sortFeedbackGeneration = generation;
        // Safety: never strand the dim if the compute is
        // lost; a newer sort re-arms with its generation.
        __weak typeof(self) weakFeedback = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(3.0 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
            LCUpdaterBrowseViewController *c = weakFeedback;
            if (c && c->_sortFeedbackGeneration == generation) {
                [c clearSortFeedback];
            }
        });
    }
    __weak typeof(self) weakSelf = self;
    static dispatch_queue_t filterQueue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        filterQueue = dispatch_queue_create(
            "com.lcappupdater.browse-filter", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(filterQueue, ^{
        // Skip stale queued rounds: progressive publishes /
        // keystrokes can enqueue faster than a round computes,
        // and running every superseded round only delays the
        // latest one behind them on the serial queue.
        LCUpdaterBrowseViewController *queued = weakSelf;
        if (!queued ||
            __atomic_load_n(&queued->_applyFilterGeneration,
                            __ATOMIC_RELAXED) != generation) {
            return;
        }
        NSDictionary *computed = [weakSelf computeFilterWithSources:sources
            nameSorted:nameSorted selectedKey:selectedKey query:query
            sort:sort snapshot:snapshot metricsKey:metricsKey
            displayMap:displayMap generation:generation];
        if (!computed) { return; } // superseded mid-compute
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterBrowseViewController *controller = weakSelf;
            if (!controller ||
                controller->_applyFilterGeneration != generation) {
                return;
            }
            [controller applyComputedFilter:computed query:query
                focusedInstallKey:focusedInstallKey];
        });
    });
}

- (NSDictionary *)computeFilterWithSources:(NSArray<LCSourceStatus *> *)sources
    nameSorted:(NSArray<NSArray<LCSourceApp *> *> *)nameSortedAppsBySource
    selectedKey:(NSString *)selectedSourceKey
    query:(NSString *)query
    sort:(LCUpdaterBrowseSort)sort
    snapshot:(LCUpdaterSnapshot *)snapshot
    metricsKey:(NSString *)metricsKey
    displayMap:(NSDictionary<NSString *,
        LCUpdaterSourceDisplayIdentity *> *)displayMap
    generation:(NSUInteger)generation {
    // Generation abort: a newer applyFilter supersedes this
    // round; bail between phases (and inside the long loops)
    // instead of finishing O(N) work whose result the apply
    // guard would only drop. Nil = superseded.
    BOOL (^superseded)(void) = ^BOOL {
        return __atomic_load_n(&_applyFilterGeneration,
                               __ATOMIC_RELAXED) != generation;
    };
    // Build the claims/match index here, on the compute
    // queue, unconditionally: single-source views never call
    // MatchForSourceApp below, so the first visible cell used
    // to build the whole index on the main thread mid-scroll.
    if (snapshot.library.count) {
        LCUpdaterMatchForSourceApp(snapshot, snapshot.library.firstObject);
    }
    // Per-source name order: rebuilt here (filter queue for
    // large lists) when the snapshot apply invalidated it,
    // reused as-is while it still lines up with sources.
    // Returned in the computed dict; applyComputed installs
    // it as _nameSortedAppsBySource only if the sources it
    // was built from are still current (the generation
    // guard is the primary stale-result defence).
    NSArray<NSArray<LCSourceApp *> *> *nameSorted = nameSortedAppsBySource;
    if (nameSorted.count != sources.count) {
        NSMutableArray<NSArray<LCSourceApp *> *> *sortedBySource =
            [NSMutableArray arrayWithCapacity:sources.count];
        for (LCSourceStatus *status in sources) {
            if (superseded()) { return nil; }
            [sortedBySource addObject:
                [status.apps sortedArrayUsingComparator:
                    ^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
                    return [a.name localizedStandardCompare:b.name];
                }] ?: @[]];
        }
        nameSorted = sortedBySource;
    }
    NSMutableArray<LCSourceApp *> *entries = [NSMutableArray array];
    NSMutableArray<LCSourceApp *> *fullEntries = [NSMutableArray array];
    NSMutableSet<LCSourceApp *> *matched = [NSMutableSet set];
    // Normalize + lowercase the query once for the whole list,
    // not once per entry inside the match helper.
    NSString *normalizedQuery =
        LCUpdaterNormalizeBrowseQuery(query).lowercaseString;
    for (NSUInteger i = 0; i < sources.count; i++) {
        LCSourceStatus *status = sources[i];
        if (selectedSourceKey &&
            ![LCUpdaterSourceKeyForStatus(status) isEqualToString:selectedSourceKey]) {
            continue;
        }
        // Filtering preserves per-source name order, so the
        // default sort needs no further work.
        NSArray<LCSourceApp *> *apps = nameSorted[i];
        NSUInteger scanned = 0;
        for (LCSourceApp *app in apps) {
            if ((++scanned & 0xFF) == 0 && superseded()) {
                return nil;
            }
            [fullEntries addObject:app];
            if (LCUpdaterBrowseMatchesNormalizedQuery(
                    normalizedQuery, app.name, app.bundleIdentifier,
                    app.sourceName, app.gitHubFullName)) {
                [matched addObject:app];
                [entries addObject:app];
            }
        }
    }
    if (superseded()) { return nil; }
    NSDictionary<NSString *, NSArray<LCSourceApp *> *> *mergedGroupsResult = nil;
    if (!selectedSourceKey) {
        // All view: one entry per bundle ID, grouped from the FULL
        // set before search filtering. A group is shown when ANY
        // member matches, and the representative, picker, and
        // count include every member — filtering first would hide
        // non-matching sources of a matched app (and could pick a
        // worse install source). Same-source duplicate listings
        // stay separate members; nothing is dropped by source key.
        NSMutableDictionary<NSString *, NSMutableArray<LCSourceApp *> *> *groups =
            [NSMutableDictionary dictionary];
        NSUInteger grouped = 0;
        for (LCSourceApp *app in fullEntries) {
            if ((++grouped & 0xFF) == 0 && superseded()) {
                return nil;
            }
            NSString *bundle =
                LCTrimmedBundleIdentifier(app.bundleIdentifier)
                    .lowercaseString;
            if (bundle.length == 0) {
                continue;
            }
            if (!groups[bundle]) {
                groups[bundle] = [NSMutableArray array];
            }
            [groups[bundle] addObject:app];
        }
        NSMutableDictionary<NSString *, NSArray<LCSourceApp *> *> *merged =
            [NSMutableDictionary dictionary];
        NSMutableArray<LCSourceApp *> *mergedEntries = [NSMutableArray array];
        NSMutableSet<NSString *> *emitted = [NSMutableSet set];
        NSUInteger emittedCount = 0;
        for (LCSourceApp *app in fullEntries) {
            if ((++emittedCount & 0xFF) == 0 && superseded()) {
                return nil;
            }
            if (![matched containsObject:app]) {
                continue;
            }
            NSString *bundle =
                LCTrimmedBundleIdentifier(app.bundleIdentifier)
                    .lowercaseString;
            NSArray<LCSourceApp *> *group = bundle.length ? groups[bundle] : nil;
            if (group.count <= 1) {
                [mergedEntries addObject:app];
                continue;
            }
            if ([emitted containsObject:bundle]) {
                continue;
            }
            [emitted addObject:bundle];
            merged[bundle] = group;
            LCSourceApp *representative = group.firstObject;
            LCAppUpdateMatch *match =
                LCUpdaterMatchForSourceApp(snapshot, app);
            LCInstalledApp *installed = match.installed ?:
                LCUpdaterInstalledAppForSourceApp(snapshot, app);
            NSMutableArray<LCUpdaterTargetSource *> *sources = [NSMutableArray array];
            for (LCSourceApp *member in group) {
                [sources addObject:LCUpdaterTargetSourceFromSourceApp(member)];
            }
            LCUpdaterTargetResolution *aggregate =
                LCUpdaterResolveAggregateTargetForInstalledBundle(
                    sources, installed.bundleIdentifier,
                    installed.version, installed.buildVersion);
            id original = aggregate.targetSource.originalSource;
            if ([original isKindOfClass:[LCSourceApp class]] &&
                [group containsObject:original]) {
                representative = original;
            }
            [mergedEntries addObject:representative];
        }
        mergedGroupsResult = merged;
        entries = mergedEntries;
    }
    if (superseded()) { return nil; }
    NSDictionary<NSString *, NSArray<LCSourceApp *> *> *mergedGroups = mergedGroupsResult;
    NSArray<LCSourceApp *> *sortedEntries = LCUpdaterBrowseSortedItems(entries, sort,
        ^NSString *(LCSourceApp *app) { return app.name; },
        ^NSDate *(LCSourceApp *app) {
            NSDate *latest = app.latestVersion.releaseDate;
            NSString *bundle =
                LCTrimmedBundleIdentifier(app.bundleIdentifier)
                    .lowercaseString;
            for (LCSourceApp *member in
                     (bundle.length ? mergedGroups[bundle] : nil) ?: @[]) {
                NSDate *date = member.latestVersion.releaseDate;
                if (date && (!latest || [date compare:latest] == NSOrderedDescending)) {
                    latest = date;
                }
            }
            return latest;
        },
        ^NSString *(LCSourceApp *app) { return app.sourceName; },
        ^NSString *(LCSourceApp *app) {
            return LCTrimmedBundleIdentifier(app.bundleIdentifier);
        });

    // Tail abort: sort/group/keys are the expensive tail on
    // 8000-app lists; without checks between them a
    // superseded round still paid all of it before the
    // apply guard dropped the result, delaying the latest
    // round behind it on the serial queue.
    if (superseded()) { return nil; }
    // Hash here (filter queue for large lists): apply
    // must not walk two O(N) key arrays on the main
    // thread, and the arrays themselves are not retained.
    NSUInteger entryKeysHash = LCUpdaterBrowseKeysHash(
        LCUpdaterBrowseEntryKeys(sortedEntries));
    if (superseded()) { return nil; }
    NSUInteger entryContentKeysHash = LCUpdaterBrowseKeysHash(
        LCUpdaterBrowseEntryContentKeys(
            sortedEntries, mergedGroupsResult, metricsKey,
            snapshot.installedApps, displayMap));
    if (superseded()) { return nil; }
    return @{
        @"entries": sortedEntries ?: @[],
        @"mergedGroups": mergedGroupsResult ?: @{},
        @"entryKeysHash": @(entryKeysHash),
        @"entryContentKeysHash": @(entryContentKeysHash),
        @"nameSorted": nameSorted ?: @[],
        @"sources": sources ?: @[],
    };
}

- (void)clearSortFeedback {
    _sortFeedbackPending = NO;
    _sortFeedbackGeneration = 0;
    _tableView.alpha = 1.0;
    _collectionView.alpha = 1.0;
    [_sortSpinner stopAnimating];
}

- (void)applyComputedFilter:(NSDictionary *)computed
    query:(NSString *)query
    focusedInstallKey:(NSString *)focusedInstallKey {
    // Scroll gate: background compute finishing mid-fling
    // used to land reloadData/layoutIfNeeded + cold visible
    // cells right in the scroll frames. Stash latest-only
    // and flush when scrolling settles; user actions that
    // scroll to top (search/sort/source/layout) pass through.
    BOOL scrollingNow = _tableView.isDragging ||
        _tableView.isDecelerating || _tableView.isTracking ||
        _collectionView.isDragging ||
        _collectionView.isDecelerating ||
        _collectionView.isTracking;
    // Covered/off-window landing reloads a page nobody sees
    // and can garble the covering transition; stash like the
    // scroll gate and flush on viewDidAppear. First paint
    // (no entries yet) still applies synchronously.
    BOOL coveredNow = _entries.count > 0 &&
        self.isViewLoaded && !LCUpdaterHostIsVisibleTop(self);
    if ((scrollingNow || coveredNow) &&
        !_scrollToTopOnNextReload &&
        _entries.count > 0) {
        _pendingComputedFilter = computed;
        _pendingComputedGeneration = _applyFilterGeneration;
        _pendingComputedQuery = query;
        _pendingComputedFocusedKey = focusedInstallKey;
        if (!_pendingComputedScheduled) {
            _pendingComputedScheduled = YES;
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                LCUpdaterBrowseViewController *c = weakSelf;
                if (!c) { return; }
                c->_pendingComputedScheduled = NO;
                [c flushPendingComputedFilter];
            });
        }
        return;
    }
    // A direct (newer) apply supersedes any stashed older
    // computed: without this the flush timer landed the
    // stale stash after the newer data and the list flipped
    // back until the next publish (2026-12-25 video).
    _pendingComputedFilter = nil;
    _pendingComputedQuery = nil;
    _pendingComputedFocusedKey = nil;
    // Sort feedback clears when this apply (or a newer one
    // superseding it) lands; stale computes never reach
    // here, so they cannot clear it early.
    if (_sortFeedbackGeneration &&
        _applyFilterGeneration >= _sortFeedbackGeneration) {
        [self clearSortFeedback];
    }
    NSTimeInterval applyStart =
        [NSDate timeIntervalSinceReferenceDate];
    _entries = computed[@"entries"];
    _mergedGroups = [computed[@"mergedGroups"] count]
        ? computed[@"mergedGroups"] : nil;
    // Install the per-source name sort computeFilter built
    // (filter queue for large lists) only when it was built
    // from the still-current sources. The apply-filter
    // generation guard already drops stale computes; this
    // pointer check keeps a superseded sources array from
    // ever pairing with another snapshot's sort cache.
    if (computed[@"sources"] == _sources) {
        _nameSortedAppsBySource = computed[@"nameSorted"];
    }
    // No install-time VM clear yet: the skip-reload
    // judgment below decides. Clearing here (before it)
    // cold-built every row on a publish that changed
    // nothing visible. On skip the VMs restamp; on a
    // confirmed reload they clear before the reload.
    LCSourceStatus *selected = [self selectedSourceStatus];
    BOOL selectedExists = selected != nil;
    BOOL selectedFailed = selected.errorMessage.length > 0;
    NSUInteger selectedUsableCount = selected.apps.count;
    _browseState = LCUpdaterResolveBrowseState(
        _snapshot != nil,
        selectedExists,
        selectedFailed,
        selectedUsableCount,
        _sources.count,
        query,
        _entries.count);
    // Empty while loading is Loading, never "Sources are
    // empty" — that is only honest for a finished snapshot.
    // The service flag covers the tail past the manual
    // watchdog's cap (and refreshes this page did not start):
    // the empty state must not flip mid-refresh just because
    // this controller stopped owning the spinner.
    if ((_contentLoadInFlight || _manualRefreshInFlight ||
         [LCUpdaterService sharedService].refreshInFlight) &&
        _entries.count == 0 &&
        (_browseState.state == LCUpdaterBrowsePresentationStateNoSources ||
         _browseState.state == LCUpdaterBrowsePresentationStateEmptyAllSources)) {
        _browseState.state = LCUpdaterBrowsePresentationStateLoading;
    }
    // Partial failure in the All view (some sources
    // failed, cache serving the rest) also gets the bar
    // + Retry: before, only a selected failed source
    // showed it, so All-view users had no retry entry
    // short of pull-to-refreshing everything.
    NSString *partialWarning = !selected
        ? LCUpdaterSourceWarningText(_snapshot, _displayMap)
        : nil;
    if (_browseState.showsTopErrorBar && selected.errorMessage.length) {
        _errorLabel.text = selected.errorMessage;
        _errorContainer.hidden = NO;
    } else if (partialWarning.length) {
        _errorLabel.text = partialWarning;
        _errorContainer.hidden = NO;
    } else {
        _errorLabel.text = nil;
        _errorContainer.hidden = YES;
    }
    // Any retry in flight disables the capsule, not only a
    // retry of the selected source: the handler refuses while
    // _retrying, so an enabled Retry for a different source
    // was a dead button.
    NSString *retryTitle = _retrying ? LCLocalized(@"Retrying…") : LCLocalized(@"Retry");
    UIButtonConfiguration *retryConfig = _errorRetryButton.configuration;
    retryConfig.title = retryTitle;
    _errorRetryButton.configuration = retryConfig;
    _errorRetryButton.enabled = !_retrying;
    _errorRetryButton.accessibilityLabel = [self retryControlTitleForSelectedSource:selected];
    if (_entries.count == 0) {
        // Snapshot-driven: no snap animation overlapping reload.
        [_topCollapser expandAnimated:NO];
    }
    _browseQueryEmpty =
        LCUpdaterNormalizeBrowseQuery(query).length == 0;
    _showsAddSourceCell = !_scoped &&
        _entries.count > 0 && _browseQueryEmpty;
    [self refreshSourceMenu];
    [self updateContentVisibility];
    [self refreshSourcesFooter];
    // C08: identical row identity/order -> reload visible cells
    // only (off-screen cells reconfigure when dequeued). Any
    // insert/delete/reorder/empty-state change falls back to a
    // full reload. begin/endUpdates drops cached row heights.
    NSUInteger entryKeysHash =
        [computed[@"entryKeysHash"] unsignedIntegerValue];
    NSUInteger entryContentKeysHash =
        [computed[@"entryContentKeysHash"] unsignedIntegerValue];
    BOOL sameIdentity = _entries.count > 0 &&
        _lastReloadedKeysValid &&
        _lastReloadedEntryCount == _entries.count &&
        _lastReloadedShowsAddCell == _showsAddSourceCell &&
        entryKeysHash == _lastReloadedEntryKeysHash;
    BOOL showTable = !_tableView.hidden;
    // The visible surface skipped a reload while it was
    // hidden (layout/visibility switch): its internal
    // count may not match _entries, so neither the skip
    // nor the visible-rows path below is safe for it —
    // force the full reload, which clears the flag.
    BOOL visibleStale = showTable ? _tableReloadPending
                                  : _collectionReloadPending;
    // Progressive partial touching other sources only: visible
    // identity+versions unchanged, menu/header already updated
    // above — skip the reload (grid flicker / offset jump).
    if (sameIdentity && !visibleStale && !_scrollToTopOnNextReload &&
        entryContentKeysHash ==
            _lastReloadedEntryContentKeysHash) {
        // Skip: entries swapped for content-identical
        // objects; keep the warm VMs and restamp their
        // generation against the current map/selection/
        // language/state so hit-path validation passes.
        _cellVMEntriesCount = _entries.count;
        [self stampBrowseCellVMGeneration];
        // No reload: focused control (if any) stays put.
        // Still clamp a settled overscroll gap: this skip is
        // a final-apply path too (refresh changed nothing
        // visible), and no restore below will run. Guarded
        // inside, so progressive applies mid-pull skip it.
        [self clampOverscrollIfSettled];
        LCLogDebug(@"BrowseTiming apply-computed: %.1fms "
            @"entries=%lu reload=skip layout=%@",
            ([NSDate timeIntervalSinceReferenceDate] - applyStart) * 1000.0,
            (unsigned long)_entries.count,
            _layout == LCUpdaterBrowseLayoutGrid ? @"grid" : @"list");
        return;
    }
    // No-animation reload + offset preservation: progressive
    // snapshot applies during pull-refresh otherwise animated
    // cell swaps under the spinner (row ghosting) and let
    // reloadData shift the offset. Overscroll is restored
    // exactly below, then clampOverscrollIfSettled removes
    // it once the refresh has actually ended.
    CGPoint tableOffset = _tableView.contentOffset;
    CGPoint collectionOffset = _collectionView.contentOffset;
    BOOL scrollToTop = _scrollToTopOnNextReload;
    _scrollToTopOnNextReload = NO;
    // Restore the exact captured offset, overscroll included:
    // leaving it to the refresh control let reloadData shift
    // the list under the spinner (offset jump).
    BOOL restoreTable = !scrollToTop;
    BOOL restoreCollection = !scrollToTop;
    // Only the visible surface reloads: reloading+laying out
    // the hidden one configured ~35 grid cells (or the list)
    // nobody sees on every progressive publish. The hidden
    // surface is marked pending instead of reloadData'd;
    // the switch paths (selectLayout / viewWillAppear) and
    // the visibleStale check above reload it before it is
    // laid out as the visible surface, so its count never
    // indexes _entries out of bounds.
    NSString *reloadMode = (sameIdentity && !visibleStale)
        ? @"visible" : @"full";
    // Reload confirmed: now the VMs (keyed by entry index
    // against the old entries/groups) must go, before any
    // cell reconfigures against the new list.
    [self clearBrowseCellCaches];
    [UIView performWithoutAnimation:^{
        if (sameIdentity && !visibleStale) {
            if (showTable) {
                _collectionReloadPending = YES;
            } else {
                _tableReloadPending = YES;
            }
            if (showTable) {
                NSArray<NSIndexPath *> *rows =
                    _tableView.indexPathsForVisibleRows;
                if (rows.count) {
                    [_tableView beginUpdates];
                    [_tableView reloadRowsAtIndexPaths:rows
                                      withRowAnimation:
                                          UITableViewRowAnimationNone];
                    [_tableView endUpdates];
                }
            } else {
                NSArray<NSIndexPath *> *items =
                    _collectionView.indexPathsForVisibleItems;
                if (items.count) {
                    [_collectionView reloadItemsAtIndexPaths:items];
                }
            }
        } else {
            if (showTable) {
                [_tableView reloadData];
                _tableReloadPending = NO;
                _collectionReloadPending = YES;
            } else {
                [_collectionView.collectionViewLayout invalidateLayout];
                [_collectionView reloadData];
                _collectionReloadPending = NO;
                _tableReloadPending = YES;
            }
        }
        if (showTable) {
            [_tableView layoutIfNeeded];
        } else {
            [_collectionView layoutIfNeeded];
        }
        if (scrollToTop) {
            _tableView.contentOffset = CGPointMake(
                0, -_tableView.adjustedContentInset.top);
            _collectionView.contentOffset = CGPointMake(
                0, -_collectionView.adjustedContentInset.top);
        }
        if (restoreTable) {
            CGFloat maxY = MAX(
                -_tableView.adjustedContentInset.top,
                _tableView.contentSize.height -
                    CGRectGetHeight(_tableView.bounds) +
                    _tableView.adjustedContentInset.bottom);
            _tableView.contentOffset = CGPointMake(
                tableOffset.x, MIN(tableOffset.y, maxY));
        }
        if (restoreCollection) {
            CGFloat maxY = MAX(
                -_collectionView.adjustedContentInset.top,
                _collectionView.contentSize.height -
                    CGRectGetHeight(_collectionView.bounds) +
                    _collectionView.adjustedContentInset.bottom);
            _collectionView.contentOffset = CGPointMake(
                collectionOffset.x, MIN(collectionOffset.y, maxY));
        }
    }];
    // After reloadData + exact restore: if the refresh just
    // ended, the restored overscroll would strand the blank
    // gap (restore cancelled the snap-back); clamp it back
    // to the resting top, animated. Mid-refresh/provisional
    // applies return inside the helper, preserving the
    // spinner hold. Also covers content shorter than the
    // viewport, whose restore caps at the resting top but
    // keeps any captured overscroll below it.
    [self clampOverscrollIfSettled];
    _lastReloadedEntryKeysHash = entryKeysHash;
    _lastReloadedEntryContentKeysHash = entryContentKeysHash;
    _lastReloadedEntryCount = _entries.count;
    _lastReloadedShowsAddCell = _showsAddSourceCell;
    _lastReloadedKeysValid = YES;
    if (focusedInstallKey.length > 0) {
        // Visible surface only: laying out the hidden one
        // configures its cells (and its count may be pending
        // a switch reload); the focus target can only be in
        // the visible surface anyway.
        if (showTable) {
            [_tableView layoutIfNeeded];
        } else {
            [_collectionView layoutIfNeeded];
        }
        if (![self visibleInstallControlForEntryKey:focusedInstallKey] &&
            UIAccessibilityIsVoiceOverRunning()) {
            UIView *detailsTarget = [self visibleDetailsTargetForEntryKey:focusedInstallKey];
            UIView *target = detailsTarget ?:
                ([_sortLayoutControl.menuButton isDescendantOfView:self.view]
                    ? _sortLayoutControl.menuButton : nil);
            if (target) {
                UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, target);
            }
        }
    }
    LCLogDebug(@"BrowseTiming apply-computed: %.1fms "
        @"entries=%lu reload=%@ layout=%@",
        ([NSDate timeIntervalSinceReferenceDate] - applyStart) * 1000.0,
        (unsigned long)_entries.count, reloadMode,
        _layout == LCUpdaterBrowseLayoutGrid ? @"grid" : @"list");
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    LCUpdaterTabCapsuleScrollViewDidScroll(scrollView);
    // Cheap check only: this runs per scroll event, and
    // normalizing the query allocated a trimmed/lowercased
    // string every time. A whitespace-only query keeps the
    // row expanded, which is harmless.
    if (_search.isActive || _embeddedSearchBar.isFirstResponder ||
        _searchBar.text.length > 0) {
        [_topCollapser expandAnimated:YES];
        return;
    }
    [_topCollapser handleScrollView:scrollView];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDragging:scrollView
                             willDecelerate:decelerate
                                   velocity:[scrollView.panGestureRecognizer
                                       velocityInView:scrollView]];
    if (!decelerate) {
        [self flushPendingComputedFilter];
        LCUpdaterFlushBrowseCellTiming();
    }
}
- (void)flushPendingComputedFilter {
    if (!_pendingComputedFilter) { return; }
    if (_entries.count > 0 && self.isViewLoaded &&
        !LCUpdaterHostIsVisibleTop(self)) {
        // Covered: retry on a timer while in a window;
        // off-window waits for viewDidAppear's flush.
        if (self.view.window && !_pendingComputedScheduled) {
            _pendingComputedScheduled = YES;
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.45 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                LCUpdaterBrowseViewController *c = weakSelf;
                if (!c) { return; }
                c->_pendingComputedScheduled = NO;
                [c flushPendingComputedFilter];
            });
        }
        return;
    }
    BOOL scrollingNow = _tableView.isDragging ||
        _tableView.isDecelerating || _tableView.isTracking ||
        _collectionView.isDragging ||
        _collectionView.isDecelerating ||
        _collectionView.isTracking;
    if (scrollingNow) {
        if (!_pendingComputedScheduled) {
            _pendingComputedScheduled = YES;
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                LCUpdaterBrowseViewController *c = weakSelf;
                if (!c) { return; }
                c->_pendingComputedScheduled = NO;
                [c flushPendingComputedFilter];
            });
        }
        return;
    }
    NSDictionary *computed = _pendingComputedFilter;
    NSString *query = _pendingComputedQuery;
    NSString *focused = _pendingComputedFocusedKey;
    NSUInteger pendingGeneration = _pendingComputedGeneration;
    _pendingComputedFilter = nil;
    _pendingComputedQuery = nil;
    _pendingComputedFocusedKey = nil;
    if (pendingGeneration != _applyFilterGeneration) {
        LCLogWarn(@"Browse pending computed dropped stale "
                     @"gen=%lu current=%lu",
                     (unsigned long)pendingGeneration,
                     (unsigned long)_applyFilterGeneration);
        return;
    }
    [self applyComputedFilter:computed query:query
        focusedInstallKey:focused];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDecelerating:scrollView];
    [self flushPendingComputedFilter];
    LCUpdaterFlushBrowseCellTiming();
}
- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [self flushPendingComputedFilter];
}
- (void)updateContentVisibility {
    // Empty states always render in the table so the existing empty cell
    // (with its add-source / retry actions) covers every layout.
    BOOL showTable = _layout == LCUpdaterBrowseLayoutList || _entries.count == 0;
    _tableView.hidden = !showTable;
    _collectionView.hidden = showTable;
}

- (void)searchBar:(UISearchBar *)searchBar
    textDidChange:(NSString *)searchText {
    LCUpdaterSearchBarTextDidChange(searchBar, _embeddedSearchBar, ^{
        [self applySearchQueryChange];
    });
}
- (void)searchBarTextDidEndEditing:(UISearchBar *)searchBar {
    LCUpdaterSearchBarDidEndEditing(searchBar, _embeddedSearchBar);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)otherGestureRecognizer {
    (void)gestureRecognizer; (void)otherGestureRecognizer;
    return YES; // blank tap only resigns, never consumes
}
- (void)handleBlankTap:(UITapGestureRecognizer *)tap {
    LCUpdaterHandleSearchBlankTap(tap, _searchBar);
}
- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar {
    LCUpdaterSearchBarDidBeginEditing(searchBar, _embeddedSearchBar);
}
- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    LCUpdaterSearchBarCancelClicked(searchBar, _embeddedSearchBar,
        _search, &_searchGeneration, ^{
            [self applyFilter];
        });
}
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    LCUpdaterSearchBarSearchClicked(searchBar, _search);
}
- (void)didDismissSearchController:(UISearchController *)searchController {
    LCUpdaterSearchControllerDidDismiss(searchController, _search);
}
- (void)searchController:(UISearchController *)searchController
    didSelectSearchSuggestion:(UISearchSuggestionItem *)searchSuggestion
    API_AVAILABLE(ios(16.0)) {
    LCUpdaterSearchControllerDidSelectSuggestion(searchController,
        searchSuggestion, ^(UISearchController *controller) {
            [self updateSearchResultsForSearchController:controller];
        });
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self applySearchQueryChange];
}
- (void)applySearchQueryChange {
    // Search is a user action: scroll to top and pass the
    // computed scroll/covered gate instead of stashing the
    // result behind the fling it was typed during.
    __weak typeof(self) weakSelf = self;
    LCUpdaterDebouncedSearchApply(_searchBar.text, &_searchGeneration,
        ^BOOL(NSUInteger generation) {
            LCUpdaterBrowseViewController *controller = weakSelf;
            return controller &&
                controller->_searchGeneration == generation;
        }, ^{
            LCUpdaterBrowseViewController *controller = weakSelf;
            if (!controller) { return; }
            controller->_scrollToTopOnNextReload = YES;
            [controller applyFilter];
        });
}

- (void)openVersionsForApp:(LCSourceApp *)app {
    [self openVersionsForApp:app
                    tapStart:[NSDate timeIntervalSinceReferenceDate]
                    vmGateMs:0];
}
/// tapStart/vmGateMs come from the didSelect entry points
/// so the log splits the VM pending-gate from page
/// construction; the grid details handler (no VM gate of
/// its own) passes its tap time with vmGateMs 0 and is
/// gated here instead.
- (UIViewController *)versionsPageForApp:(LCSourceApp *)app {
    return [self versionsPageForApp:app
                           tapStart:[NSDate
                               timeIntervalSinceReferenceDate]
                           vmGateMs:0];
}
- (UIViewController *)versionsPageForApp:(LCSourceApp *)app
                                tapStart:(NSTimeInterval)detailTapStart
                                vmGateMs:(double)vmGateMs {
    // One combined resolve (the old match-then-installed
    // pair rescanned claims twice), and on large lists the
    // non-blocking variant: a grid details tap landing
    // after the state generation moved (cell configured
    // ready, index since invalidated) used to pay the
    // synchronous main-thread index Ensure here. Pending
    // is a no-op, exactly like a pending didSelect; the
    // ready notification reconfigures the cell.
    LCAppUpdateMatch *match = nil;
    LCInstalledApp *installed = nil;
    if (_snapshot.library.count >= 1500) {
        LCUpdaterMatchLookupState state =
            LCUpdaterMatchAndInstalledForSourceAppIfReady(
                _snapshot, app, &match, &installed);
        if (state == LCUpdaterMatchLookupStatePending) {
            LCLogDebug(@"DetailTiming browse-tap-to-push: "
                         @"pending vm-gate=%.1fms library=%lu",
                vmGateMs,
                (unsigned long)_snapshot.library.count);
            return nil;
        }
    } else {
        LCUpdaterMatchAndInstalledForSourceApp(
            _snapshot, app, &match, &installed);
    }
    NSTimeInterval constructStart =
        [NSDate timeIntervalSinceReferenceDate];
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                        installed:installed
                                                                                         versions:app.versions
                                                                                            match:match
                                                                                 bundleIdentifier:LCUpdaterEffectiveBundleForSourceApp(app, installed)
                                                                                          iconURL:app.iconURL];
    page.appDescription = app.appDescription;
    page.appSubtitle = app.subtitle;
    page.selectedSourceApp = app;
    page.sourceApps = [self mergedGroupForApp:app];
    page.sourceDisplayMap = _displayMap;
    double constructMs =
        ([NSDate timeIntervalSinceReferenceDate] -
         constructStart) * 1000.0;
    LCLogDebug(@"DetailTiming browse-tap-to-push: %.1fms "
                 @"vm-gate=%.1fms construct=%.1fms library=%lu",
        ([NSDate timeIntervalSinceReferenceDate] -
         detailTapStart) * 1000.0,
        vmGateMs, constructMs,
        (unsigned long)_snapshot.library.count);
    return page;
}
- (void)openVersionsForApp:(LCSourceApp *)app
                  tapStart:(NSTimeInterval)detailTapStart
                  vmGateMs:(double)vmGateMs {
    UIViewController *page = [self versionsPageForApp:app
                                             tapStart:detailTapStart
                                             vmGateMs:vmGateMs];
    if (page) {
        [self.navigationController pushViewController:page
                                             animated:YES];
    }
}

/// Retry watchdog, mirroring the manual-refresh one: the
/// single-source load is slot- and deadline-bound and its
/// full-refresh fallback is bounded too, but a lost
/// completion must never strand the Retry button in its
/// Retrying state forever. Re-arm while the service
/// reports a refresh in flight (the fallback build),
/// capped at 240 s; expiry clears the retry state and
/// bumps the generation so a late completion is ignored
/// (its publish broadcast, if any, already applied).
- (void)armRetryWatchdogGeneration:(NSUInteger)generation
                         startedAt:(NSDate *)startedAt
                             delay:(NSTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller ||
            controller->_retryGeneration != generation ||
            !controller->_retrying) { return; }
        NSTimeInterval elapsed =
            [[NSDate date] timeIntervalSinceDate:startedAt];
        if (elapsed < 240 &&
            ([LCUpdaterService sharedService].refreshInFlight ||
             [LCUpdaterService sharedService]
                 .singleSourceRefreshInFlight)) {
            [controller armRetryWatchdogGeneration:generation
                                         startedAt:startedAt
                                             delay:MIN(30.0, 240 - elapsed)];
            return;
        }
        controller->_retrying = NO;
        controller->_retrySourceKey = nil;
        controller->_retryGeneration++;
        [controller applyFilter];
    });
}

/// All-view partial failure: retry only the failed
/// sources, one at a time (each completion publishes a
/// fresh snapshot; re-read the failed set from it so a
/// source that recovered drops out). Bounded by the
/// failed count captured at entry.
- (void)retryFailedSources {
    NSMutableArray<LCSourceStatus *> *failed =
        [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        if (status.errorMessage.length) {
            [failed addObject:status];
        }
    }
    if (!failed.count) {
        return;
    }
    _retrying = YES;
    NSUInteger generation = ++_retryGeneration;
    [self applyFilter];
    [self armRetryWatchdogGeneration:generation
                           startedAt:[NSDate date]
                               delay:120];
    [self retryFailedSources:failed index:0
                  generation:generation];
}
- (void)retryFailedSources:(NSArray<LCSourceStatus *> *)failed
                     index:(NSUInteger)index
                generation:(NSUInteger)generation {
    if (_retryGeneration != generation || !_retrying) {
        return;
    }
    if (index >= failed.count) {
        BOOL anyFailed = NO;
        for (LCSourceStatus *status in _sources) {
            if (status.errorMessage.length) {
                anyFailed = YES;
                break;
            }
        }
        _retrying = NO;
        _retrySourceKey = nil;
        _retryGeneration++;
        [self applyFilter];
        LCUpdaterNotifyHaptic(!anyFailed);
        LCUpdaterShowToastOnController(self,
            !anyFailed ? LCLocalized(@"Refreshed")
               : LCUpdaterSourceWarningText(
                     _snapshot, _displayMap) ?:
                     LCLocalized(@"Refresh failed"),
            !anyFailed ? LCUpdaterToastStyleSuccess
               : LCUpdaterToastStyleWarning);
        return;
    }
    LCSourceStatus *status = failed[index];
    _retrySourceKey =
        [LCUpdaterSourceKeyForStatus(status) copy];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService]
        refreshSingleSourceWithStatus:status
        completion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller ||
            controller->_retryGeneration != generation) {
            return;
        }
        [[LCUpdaterUI sharedUI]
            updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        [controller retryFailedSources:failed
                                 index:index + 1
                            generation:generation];
    }];
}
- (void)retrySelectedSource {
    if (_retrying || !_snapshot) {
        return;
    }
    LCSourceStatus *selected = [self selectedSourceStatus];
    if (!selected) {
        [self retryFailedSources];
        return;
    }
    _retrying = YES;
    _retrySourceKey = [LCUpdaterSourceKeyForStatus(selected) copy];
    NSUInteger generation = ++_retryGeneration;
    [self applyFilter];
    // 120 s initial: slot wait (75 s deadline) + fetch +
    // possible full-refresh fallback legitimately exceeds
    // the old 90 s; generation guard keeps a late expiry
    // from clearing a newer retry.
    [self armRetryWatchdogGeneration:generation
                           startedAt:[NSDate date]
                               delay:120];
    NSString *sourceKey = [_retrySourceKey copy];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:selected
                                                        completion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller || controller->_retryGeneration != generation ||
            !controller->_retrying ||
            ![controller->_retrySourceKey isEqualToString:sourceKey]) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        LCSourceStatus *now = [controller selectedSourceStatus];
        BOOL ok = now && !now.errorMessage.length;
        LCUpdaterNotifyHaptic(ok);
        LCUpdaterShowToastOnController(controller,
            ok ? LCLocalized(@"Refreshed")
               : (now.errorMessage ?: LCLocalized(@"Refreshed")),
            ok ? LCUpdaterToastStyleSuccess
               : LCUpdaterToastStyleWarning);
        if (controller->_retryGeneration == generation) {
            controller->_retrying = NO;
            controller->_retrySourceKey = nil;
            controller->_retryGeneration++;
            [controller applyFilter];
        }
    }];
}

- (NSString *)retryControlTitleForSelectedSource:(LCSourceStatus *)selected {
    if (_retrying) {
        return LCLocalized(@"Retrying…");
    }
    LCUpdaterSourceDisplayIdentity *identity =
        selected ? LCUpdaterDisplayIdentityForSourceKey(
            _displayMap, LCUpdaterSourceKeyForStatus(selected), selected.name,
            selected.url, selected.isGitHub, selected.gitHubFullName) : nil;
    NSString *source = identity.spokenOrigin.length ? identity.spokenOrigin :
        (selected.name ?: LCLocalized(@"Source"));
    return LCLocalizedFormat(@"Retry loading %@", source);
}

#pragma mark UITableView

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _entries.count > 0 ? (NSInteger)_entries.count : 1;
}

// insetGrouped ignores sectionHeaderHeight for a headerless
// section and keeps its default top padding (~48pt gap under
// the summary row); the delegate height is authoritative.
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 12;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    // v3 unified section header (15/700 ink); untitled
    // sections keep nil so delegate heights stay tight.
    if (![self respondsToSelector:
            @selector(tableView:titleForHeaderInSection:)]) {
        return nil;
    }
    return LCUpdaterSectionHeaderView(
        [self tableView:tableView
            titleForHeaderInSection:section]);
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 12;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}

/// App rows are a fixed height (44pt icon + 10/10 padding,
/// two single-line labels): self-sizing measurement of every
/// row during a fast scroll was main-thread layout churn.
/// Height follows Dynamic Type via the scaled label fonts;
/// the empty-state row keeps automatic sizing.
- (CGFloat)browseRowHeight {
    NSString *category =
        self.traitCollection.preferredContentSizeCategory ?: @"";
    if (_cachedRowHeight > 0 &&
        [category isEqualToString:_cachedRowHeightCategory]) {
        return _cachedRowHeight;
    }
    CGFloat text = LCScaledFont(16, UIFontWeightSemibold).lineHeight +
        4 + LCScaledFont(12, UIFontWeightRegular).lineHeight;
    _cachedRowHeight = UIContentSizeCategoryIsAccessibilityCategory(UIApplication.sharedApplication.preferredContentSizeCategory) ? ceil(MAX(60, text + 16)) : 60;
    _cachedRowHeightCategory = [category copy];
    return _cachedRowHeight;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    return _entries.count > 0 ? [self browseRowHeight]
                              : UITableViewAutomaticDimension;
}
/// Configure one list cell from its VM (or the pending
/// placeholder). Shared by cellForRow and the match-ready
/// visible-cell reconfigure, so both render identically.
- (void)configureListCell:(LCUpdaterAppCell *)cell
              atIndexPath:(NSIndexPath *)indexPath {
    LCSourceApp *app = _entries[(NSUInteger)indexPath.row];
    BOOL pending = NO;
    LCUpdaterBrowseCellVM *vm =
        [self browseCellVMAtIndex:(NSUInteger)indexPath.row
                          pending:&pending];
    if (pending || !vm) {
        LCUpdaterConfigurePendingListCell(cell, app);
    } else {
        LCUpdaterApplyBrowseCellVM(cell, vm, self);
    }
    // Chevron only without an action pill; pill + chevron is
    // redundant chrome. Pending has no pill and no chevron
    // promise either: selection is a no-op until ready.
    cell.accessoryType = !pending && cell.actionButton.hidden
        ? UITableViewCellAccessoryDisclosureIndicator
        : UITableViewCellAccessoryNone;
}
- (void)configureGridCell:(LCUpdaterBrowseGridCell *)cell
              atIndexPath:(NSIndexPath *)indexPath {
    LCSourceApp *app = _entries[(NSUInteger)indexPath.item];
    BOOL pending = NO;
    LCUpdaterBrowseCellVM *vm =
        [self browseCellVMAtIndex:(NSUInteger)indexPath.item
                          pending:&pending];
    if (pending || !vm) {
        LCUpdaterConfigurePendingGridCell(cell, app);
        return;
    }
    LCUpdaterBrowseCellVMEnsureGrid(vm);
    [cell configureName:app.name
                   meta:vm.gridMeta
              metaColor:vm.gridMetaColorKind == 1
                  ? LCUpdaterTileOrangeColor()
                  : (vm.gridMetaColorKind == 2
                      ? LCUpdaterAccentColor() : nil)
            updateBadge:vm.gridUpdate
           currentBadge:vm.resolution.state ==
                             LCUpdaterTargetStateCurrent
                iconURL:app.iconURL
                   icon:vm.installed.icon];
    [cell setDetailsAccessibilityLabel:vm.gridAccessibilityLabel];
    __weak typeof(self) weakSelf = self;
    cell.detailsHandler = ^{
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (controller) {
            [controller openVersionsForApp:app];
        }
    };
}
/// Warm the lazy VM and icon loader for rows about to
/// appear, so cellForRow does neither synchronously.
- (void)prefetchEntriesAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths {
    // Cap the batch: fast flings hand us hundreds of rows;
    // resolving/icon-loading all of them starves scrolling.
    // Budget follows the surface density: a grid viewport
    // shows ~5x the cells of the list, so it prefetches
    // roughly two viewports' worth where the list takes
    // about one and a half.
    NSUInteger budget =
        _layout == LCUpdaterBrowseLayoutGrid ? 30 : 16;
    // Time budget too: VM builds are synchronous on main,
    // and 16-30 of them in one prefetch callback is itself
    // a scroll hitch on the 8000-app source. Rows past the
    // budget build lazily in cellForRow instead.
    NSTimeInterval prefetchStart =
        [NSDate timeIntervalSinceReferenceDate];
    for (NSIndexPath *indexPath in indexPaths) {
        if (budget == 0) { break; }
        budget--;
        if ([NSDate timeIntervalSinceReferenceDate] -
                prefetchStart > 0.004) {
            break;
        }
        NSInteger row = indexPath.row;
        if (row < 0 || row >= (NSInteger)_entries.count) {
            continue;
        }
        LCSourceApp *app = _entries[(NSUInteger)row];
        // Prebuild the lazy VM (match/installed/resolution/
        // strings; grid fields in grid layout) so the cell
        // only applies it. Pending builds nothing and
        // caches nothing; the background index build is
        // already scheduled by the IfReady lookup.
        BOOL pending = NO;
        LCUpdaterBrowseCellVM *vm =
            [self browseCellVMAtIndex:(NSUInteger)row
                              pending:&pending];
        if (vm && _layout == LCUpdaterBrowseLayoutGrid) {
            LCUpdaterBrowseCellVMEnsureGrid(vm);
        }
        // Installed icon wins in both cell types: a remote
        // prefetch for such an entry is never displayed.
        if (!vm.installed.hasIcon && app.iconURL &&
            ![[LCUpdaterIconLoader sharedLoader]
                cachedIconForURL:app.iconURL]) {
            [[LCUpdaterIconLoader sharedLoader]
                loadIconURL:app.iconURL completion:nil];
        }
    }
}
- (void)tableView:(UITableView *)tableView
    prefetchRowsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths {
    (void)tableView;
    [self prefetchEntriesAtIndexPaths:indexPaths];
}
- (void)collectionView:(UICollectionView *)collectionView
    prefetchItemsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths {
    (void)collectionView;
    [self prefetchEntriesAtIndexPaths:indexPaths];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_entries.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        empty.backgroundColor = LCUpdaterPaperColor();
        empty.actionHandler = nil;
        empty.actionButton.enabled = YES;
        empty.actionButton.accessibilityLabel = nil;
        __weak typeof(self) weakSelf = self;
        LCSourceStatus *selected = [self selectedSourceStatus];
        LCUpdaterSourceDisplayIdentity *identity = selected
            ? LCUpdaterDisplayIdentityForSourceKey(
                _displayMap, LCUpdaterSourceKeyForStatus(selected), selected.name,
                selected.url, selected.isGitHub, selected.gitHubFullName)
            : nil;
        // Disabled whenever any retry is in flight (the
        // handler refuses), not only this source's retry.
        BOOL retryInFlight = _retrying;
        switch (_browseState.state) {
            case LCUpdaterBrowsePresentationStateLoading: {
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"Loading sources") detail:nil actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateNoMatches: {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"No matching apps") detail:LCLocalized(@"Try another keyword or clear the search.") actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateNoSources: {
            // Scoped level-2: Add Source lives on
            // level 1 only, no action here.
            [empty configureSymbol:@"tray.full" title:LCLocalized(@"Sources are empty") detail:nil actionTitle:_scoped ? nil : LCLocalized(@"Add Source")];
            empty.actionButton.accessibilityLabel = _scoped ? nil : LCLocalized(@"Add Source");
            empty.actionHandler = _scoped ? nil : ^{
                LCUpdaterPresentAddSource(weakSelf);
            };
            // One-tap paths besides manual Add Source: load the
            // already-saved defaults list when the snapshot is empty
            // but defaults are not, otherwise batch-import a list
            // from the clipboard — plus the recommended sources
            // below, each showing Added once configured.
            NSUInteger savedCount =
                [[LCUpdaterService sharedService] jsonSourceURLs].count +
                [[LCUpdaterService sharedService] gitHubRepos].count;
            if (_scoped) {
                [empty setSecondaryActionTitle:nil handler:nil];
                [empty setRecommendedSourcesVisible:NO onSourcesChanged:nil];
            } else if (savedCount > 0) {
                [empty setSecondaryActionTitle:LCLocalized(@"Load Saved Sources")
                    handler:^{
                        LCUpdaterLightHaptic();
                        LCUpdaterRefreshAfterSourceChange();
                    }];
            } else {
                [empty setSecondaryActionTitle:LCLocalized(@"Import Sources")
                    handler:^{
                        LCUpdaterImportSourcesFromClipboard(weakSelf);
                    }];
            }
            if (!_scoped) {
                [empty setRecommendedSourcesVisible:YES onSourcesChanged:nil];
            }
            break;
            }
            case LCUpdaterBrowsePresentationStateSelectedSourceErrorEmpty: {
            [empty configureSymbol:@"exclamationmark.triangle"
                              title:LCLocalized(@"This source failed to load")
                             detail:LCLocalizedFormat(@"%@ · %@",
                                                      selected.errorMessage ?: @"",
                                                      identity.accessibleLabel ?: @"")
                        actionTitle:retryInFlight ? LCLocalized(@"Retrying…") : LCLocalized(@"Retry")];
            empty.actionButton.enabled = !retryInFlight;
            empty.actionButton.accessibilityLabel =
                [self retryControlTitleForSelectedSource:selected];
            empty.actionHandler = ^{
                LCUpdaterBrowseViewController *controller = weakSelf;
                if (controller) {
                    LCUpdaterLightHaptic();
                    [controller retrySelectedSource];
                }
            };
            // A tweak repo added as an app source (batch add,
            // clipboard, older version) lands here with the
            // no-.ipa error: offer the unified import route
            // instead of leaving Retry as the only action.
            if (selected.isGitHub && selected.hasTweakReleaseAssets &&
                selected.gitHubFullName.length) {
                NSString *repo = selected.gitHubFullName;
                [empty setSecondaryActionTitle:LCLocalized(@"Import as Tweak")
                    handler:^{
                        LCUpdaterBrowseViewController *controller = weakSelf;
                        if (controller) {
                            LCUpdaterLightHaptic();
                            LCUpdaterOpenTweakGitHubImport(
                                LCUpdaterPluginContainer(controller), repo);
                        }
                    }];
            }
            break;
            }
            case LCUpdaterBrowsePresentationStateEmptySelectedSource: {
            [empty configureSymbol:@"tray" title:LCLocalized(@"No apps in this source") detail:nil actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateEmptyAllSources: {
            [empty configureSymbol:@"tray.full" title:LCLocalized(@"No apps to browse") detail:LCLocalized(@"The sources did not return any apps. Check their status.") actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateContent:
            default:
            break;
        }
        return empty;
    }
    NSTimeInterval cellStart =
        [NSDate timeIntervalSinceReferenceDate];
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (indexPath.row >= (NSInteger)_entries.count) {
        // Stale-count dequeue: never leave the previous
        // app's handler/title/meta on a recycled cell
        // (prepareForReuse keeps label texts for the
        // configure same-value gates, so blank explicitly,
        // like the Installed grid stale path).
        cell.actionHandler = nil;
        cell.actionButton.hidden = YES;
        [cell applyIconURL:nil];
        [cell configureTitle:@""
                 versionFrom:nil
                   versionTo:nil
               emphasizeNew:NO
                  secondary:nil
                     source:nil
                actionTitle:nil
                actionStyle:LCPillStyleNeutral];
        [cell setBetaBadgeVisible:NO];
        [cell setActionAccessibilityLabel:nil];
        cell.accessibilityLabel = nil;
        cell.accessibilityHint = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    [self configureListCell:cell atIndexPath:indexPath];
    // Scroll-cost evidence for the 8000-app source: aggregate
    // cell-config time split by layout, logged per 200 cells
    // so a device log export shows avg/max without per-cell
    // log spam.
    LCUpdaterRecordBrowseCellTiming(
        ([NSDate timeIntervalSinceReferenceDate] - cellStart) * 1000.0,
        _entries.count, NO);
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSTimeInterval tapStart =
        [NSDate timeIntervalSinceReferenceDate];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_entries.count) {
        // Empty-state row (also the VoiceOver path, where
        // the blank-area tap gesture never fires).
        [_searchBar resignFirstResponder];
        return;
    }
    // Pending placeholder selection is a no-op (chosen
    // over a detail page in a pending state): the detail
    // page needs match/installed attribution the lookup
    // has not verified yet, and the ready notification
    // reconfigures the row within the build's duration.
    BOOL pending = NO;
    [self browseCellVMAtIndex:(NSUInteger)indexPath.row
                      pending:&pending];
    double vmGateMs = ([NSDate timeIntervalSinceReferenceDate] -
                       tapStart) * 1000.0;
    if (pending) {
        LCLogDebug(@"DetailTiming browse-tap-to-push: "
                     @"pending vm-gate=%.1fms library=%lu",
            vmGateMs, (unsigned long)_snapshot.library.count);
        // No-op tap: at least drop the search keyboard so
        // the tap is not swallowed with nothing changing.
        [_searchBar resignFirstResponder];
        return;
    }
    [self openVersionsForApp:_entries[indexPath.row]
                    tapStart:tapStart
                    vmGateMs:vmGateMs];
}

#pragma mark UICollectionView

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    // +1: prototype Add Source tail tile while browsing.
    return (NSInteger)_entries.count +
        (_showsAddSourceCell ? 1 : 0);
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.item == (NSInteger)_entries.count &&
        _showsAddSourceCell) {
        LCUpdaterBrowseGridCell *addCell =
            [collectionView dequeueReusableCellWithReuseIdentifier:@"grid"
                                                      forIndexPath:indexPath];
        [addCell configureAddSourceTileName:
                     LCLocalized(@"Add Source")
                                       meta:@"URL / GitHub"];
        __weak typeof(self) weakSelf = self;
        addCell.detailsHandler = ^{
            [weakSelf addSource];
        };
        return addCell;
    }
    if (indexPath.item >= (NSInteger)_entries.count) {
        // Stale-count dequeue: blank name/meta/icon/badges,
        // not just the handler (prepareForReuse keeps them
        // for the configure same-value gates).
        LCUpdaterBrowseGridCell *stale =
            [collectionView dequeueReusableCellWithReuseIdentifier:@"grid"
                                                      forIndexPath:indexPath];
        [stale configureName:@"" meta:nil metaColor:nil
                 updateBadge:NO currentBadge:NO
                     iconURL:nil icon:nil];
        [stale setDetailsAccessibilityLabel:@""];
        stale.detailsHandler = nil;
        return stale;
    }
    NSTimeInterval gridCellStart =
        [NSDate timeIntervalSinceReferenceDate];
    LCUpdaterBrowseGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"grid"
                                                                              forIndexPath:indexPath];
    [self configureGridCell:cell atIndexPath:indexPath];
    LCUpdaterRecordBrowseCellTiming(
        ([NSDate timeIntervalSinceReferenceDate] - gridCellStart) * 1000.0,
        _entries.count, YES);
    return cell;
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    NSTimeInterval tapStart =
        [NSDate timeIntervalSinceReferenceDate];
    [collectionView deselectItemAtIndexPath:indexPath animated:YES];
    if (indexPath.item == (NSInteger)_entries.count &&
        _showsAddSourceCell) {
        [self addSource];
        return;
    }
    if (indexPath.item >= (NSInteger)_entries.count) {
        [_searchBar resignFirstResponder];
        return;
    }
    // Pending placeholder: no-op, as in the list.
    BOOL pending = NO;
    [self browseCellVMAtIndex:(NSUInteger)indexPath.item
                      pending:&pending];
    double vmGateMs = ([NSDate timeIntervalSinceReferenceDate] -
                       tapStart) * 1000.0;
    if (pending) {
        LCLogDebug(@"DetailTiming browse-tap-to-push: "
                     @"pending vm-gate=%.1fms library=%lu",
            vmGateMs, (unsigned long)_snapshot.library.count);
        [_searchBar resignFirstResponder];
        return;
    }
    [self openVersionsForApp:_entries[indexPath.item]
                    tapStart:tapStart
                    vmGateMs:vmGateMs];
}


@end

#pragma mark - Discover level-1 (source list)

/// A1: All Apps first row, one row per enabled source,
/// Add Source last; global search pushes the All Apps
/// grid with the query. Rows reuse the old Sources
/// footer anatomy (tile 44 / name 16 / meta 12 /
/// chevron disc 36 / row 60).
@implementation LCUpdaterDiscoverViewController {
    LCUpdaterSnapshot *_snapshot;
    NSArray<LCSourceStatus *> *_sources;
    UIView *_pageHeader;
    UIView *_tableHeader;
    UISearchBar *_searchBar;
    NSString *_signature;
    BOOL _loadInFlight;
    NSDate *_lastLoadCompletion;
    BOOL _pushedSearch;
}
- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _sources = @[];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    LCUpdaterApplyPrototypeTableStyle(self.tableView);
    self.title = LCUpdaterIsNativeEmbedded(self)
        ? nil : LCLocalized(@"Browse");
    self.view.backgroundColor = LCUpdaterPaperColor();
    if (!LCUpdaterIsNativeEmbedded(self)) {
        self.navigationItem.leftBarButtonItem =
            LCSymbolBarItem(@"xmark", LCLocalized(@"Close"),
                            self, @selector(close));
        self.navigationItem.rightBarButtonItems = @[
            LCSymbolBarItem(@"arrow.clockwise",
                            LCLocalized(@"Refresh"), self,
                            @selector(manualRefresh)),
        ];
    }
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    _pageHeader = LCUpdaterPageHeaderView(
        nil, LCLocalized(@"Discover"),
        [self discoverMeta]);
    _pageHeader.translatesAutoresizingMaskIntoConstraints = NO;
    _searchBar = [[UISearchBar alloc] init];
    _searchBar.delegate = self;
    _searchBar.placeholder = LCLocalized(@"Search all apps");
    _searchBar.returnKeyType = UIReturnKeySearch;
    LCUpdaterStyleSearchBar(_searchBar);
    _searchBar.translatesAutoresizingMaskIntoConstraints = NO;
    UIButton *addButton = LCUpdaterMakeGroupedPlusButton(
        LCUpdaterBrowsePlusAccessibilityLabel());
    addButton.menu = [self plusMenu];
    addButton.showsMenuAsPrimaryAction = YES;
    UIStackView *searchRow = [[UIStackView alloc]
        initWithArrangedSubviews:@[_searchBar, addButton]];
    searchRow.axis = UILayoutConstraintAxisHorizontal;
    searchRow.alignment = UIStackViewAlignmentCenter;
    searchRow.spacing = 8;
    // Same search-row geometry as Updates/Browse/Tweaks
    // (LCUpdaterInstallAppListTopStack): UISearchBar
    // Minimal insets its field 8 inside the bar, so the
    // row margin is 8 for a visible field leading of 16
    // (pinning the row at 16 put the field at 24 on
    // device, Hui 2026-12-31). Row height pinned 40 +
    // clips: the bar's intrinsic ~50 otherwise wins in
    // the table-header fitting pass (field read 50).
    searchRow.directionalLayoutMargins =
        NSDirectionalEdgeInsetsMake(0, 8, 0, 16);
    searchRow.layoutMarginsRelativeArrangement = YES;
    searchRow.clipsToBounds = YES;
    searchRow.translatesAutoresizingMaskIntoConstraints = NO;
    [_searchBar setContentCompressionResistancePriority:
        UILayoutPriorityDefaultLow
        forAxis:UILayoutConstraintAxisHorizontal];
    [_searchBar setContentHuggingPriority:
        UILayoutPriorityDefaultLow
        forAxis:UILayoutConstraintAxisHorizontal];
    [searchRow.heightAnchor
        constraintEqualToConstant:40].active = YES;
    UIView *header = [[UIView alloc] init];
    [header addSubview:_pageHeader];
    [header addSubview:searchRow];
    [NSLayoutConstraint activateConstraints:@[
        [_pageHeader.leadingAnchor
            constraintEqualToAnchor:header.leadingAnchor],
        [_pageHeader.trailingAnchor
            constraintEqualToAnchor:header.trailingAnchor],
        [_pageHeader.topAnchor
            constraintEqualToAnchor:header.topAnchor],
        [searchRow.leadingAnchor
            constraintEqualToAnchor:header.leadingAnchor],
        [searchRow.trailingAnchor
            constraintEqualToAnchor:header.trailingAnchor],
        // Meta bottom inset 4 + 8 = prototype 12 above
        // the search row; 12 below it to the All Apps row
        // (section 0 header is CGFLOAT_MIN).
        [searchRow.topAnchor
            constraintEqualToAnchor:_pageHeader.bottomAnchor
                           constant:8],
        [searchRow.bottomAnchor
            constraintEqualToAnchor:header.bottomAnchor
                           constant:-12],
        [_searchBar.heightAnchor
            constraintEqualToConstant:40],
        [addButton.widthAnchor
            constraintEqualToConstant:kLCDensityLargeRound],
        [addButton.heightAnchor
            constraintEqualToConstant:kLCDensityLargeRound],
    ]];
    _tableHeader = header;
    LCSizeTableHeader(self.tableView, header);
    // Section spacing is owned by the header label's
    // 16 top inset alone (All -> Sources = 16). Zero
    // every additive system term: grouped default
    // footer / header top padding stacked ~32 under
    // the All row on device (blank ~48, Hui
    // 2026-12-31) despite heightForFooter returning
    // CGFLOAT_MIN -- it had no viewForFooter pair and
    // no estimated delegates, unlike Installed /
    // Settings which stay tight.
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.sectionHeaderHeight = 40;
    self.tableView.sectionFooterHeight = 0;
    self.tableView.estimatedSectionHeaderHeight = 40;
    self.tableView.estimatedSectionFooterHeight = 0;
    // System separators draw a line flush under the
    // search row (grouped section top) -- prototype
    // has none there; rows draw their own bottom
    // hairline in configureRowCell instead.
    self.tableView.separatorStyle =
        UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = kLCDensityLargeRow;
    self.tableView.estimatedRowHeight = kLCDensityLargeRow;
    // Clear the floating capsule (44) over the last row.
    self.tableView.contentInset =
        UIEdgeInsetsMake(0, 0, 64, 0);
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self
                            action:@selector(manualRefresh)
                  forControlEvents:UIControlEventValueChanged];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(snapshotArrived:)
               name:LCUpdaterSnapshotDidRefreshNotification
             object:nil];
    [self applySnapshot:
        [LCUpdaterService sharedService].latestSnapshot];
    [self ensureContentLoaded];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterSyncRootNavigationBar(self, YES, animated);
    if (!self.tableView.tableHeaderView && _tableHeader) {
        // Width was 0 at viewDidLoad; install now.
        LCSizeTableHeader(self.tableView, _tableHeader);
    }
    _pushedSearch = NO;
    if (_searchBar.text.length) {
        _searchBar.text = nil;
    }
    [self applySnapshot:
        [LCUpdaterService sharedService].latestSnapshot];
    [self ensureContentLoaded];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_searchBar resignFirstResponder];
    LCUpdaterSyncRootNavigationBar(self, NO, animated);
}
- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}
// Scroll-hide the floating capsule like the other root
// pages (Installed/Browse/Tweaks/Settings all forward
// here; this level-1 page never did, so the capsule
// stayed put on scroll -- Hui 2026-12-31).
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView == self.tableView) {
        LCUpdaterTabCapsuleScrollViewDidScroll(scrollView);
    }
}
- (NSString *)discoverMeta {
    return [@[LCLocalized(@"Browse by source"),
              LCLocalized(@"Add Source"),
              LCLocalized(@"Import IPA from File")]
        componentsJoinedByString:@" · "];
}
- (UIMenu *)plusMenu {
    __weak typeof(self) weakSelf = self;
    return [UIMenu menuWithTitle:@"" children:@[
        [UIAction actionWithTitle:LCLocalized(@"Add Source")
                            image:[UIImage systemImageNamed:
                                       @"folder.badge.plus"]
                       identifier:nil
                          handler:^(__unused UIAction *a) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                LCUpdaterPresentAddSource(weakSelf);
            });
        }],
        [UIAction actionWithTitle:
                      LCLocalized(@"Download IPA from URL")
                            image:[UIImage systemImageNamed:
                                       @"arrow.down"]
                       identifier:nil
                          handler:^(__unused UIAction *a) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                if (weakSelf) {
                    LCUpdaterPresentDirectIPADownloadPrompt(
                        weakSelf);
                }
            });
        }],
        [UIAction actionWithTitle:
                      LCLocalized(@"Import IPA from File")
                            image:[UIImage systemImageNamed:
                                       @"folder"]
                       identifier:nil
                          handler:^(__unused UIAction *a) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                if (weakSelf) {
                    LCUpdaterPresentLocalIPAImport(weakSelf);
                }
            });
        }],
    ]];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    NSMutableArray<LCSourceStatus *> *enabled =
        [NSMutableArray array];
    for (LCSourceStatus *status in
         [(snapshot.jsonStatuses ?: @[])
             arrayByAddingObjectsFromArray:
                 snapshot.gitHubStatuses ?: @[]]) {
        if (status.enabled) {
            [enabled addObject:status];
        }
    }
    _sources = [enabled sortedArrayUsingComparator:
        ^NSComparisonResult(LCSourceStatus *a,
                            LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    NSUInteger apps = 0;
    NSMutableString *signature = [NSMutableString string];
    for (LCSourceStatus *status in _sources) {
        NSUInteger count = status.apps.count ?: status.appCount;
        apps += count;
        [signature appendFormat:@"%@|%@|%lu|%d|%d|%@\n",
            LCUpdaterSourceKeyForStatus(status),
            status.name ?: @"", (unsigned long)count,
            status.usedCache,
            status.errorMessage.length > 0,
            [self metaForStatus:status]];
    }
    NSString *kicker = _sources.count
        ? [NSString stringWithFormat:@"%@ · %@",
              LCLocalizedFormat(@"%lu apps",
                                (unsigned long)apps),
              LCLocalizedFormat(@"%lu sources",
                                (unsigned long)_sources.count)]
        : nil;
    LCUpdaterUpdatePageHeader(_pageHeader, kicker,
        LCLocalized(@"Discover"), [self discoverMeta]);
    if ([signature isEqualToString:_signature]) {
        return;
    }
    _signature = [signature copy];
    [self.tableView reloadData];
}
- (NSString *)metaForStatus:(LCSourceStatus *)status {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (status.usedCache) {
        [parts addObject:LCLocalized(@"Using Cache")];
    } else if (status.errorMessage.length) {
        [parts addObject:LCLocalized(@"Failed to Load")];
    }
    [parts addObject:LCLocalizedFormat(@"%lu apps",
        (unsigned long)(status.apps.count ?: status.appCount))];
    NSString *ago = LCUpdaterBrowseShortAgo(status.lastSuccessAt);
    if (ago.length) {
        [parts addObject:ago];
    }
    return [parts componentsJoinedByString:@" · "];
}
- (NSUInteger)allAppsCount {
    NSUInteger apps = 0;
    for (LCSourceStatus *status in _sources) {
        apps += status.apps.count ?: status.appCount;
    }
    return apps;
}
- (void)ensureContentLoaded {
    if (_loadInFlight) { return; }
    NSUInteger savedCount =
        [[LCUpdaterService sharedService] jsonSourceURLs].count +
        [[LCUpdaterService sharedService] gitHubRepos].count;
    NSUInteger statusCount = _snapshot
        ? _snapshot.jsonStatuses.count +
              _snapshot.gitHubStatuses.count
        : 0;
    if (_snapshot && statusCount >= savedCount) {
        return;
    }
    if (_lastLoadCompletion &&
        [[NSDate date] timeIntervalSinceDate:
            _lastLoadCompletion] < 60) {
        return;
    }
    _loadInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService]
        loadCachedSnapshotWithCompletion:
            ^(LCUpdaterSnapshot *cached) {
        if (cached && (cached.jsonStatuses.count +
                       cached.gitHubStatuses.count) > 0) {
            [weakSelf applySnapshot:cached];
        }
        [[LCUpdaterService sharedService]
            refreshAllIfNeededWithCompletion:
                ^(LCUpdaterSnapshot *snapshot) {
            LCUpdaterDiscoverViewController *controller =
                weakSelf;
            if (controller) {
                controller->_loadInFlight = NO;
                controller->_lastLoadCompletion = [NSDate date];
            }
            [controller applySnapshot:snapshot];
        }];
    }];
}
- (void)manageTapped {
    LCUpdaterLightHaptic();
    LCUpdaterOpenSourceManagement(
        LCUpdaterPluginContainer(self));
}
- (void)manualRefresh {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService]
        refreshAllSettledWithCompletion:
            ^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterDiscoverViewController *controller = weakSelf;
        [controller.refreshControl endRefreshing];
        [[LCUpdaterUI sharedUI]
            updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        LCUpdaterShowRefreshResultToast(controller, snapshot);
    }];
}
#pragma mark Discover table
- (NSInteger)numberOfSectionsInTableView:
    (UITableView *)tableView {
    return 2;
}
- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    // Section 0: All Apps. Section 1: sources + Add.
    return section == 0 ? 1 : (NSInteger)_sources.count + 1;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return nil;
    }
    UIView *header = [[UIView alloc] init];
    header.backgroundColor = LCUpdaterPaperColor();
    UILabel *label = [[UILabel alloc] init];
    label.text = LCLocalized(@"Sources");
    label.font = [UIFont systemFontOfSize:16
                                   weight:UIFontWeightBold];
    label.textColor = LCUpdaterInkColor();
    label.accessibilityTraits = UIAccessibilityTraitHeader;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    UIButton *manage =
        [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeCustom];
    [manage setTitle:LCLocalized(@"Manage")
            forState:UIControlStateNormal];
    [manage setTitleColor:LCUpdaterSecondaryTextColor()
                 forState:UIControlStateNormal];
    manage.titleLabel.font =
        [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    [manage addTarget:self
               action:@selector(manageTapped)
     forControlEvents:UIControlEventTouchUpInside];
    manage.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:label];
    [header addSubview:manage];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor
            constraintEqualToAnchor:header.leadingAnchor
                           constant:16],
        [label.topAnchor
            constraintEqualToAnchor:header.topAnchor
                           constant:16],
        [label.bottomAnchor
            constraintEqualToAnchor:header.bottomAnchor
                           constant:-4],
        [manage.trailingAnchor
            constraintEqualToAnchor:header.trailingAnchor
                           constant:-16],
        [manage.centerYAnchor
            constraintEqualToAnchor:label.centerYAnchor],
    ]];
    return header;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    // Sources header 40 = 16 above + 16pt label + 4
    // below (prototype .sec margin 16/4).
    return section == 0 ? CGFLOAT_MIN : 40;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section {
    return CGFLOAT_MIN;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView
    estimatedHeightForHeaderInSection:(NSInteger)section {
    return [self tableView:tableView
        heightForHeaderInSection:section];
}
- (CGFloat)tableView:(UITableView *)tableView
    estimatedHeightForFooterInSection:(NSInteger)section {
    return CGFLOAT_MIN;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    // Explicit 60 (All Apps + source rows): rowHeight
    // alone read 62 on device; delegate height is
    // authoritative over estimated/automatic drift.
    return kLCDensityLargeRow;
}
- (void)configureRowCell:(UITableViewCell *)cell
                    name:(NSString *)name
                    meta:(NSString *)meta
                 iconURL:(NSURL *)iconURL
                  symbol:(NSString *)symbol
                 initial:(NSString *)initial
                  accent:(BOOL)accent
                   error:(BOOL)error {
    cell.backgroundColor = LCUpdaterPaperColor();
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    for (UIView *subview in [cell.contentView.subviews copy]) {
        [subview removeFromSuperview];
    }
    UIImageView *icon = LCMakeAppIconView();
    icon.layer.cornerRadius = 12;
    icon.backgroundColor = accent
        ? LCUpdaterAccentFillColor()
        : LCUpdaterTileBlueColor();
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *glyph = [[UILabel alloc] init];
    glyph.textAlignment = NSTextAlignmentCenter;
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    if (symbol.length) {
        UIImageView *symbolView = [[UIImageView alloc]
            initWithImage:[UIImage systemImageNamed:symbol
                withConfiguration:[UIImageSymbolConfiguration
                    configurationWithPointSize:17
                                        weight:
                        UIImageSymbolWeightSemibold]]];
        symbolView.tintColor = accent
            ? LCUpdaterAccentColor() : [UIColor whiteColor];
        symbolView.contentMode = UIViewContentModeCenter;
        symbolView.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:icon];
        [cell.contentView addSubview:symbolView];
        [NSLayoutConstraint activateConstraints:@[
            [symbolView.centerXAnchor
                constraintEqualToAnchor:icon.centerXAnchor],
            [symbolView.centerYAnchor
                constraintEqualToAnchor:icon.centerYAnchor],
        ]];
    } else {
        glyph.text = initial;
        glyph.font = [UIFont systemFontOfSize:17
                                       weight:UIFontWeightHeavy];
        glyph.textColor = accent
            ? LCUpdaterAccentColor() : [UIColor whiteColor];
        [cell.contentView addSubview:icon];
        [cell.contentView addSubview:glyph];
        [NSLayoutConstraint activateConstraints:@[
            [glyph.centerXAnchor
                constraintEqualToAnchor:icon.centerXAnchor],
            [glyph.centerYAnchor
                constraintEqualToAnchor:icon.centerYAnchor],
        ]];
    }
    if (iconURL) {
        __weak UIImageView *weakIcon = icon;
        __weak UIView *weakGlyph = glyph;
        [[LCUpdaterIconLoader sharedLoader]
            loadIconURL:iconURL
             completion:^(UIImage *image) {
            if (weakIcon && image) {
                weakGlyph.hidden = YES;
                LCApplyIcon(weakIcon, image);
            }
        }];
    }
    UILabel *nameLabel = [[UILabel alloc] init];
    nameLabel.text = name;
    nameLabel.font = LCScaledFont(kLCDensityLargeName,
                                  UIFontWeightSemibold);
    nameLabel.textColor = LCUpdaterInkColor();
    nameLabel.numberOfLines = 1;
    nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *metaLabel = [[UILabel alloc] init];
    metaLabel.text = meta;
    metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
    metaLabel.textColor = error
        ? LCUpdaterTileOrangeColor()
        : LCUpdaterSecondaryTextColor();
    metaLabel.numberOfLines = 1;
    metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *text = [[UIStackView alloc]
        initWithArrangedSubviews:@[nameLabel, metaLabel]];
    text.axis = UILayoutConstraintAxisVertical;
    text.alignment = UIStackViewAlignmentLeading;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    text.userInteractionEnabled = NO;
    UIView *chevronDisc = [[UIView alloc] init];
    chevronDisc.backgroundColor = LCUpdaterNeutralFillColor();
    chevronDisc.layer.cornerRadius = kLCDensityLargeRound / 2;
    chevronDisc.layer.cornerCurve = kCACornerCurveContinuous;
    chevronDisc.translatesAutoresizingMaskIntoConstraints = NO;
    chevronDisc.userInteractionEnabled = NO;
    UIImageView *chevron = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:@"chevron.right"
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithPointSize:13
                                    weight:
                    UIImageSymbolWeightSemibold]]];
    chevron.tintColor = LCUpdaterSecondaryTextColor();
    chevron.contentMode = UIViewContentModeCenter;
    chevron.translatesAutoresizingMaskIntoConstraints = NO;
    [chevronDisc addSubview:chevron];
    [cell.contentView addSubview:text];
    [cell.contentView addSubview:chevronDisc];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor
            constraintEqualToAnchor:cell.contentView.leadingAnchor
                           constant:16],
        [icon.centerYAnchor
            constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [icon.widthAnchor
            constraintEqualToConstant:kLCDensityLargeIcon],
        [icon.heightAnchor
            constraintEqualToConstant:kLCDensityLargeIcon],
        [text.leadingAnchor
            constraintEqualToAnchor:icon.trailingAnchor
                           constant:12],
        [text.centerYAnchor
            constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [text.trailingAnchor
            constraintLessThanOrEqualToAnchor:
                chevronDisc.leadingAnchor constant:-8],
        [chevronDisc.trailingAnchor
            constraintEqualToAnchor:cell.contentView.trailingAnchor
                           constant:-16],
        [chevronDisc.centerYAnchor
            constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [chevronDisc.widthAnchor
            constraintEqualToConstant:kLCDensityLargeRound],
        [chevronDisc.heightAnchor
            constraintEqualToConstant:kLCDensityLargeRound],
        [chevron.centerXAnchor
            constraintEqualToAnchor:chevronDisc.centerXAnchor],
        [chevron.centerYAnchor
            constraintEqualToAnchor:chevronDisc.centerYAnchor],
    ]];
    // Prototype .row border-bottom (system separators
    // are off on this table, see viewDidLoad).
    UIView *hairline = [[UIView alloc] init];
    hairline.backgroundColor = LCUpdaterSeparatorColor();
    hairline.translatesAutoresizingMaskIntoConstraints = NO;
    hairline.userInteractionEnabled = NO;
    [cell.contentView addSubview:hairline];
    [NSLayoutConstraint activateConstraints:@[
        [hairline.leadingAnchor
            constraintEqualToAnchor:cell.contentView.leadingAnchor
                           constant:16],
        [hairline.trailingAnchor
            constraintEqualToAnchor:cell.contentView.trailingAnchor
                           constant:-16],
        [hairline.bottomAnchor
            constraintEqualToAnchor:cell.contentView.bottomAnchor],
        [hairline.heightAnchor
            constraintEqualToConstant:
                1.0 / UIScreen.mainScreen.scale],
    ]];
    cell.accessibilityLabel =
        [NSString stringWithFormat:@"%@, %@", name, meta ?: @""];
    cell.accessibilityTraits = UIAccessibilityTraitButton;
}
- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView
        dequeueReusableCellWithIdentifier:@"discoverRow"];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleDefault
          reuseIdentifier:@"discoverRow"];
    }
    if (indexPath.section == 0) {
        [self configureRowCell:cell
                          name:LCLocalized(@"All Apps")
                          meta:[NSString stringWithFormat:
                              @"%@ · %@",
                              LCLocalizedFormat(@"%lu apps",
                                  (unsigned long)
                                      [self allAppsCount]),
                              LCLocalized(@"all sources")]
                       iconURL:nil
                        symbol:@"square.grid.2x2"
                       initial:nil
                        accent:YES
                         error:NO];
        return cell;
    }
    if (indexPath.row >= (NSInteger)_sources.count) {
        [self configureRowCell:cell
                          name:LCLocalized(@"Add Source")
                          meta:LCLocalized(@"URL / GitHub")
                       iconURL:nil
                        symbol:@"plus"
                       initial:nil
                        accent:YES
                         error:NO];
        return cell;
    }
    LCSourceStatus *status = _sources[(NSUInteger)indexPath.row];
    NSString *name = status.name.length
        ? status.name : LCLocalized(@"Source");
    NSString *initial = @"?";
    if (name.length) {
        NSRange first =
            [name rangeOfComposedCharacterSequenceAtIndex:0];
        initial = [[name substringWithRange:first] uppercaseString];
    }
    [self configureRowCell:cell
                      name:name
                      meta:[self metaForStatus:status]
                   iconURL:status.iconURL
                    symbol:nil
                   initial:initial
                    accent:status.isGitHub
                     error:status.errorMessage.length > 0 ||
                           status.usedCache];
    return cell;
}
- (void)pushBrowseScopedKey:(NSString *)key
                       name:(NSString *)name
                      query:(NSString *)query {
    LCUpdaterBrowseViewController *page =
        [[LCUpdaterBrowseViewController alloc] init];
    page.scoped = YES;
    page.scopedSourceKey = key;
    page.scopedSourceName = name;
    page.initialSearchQuery = query;
    [self.navigationController pushViewController:page
                                         animated:YES];
}
- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCUpdaterLightHaptic();
    if (indexPath.section == 0) {
        [self pushBrowseScopedKey:nil name:nil query:nil];
        return;
    }
    if (indexPath.row >= (NSInteger)_sources.count) {
        LCUpdaterPresentAddSource(self);
        return;
    }
    LCSourceStatus *status = _sources[(NSUInteger)indexPath.row];
    NSString *key = LCUpdaterSourceKeyForStatus(status);
    // Single-app source: straight to detail, no empty
    // level-2 grid in between (Hui 2026-12-31).
    if (status.apps.count == 1) {
        LCUpdaterBrowseViewController *scope =
            [[LCUpdaterBrowseViewController alloc] init];
        scope.scoped = YES;
        scope.scopedSourceKey = key;
        scope.scopedSourceName = status.name;
        (void)scope.view;
        UIViewController *page =
            [scope versionsPageForApp:status.apps.firstObject];
        if (page) {
            [self.navigationController
                pushViewController:page animated:YES];
            return;
        }
        // Match index pending: fall through to the grid,
        // whose cells resolve when the index lands.
    }
    [self pushBrowseScopedKey:key name:status.name query:nil];
}
- (BOOL)tableView:(UITableView *)tableView
    shouldShowMenuForRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 1 &&
        indexPath.row < (NSInteger)_sources.count;
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:
        (NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    if (indexPath.section != 1 ||
        indexPath.row >= (NSInteger)_sources.count) {
        return nil;
    }
    LCSourceStatus *status = _sources[(NSUInteger)indexPath.row];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration
        configurationWithIdentifier:nil
                    previewProvider:nil
                     actionProvider:
        ^UIMenu *(__unused NSArray<UIMenuElement *> *suggested) {
        return [UIMenu menuWithTitle:@"" children:@[
            [UIAction actionWithTitle:LCLocalized(@"Manage")
                                image:[UIImage systemImageNamed:
                                           @"gearshape"]
                           identifier:nil
                              handler:
                ^(__unused UIAction *a) {
                LCUpdaterOpenSourceManagement(
                    LCUpdaterPluginContainer(weakSelf));
            }],
            [UIAction actionWithTitle:
                          LCLocalized(@"Source Details")
                                image:[UIImage systemImageNamed:
                                           @"info.circle"]
                           identifier:nil
                              handler:
                ^(__unused UIAction *a) {
                LCUpdaterOpenSourceDetail(
                    LCUpdaterPluginContainer(weakSelf), status);
            }],
        ]];
    }];
}
#pragma mark Discover global search
- (void)searchBar:(UISearchBar *)searchBar
    textDidChange:(NSString *)searchText {
    NSString *query = [searchText
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!query.length || _pushedSearch) {
        return;
    }
    // First character hands off to the All Apps grid,
    // which keeps the query + keyboard (global search
    // straight to apps, prototype A1).
    _pushedSearch = YES;
    [self pushBrowseScopedKey:nil name:nil query:searchText];
}
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}
@end

#pragma mark - Link GitHub repo

@implementation LCUpdaterBindViewController {
    LCGitHubRepo *_repo;
    NSArray<LCInstalledApp *> *_installed;
}
- (instancetype)initWithRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _repo = repo;
        _installed = [installed copy] ?: @[];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.title = LCLocalized(@"Link App");
    self.tableView.backgroundColor = LCUpdaterPaperColor();
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    LCUpdaterInstallSecondaryPageHeader(self);
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : (NSInteger)_installed.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? LCLocalized(@"Current Link") : LCLocalized(@"Installed Apps");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    return [self tableView:tableView
        titleForHeaderInSection:section].length ? 40 : CGFLOAT_MIN;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    return LCUpdaterSectionHeaderView(
        [self tableView:tableView
            titleForHeaderInSection:section]);
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section {
    return CGFLOAT_MIN;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"b"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"b"];
        cell.detailTextLabel.numberOfLines = 2;
    }
    cell.backgroundColor = LCUpdaterPaperColor();
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = LCScaledFont(12, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = LCUpdaterSecondaryTextColor();
    if (indexPath.section == 0) {
        cell.textLabel.text = _repo.bundleIdentifier.length ? _repo.bundleIdentifier : LCLocalized(@"Not Linked");
        cell.detailTextLabel.text = LCLocalized(@"Tap to unlink");
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.textColor = _repo.bundleIdentifier.length ? LCUpdaterInkColor() : LCUpdaterSecondaryTextColor();
        return cell;
    }
    LCInstalledApp *app = _installed[indexPath.row];
    cell.textLabel.text = app.displayName;
    cell.detailTextLabel.text = app.secondaryLabel;
    cell.textLabel.textColor = LCUpdaterInkColor();
    BOOL selected = _repo.bundleIdentifier.length && [app.bundleIdentifier caseInsensitiveCompare:_repo.bundleIdentifier] == NSOrderedSame;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        _repo.bundleIdentifier = nil;
    } else {
        _repo.bundleIdentifier = _installed[indexPath.row].bundleIdentifier;
        _repo.displayName = _installed[indexPath.row].displayName;
    }
    [[LCUpdaterService sharedService] saveGitHubRepo:_repo];
    [tableView reloadData];
}
@end

#pragma mark - Add source

/// Detect every source in free text: JSON-array/object text goes
/// through the batch parser; otherwise one entry per line (JSON
/// source URL, GitHub repo URL incl. /releases, owner/repo, a
/// scheme-less JSON URL, or a local JSON file path). Invalid
/// non-blank lines count as invalid, never silently dropped.
static LCUpdaterSourceListParseResult *
LCUpdaterDetectSourcesInText(NSString *text) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed hasPrefix:@"["] || [trimmed hasPrefix:@"{"]) {
        return LCUpdaterParseSourceListText(text);
    }
    LCUpdaterSourceListParseResult *result =
        [[LCUpdaterSourceListParseResult alloc] init];
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    NSUInteger invalid = 0;
    for (NSString *rawLine in [text componentsSeparatedByCharactersInSet:
             [NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length == 0 || [line hasPrefix:@"#"]) {
            continue;
        }
        NSDictionary *entry = LCUpdaterSourceEntryFromString(line);
        if (!entry) {
            NSString *owner = nil;
            NSString *repo = nil;
            if ([LCGitHubRepo parseInput:line owner:&owner repo:&repo]) {
                entry = LCUpdaterSourceEntryFromString(
                    [NSString stringWithFormat:@"%@/%@", owner, repo]);
            }
        }
        if (!entry && [line hasPrefix:@"/"]) {
            NSString *fileURL = [NSURL fileURLWithPath:line].absoluteString;
            if (fileURL.length) {
                entry = @{
                    LCUpdaterSourceEntryKindKey: LCUpdaterSourceEntryKindJSON,
                    LCUpdaterSourceEntryValueKey: fileURL,
                    LCUpdaterSourceEntryKeyKey:
                        [@"raw:" stringByAppendingString:fileURL],
                };
            }
        }
        if (!entry && ![line containsString:@"://"] &&
            [line containsString:@"."] && [line containsString:@"/"]) {
            entry = LCUpdaterSourceEntryFromString(
                [@"https://" stringByAppendingString:line]);
        }
        if (entry) {
            [entries addObject:entry];
        } else {
            invalid++;
        }
    }
    result.entries = entries;
    result.invalidCount = invalid;
    return result;
}

/// Add Source sheet: title + description, Manual/Pasteboard
/// segmented input, multiline text (one source per line), live
/// detection preview (count + list, duplicates against existing
/// sources and within the text), Add enabled only when at least
/// one new valid source is detected, and the recommended sources
/// below (tap / Add All, Added once configured; adding one stays
/// in the sheet and refreshes the preview dedupe). The sheet
/// scrolls so the recommended list fits the medium detent and the
/// keyboard. Encrypted JSON sources decode with the built-in keystream.
/// This sheet is also the unified GitHub import entry (Issue
/// #30): a single GitHub repo is asset-detected on Add and
/// routed to app source / tweak import / choice, so tweak repos
/// no longer need the Tweaks menu to be found.
@implementation LCUpdaterAddSourceViewController {
    UIScrollView *_scrollView;
    UISegmentedControl *_segmented;
    UITextView *_textView;
    UILabel *_placeholder;
    UITextView *_previewView;
    UILabel *_errorLabel;
    LCUpdaterRecommendedSourcesView *_recommendedView;
    UIBarButtonItem *_addItem;
    NSString *_manualText;
    /// Pasteboard-segment text as edited, plus the raw
    /// clipboard it was seeded from: switching away and
    /// back restores the edits while the clipboard is
    /// unchanged, and re-seeds only on a new clipboard.
    NSString *_pasteboardText;
    NSString *_pasteboardSourceText;
    NSArray<NSDictionary *> *_newEntries;
    /// Single entered repo that is already configured: Add stays
    /// enabled so re-entering a mis-added tweak repo offers
    /// Import as Tweak instead of a disabled-button dead end.
    NSString *_duplicateGitHubRepo;
    BOOL _checkingRepo; // unified-import detection in flight
    // Bumped when a check starts and when the sheet is
    // dismissed mid-check, so a completion landing after
    // cancel + re-present of the same controller cannot
    // add/show a route card for the cancelled check.
    NSUInteger _checkingGeneration;
    // Preview debounce/background-classify generations:
    // installed != current means the shown preview (and
    // _newEntries) lags the text; confirm flushes sync.
    NSUInteger _previewGeneration;
    NSUInteger _previewInstalledGeneration;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.title = LCLocalized(@"Add Source");
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:LCLocalized(@"Cancel") style:UIBarButtonItemStylePlain
                             target:self action:@selector(cancel)];
    _addItem = [[UIBarButtonItem alloc]
        initWithTitle:LCLocalized(@"Add")
                style:UIBarButtonItemStyleDone
               target:self action:@selector(confirm)];
    _addItem.enabled = NO;
    self.navigationItem.rightBarButtonItem = _addItem;
    _addItem.tintColor = LCUpdaterAccentColor();
    self.navigationItem.leftBarButtonItem.tintColor =
        LCUpdaterInkColor();


    _segmented = [[UISegmentedControl alloc] initWithItems:@[
        LCLocalized(@"Manual"), LCLocalized(@"Pasteboard")]];
    _segmented.selectedSegmentIndex = 0;
    [_segmented addTarget:self action:@selector(segmentChanged)
         forControlEvents:UIControlEventValueChanged];

    _textView = [[UITextView alloc] init];
    LCUpdaterHideScrollEdgeEffects(_textView);
    _textView.font = LCScaledFont(16, UIFontWeightRegular);
    _textView.adjustsFontForContentSizeCategory = YES;
    _textView.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _textView.autocorrectionType = UITextAutocorrectionTypeNo;
    _textView.keyboardType = UIKeyboardTypeURL;
    _textView.backgroundColor = LCUpdaterSurfaceColor();
    _textView.layer.cornerRadius = 16;
    _textView.layer.cornerCurve = kCACornerCurveContinuous;
    _textView.textContainerInset = UIEdgeInsetsMake(10, 8, 10, 8);
    _textView.delegate = self;
    _textView.accessibilityLabel = LCLocalized(@"JSON source or GitHub repository");
    _placeholder = [[UILabel alloc] init];
    _placeholder.text = LCLocalized(@"One source per line: https://example.com/apps.json or owner/repo");
    _placeholder.font = _textView.font;
    _placeholder.textColor = LCUpdaterSecondaryTextColor();
    _placeholder.numberOfLines = 0;
    _placeholder.translatesAutoresizingMaskIntoConstraints = NO;
    [_textView addSubview:_placeholder];
    [NSLayoutConstraint activateConstraints:@[
        [_placeholder.leadingAnchor constraintEqualToAnchor:_textView.frameLayoutGuide.leadingAnchor constant:13],
        [_placeholder.topAnchor constraintEqualToAnchor:_textView.frameLayoutGuide.topAnchor constant:10],
        [_placeholder.trailingAnchor constraintLessThanOrEqualToAnchor:_textView.frameLayoutGuide.trailingAnchor constant:-13],
    ]];

    _previewView = [[UITextView alloc] init];
    LCUpdaterHideScrollEdgeEffects(_previewView);
    _previewView.font = LCScaledFont(12, UIFontWeightRegular);
    _previewView.textColor = LCUpdaterSecondaryTextColor();
    _previewView.adjustsFontForContentSizeCategory = YES;
    _previewView.editable = NO;
    _previewView.backgroundColor = [UIColor clearColor];
    _previewView.textContainerInset = UIEdgeInsetsZero;
    _previewView.textContainer.lineFragmentPadding = 0;
    _errorLabel = [[UILabel alloc] init];
    _errorLabel.font = LCScaledFont(12, UIFontWeightRegular);
    _errorLabel.textColor = LCUpdaterDangerColor();
    _errorLabel.numberOfLines = 0;
    _errorLabel.adjustsFontForContentSizeCategory = YES;
    _errorLabel.hidden = YES;

    _recommendedView = [[LCUpdaterRecommendedSourcesView alloc] init];
    __weak typeof(self) weakSelf = self;
    _recommendedView.onSourcesChanged = ^{
        // A recommended source just landed in the defaults, so a
        // manual entry for the same URL is now a duplicate.
        [weakSelf updatePreview];
    };

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _segmented, _textView, _previewView,
        _errorLabel, _recommendedView]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    // Scrolling keeps every section reachable at the medium detent
    // and with the keyboard up, instead of compressing the text /
    // preview views (which clipped the segmented control before).
    _scrollView = [[UIScrollView alloc] init];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.alwaysBounceVertical = YES;
    _scrollView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:_scrollView];
    [_scrollView addSubview:stack];
    for (UIView *fixed in @[_segmented, _errorLabel]) {
        [fixed setContentHuggingPriority:UILayoutPriorityRequired
                                 forAxis:UILayoutConstraintAxisVertical];
        [fixed setContentCompressionResistancePriority:UILayoutPriorityRequired
                                              forAxis:UILayoutConstraintAxisVertical];
    }
    for (UIView *flexible in @[_textView, _previewView]) {
        [flexible setContentHuggingPriority:UILayoutPriorityDefaultLow
                                    forAxis:UILayoutConstraintAxisVertical];
        [flexible setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                 forAxis:UILayoutConstraintAxisVertical];
    }
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    UILayoutGuide *content = _scrollView.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
        [_scrollView.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
        [stack.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor constant:-32],
        [_segmented.heightAnchor constraintGreaterThanOrEqualToConstant:36],
        [_textView.heightAnchor constraintGreaterThanOrEqualToConstant:56],
        [_textView.heightAnchor constraintLessThanOrEqualToConstant:120],
        [_previewView.heightAnchor constraintGreaterThanOrEqualToConstant:20],
        [_previewView.heightAnchor constraintLessThanOrEqualToConstant:88],
    ]];
    // Preferred heights inside the scroll view (the old fill
    // distribution no longer stretches them to the sheet height);
    // both stay within their previous min/max ranges.
    NSLayoutConstraint *textHeight =
        [_textView.heightAnchor constraintEqualToConstant:72];
    textHeight.priority = UILayoutPriorityDefaultHigh;
    textHeight.active = YES;
    NSLayoutConstraint *previewHeight =
        [_previewView.heightAnchor constraintEqualToConstant:40];
    previewHeight.priority = UILayoutPriorityDefaultHigh;
    previewHeight.active = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(keyboardWillChangeFrame:)
            name:UIKeyboardWillChangeFrameNotification object:nil];
    [self updatePreview];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    [_recommendedView refreshState];
    // Re-presented after a dismissal dropped a late
    // preview install: catch the preview up to the text.
    if (_previewInstalledGeneration != _previewGeneration) {
        [self updatePreview];
    }
}
/// Keep the whole stack scrollable above the keyboard instead of
/// letting it cover the preview / recommended sections.
- (void)keyboardWillChangeFrame:(NSNotification *)note {
    CGRect keyboardFrame =
        [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect scrollFrame = [_scrollView convertRect:_scrollView.bounds
                                           toView:nil];
    CGFloat overlap = MAX(0.0,
        CGRectGetMaxY(scrollFrame) - CGRectGetMinY(keyboardFrame));
    UIEdgeInsets insets = _scrollView.contentInset;
    insets.bottom = overlap;
    _scrollView.contentInset = insets;
    _scrollView.verticalScrollIndicatorInsets = insets;
}
- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)segmentChanged {
    _errorLabel.hidden = YES;
    if (_segmented.selectedSegmentIndex == 1) {
        _manualText = _textView.text;
        NSString *clipboard = [UIPasteboard generalPasteboard].string;
        if (_pasteboardText &&
            [clipboard ?: @"" isEqualToString:
                _pasteboardSourceText ?: @""]) {
            // Same clipboard as last time: restore the
            // user's edits instead of overwriting them
            // with the raw pasteboard again.
            _textView.text = _pasteboardText;
        } else {
            _pasteboardSourceText = [clipboard copy];
            _pasteboardText = clipboard ?: @"";
            _textView.text = clipboard ?: @"";
        }
        if (![_textView.text stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]].length) {
            _errorLabel.text = LCLocalized(@"Clipboard is empty or has no text.");
            _errorLabel.hidden = NO;
        }
        [_textView resignFirstResponder];
    } else {
        _pasteboardText = _textView.text;
        _textView.text = _manualText ?: @"";
        [_textView becomeFirstResponder];
    }
    [self updatePreview];
}
- (void)textViewDidChange:(UITextView *)textView {
    if (_segmented.selectedSegmentIndex == 0) {
        _manualText = textView.text;
    } else {
        _pasteboardText = textView.text;
    }
    _errorLabel.hidden = YES;
    _placeholder.hidden = textView.text.length > 0;
    // Debounce per-keystroke preview: detect+classify over
    // a large paste ran on the main thread for every key.
    NSUInteger generation = ++_previewGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.15 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
        LCUpdaterAddSourceViewController *controller = weakSelf;
        if (controller &&
            controller->_previewGeneration == generation) {
            [controller runPreviewGeneration:generation];
        }
    });
}
/// Immediate preview for non-typing callers (segment
/// switch, recommended add, checking end): cancels any
/// pending debounce, classify still runs off-main.
- (void)updatePreview {
    [self runPreviewGeneration:++_previewGeneration];
}
- (NSSet<NSString *> *)previewExistingKeys {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableArray<NSString *> *configuredURLs = [NSMutableArray array];
    for (NSURL *url in [service jsonSourceURLs]) {
        if (url.absoluteString.length) {
            [configuredURLs addObject:url.absoluteString];
        }
    }
    NSMutableSet<NSString *> *existingKeys =
        [LCUpdaterExistingJSONSourceKeys(configuredURLs) mutableCopy];
    for (LCGitHubRepo *repo in [service gitHubRepos]) {
        NSString *key = LCUpdaterSourceEntryKey(
            LCUpdaterSourceEntryKindGitHub, repo.fullName);
        if (key.length) {
            [existingKeys addObject:key];
        }
    }
    return existingKeys;
}
- (void)runPreviewGeneration:(NSUInteger)generation {
    _placeholder.hidden = _textView.text.length > 0;
    NSString *text = _textView.text ?: @"";
    // Configured-source keys snapshot on main (service
    // lock reads); detect+classify are pure and run
    // off-main. Empty text installs synchronously so
    // first paint / clearing never lags a frame.
    NSSet<NSString *> *existingKeys = [self previewExistingKeys];
    if (text.length == 0) {
        [self installPreviewParsed:LCUpdaterDetectSourcesInText(text)
                        classified:LCUpdaterClassifySourceEntries(
                            @[], existingKeys)
                        generation:generation];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(
        QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterSourceListParseResult *parsed =
            LCUpdaterDetectSourcesInText(text);
        LCUpdaterSourceListClassification *classified =
            LCUpdaterClassifySourceEntries(parsed.entries,
                                           existingKeys);
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterAddSourceViewController *controller =
                weakSelf;
            if (!controller ||
                controller->_previewGeneration != generation) {
                return; // superseded by a newer edit/call
            }
            [controller installPreviewParsed:parsed
                                  classified:classified
                                  generation:generation];
        });
    });
}
- (void)installPreviewParsed:(LCUpdaterSourceListParseResult *)parsed
                  classified:(LCUpdaterSourceListClassification *)classified
                  generation:(NSUInteger)generation {
    _previewInstalledGeneration = generation;
    _newEntries = classified.addedEntries;
    _duplicateGitHubRepo = nil;
    if (parsed.entries.count == 1 && _newEntries.count == 0 &&
        classified.duplicateCount == 1) {
        NSDictionary *only = parsed.entries.firstObject;
        if ([only[LCUpdaterSourceEntryKindKey]
                isEqualToString:LCUpdaterSourceEntryKindGitHub]) {
            _duplicateGitHubRepo = only[LCUpdaterSourceEntryValueKey];
        }
    }
    _addItem.enabled = _newEntries.count > 0 ||
        _duplicateGitHubRepo.length > 0;
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:
        LCLocalizedFormat(@"%lu detected · %lu new · %lu duplicate · %lu invalid",
            (unsigned long)parsed.entries.count,
            (unsigned long)classified.addedEntries.count,
            (unsigned long)classified.duplicateCount,
            (unsigned long)parsed.invalidCount)];
    if (parsed.truncatedCount) {
        [lines addObject:LCLocalizedFormat(
            @"Skipped over limit: %lu",
            (unsigned long)parsed.truncatedCount)];
    }
    NSUInteger shown = MIN(_newEntries.count, (NSUInteger)20);
    for (NSUInteger i = 0; i < shown; i++) {
        NSDictionary *entry = _newEntries[i];
        BOOL github = [entry[LCUpdaterSourceEntryKindKey]
            isEqualToString:LCUpdaterSourceEntryKindGitHub];
        [lines addObject:[NSString stringWithFormat:@"%@ · %@",
            github ? @"GitHub" : @"JSON",
            entry[LCUpdaterSourceEntryValueKey]]];
    }
    if (_newEntries.count > shown) {
        [lines addObject:LCLocalizedFormat(@"More: %lu…",
            (unsigned long)(_newEntries.count - shown))];
    }
    _previewView.text = [lines componentsJoinedByString:@"\n"];
    _previewView.accessibilityLabel = _previewView.text;
}
/// Unified GitHub import (Issue #30): a single new GitHub repo
/// is detected before adding — .ipa adds as an app source as
/// before, tweak-only / both / neither offer the route card
/// instead of landing as a no-.ipa error the user has to decode.
/// Batch adds (several entries, or JSON mixed in) keep the
/// previous behaviour with no detection requests; a tweak repo
/// added that way offers Import as Tweak on its source detail
/// page after the refresh. Detection failure also adds
/// normally: the refresh guidance is the fallback, never a
/// blocked import.
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (self.isBeingDismissed ||
        self.navigationController.isBeingDismissed ||
        self.isMovingFromParentViewController) {
        // Cancel/swipe during repo detection: never leave
        // the sheet permanently in checking state if this
        // controller is retained/re-presented, and retire
        // the in-flight check's generation so its late
        // completion is dropped even after re-presentation.
        if (_checkingRepo) {
            _checkingGeneration++;
            [self setCheckingRepo:NO];
        }
        // Drop any in-flight preview install for the
        // dismissed sheet (viewWillAppear re-runs it).
        _previewGeneration++;
    }
}
- (void)confirm {
    if (_checkingRepo) {
        return;
    }
    if (_previewInstalledGeneration != _previewGeneration) {
        // Preview lags the text (debounce/background
        // classify still in flight): classify synchronously
        // once so Add acts on what is actually typed, never
        // on the previous preview's entries.
        NSUInteger generation = ++_previewGeneration;
        NSString *text = _textView.text ?: @"";
        LCUpdaterSourceListParseResult *parsed =
            LCUpdaterDetectSourcesInText(text);
        [self installPreviewParsed:parsed
                        classified:LCUpdaterClassifySourceEntries(
                            parsed.entries,
                            [self previewExistingKeys])
                        generation:generation];
    }
    if (_newEntries.count == 0) {
        if (_duplicateGitHubRepo.length) {
            [self checkDuplicateRepoForTweakImport:_duplicateGitHubRepo];
        }
        return;
    }
    NSDictionary *only = _newEntries.count == 1 ? _newEntries.firstObject : nil;
    if (only && [only[LCUpdaterSourceEntryKindKey]
                     isEqualToString:LCUpdaterSourceEntryKindGitHub]) {
        [self checkRepoForUnifiedImport:only];
        return;
    }
    [self addEntries:_newEntries];
}
- (void)setCheckingRepo:(BOOL)checking {
    _checkingRepo = checking;
    _segmented.enabled = !checking;
    _textView.editable = !checking;
    _recommendedView.userInteractionEnabled = !checking;
    if (checking) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        spinner.accessibilityLabel = LCLocalized(@"Checking repository…");
        [spinner startAnimating];
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithCustomView:spinner];
    } else {
        self.navigationItem.rightBarButtonItem = _addItem;
        [self updatePreview];
    }
}
- (void)checkRepoForUnifiedImport:(NSDictionary *)entry {
    NSString *repo = entry[LCUpdaterSourceEntryValueKey];
    NSUInteger generation = ++_checkingGeneration;
    [self setCheckingRepo:YES];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] checkGitHubRepoAssets:repo
        completion:^(LCUpdaterRepoAssetOptions assets, NSError *error) {
        LCUpdaterAddSourceViewController *controller = weakSelf;
        if (!controller ||
            generation != controller->_checkingGeneration) {
            return; // cancelled (and possibly re-presented)
        }
        [controller setCheckingRepo:NO];
        if (!controller.view.window ||
            controller.isBeingDismissed ||
            controller.navigationController.isBeingDismissed) {
            // Sheet cancelled while checking: nothing was added,
            // and presenting a route card on a dismissed sheet
            // would lose it (or resurrect the sheet).
            return;
        }
        if (error) {
            [controller addEntries:@[entry]];
            return;
        }
        switch (LCUpdaterRepoImportRouteForAssets(assets)) {
            case LCUpdaterRepoImportRouteAppSource:
                [controller addEntries:@[entry]];
                break;
            case LCUpdaterRepoImportRouteTweak:
            case LCUpdaterRepoImportRouteChoice:
            case LCUpdaterRepoImportRouteGuidance:
                [controller showRepoRouteCardForEntry:entry assets:assets];
                break;
        }
    }];
}
/// Re-entering an already-configured repo: a mis-added tweak
/// repo must not dead-end on "already added". Detect assets;
/// tweak assets offer Import as Tweak, and a detection failure
/// still offers it (the import flow re-detects and guides) —
/// never a blocked path.
- (void)checkDuplicateRepoForTweakImport:(NSString *)repo {
    NSUInteger generation = ++_checkingGeneration;
    [self setCheckingRepo:YES];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] checkGitHubRepoAssets:repo
        completion:^(LCUpdaterRepoAssetOptions assets, NSError *error) {
        LCUpdaterAddSourceViewController *controller = weakSelf;
        if (!controller ||
            generation != controller->_checkingGeneration) {
            return; // cancelled (and possibly re-presented)
        }
        [controller setCheckingRepo:NO];
        if (!controller.view.window ||
            controller.isBeingDismissed ||
            controller.navigationController.isBeingDismissed) {
            return;
        }
        BOOL hasTweak = error != nil ||
            (assets & LCUpdaterRepoAssetTweak) != 0;
        NSString *message = hasTweak
            ? LCLocalizedFormat(
                @"%@ has already been added as an app source. Import it as a tweak instead?", repo)
            : LCLocalizedFormat(
                @"%@ has already been added as an app source.", repo);
        UIAlertController *card = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Already Added")
                             message:message
                      preferredStyle:UIAlertControllerStyleAlert];
        if (hasTweak) {
            [card addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Import as Tweak")
                          style:UIAlertActionStyleDefault
                        handler:^(__unused UIAlertAction *action) {
                LCUpdaterAddSourceViewController *host = weakSelf;
                id<LCUpdaterPageContainer> tabs = host.hostTabs;
                [host dismissViewControllerAnimated:YES completion:^{
                    LCUpdaterOpenTweakGitHubImport(tabs, repo);
                }];
            }]];
        }
        [card addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"OK")
                      style:UIAlertActionStyleCancel
                    handler:nil]];
        LCUpdaterPresentFromHost(controller, card);
    }];
}
/// Route card for a repo that is not (only) an app source.
/// Import as Tweak is the primary action when tweak assets
/// exist; adding as an app source anyway stays available so a
/// repo expected to publish .ipa later can still be pre-added.
- (void)showRepoRouteCardForEntry:(NSDictionary *)entry
                           assets:(LCUpdaterRepoAssetOptions)assets {
    NSString *repo = entry[LCUpdaterSourceEntryValueKey];
    BOOL hasIPA = (assets & LCUpdaterRepoAssetIPA) != 0;
    BOOL hasTweak = (assets & LCUpdaterRepoAssetTweak) != 0;
    NSString *message = nil;
    if (hasIPA && hasTweak) {
        message = LCLocalizedFormat(
            @"%@ has both .ipa and tweak (.dylib/.deb) files in its releases. Add it as an app source, or import the tweak?", repo);
    } else if (hasTweak) {
        message = LCLocalizedFormat(
            @"%@ has tweak (.dylib/.deb) files but no .ipa in its recent releases. Import it as a tweak?", repo);
    } else {
        message = LCLocalizedFormat(
            @"%@ has no .ipa, .dylib, or .deb files in its recent releases, so there is nothing to import yet.", repo);
    }
    UIAlertController *card = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Import from GitHub Repo")
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    if (hasTweak) {
        [card addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Import as Tweak")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            LCUpdaterAddSourceViewController *controller = weakSelf;
            id<LCUpdaterPageContainer> tabs = controller.hostTabs;
            [controller dismissViewControllerAnimated:YES completion:^{
                LCUpdaterOpenTweakGitHubImport(tabs, repo);
            }];
        }]];
    }
    [card addAction:[UIAlertAction
        actionWithTitle:hasTweak || hasIPA
            ? LCLocalized(@"Add as App Source")
            : LCLocalized(@"Add as App Source Anyway")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        [weakSelf addEntries:@[entry]];
    }]];
    [card addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                             style:UIAlertActionStyleCancel
                                           handler:nil]];
    LCUpdaterPresentFromHost(self, card);
}
- (void)addEntries:(NSArray<NSDictionary *> *)entries {
    // One batch add: the per-entry loop canonicalized and
    // persisted the whole list per entry on the main
    // thread (O(N^2) at the 500-entry parse cap).
    NSDictionary<NSString *, NSNumber *> *result =
        [[LCUpdaterService sharedService]
            addSourceEntries:entries];
    NSUInteger added = result[@"added"].unsignedIntegerValue;
    NSArray<NSString *> *failures =
        LCUpdaterBatchAddFailureLines(result);
    NSUInteger failed = result[@"duplicates"].unsignedIntegerValue +
        result[@"invalid"].unsignedIntegerValue +
        result[@"truncated"].unsignedIntegerValue;
    if (added > 0 && failed == 0) {
        LCUpdaterNotifyHaptic(YES);
        id<LCUpdaterPageContainer> tabs = self.hostTabs;
        UIView *toastHost = self.presentingViewController.view
            ?: self.view;
        [self dismissViewControllerAnimated:YES completion:^{
            LCUpdaterShowToastWithAction(
                toastHost, LCLocalized(@"Source added"),
                LCUpdaterToastStyleSuccess,
                LCLocalized(@"Open"), ^{
                    LCUpdaterOpenSourceManagement(tabs);
                }, nil);
            LCUpdaterRefreshAfterSourceChange();
        }];
        return;
    }
    // Partial (or total) failure: keep the sheet up with the
    // added/failed counts and the failed entries, instead of
    // dismissing as if everything landed. Sources that did
    // land refresh now; the preview re-dedupes against them.
    if (added > 0) {
        LCUpdaterRefreshAfterSourceChange();
    }
    _errorLabel.text = failures.count
        ? LCLocalizedFormat(@"Added %lu, failed %lu:\n%@",
              (unsigned long)added, (unsigned long)failed,
              [failures componentsJoinedByString:@"\n"])
        : LCLocalized(@"Unable to Add");
    _errorLabel.hidden = NO;
    LCUpdaterNotifyHaptic(NO);
    [self updatePreview];
}
@end

void LCUpdaterPresentAddSource(UIViewController *host) {
    if (!host) {
        return;
    }
    // Next runloop: let the tap / menu dismissal finish
    // before building and presenting the sheet.
    __weak UIViewController *weakHost = host;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *host = weakHost;
        if (!host) { return; }
    LCUpdaterAddSourceViewController *page =
        [[LCUpdaterAddSourceViewController alloc] init];
    page.hostTabs = LCUpdaterPluginContainer(host);
    UINavigationController *nav =
        [[UINavigationController alloc] initWithRootViewController:page];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.view.backgroundColor = LCUpdaterPaperColor();
    nav.view.opaque = YES;
    UISheetPresentationController *sheet = nav.sheetPresentationController;
    // Medium first: large-first left a big empty area
    // under the form (Hui 2026-12-28); large stays
    // reachable by dragging for the recommended list.
    sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent,
                      UISheetPresentationControllerDetent.largeDetent];
    sheet.prefersGrabberVisible = YES;
    sheet.preferredCornerRadius = 26;
    LCUpdaterPresentFromHost(host, nav);
    });
}

#pragma mark - Source list clipboard import / export

static void LCUpdaterShowSourceListAlert(UIViewController *host,
                                         NSString *title,
                                         NSString *message,
                                         BOOL success) {
    if (!host) {
        return;
    }
    LCUpdaterNotifyHaptic(success);
    // Success / pure notifications toast; failures keep the
    // card with their detail no matter how short (a short
    // "added: 0, failed: 1 ..." toast expired before it
    // could be read or copied). Empty-clipboard / nothing-
    // to-copy arrive as success=NO too, so they modal as
    // well — acceptable: they need no action either way.
    if (!success) {
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:title message:message
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
            style:UIAlertActionStyleDefault handler:nil]];
        LCUpdaterPresentResult(host, alert);
        return;
    }
    NSString *text = message.length
        ? [NSString stringWithFormat:@"%@: %@", title,
            [message stringByReplacingOccurrencesOfString:@"\n"
                                               withString:@" "]]
        : title;
    LCUpdaterShowToastOnController(host, text,
        success ? LCUpdaterToastStyleSuccess
                : LCUpdaterToastStyleWarning);
}

/// Export is clipboard-only: a JSON array of the JSON source URLs
/// followed by owner/repo strings, copied as configured.
void LCUpdaterCopySourceListToClipboard(UIViewController *host) {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    for (NSURL *url in [service jsonSourceURLs]) {
        if (url.absoluteString.length) {
            [urls addObject:url.absoluteString];
        }
    }
    NSMutableArray<NSString *> *repos = [NSMutableArray array];
    for (LCGitHubRepo *repo in [service gitHubRepos]) {
        [repos addObject:repo.fullName];
    }
    NSUInteger total = urls.count + repos.count;
    if (total == 0) {
        LCUpdaterShowSourceListAlert(host, LCLocalized(@"Copy Sources"),
            LCLocalized(@"No sources to copy."), NO);
        return;
    }
    [UIPasteboard generalPasteboard].string =
        LCUpdaterSourceListExportText(urls, repos);
    LCUpdaterShowSourceListAlert(host, LCLocalized(@"Copied"),
        [NSString stringWithFormat:@"%@\n%@",
            LCLocalizedFormat(@"Sources copied: %lu", (unsigned long)total),
            LCLocalized(@"Source URLs are copied as configured.")],
        YES);
}

/// Import is clipboard-only: parse (JSON array/objects or plain
/// lines), validate http/https / owner-repo, dedupe against existing
/// sources and within the import, preview counts, confirm, then add.
void LCUpdaterImportSourcesFromClipboard(UIViewController *host) {
    if (!host) {
        return;
    }
    NSString *text = [UIPasteboard generalPasteboard].string;
    if (![text stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].length) {
        LCUpdaterShowSourceListAlert(host,
            LCLocalized(@"Import Sources"),
            LCLocalized(@"Clipboard is empty or has no text."), NO);
        return;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableArray<NSString *> *configuredURLs = [NSMutableArray array];
    for (NSURL *url in [service jsonSourceURLs]) {
        if (url.absoluteString.length) {
            [configuredURLs addObject:url.absoluteString];
        }
    }
    NSMutableSet<NSString *> *existingKeys =
        [LCUpdaterExistingJSONSourceKeys(configuredURLs) mutableCopy];
    for (LCGitHubRepo *repo in [service gitHubRepos]) {
        NSString *key = LCUpdaterSourceEntryKey(
            LCUpdaterSourceEntryKindGitHub, repo.fullName);
        if (key.length) {
            [existingKeys addObject:key];
        }
    }
    LCUpdaterSourceListParseResult *parsed =
        LCUpdaterParseSourceListText(text);
    LCUpdaterSourceListClassification *classified =
        LCUpdaterClassifySourceEntries(parsed.entries, existingKeys);
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObjects:
        LCLocalizedFormat(@"New sources: %lu",
            (unsigned long)classified.addedEntries.count),
        LCLocalizedFormat(@"Duplicate sources: %lu",
            (unsigned long)classified.duplicateCount),
        LCLocalizedFormat(@"Invalid entries: %lu",
            (unsigned long)parsed.invalidCount),
        nil];
    if (parsed.truncatedCount) {
        [lines addObject:LCLocalizedFormat(
            @"Skipped over limit: %lu",
            (unsigned long)parsed.truncatedCount)];
    }
    NSUInteger previewCount = MIN(classified.addedEntries.count, (NSUInteger)5);
    for (NSUInteger i = 0; i < previewCount; i++) {
        [lines addObject:classified.addedEntries[i]
            [LCUpdaterSourceEntryValueKey]];
    }
    if (classified.addedEntries.count > previewCount) {
        [lines addObject:LCLocalizedFormat(@"More: %lu…",
            (unsigned long)(classified.addedEntries.count - previewCount))];
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Import Sources from Clipboard?")
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    __weak UIViewController *weakHost = host;
    NSArray *addedEntries = classified.addedEntries;
    UIAlertAction *confirm = [UIAlertAction
        actionWithTitle:LCLocalized(@"Add")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        UIViewController *controller = weakHost;
        // One batch add (see addEntries:): per-entry adds
        // persisted the whole list per entry on main.
        NSDictionary<NSString *, NSNumber *> *result =
            [[LCUpdaterService sharedService]
                addSourceEntries:addedEntries];
        NSUInteger added =
            result[@"added"].unsignedIntegerValue;
        NSArray<NSString *> *failures =
            LCUpdaterBatchAddFailureLines(result);
        NSUInteger failed =
            result[@"duplicates"].unsignedIntegerValue +
            result[@"invalid"].unsignedIntegerValue +
            result[@"truncated"].unsignedIntegerValue;
        if (added > 0) {
            LCUpdaterRefreshAfterSourceChange();
        }
        LCUpdaterShowSourceListAlert(controller,
            LCLocalized(@"Import Sources"),
            failures.count
                ? LCLocalizedFormat(
                      @"Sources added: %lu, failed: %lu\n%@",
                      (unsigned long)added,
                      (unsigned long)failed,
                      [failures componentsJoinedByString:@"\n"])
                : LCLocalizedFormat(@"Sources added: %lu",
                      (unsigned long)added),
            added > 0 && failed == 0);
    }];
    confirm.enabled = classified.addedEntries.count > 0;
    [alert addAction:confirm];
    alert.preferredAction = confirm.enabled ? confirm : nil;
    LCUpdaterPresentFromHost(host, alert);
}

// Cell-config aggregate split by layout (index 0 = list,
// 1 = grid): the two cell types have different config
// costs, and a blended average hid which one regressed.
// Flushes every 200 cells of either kind and on scroll
// end, so a short scroll still leaves a BrowseTiming
// line in an exported log (the old 120-cell list-only
// threshold produced none).
static NSUInteger LCUpdaterCellTimingCount[2];
static double LCUpdaterCellTimingTotalMs[2];
static double LCUpdaterCellTimingMaxMs[2];
static NSUInteger LCUpdaterCellTimingEntries[2];
static void LCUpdaterFlushBrowseCellTiming(void) {
    for (NSUInteger layout = 0; layout < 2; layout++) {
        if (!LCUpdaterCellTimingCount[layout]) { continue; }
        LCLogDebug(@"BrowseTiming cell-config layout=%@: "
            @"n=%lu avg=%.2fms max=%.2fms entries=%lu",
            layout ? @"grid" : @"list",
            (unsigned long)LCUpdaterCellTimingCount[layout],
            LCUpdaterCellTimingTotalMs[layout] /
                LCUpdaterCellTimingCount[layout],
            LCUpdaterCellTimingMaxMs[layout],
            (unsigned long)LCUpdaterCellTimingEntries[layout]);
        LCUpdaterCellTimingCount[layout] = 0;
        LCUpdaterCellTimingTotalMs[layout] = 0;
        LCUpdaterCellTimingMaxMs[layout] = 0;
    }
}
static void LCUpdaterRecordBrowseCellTiming(double ms,
                                            NSUInteger entries,
                                            BOOL isGrid) {
    NSUInteger layout = isGrid ? 1 : 0;
    LCUpdaterCellTimingCount[layout]++;
    LCUpdaterCellTimingTotalMs[layout] += ms;
    LCUpdaterCellTimingMaxMs[layout] =
        MAX(LCUpdaterCellTimingMaxMs[layout], ms);
    LCUpdaterCellTimingEntries[layout] = entries;
    if (LCUpdaterCellTimingCount[layout] >= 200) {
        LCUpdaterFlushBrowseCellTiming();
    }
}


