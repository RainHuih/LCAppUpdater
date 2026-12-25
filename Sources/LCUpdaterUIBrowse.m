// LCAppUpdater — Browse tab UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - Browse tab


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

static void LCUpdaterConfigureSourceAppCellWithSourceLabel(
    LCUpdaterAppCell *cell, LCSourceApp *app, LCUpdaterSnapshot *snapshot,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
    UIViewController *controller, BOOL showSourceName,
    LCUpdaterTargetResolution *cachedResolution,
    NSString * _Nullable sourceLabelOverride);
void LCUpdaterConfigureSourceAppCell(LCUpdaterAppCell *cell,
                                            LCSourceApp *app,
                                            LCUpdaterSnapshot *snapshot,
                                            NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
                                            UIViewController *controller,
                                            BOOL showSourceName,
                                            LCUpdaterTargetResolution *cachedResolution) {
    LCUpdaterConfigureSourceAppCellWithSourceLabel(cell, app, snapshot,
        displayMap, controller, showSourceName, cachedResolution, nil);
}
static void LCUpdaterConfigureSourceAppCellWithSourceLabel(
                                            LCUpdaterAppCell *cell,
                                            LCSourceApp *app,
                                            LCUpdaterSnapshot *snapshot,
                                            NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
                                            UIViewController *controller,
                                            BOOL showSourceName,
                                            LCUpdaterTargetResolution *cachedResolution,
                                            NSString * _Nullable sourceLabelOverride) {
    LCUpdaterTargetResolution *resolution = cachedResolution ?:
        LCUpdaterResolutionForSourceApp(app, snapshot);
    LCAppUpdateMatch *match = LCUpdaterMatchForSourceApp(snapshot, app);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForSourceApp(snapshot, app);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(app, displayMap);
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *versionTo = LCUpdaterResolutionVersionString(
        resolution, app.latestVersion.displayVersion ?: LCLocalized(@"No Version Available"));
    // Row label only: Current rows name the actual version
    // with its tag; accessibility/action text keep versionTo
    // (the reinstall target) plus the header status, which
    // already carries the actual (tag) form.
    NSString *listVersion = LCUpdaterResolutionListVersionString(
        resolution, installed,
        app.latestVersion.displayVersion ?:
            LCLocalized(@"No Version Available"));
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
    NSString *sizeText = LCFormatSize(target.size ?: target.displaySize);
    if (sizeText.length) { [metaParts addObject:sizeText]; }
    NSString *secondary = metaParts.count
        ? [metaParts componentsJoinedByString:@" · "] : nil;
    if (installed.icon) {
        [cell applyIcon:installed.icon];
    } else {
        [cell applyIconURL:app.iconURL];
    }
    [cell configureTitle:app.name
             versionFrom:resolution.state == LCUpdaterTargetStateUpdate
                ? (installed.version ?: @"?") : nil
               versionTo:listVersion
           emphasizeNew:resolution.state == LCUpdaterTargetStateUpdate
              secondary:secondary
                 source:showSourceName
                    ? (sourceLabelOverride.length
                        ? sourceLabelOverride : identity.wideDisplayName)
                    : nil
            actionTitle:actionTitle
            // Shared pill semantics: Update solid blue,
            // Install light blue, Reinstall light orange;
            // Unlock stays solid blue.
            actionStyle:needsUnlock ? LCPillStylePrimary
                : LCUpdaterResolutionActionStyle(resolution)];
    [cell setBetaBadgeVisible:target.prerelease ||
                              app.latestVersion.prerelease];
    [cell setActionAccessibilityLabel:needsUnlock
        ? LCLocalizedFormat(@"Unlock %@", app.name)
        : LCUpdaterInstallAccessibilityLabel(resolution, app.name, versionTo, identity)];
    NSString *capturedName = app.name ?: @"";
    NSString *capturedBundle =
        LCUpdaterEffectiveBundleForSourceApp(app, installed);
    LCUpdaterTargetResolution *capturedResolution = resolution;
    LCSourceVersion *capturedTarget = target;
    LCUpdaterSourceDisplayIdentity *capturedIdentity = identity;
    NSURL *capturedIconURL = app.iconURL;
    UIImage *capturedIcon = installed.icon;
    __weak UIViewController *weakController = controller;
    LCSourceApp *capturedApp = unlockApp ?: app;
    NSString *capturedInstalledVersion = installed.version;
    cell.actionHandler = needsUnlock
        ? ^{
            UIViewController *host = weakController;
            if (!host) { return; }
            LCUpdaterPresentUnlock(host, capturedApp,
                capturedInstalledVersion, capturedBundle,
                capturedIconURL, capturedIcon, capturedTarget);
        }
        : (capturedResolution.hasAllowedDownload
        ? ^{
            UIViewController *host = weakController;
            if (!host || !capturedTarget) { return; }
            LCUpdaterDownloadThenInstallWithSourceIdentity(
                host,
                capturedName,
                installed.version,
                LCUpdaterResolutionVersionString(capturedResolution, nil),
                capturedTarget,
                capturedBundle,
                LCUpdaterResolutionActionTitle(capturedResolution),
                capturedIdentity, capturedIconURL, capturedIcon);
        } : nil);
    cell.accessibilityLabel = LCUpdaterDetailsAccessibilityLabel(
        app.name, versionTo, resolution, installed, nil,
        showSourceName ? identity : nil);
    cell.accessibilityHint = LCLocalized(@"Shows version history and app details");
}

NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus *status) {
    if (status.isGitHub) {
        return LCUpdaterGitHubSourceKey(status.gitHubFullName) ?: @"";
    }
    return LCUpdaterCanonicalArchiveURLString(status.url) ?: status.name ?: @"";
}

/// 1.5.20: source pills replace the grouped/collapsible sections, and the
/// entries can be shown as a list (default) or 3/4-column grids,
/// sorted by default order / recently updated / name. Layout and sort
/// persist; the pill selection does not (all sources on each open).
static char kLCUpdaterPillKeyAssociation;
static char kLCUpdaterPillTitleAssociation;
static char kLCUpdaterPillWidthConstraintAssociation;
static char kLCUpdaterPillHeightConstraintAssociation;

// Browse pill/menu buttons are configuration-based; setting
// titleLabel.font directly is overwritten whenever the configuration is
// reassigned (pill selection restyle, menu title refresh), silently
// falling back to the configuration's default font. Route the font
// through the configuration's text-attributes transformer instead.
// 1.5.21: fixed 13pt semibold, matching the reference pill spec
// (32pt height, 16pt radius, single line) the user asked to follow.
void LCApplyBrowseButtonFont(UIButtonConfiguration *config) {
    config.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated = [attributes mutableCopy];
            updated[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
            return updated;
        };
}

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

/// Content counterpart to the identity keys: name/version/icon/
/// size/state a cell actually renders. Identity+content unchanged
/// (progressive partial from another source) -> skip the reload
/// entirely; identity same but content changed -> visible cells
/// only. Metrics category rides along so a Dynamic Type change
/// never dedupes away.
static NSArray<NSString *> *LCUpdaterBrowseEntryContentKeys(
    NSArray<LCSourceApp *> *entries,
    NSDictionary<NSString *, NSArray<LCSourceApp *> *> *mergedGroups,
    NSString *metrics) {
    NSMutableArray<NSString *> *keys =
        [NSMutableArray arrayWithCapacity:entries.count + 1];
    [keys addObject:metrics ?: @""];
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
        NSString *bundle =
            LCTrimmedBundleIdentifier(app.bundleIdentifier)
                .lowercaseString;
        for (LCSourceApp *member in
                 (bundle.length ? mergedGroups[bundle] : nil) ?: @[]) {
            [key appendFormat:@"|%@:%@",
                member.sourceName ?: @"",
                member.latestVersion.displayVersion ?: @""];
        }
        [keys addObject:key];
    }
    return keys;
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
    UILabel *_summaryLabel;
    UIScrollView *_pillScrollView;
    UIStackView *_pillStack;
    NSLayoutConstraint *_pillScrollHeight;
    UIView *_errorContainer;
    UILabel *_errorLabel;
    UIButton *_errorRetryButton;
    LCUpdaterSortLayoutControl *_sortLayoutControl;
    UITableView *_tableView;
    UICollectionView *_collectionView;
    UIRefreshControl *_tableRefresh;
    UIRefreshControl *_collectionRefresh;
    NSUInteger _searchGeneration;
    CGFloat _lastLayoutWidth;
    LCUpdaterTopBarCollapser *_topCollapser;
    LCUpdaterBrowseStateResolution *_browseState;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    NSString *_displayMapSignature;
    NSString *_lastDisplaySignature;
    NSUInteger _snapshotGeneration;
    NSMutableDictionary<NSString *, LCUpdaterTargetResolution *> *_resolutionCache;
    UIButton *_allPillButton;
    NSMutableDictionary<NSString *, UIButton *> *_pillButtons;
    BOOL _retrying;
    NSString *_retrySourceKey;
    NSUInteger _retryGeneration;
    NSArray<NSString *> *_lastReloadedEntryKeys; // C08
    NSArray<NSString *> *_lastReloadedEntryContentKeys;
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
    LCUpdaterSnapshot *_pendingSnapshotApply;
    BOOL _pendingSnapshotProvisional;
    BOOL _snapshotApplyScheduled;
    BOOL _applyingPendingSnapshot;
    NSDate *_lastSnapshotApplyAt;
    CGFloat _cachedRowHeight;
    NSString *_cachedRowHeightCategory;
}
- (void)loadView {
    self.view = [[LCUpdaterExpandedHitRootView alloc] initWithFrame:UIScreen.mainScreen.bounds];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Catalog page title. Source-management strings below
    // (Add Source, Import Sources, "Sources are empty", ...)
    // stay source concepts; only this page is Browse.
    self.title = LCUpdaterIsNativeEmbedded(self)
        ? nil : LCLocalized(@"Browse");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    if (!LCUpdaterIsNativeEmbedded(self)) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    }
    // 1.5.1: "+" shortcut for adding a source (same flow as 源管理);
    // the refresh after adding reaches this tab via the snapshot
    // notification, so no extra wiring is needed.
    BOOL nativeEmbedded = LCUpdaterIsNativeEmbedded(self);
    if (!nativeEmbedded) {
        self.navigationItem.rightBarButtonItems = @[
            LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"Refresh"), self, @selector(manualRefresh)),
            LCSymbolBarItem(@"plus", LCLocalized(@"Add"), self, @selector(addSource))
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
    // Search bar and inline title stay fixed: the native large-title/
    // search collapse (hidesSearchBarWhenScrolling + content scroll
    // view) reappeared over content on pull-down refresh, ghosting
    // a double header. Only the search row collapses;
    // summary/pills stay (LCUpdaterTopBarCollapser).
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.definesPresentationContext = YES;

    _preferenceStorage =
        [[LCUpdaterUserDefaultsStorage alloc] initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
    _layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    _sort = LCUpdaterLoadBrowseSort(_preferenceStorage);
    _sources = @[];
    _entries = @[];
    _pillButtons = [NSMutableDictionary dictionary];
    _displayMap = @{};
    _resolutionCache = [NSMutableDictionary dictionary];

    _headerContainer = [[UIView alloc] init];
    _headerContainer.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *pillStack = nil;
    NSLayoutConstraint *pillScrollHeight = nil;
    _pillScrollView = LCUpdaterMakePillScrollView(YES, &pillStack,
                                                  &pillScrollHeight);
    _pillStack = pillStack;
    _pillScrollHeight = pillScrollHeight;
    _allPillButton = [self pillButtonWithKey:nil];

    _errorLabel = [[UILabel alloc] init];
    _errorLabel.font = LCScaledFont(12, UIFontWeightRegular);
    _errorLabel.textColor = [UIColor systemOrangeColor];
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
    UIButtonConfiguration *retryConfig = [UIButtonConfiguration grayButtonConfiguration];
    retryConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    retryConfig.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
    retryConfig.title = LCLocalized(@"Retry");
    retryConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *
        (NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated =
                [attributes mutableCopy];
            updated[NSFontAttributeName] =
                [UIFont systemFontOfSize:13
                                  weight:UIFontWeightSemibold];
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

    // Catalog summary line above the pill row: total apps
    // across enabled sources · enabled source count (not the
    // search/pill-filtered count, so typing or switching pills
    // never rewrites it). Always present with its text set, so
    // progressive snapshots only swap the numbers in place —
    // the row height, and with it the collapser's content
    // inset, never changes under the list.
    _summaryLabel = [[UILabel alloc] init];
    _summaryLabel.font = LCScaledFont(12, UIFontWeightRegular);
    _summaryLabel.textColor = [UIColor secondaryLabelColor];
    _summaryLabel.numberOfLines = 1;
    _summaryLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _summaryLabel.adjustsFontForContentSizeCategory = YES;
    _summaryLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *summaryRow = [[UIView alloc] init];
    summaryRow.translatesAutoresizingMaskIntoConstraints = NO;
    [summaryRow addSubview:_summaryLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_summaryLabel.leadingAnchor
            constraintEqualToAnchor:summaryRow.leadingAnchor constant:16],
        [_summaryLabel.trailingAnchor
            constraintEqualToAnchor:summaryRow.trailingAnchor constant:-16],
        [summaryRow.heightAnchor constraintGreaterThanOrEqualToConstant:28],
        [_summaryLabel.centerYAnchor
            constraintEqualToAnchor:summaryRow.centerYAnchor]
    ]];
    [self refreshSummaryLabel];

    _sortLayoutControl = [[LCUpdaterSortLayoutControl alloc] init];
    UIView *pillRow = LCUpdaterPillRowWithControl(_pillScrollView, _sortLayoutControl);

    NSMutableArray<UIView *> *topRows = [NSMutableArray array];
    UIStackView *searchRow = nil;
    if (nativeEmbedded) {
        // Search + Add in the header area; navigation bar is
        // hidden in native mode, so "+" must live here.
        UIButton *addButton = LCUpdaterMakePlusButton(LCLocalized(@"Add"));
        [addButton addTarget:self action:@selector(addSource)
            forControlEvents:UIControlEventTouchUpInside];
        searchRow = [[UIStackView alloc]
            initWithArrangedSubviews:@[_searchBar, addButton]];
        searchRow.axis = UILayoutConstraintAxisHorizontal;
        searchRow.alignment = UIStackViewAlignmentCenter;
        searchRow.spacing = 8;
        // Align with Tweaks search row + segmented row: search
        // field leading ~16, "+" trailing 16 (was flush right).
        searchRow.directionalLayoutMargins =
            NSDirectionalEdgeInsetsMake(0, 8, 0, 16);
        searchRow.layoutMarginsRelativeArrangement = YES;
        searchRow.translatesAutoresizingMaskIntoConstraints = NO;
        [topRows addObject:searchRow];
    }
    [topRows addObjectsFromArray:@[_headerContainer, summaryRow, pillRow, _errorContainer]];
    UIStackView *topStack = [[UIStackView alloc]
        initWithArrangedSubviews:topRows];
    topStack.axis = UILayoutConstraintAxisVertical;
    topStack.spacing = 3;
    topStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:topStack];
    _topCollapser = [[LCUpdaterTopBarCollapser alloc] initWithStack:topStack hostView:self.view
        collapsibleSearchRow:searchRow];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.prefetchDataSource = self;
    _tableView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _tableView.rowHeight = UITableViewAutomaticDimension;
    _tableView.estimatedRowHeight = 64;
    _tableView.sectionHeaderHeight = 12;
    _tableView.sectionFooterHeight = 12;
    _tableView.estimatedSectionHeaderHeight = 12;
    _tableView.estimatedSectionFooterHeight = 12;
    _tableView.tableHeaderView = nil;
    [_tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [_tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _tableRefresh = [[UIRefreshControl alloc] init];
    [_tableRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _tableView.refreshControl = _tableRefresh;
    [self.view addSubview:_tableView];

    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    flow.sectionInset = UIEdgeInsetsMake(12, 16, 16, 16);
    flow.minimumLineSpacing = 12;
    flow.minimumInteritemSpacing = 12;
    flow.headerReferenceSize = CGSizeZero;
    flow.footerReferenceSize = CGSizeZero;
    _collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:flow];
    _collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    _collectionView.dataSource = self;
    _collectionView.delegate = self;
    _collectionView.prefetchDataSource = self;
    _collectionView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _collectionView.alwaysBounceVertical = YES;
    [_collectionView registerClass:[LCUpdaterBrowseGridCell class] forCellWithReuseIdentifier:@"grid"];
    _collectionRefresh = [[UIRefreshControl alloc] init];
    [_collectionRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _collectionView.refreshControl = _collectionRefresh;
    [self.view addSubview:_collectionView];
    LCUpdaterInstallSwipeSwitch(_tableView, self, @selector(handleSwipeSwitch:));
    LCUpdaterInstallSwipeSwitch(_collectionView, self, @selector(handleSwipeSwitch:));

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:2],
        [topStack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [topStack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_collectionView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_collectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_collectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_collectionView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    [self refreshControlMenus];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    // Overlay header: floats above content, which scrolls under it.
    // Registered after applySnapshot so the header height (and thus
    // the content inset) is known before first layout/display.
    [self.view bringSubviewToFront:topStack];
    [self.view layoutIfNeeded];
    [_topCollapser registerScrollView:_tableView];
    [_topCollapser registerScrollView:_collectionView];
    [self ensureContentLoaded];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterSyncRootNavigationBar(self, YES, animated);
    [_topCollapser expandAnimated:NO];
    // Pick up layout/sort restored from a config backup while this page
    // already existed.
    LCUpdaterBrowseLayout layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    LCUpdaterBrowseSort sort = LCUpdaterLoadBrowseSort(_preferenceStorage);
    if (layout != _layout || sort != _sort) {
        BOOL layoutChanged = layout != _layout;
        _layout = layout;
        _sort = sort;
        [self refreshControlMenus];
        if (layoutChanged) {
            [self rebuildPills];
            [_collectionView.collectionViewLayout invalidateLayout];
            _lastReloadedEntryKeys = nil;
            _lastReloadedEntryContentKeys = nil;
        }
        [self applyFilter];
    }
    [self ensureContentLoaded];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self scrollSelectedPillIntoViewAnimated:NO];
    });
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    LCUpdaterSyncRootNavigationBar(self, NO, animated);
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // Snapshot applies deferred while covered / in a
    // transition flush now that the page has settled.
    [self flushPendingSnapshotApply];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [_topCollapser refreshMetrics];
    CGFloat width = self.view.bounds.size.width;
    if (width >= 1.0 && fabs(width - _lastLayoutWidth) > 0.5) {
        _lastLayoutWidth = width;
        [self refreshWarningHeader];
        [self rebuildPills];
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
    if (@available(iOS 13.0, *)) {
        boldChanged = previousTraitCollection.legibilityWeight !=
            self.traitCollection.legibilityWeight;
    }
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
    [self refreshWarningHeader];
    [self rebuildPills];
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
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *layoutActions = [NSMutableArray array];
    NSArray<NSNumber *> *layouts = @[@(LCUpdaterBrowseLayoutList),
                                     @(LCUpdaterBrowseLayoutGrid)];
    NSArray<NSString *> *layoutSymbols = @[@"list.bullet",
                                           @"square.grid.4x3.fill"];
    for (NSUInteger i = 0; i < layouts.count; i++) {
        LCUpdaterBrowseLayout layout = (LCUpdaterBrowseLayout)layouts[i].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self layoutTitle:layout]
                                               image:[UIImage systemImageNamed:layoutSymbols[i]]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            [weakSelf selectLayout:layout];
        }];
        action.state = layout == _layout ? UIMenuElementStateOn : UIMenuElementStateOff;
        [layoutActions addObject:action];
    }
    _sortLayoutControl.layoutButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"Layout") children:layoutActions];
    [_sortLayoutControl setLayoutSymbol:layoutSymbols[(NSUInteger)_layout]
                                  value:[self layoutTitle:_layout]];

    NSMutableArray<UIMenuElement *> *sortActions = [NSMutableArray array];
    NSArray<NSNumber *> *sorts = @[@(LCUpdaterBrowseSortDefault), @(LCUpdaterBrowseSortRecent),
                                   @(LCUpdaterBrowseSortName)];
    NSArray<NSString *> *sortSymbols = @[@"arrow.up.arrow.down", @"clock", @"textformat.abc"];
    for (NSUInteger i = 0; i < sorts.count; i++) {
        LCUpdaterBrowseSort sort = (LCUpdaterBrowseSort)sorts[i].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self sortTitle:sort]
                                               image:[UIImage systemImageNamed:sortSymbols[i]]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            [weakSelf selectSort:sort];
        }];
        action.state = sort == _sort ? UIMenuElementStateOn : UIMenuElementStateOff;
        [sortActions addObject:action];
    }
    _sortLayoutControl.sortButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"Sort") children:sortActions];
    [_sortLayoutControl setSortSymbol:@"arrow.up.arrow.down"
                                value:[self sortTitle:_sort]];
}

- (void)selectLayout:(LCUpdaterBrowseLayout)layout {
    if (layout == _layout) {
        return;
    }
    _layout = layout;
    LCUpdaterSaveBrowseLayout(_preferenceStorage, layout);
    LCUpdaterLightHaptic();
    // Instant swap: menu glass morph + animated reload
    // crossfaded old/new cells (ghosting). No animation,
    // scroll to top.
    _scrollToTopOnNextReload = YES;
    [UIView performWithoutAnimation:^{
        [_topCollapser expandAnimated:NO];
        [self refreshControlMenus];
        [self rebuildPills];
        // Invalidate + full reload BEFORE the swap is visible:
        // identical-keys fast path only reloads visible items and
        // would keep stale layout attributes for the first frame.
        [_collectionView.collectionViewLayout invalidateLayout];
        _lastReloadedEntryKeys = nil;
            _lastReloadedEntryContentKeys = nil;
        [self applyFilter];
        [_collectionView layoutIfNeeded];
        [_tableView layoutIfNeeded];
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
    [UIView performWithoutAnimation:^{
        [self refreshControlMenus];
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

- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}

/// Summary counts from the current snapshot's enabled
/// sources (_sources): every catalog app they carry, not the
/// filtered/shown subset. Text-only, set only on change, and
/// called from applyFilter ahead of its content-key early
/// return, so a progressive snapshot that changes only other
/// sources' counts still updates the line without a reload.
/// A deduped snapshot needs no call: the display signature
/// covers each status's enabled flag and app count, so equal
/// signature means equal counts. Never calls back into
/// applyFilter/applySnapshot, so it cannot loop.
- (void)refreshSummaryLabel {
    NSUInteger totalApps = 0;
    for (LCSourceStatus *status in _sources) {
        totalApps += status.apps.count;
    }
    NSString *text = LCLocalizedFormat(@"%lu apps · %lu sources",
                                       (unsigned long)totalApps,
                                       (unsigned long)_sources.count);
    if (![text isEqualToString:_summaryLabel.text]) {
        _summaryLabel.text = text;
    }
}

- (void)refreshWarningHeader {
    for (UIView *subview in [_headerContainer.subviews copy]) {
        [subview removeFromSuperview];
    }
    CGFloat width = MAX(self.view.bounds.size.width, 1.0);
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
/// pill bar and the list (worse when the final snapshot was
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
        // Settle the header height / top inset first: pills
        // or the warning row may have just changed height,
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

/// Snapshot-apply gate (2026-12-25 video): progressive
/// publishes land ~every 150ms during a refresh, and each
/// apply rebuilds pills/header + reloads the list. Landing
/// one mid push/pop (or under a pushed detail page / modal)
/// re-laid-out the covered list inside the transition —
/// both pages visible, garbled overlap — and back-to-back
/// reloads during pull-refresh ghosted rows. Defer to the
/// latest snapshot only: stash while a transition runs,
/// while covered, or off-window (repeat paints), coalesce
/// bursts to >=400ms, flush on transition completion /
/// viewDidAppear / timer. First paint (no snapshot yet,
/// off-window, no transition) still applies synchronously
/// so header metrics exist before first layout.
- (BOOL)snapshotApplyCanRun {
    return self.isViewLoaded && self.view.window &&
        LCUpdaterHostIsVisibleTop(self) &&
        !LCUpdaterHostTransitionCoordinator(self);
}
- (void)scheduleSnapshotApplyFlushAfter:(NSTimeInterval)delay {
    if (_snapshotApplyScheduled) { return; }
    _snapshotApplyScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) controller = weakSelf;
        if (!controller) { return; }
        controller->_snapshotApplyScheduled = NO;
        [controller flushPendingSnapshotApply];
    });
}
- (void)flushPendingSnapshotApply {
    if (!_pendingSnapshotApply) { return; }
    // Pull-refresh / fling in progress: applying now rebuilds
    // pills + regroups/resolves every entry + reloads visible
    // rows while the list is rebounding under the spinner —
    // the semi-transparent row ghosting in Hui's 2026-12-25
    // video. Stash stays latest-only; flush once settled.
    if (_manualRefreshInFlight ||
        _tableView.isDragging || _tableView.isDecelerating ||
        _collectionView.isDragging || _collectionView.isDecelerating) {
        [self scheduleSnapshotApplyFlushAfter:0.3];
        return;
    }
    if (![self snapshotApplyCanRun]) {
        // Covered by a settled detail/modal: no appearance
        // hook fires for this page until it is uncovered;
        // re-check on a short timer while in a window.
        // Off-window (other tab) waits for viewDidAppear.
        if (self.isViewLoaded && self.view.window) {
            [self scheduleSnapshotApplyFlushAfter:0.45];
        }
        return;
    }
    NSTimeInterval since = _lastSnapshotApplyAt
        ? -[_lastSnapshotApplyAt timeIntervalSinceNow] : 1.0;
    if (since < 0.4) {
        [self scheduleSnapshotApplyFlushAfter:0.4 - since];
        return;
    }
    LCUpdaterSnapshot *pending = _pendingSnapshotApply;
    BOOL provisional = _pendingSnapshotProvisional;
    _pendingSnapshotApply = nil;
    _lastSnapshotApplyAt = [NSDate date];
    _applyingPendingSnapshot = YES;
    [self applySnapshot:pending provisional:provisional];
    _applyingPendingSnapshot = NO;
}
/// Returns YES when the snapshot was stashed for later.
- (BOOL)deferSnapshotApplyIfNeeded:(LCUpdaterSnapshot *)snapshot
                       provisional:(BOOL)provisional {
    if (_applyingPendingSnapshot || !self.isViewLoaded) {
        return NO;
    }
    BOOL firstPaint = !_snapshot && !self.view.window &&
        !LCUpdaterHostTransitionCoordinator(self);
    if (firstPaint) {
        _lastSnapshotApplyAt = [NSDate date];
        return NO;
    }
    NSTimeInterval since = _lastSnapshotApplyAt
        ? -[_lastSnapshotApplyAt timeIntervalSinceNow] : 1.0;
    // During a manual pull-refresh, progressive publishes
    // (~every 150ms) must not apply at all, coalesced or
    // not: each apply regroups/resolves all entries, rebuilds
    // pills, clears the resolution cache and reloads visible
    // rows mid-rebound. Stash latest only; the settled final
    // snapshot applies once (manual completion clears the
    // in-flight flag first).
    if (!_manualRefreshInFlight &&
        [self snapshotApplyCanRun] && since >= 0.4) {
        _lastSnapshotApplyAt = [NSDate date];
        return NO;
    }
    _pendingSnapshotApply = snapshot;
    _pendingSnapshotProvisional = provisional;
    // Visible page: keep the spinner up until the deferred
    // apply lands and reloads, then end it (applySnapshot
    // ends refreshing after applyFilter). Ending it here
    // started the bounce-back animation and the deferred
    // reload + offset restore fought it. Covered/off-window
    // still ends now so the control cannot stick.
    if (![self snapshotApplyCanRun]) {
        [self endRefreshingUnlessManualRefreshInFlight];
    }
    id<UIViewControllerTransitionCoordinator> coordinator =
        LCUpdaterHostTransitionCoordinator(self);
    if (coordinator) {
        __weak typeof(self) weakSelf = self;
        [coordinator animateAlongsideTransition:nil
                                     completion:^(
            __unused id<UIViewControllerTransitionCoordinatorContext> ctx) {
            [weakSelf flushPendingSnapshotApply];
        }];
    }
    [self scheduleSnapshotApplyFlushAfter:
        [self snapshotApplyCanRun] ? MAX(0.05, 0.4 - since) : 0.45];
    return YES;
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
    _pendingSnapshotApply = nil;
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
    UIButton *removedButton = previousKey.length ? _pillButtons[previousKey] : nil;
    BOOL retryWasRemovedSource = wasRetrying && previousKey.length &&
        [previousKey isEqualToString:_retrySourceKey];
    _snapshot = snapshot;
    _snapshotGeneration++;
    _displayMapSignature = nil;
    [_resolutionCache removeAllObjects];
    [_topCollapser refreshMetrics];
    NSArray *allSources = [(_snapshot.jsonStatuses ?: @[]) arrayByAddingObjectsFromArray:_snapshot.gitHubStatuses ?: @[]];
    NSMutableArray<LCSourceStatus *> *enabledSources = [NSMutableArray array];
    for (LCSourceStatus *status in allSources) {
        if (status.enabled) { [enabledSources addObject:status]; }
    }
    _sources = [enabledSources sortedArrayUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    NSMutableArray<NSArray<LCSourceApp *> *> *sortedBySource =
        [NSMutableArray arrayWithCapacity:_sources.count];
    for (LCSourceStatus *status in _sources) {
        [sortedBySource addObject:
            [status.apps sortedArrayUsingComparator:^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
                return [a.name localizedStandardCompare:b.name];
            }] ?: @[]];
    }
    _nameSortedAppsBySource = sortedBySource;
    NSMutableArray<NSString *> *availableKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        [availableKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    BOOL selectedRemoved = previousKey.length && ![availableKeys containsObject:previousKey];
    if (selectedRemoved) {
        _selectedSourceKey = nil;
    }
    if (_retrySourceKey.length && ![availableKeys containsObject:_retrySourceKey]) {
        _retrying = NO;
        _retrySourceKey = nil;
        _retryGeneration++;
    }
    BOOL focusWasRemoved = selectedRemoved &&
        ((removedButton && focusedBefore == removedButton) ||
         (wasRetrying && focusedBefore == _errorRetryButton) ||
         (retryWasRemovedSource && [focusedBefore isKindOfClass:[UIButton class]]));
    _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
    [self refreshWarningHeader];
    [self rebuildPills];
    [self applyFilter];
    LCUpdaterLog(@"Browse snapshot applied: %lu entries, "
                 @"manualRefresh=%d",
                 (unsigned long)_entries.count,
                 _manualRefreshInFlight);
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
                                            _allPillButton);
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
/// refresh in flight, capped at 240 s total so a truly lost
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
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller ||
            controller->_manualRefreshGeneration != generation ||
            !controller->_manualRefreshInFlight) { return; }
        NSTimeInterval elapsed =
            [[NSDate date] timeIntervalSinceDate:startedAt];
        if (elapsed < 240 &&
            [LCUpdaterService sharedService].refreshInFlight) {
            [controller armManualRefreshWatchdogGeneration:generation
                                                 startedAt:startedAt
                                                     delay:MIN(30.0, 240 - elapsed)
                                           graceRechecked:NO];
            return;
        }
        if (elapsed < 240 && !graceRechecked) {
            [controller armManualRefreshWatchdogGeneration:generation
                                                 startedAt:startedAt
                                                     delay:MIN(2.0, 240 - elapsed)
                                           graceRechecked:YES];
            return;
        }
        controller->_manualRefreshInFlight = NO;
        if (controller->_pendingSnapshotApply) {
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
                                       delay:90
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
    }];
}

- (NSArray<LCSourceApp *> *)mergedGroupForApp:(LCSourceApp *)app {
    NSString *bundle =
        LCTrimmedBundleIdentifier(app.bundleIdentifier).lowercaseString;
    if (_selectedSourceKey || bundle.length == 0) {
        return nil;
    }
    NSArray<LCSourceApp *> *group = _mergedGroups[bundle];
    return group.count > 1 ? group : nil;
}
- (LCUpdaterTargetResolution *)resolutionForApp:(LCSourceApp *)app {
    NSArray<LCSourceApp *> *group = [self mergedGroupForApp:app];
    // Pointer + stable key: duplicate same-source/bundle/name entries in
    // one snapshot must not share a cached resolution. A merged All
    // entry resolves in aggregate across its sources, so the row
    // shows the best target and installs from that source.
    NSString *key = nil;
    if (group) {
        // Key by the group's actual members, not just the bundle:
        // a cached aggregate must never outlive the membership it
        // was resolved from (applyFilter also clears the cache).
        NSMutableArray<NSString *> *members = [NSMutableArray array];
        for (LCSourceApp *member in group) {
            [members addObject:[NSString stringWithFormat:@"%p", member]];
        }
        key = [NSString stringWithFormat:@"merged|%@|%@",
            LCTrimmedBundleIdentifier(app.bundleIdentifier).lowercaseString,
            [members componentsJoinedByString:@","]];
    } else {
        key = [NSString stringWithFormat:@"%p|%@",
            app, LCUpdaterBrowseEntryStableKey(app)];
    }
    LCUpdaterTargetResolution *cached = key.length ? _resolutionCache[key] : nil;
    if (cached) {
        return cached;
    }
    LCUpdaterTargetResolution *resolution;
    if (group) {
            LCAppUpdateMatch *match =
            LCUpdaterMatchForSourceApp(_snapshot, app);
        LCInstalledApp *installed = match.installed ?:
            LCUpdaterInstalledAppForSourceApp(_snapshot, app);
        NSMutableArray<LCUpdaterTargetSource *> *sources = [NSMutableArray array];
        for (LCSourceApp *member in group) {
            [sources addObject:LCUpdaterTargetSourceFromSourceApp(member)];
        }
        resolution = LCUpdaterResolveAggregateTargetForInstalledBundle(
            sources, installed.bundleIdentifier,
            installed.version, installed.buildVersion);
    } else {
        resolution = LCUpdaterResolutionForSourceApp(app, _snapshot);
    }
    if (key.length && resolution) {
        _resolutionCache[key] = resolution;
    }
    return resolution;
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
        CGFloat spacing = 12.0 * (CGFloat)(columns - 1);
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
    CGFloat spacing = 12.0 * (CGFloat)(columns - 1);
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

- (void)rebuildPills {
    CGFloat viewport = self.view.bounds.size.width;
    if (viewport < 1.0) {
        viewport = UIScreen.mainScreen.bounds.size.width;
    }
    NSString *signature = [NSString stringWithFormat:@"%lu|%ld|%.2f|%@|%d",
        (unsigned long)_snapshotGeneration, (long)_layout, viewport,
        self.traitCollection.preferredContentSizeCategory ?: @"",
        UIAccessibilityIsBoldTextEnabled() ? 1 : 0];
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
    NSMutableArray<NSString *> *orderedKeys = [NSMutableArray arrayWithObject:@""];
    for (LCSourceStatus *status in _sources) {
        [orderedKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    NSMutableSet<NSString *> *wanted = [NSMutableSet setWithArray:orderedKeys];
    for (NSString *key in _pillButtons.allKeys) {
        if (![wanted containsObject:key]) {
            UIButton *gone = _pillButtons[key];
            [_pillStack removeArrangedSubview:gone];
            [gone removeFromSuperview];
            [_pillButtons removeObjectForKey:key];
        }
    }
    for (UIView *view in [_pillStack.arrangedSubviews copy]) {
        [_pillStack removeArrangedSubview:view];
    }
    CGFloat tallest = 32.0;
    for (NSString *key in orderedKeys) {
        UIButton *button = nil;
        NSString *baseTitle = nil;
        NSString *accessibleBase = nil;
        NSUInteger count = totalApps;
        if (key.length == 0) {
            button = _allPillButton;
            baseTitle = LCLocalized(@"All");
            accessibleBase = LCLocalized(@"All");
        } else {
            for (LCSourceStatus *status in _sources) {
                if ([LCUpdaterSourceKeyForStatus(status) isEqualToString:key]) {
                    count = status.apps.count;
                    LCUpdaterSourceDisplayIdentity *identity = _displayMap[key];
                    if (status.isGitHub) {
                        // Pill shows the repo name only ("CarCanvas (1)"),
                        // not "CarCanvas · owner/CarCanvas". Owner is added
                        // back only when another source has the same repo
                        // name; accessibility keeps the full owner/repo.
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
                        baseTitle = (sameRepo > 1 && parts.count >= 2)
                            ? [NSString stringWithFormat:@"%@ · %@",
                               repo, parts[parts.count - 2]]
                            : repo;
                    } else {
                        baseTitle = identity.wideDisplayName.length
                            ? identity.wideDisplayName : status.name;
                    }
                    accessibleBase = identity.accessibleLabel.length
                        ? identity.accessibleLabel
                        : [NSString stringWithFormat:@"%@, %@",
                           status.name ?: @"", LCUpdaterDisplayIdentityForSourceKey(
                               _displayMap, key, status.name, status.url, status.isGitHub,
                               status.gitHubFullName).spokenOrigin ?: @""];
                    break;
                }
            }
            if (!baseTitle.length) {
                continue;
            }
            button = _pillButtons[key];
            if (!button) {
                button = [self pillButtonWithKey:key];
                _pillButtons[key] = button;
            }
        }
        NSString *visibleTitle = key.length == 0 ? LCLocalizedFormat(@"%@ (%lu)", baseTitle, (unsigned long)count) : baseTitle;
        NSString *accessible = LCLocalizedFormat(@"%@, Apps: %lu", accessibleBase, (unsigned long)count);
        objc_setAssociatedObject(button, &kLCUpdaterPillTitleAssociation, visibleTitle,
                                 OBJC_ASSOCIATION_COPY_NONATOMIC);
        button.accessibilityLabel = accessible;
        [_pillStack addArrangedSubview:button];
        [self updatePillButtonMetrics:button];
        NSLayoutConstraint *height = objc_getAssociatedObject(
            button, &kLCUpdaterPillHeightConstraintAssociation);
        tallest = MAX(tallest, ceil(height.constant));
    }
    _pillScrollHeight.constant = MAX(36.0, tallest + 4.0);
    [self refreshPillSelection];
    [_pillScrollView layoutIfNeeded];
    BOOL fits = _pillScrollView.contentSize.width <= _pillScrollView.bounds.size.width + 0.5;
    _pillScrollView.scrollEnabled = !fits;
    _pillScrollView.alwaysBounceHorizontal = !fits;
    _pillScrollView.showsHorizontalScrollIndicator = !fits;
    if (fits) {
        _pillScrollView.contentOffset = CGPointZero;
    } else {
        CGFloat maxOffset = MAX(_pillScrollView.contentSize.width -
                                _pillScrollView.bounds.size.width, 0);
        CGPoint offset = _pillScrollView.contentOffset;
        _pillScrollView.contentOffset = CGPointMake(MIN(MAX(offset.x, 0), maxOffset), 0);
    }
}

- (UIButton *)pillButtonWithKey:(NSString *)key {
    UIButton *button = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.adjustsFontForContentSizeCategory = NO;
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                             forAxis:UILayoutConstraintAxisVertical];
    NSLayoutConstraint *width = [button.widthAnchor constraintEqualToConstant:44];
    NSLayoutConstraint *height = [button.heightAnchor constraintEqualToConstant:32];
    [NSLayoutConstraint activateConstraints:@[width, height]];
    objc_setAssociatedObject(button, &kLCUpdaterPillWidthConstraintAssociation, width,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, &kLCUpdaterPillHeightConstraintAssociation, height,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak typeof(self) weakSelf = self;
    __weak UIButton *weakButton = button;
    NSString *pillKey = [key copy];
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakSelf selectSourceKey:pillKey scrollToButton:weakButton];
    }] forControlEvents:UIControlEventTouchUpInside];
    // Stash key and display title for selection restyling.
    objc_setAssociatedObject(button, &kLCUpdaterPillKeyAssociation, pillKey,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    return button;
}

- (void)updatePillButtonMetrics:(UIButton *)button {
    CGFloat viewport = MAX(self.view.bounds.size.width, _lastLayoutWidth);
    if (viewport < 1.0) {
        viewport = UIScreen.mainScreen.bounds.size.width;
    }
    NSString *title = objc_getAssociatedObject(button, &kLCUpdaterPillTitleAssociation);
    UIButtonConfiguration *config = button.configuration ?: [UIButtonConfiguration plainButtonConfiguration];
    config.title = title;
    config.titleLineBreakMode = NSLineBreakByTruncatingTail;
    config.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
    LCApplyBrowseButtonFont(config);
    button.configuration = config;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.adjustsFontForContentSizeCategory = NO;
    CGSize textSize = [title sizeWithAttributes:
        @{NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]}];
    CGFloat width = MIN(ceil(textSize.width) + 28.0, MAX(44.0, viewport - 28.0));
    NSLayoutConstraint *widthConstraint = objc_getAssociatedObject(
        button, &kLCUpdaterPillWidthConstraintAssociation);
    NSLayoutConstraint *heightConstraint = objc_getAssociatedObject(
        button, &kLCUpdaterPillHeightConstraintAssociation);
    widthConstraint.constant = width;
    heightConstraint.constant = 32.0;
}

- (void)refreshPillSelection {
    for (UIView *subview in _pillStack.arrangedSubviews) {
        if (![subview isKindOfClass:[UIButton class]]) {
            continue;
        }
        UIButton *button = (UIButton *)subview;
        NSString *key = objc_getAssociatedObject(button, &kLCUpdaterPillKeyAssociation);
        BOOL selected = (key == nil && _selectedSourceKey == nil) ||
                        [key isEqualToString:_selectedSourceKey];
        NSString *title = objc_getAssociatedObject(button, &kLCUpdaterPillTitleAssociation);
        UIButtonConfiguration *config = selected
            ? [UIButtonConfiguration filledButtonConfiguration]
            : [UIButtonConfiguration plainButtonConfiguration];
        if (!selected) {
            config.background.backgroundColor = [UIColor tertiarySystemFillColor];
            config.baseForegroundColor = [UIColor labelColor];
        }
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
        config.title = title;
        config.titleLineBreakMode = NSLineBreakByTruncatingTail;
        config.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
        LCApplyBrowseButtonFont(config);
        button.configuration = config;
        button.titleLabel.numberOfLines = 1;
        button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        button.accessibilityTraits = selected
            ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
            : UIAccessibilityTraitButton;
        button.accessibilityValue = selected ? LCLocalized(@"Selected") : nil;
    }
}

- (void)selectSourceKey:(NSString *)key scrollToButton:(UIButton *)button {
    if ((key == nil && _selectedSourceKey == nil) ||
        [key isEqualToString:_selectedSourceKey]) {
        return;
    }
    _selectedSourceKey = [key copy];
    LCUpdaterLightHaptic();
    _scrollToTopOnNextReload = YES;
    [UIView performWithoutAnimation:^{
        [self applyFilter];
    }];
    if (!button) {
        button = _selectedSourceKey.length ? _pillButtons[_selectedSourceKey] : _allPillButton;
    }
    [self scrollPillButtonIntoView:button animated:NO];
}

- (void)scrollSelectedPillIntoViewAnimated:(BOOL)animated {
    UIButton *button = _selectedSourceKey.length ? _pillButtons[_selectedSourceKey] : _allPillButton;
    [self scrollPillButtonIntoView:button animated:animated];
}

- (void)handleSwipeSwitch:(UISwipeGestureRecognizer *)swipe {
    NSMutableArray<NSString *> *rawKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        [rawKeys addObject:LCUpdaterSourceKeyForStatus(status) ?: @""];
    }
    // All (nil) plus unique non-empty source keys; duplicates or
    // unkeyable sources are skipped so cycling can never trap.
    NSArray<NSString *> *sourceKeys = LCUpdaterSwipeSwitchUniqueKeys(rawKeys);
    NSInteger count = (NSInteger)sourceKeys.count + 1;
    NSInteger found = _selectedSourceKey.length
        ? (NSInteger)[sourceKeys indexOfObject:_selectedSourceKey] : NSNotFound;
    NSInteger current = found == NSNotFound ? 0 : found + 1;
    NSInteger step = swipe.direction == UISwipeGestureRecognizerDirectionLeft ? 1 : -1;
    NSInteger next = LCUpdaterSwipeSwitchNextIndex(current, count, step);
    if (next == current) {
        return;
    }
    NSString *key = next == 0 ? nil : sourceKeys[next - 1];
    [_topCollapser expandAnimated:NO];
    [self selectSourceKey:key scrollToButton:nil];
}

- (void)scrollPillButtonIntoView:(UIButton *)button animated:(BOOL)animated {
    if (!button) {
        return;
    }
    [_pillScrollView layoutIfNeeded];
    CGRect frame = [button convertRect:button.bounds toView:_pillScrollView];
    // convertRect:toView: yields bounds coordinates (origin = contentOffset);
    // convert to content coordinates, then clamp via policy so a
    // long-name pill is never scrolled into the hidden left area.
    CGFloat offset = LCUpdaterPillScrollOffset(frame.origin.x, frame.size.width,
                                               _pillScrollView.bounds.size.width,
                                               _pillScrollView.contentSize.width, 14.0);
    [_pillScrollView setContentOffset:CGPointMake(offset, 0) animated:animated];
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
    // Summary first: the content-key fast path below can return
    // without reloading when only other sources changed, and
    // the counts must still track the latest snapshot.
    [self refreshSummaryLabel];
    // Search/filter/selection changes can change which group a
    // row resolves over; a merged resolution cached under the old
    // filter must not install from a now-excluded source.
    [_resolutionCache removeAllObjects];
    id focusedBefore = UIAccessibilityIsVoiceOverRunning()
        ? UIAccessibilityFocusedElement(UIAccessibilityNotificationVoiceOverIdentifier) : nil;
    NSString *focusedInstallKey = [self focusedInstallEntryKeyForElement:focusedBefore];
    NSMutableArray<NSString *> *availableKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        [availableKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    _selectedSourceKey = LCUpdaterBrowseEffectiveSourceKey(_selectedSourceKey, availableKeys);

    NSString *query = LCUpdaterNormalizeBrowseQuery(_searchBar.text);
    NSMutableArray<LCSourceApp *> *entries = [NSMutableArray array];
    NSMutableArray<LCSourceApp *> *fullEntries = [NSMutableArray array];
    NSMutableSet<LCSourceApp *> *matched = [NSMutableSet set];
    for (NSUInteger i = 0; i < _sources.count; i++) {
        LCSourceStatus *status = _sources[i];
        if (_selectedSourceKey &&
            ![LCUpdaterSourceKeyForStatus(status) isEqualToString:_selectedSourceKey]) {
            continue;
        }
        // Per-source name order is cached at snapshot time; filtering
        // preserves it, so the default sort needs no further work.
        NSArray<LCSourceApp *> *apps = i < _nameSortedAppsBySource.count
            ? _nameSortedAppsBySource[i] : status.apps;
        for (LCSourceApp *app in apps) {
            [fullEntries addObject:app];
            if (LCUpdaterBrowseMatchesQuery(query, app.name, app.bundleIdentifier,
                                            app.sourceName, app.gitHubFullName)) {
                [matched addObject:app];
                [entries addObject:app];
            }
        }
    }
    _mergedGroups = nil;
    if (!_selectedSourceKey) {
        // All view: one entry per bundle ID, grouped from the FULL
        // set before search filtering. A group is shown when ANY
        // member matches, and the representative, picker, and
        // count include every member — filtering first would hide
        // non-matching sources of a matched app (and could pick a
        // worse install source). Same-source duplicate listings
        // stay separate members; nothing is dropped by source key.
        NSMutableDictionary<NSString *, NSMutableArray<LCSourceApp *> *> *groups =
            [NSMutableDictionary dictionary];
        for (LCSourceApp *app in fullEntries) {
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
        for (LCSourceApp *app in fullEntries) {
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
                LCUpdaterMatchForSourceApp(_snapshot, app);
            LCInstalledApp *installed = match.installed ?:
                LCUpdaterInstalledAppForSourceApp(_snapshot, app);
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
        _mergedGroups = merged;
        entries = mergedEntries;
    }
    NSDictionary<NSString *, NSArray<LCSourceApp *> *> *mergedGroups = _mergedGroups;
    _entries = LCUpdaterBrowseSortedItems(entries, _sort,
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
    if (_browseState.showsTopErrorBar && selected.errorMessage.length) {
        _errorLabel.text = selected.errorMessage;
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
    [self refreshPillSelection];
    [self updateContentVisibility];
    // C08: identical row identity/order -> reload visible cells
    // only (off-screen cells reconfigure when dequeued). Any
    // insert/delete/reorder/empty-state change falls back to a
    // full reload. begin/endUpdates drops cached row heights.
    NSArray<NSString *> *entryKeys = LCUpdaterBrowseEntryKeys(_entries);
    NSString *metricsKey =
        self.traitCollection.preferredContentSizeCategory ?: @"";
    if (@available(iOS 13.0, *)) {
        metricsKey = [metricsKey stringByAppendingFormat:@"|%ld",
            (long)self.traitCollection.legibilityWeight];
    }
    NSArray<NSString *> *entryContentKeys =
        LCUpdaterBrowseEntryContentKeys(_entries, _mergedGroups, metricsKey);
    BOOL sameIdentity = _entries.count > 0 &&
        [entryKeys isEqualToArray:_lastReloadedEntryKeys];
    // Progressive partial touching other sources only: visible
    // identity+versions unchanged, pills/header already updated
    // above — skip the reload (grid flicker / offset jump).
    if (sameIdentity && !_scrollToTopOnNextReload &&
        [entryContentKeys isEqualToArray:
            _lastReloadedEntryContentKeys]) {
        // No reload: focused control (if any) stays put.
        // Still clamp a settled overscroll gap: this skip is
        // a final-apply path too (refresh changed nothing
        // visible), and no restore below will run. Guarded
        // inside, so progressive applies mid-pull skip it.
        [self clampOverscrollIfSettled];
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
    [UIView performWithoutAnimation:^{
        if (sameIdentity) {
            NSArray<NSIndexPath *> *rows =
                _tableView.indexPathsForVisibleRows;
            if (rows.count) {
                [_tableView beginUpdates];
                [_tableView reloadRowsAtIndexPaths:rows
                                  withRowAnimation:
                                      UITableViewRowAnimationNone];
                [_tableView endUpdates];
            }
            NSArray<NSIndexPath *> *items =
                _collectionView.indexPathsForVisibleItems;
            if (items.count) {
                [_collectionView reloadItemsAtIndexPaths:items];
            }
        } else {
            [_collectionView.collectionViewLayout invalidateLayout];
            [_tableView reloadData];
            [_collectionView reloadData];
        }
        [_tableView layoutIfNeeded];
        [_collectionView layoutIfNeeded];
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
    _lastReloadedEntryKeys = entryKeys;
    _lastReloadedEntryContentKeys = entryContentKeys;
    if (focusedInstallKey.length > 0) {
        [_tableView layoutIfNeeded];
        [_collectionView layoutIfNeeded];
        if (![self visibleInstallControlForEntryKey:focusedInstallKey] &&
            UIAccessibilityIsVoiceOverRunning()) {
            UIView *detailsTarget = [self visibleDetailsTargetForEntryKey:focusedInstallKey];
            UIView *target = detailsTarget ?:
                ([_sortLayoutControl.sortButton isDescendantOfView:self.view]
                    ? _sortLayoutControl.sortButton : nil);
            if (target) {
                UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, target);
            }
        }
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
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
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDecelerating:scrollView];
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
    // Embedded plain bar only; the search controller path
    // already routes through updateSearchResultsForSearchController:.
    if (searchBar == _embeddedSearchBar) {
        [self applySearchQueryChange];
    }
}
- (void)searchBarTextDidEndEditing:(UISearchBar *)searchBar {
    if (searchBar == _embeddedSearchBar) {
        LCUpdaterRecordSearchQuery(searchBar.text);
    }
}
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    LCUpdaterRecordSearchQuery(searchBar.text);
    if (_search) {
        LCUpdaterApplySearchSuggestions(_search);
    }
    if (searchBar == _embeddedSearchBar) {
        [searchBar resignFirstResponder];
    }
}
- (void)didDismissSearchController:(UISearchController *)searchController {
    LCUpdaterRecordSearchQuery(searchController.searchBar.text);
    LCUpdaterApplySearchSuggestions(_search);
}
- (void)searchController:(UISearchController *)searchController
    didSelectSearchSuggestion:(UISearchSuggestionItem *)searchSuggestion
    API_AVAILABLE(ios(16.0)) {
    NSString *query = searchSuggestion.representedObject;
    if ([query isKindOfClass:[NSString class]]) {
        searchController.searchBar.text = query;
        [self updateSearchResultsForSearchController:searchController];
    }
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self applySearchQueryChange];
}
- (void)applySearchQueryChange {
    // Debounce typing; clearing the query applies immediately.
    NSUInteger generation = ++_searchGeneration;
    if (LCUpdaterNormalizeBrowseQuery(_searchBar.text).length == 0) {
        [self applyFilter];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (controller && controller->_searchGeneration == generation) {
            [controller applyFilter];
        }
    });
}

- (void)openVersionsForApp:(LCSourceApp *)app {
    NSTimeInterval detailTapStart =
        [NSDate timeIntervalSinceReferenceDate];
    LCAppUpdateMatch *match = LCUpdaterMatchForSourceApp(_snapshot, app);
    LCInstalledApp *installed = match.installed ?: LCUpdaterInstalledAppForSourceApp(_snapshot, app);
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
    LCUpdaterLog(@"DetailTiming browse-tap-to-push: %.1fms",
        ([NSDate timeIntervalSinceReferenceDate] -
         detailTapStart) * 1000.0);
    [self.navigationController pushViewController:page animated:YES];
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

- (void)retrySelectedSource {
    if (_retrying || !_snapshot) {
        return;
    }
    LCSourceStatus *selected = [self selectedSourceStatus];
    if (!selected) {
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
// the pill row); the delegate height is authoritative.
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 12;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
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
        2 + LCScaledFont(12, UIFontWeightRegular).lineHeight;
    _cachedRowHeight = ceil(MAX(64, text + 20));
    _cachedRowHeightCategory = [category copy];
    return _cachedRowHeight;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    return _entries.count > 0 ? [self browseRowHeight]
                              : UITableViewAutomaticDimension;
}
/// Warm the resolution cache and icon loader for rows about
/// to appear, so cellForRow does neither synchronously.
- (void)prefetchEntriesAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths {
    for (NSIndexPath *indexPath in indexPaths) {
        NSInteger row = indexPath.row;
        if (row < 0 || row >= (NSInteger)_entries.count) {
            continue;
        }
        LCSourceApp *app = _entries[(NSUInteger)row];
        [self resolutionForApp:app];
        if (app.iconURL &&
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
            [empty configureSymbol:@"tray.full" title:LCLocalized(@"Sources are empty") detail:nil actionTitle:LCLocalized(@"Add Source")];
            empty.actionButton.accessibilityLabel = LCLocalized(@"Add Source");
            empty.actionHandler = ^{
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
            if (savedCount > 0) {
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
            [empty setRecommendedSourcesVisible:YES onSourcesChanged:nil];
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
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    LCSourceApp *app = _entries[indexPath.row];
    NSArray<LCSourceApp *> *group = [self mergedGroupForApp:app];
    LCUpdaterConfigureSourceAppCellWithSourceLabel(cell, app, _snapshot,
        _displayMap ?: @{}, self, _selectedSourceKey == nil,
        [self resolutionForApp:app],
        group ? LCLocalizedFormat(@"%lu sources", (unsigned long)group.count)
              : nil);
    // Chevron only without an action pill; pill + chevron is
    // redundant chrome.
    cell.accessoryType = cell.actionButton.hidden
        ? UITableViewCellAccessoryDisclosureIndicator
        : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_entries.count) {
        return;
    }
    [self openVersionsForApp:_entries[indexPath.row]];
}

#pragma mark UICollectionView

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)_entries.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    LCSourceApp *app = _entries[indexPath.item];
    BOOL showSource = _selectedSourceKey == nil;
    LCUpdaterTargetResolution *resolution = [self resolutionForApp:app];
    LCAppUpdateMatch *match = LCUpdaterMatchForSourceApp(_snapshot, app);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForSourceApp(_snapshot, app);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(app, _displayMap);
    NSString *version = LCUpdaterResolutionVersionString(
        resolution, app.latestVersion.displayVersion ?: LCLocalized(@"No Version Available"));
    __weak typeof(self) weakSelf = self;
    LCUpdaterBrowseGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"grid"
                                                                              forIndexPath:indexPath];
    // One meta line: status wins when it matters, else
    // "vX · size". Update gets blue meta + icon dot.
    NSString *plain = LCUpdaterGridPlainVersion(resolution, installed, version);
    LCSourceVersion *gridTarget =
        LCUpdaterTargetVersionForResolution(resolution);
    NSString *gridSize =
        LCFormatSize(gridTarget.size ?: gridTarget.displaySize);
    BOOL gridUnlock = !resolution.hasAllowedDownload &&
        (LCUpdaterAppNeedsUnlock(app) ||
         (showSource && LCUpdaterAppNeedsUnlock(match.lockedSourceApp)));
    NSString *gridMeta;
    UIColor *gridMetaColor = nil;
    BOOL gridUpdate = NO;
    if (gridUnlock) {
        gridMeta = LCLocalized(@"Unlock");
        gridMetaColor = [UIColor systemOrangeColor];
    } else if (resolution.state == LCUpdaterTargetStateUpdate) {
        gridMeta = [NSString stringWithFormat:@"→ %@", plain];
        gridMetaColor = [UIColor systemBlueColor];
        gridUpdate = YES;
    } else if (resolution.state == LCUpdaterTargetStateCurrent) {
        gridMeta = [plain hasPrefix:@"v"] ? plain
            : [NSString stringWithFormat:@"v%@", plain];
    } else if (resolution.state == LCUpdaterTargetStateInstall) {
        gridMeta = gridSize.length
            ? [NSString stringWithFormat:@"v%@ · %@", plain, gridSize]
            : [NSString stringWithFormat:@"v%@", plain];
    } else {
        gridMeta = LCUpdaterResolutionGridStatus(resolution, installed);
    }
    [cell configureName:app.name
                   meta:gridMeta
              metaColor:gridMetaColor
            updateBadge:gridUpdate
           currentBadge:resolution.state == LCUpdaterTargetStateCurrent
                iconURL:app.iconURL
                   icon:installed.icon];
    [cell setDetailsAccessibilityLabel:LCUpdaterDetailsAccessibilityLabel(
        app.name, version, resolution, installed, nil,
        showSource ? identity : nil)];
    cell.detailsHandler = ^{
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (controller) {
            [controller openVersionsForApp:app];
        }
    };
    return cell;
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [collectionView deselectItemAtIndexPath:indexPath animated:YES];
    if (indexPath.item >= (NSInteger)_entries.count) {
        return;
    }
    [self openVersionsForApp:_entries[indexPath.item]];
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)layout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat available = collectionView.bounds.size.width - 32; // section insets
    NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
    CGFloat spacing = 12 * (CGFloat)(columns - 1);
    CGFloat width = floor((available - spacing) / (CGFloat)columns);
    return CGSizeMake(MAX(width, 1), LCUpdaterGridCellHeight(width));
}

@end

#pragma mark - Link GitHub repo

@implementation LCUpdaterBindViewController {
    LCGitHubRepo *_repo;
    NSArray<LCInstalledApp *> *_installed;
}
- (instancetype)initWithRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _repo = repo;
        _installed = [installed copy] ?: @[];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Link App");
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
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"b"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"b"];
        cell.detailTextLabel.numberOfLines = 2;
    }
    if (indexPath.section == 0) {
        cell.textLabel.text = _repo.bundleIdentifier.length ? _repo.bundleIdentifier : LCLocalized(@"Not Linked");
        cell.detailTextLabel.text = LCLocalized(@"Tap to unlink");
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.textColor = _repo.bundleIdentifier.length ? [UIColor labelColor] : [UIColor secondaryLabelColor];
        return cell;
    }
    LCInstalledApp *app = _installed[indexPath.row];
    cell.textLabel.text = app.displayName;
    cell.detailTextLabel.text = app.secondaryLabel;
    cell.textLabel.textColor = [UIColor labelColor];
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
    NSArray<NSDictionary *> *_newEntries;
    /// Single entered repo that is already configured: Add stays
    /// enabled so re-entering a mis-added tweak repo offers
    /// Import as Tweak instead of a disabled-button dead end.
    NSString *_duplicateGitHubRepo;
    BOOL _checkingRepo; // unified-import detection in flight
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Add Source");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:LCLocalized(@"Cancel") style:UIBarButtonItemStylePlain
                             target:self action:@selector(cancel)];
    _addItem = [[UIBarButtonItem alloc]
        initWithTitle:LCLocalized(@"Add")
                style:UIBarButtonItemStyleDone
               target:self action:@selector(confirm)];
    _addItem.enabled = NO;
    self.navigationItem.rightBarButtonItem = _addItem;


    _segmented = [[UISegmentedControl alloc] initWithItems:@[
        LCLocalized(@"Manual"), LCLocalized(@"Pasteboard")]];
    _segmented.selectedSegmentIndex = 0;
    [_segmented addTarget:self action:@selector(segmentChanged)
         forControlEvents:UIControlEventValueChanged];

    _textView = [[UITextView alloc] init];
    LCUpdaterHideScrollEdgeEffects(_textView);
    _textView.font = LCScaledFont(15, UIFontWeightRegular);
    _textView.adjustsFontForContentSizeCategory = YES;
    _textView.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _textView.autocorrectionType = UITextAutocorrectionTypeNo;
    _textView.keyboardType = UIKeyboardTypeURL;
    _textView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    _textView.layer.cornerRadius = 16;
    _textView.layer.cornerCurve = kCACornerCurveContinuous;
    _textView.textContainerInset = UIEdgeInsetsMake(10, 8, 10, 8);
    _textView.delegate = self;
    _textView.accessibilityLabel = LCLocalized(@"JSON source or GitHub repository");
    _placeholder = [[UILabel alloc] init];
    _placeholder.text = LCLocalized(@"One source per line: https://example.com/apps.json or owner/repo");
    _placeholder.font = _textView.font;
    _placeholder.textColor = [UIColor placeholderTextColor];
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
    _previewView.font = LCScaledFont(13, UIFontWeightRegular);
    _previewView.textColor = [UIColor secondaryLabelColor];
    _previewView.adjustsFontForContentSizeCategory = YES;
    _previewView.editable = NO;
    _previewView.backgroundColor = [UIColor clearColor];
    _previewView.textContainerInset = UIEdgeInsetsZero;
    _previewView.textContainer.lineFragmentPadding = 0;
    _errorLabel = [[UILabel alloc] init];
    _errorLabel.font = LCScaledFont(13, UIFontWeightRegular);
    _errorLabel.textColor = [UIColor systemRedColor];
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
    [_recommendedView refreshState];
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
        _textView.text = clipboard ?: @"";
        if (![clipboard stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]].length) {
            _errorLabel.text = LCLocalized(@"Clipboard is empty or has no text.");
            _errorLabel.hidden = NO;
        }
        [_textView resignFirstResponder];
    } else {
        _textView.text = _manualText ?: @"";
        [_textView becomeFirstResponder];
    }
    [self updatePreview];
}
- (void)textViewDidChange:(UITextView *)textView {
    if (_segmented.selectedSegmentIndex == 0) {
        _manualText = textView.text;
    }
    _errorLabel.hidden = YES;
    [self updatePreview];
}
- (void)updatePreview {
    _placeholder.hidden = _textView.text.length > 0;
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
        LCUpdaterDetectSourcesInText(_textView.text ?: @"");
    LCUpdaterSourceListClassification *classified =
        LCUpdaterClassifySourceEntries(parsed.entries, existingKeys);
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
- (void)confirm {
    if (_checkingRepo) {
        return;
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
    [self setCheckingRepo:YES];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] checkGitHubRepoAssets:repo
        completion:^(LCUpdaterRepoAssetOptions assets, NSError *error) {
        LCUpdaterAddSourceViewController *controller = weakSelf;
        if (!controller || !controller.view.window ||
            controller.isBeingDismissed ||
            controller.navigationController.isBeingDismissed) {
            // Sheet cancelled while checking: nothing was added,
            // and presenting a route card on a dismissed sheet
            // would lose it (or resurrect the sheet).
            return;
        }
        [controller setCheckingRepo:NO];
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
    [self setCheckingRepo:YES];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] checkGitHubRepoAssets:repo
        completion:^(LCUpdaterRepoAssetOptions assets, NSError *error) {
        LCUpdaterAddSourceViewController *controller = weakSelf;
        if (!controller || !controller.view.window ||
            controller.isBeingDismissed ||
            controller.navigationController.isBeingDismissed) {
            return;
        }
        [controller setCheckingRepo:NO];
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
    NSUInteger added = 0;
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    for (NSDictionary *entry in entries) {
        NSError *error = nil;
        if ([entry[LCUpdaterSourceEntryKindKey]
                isEqualToString:LCUpdaterSourceEntryKindGitHub]) {
            error = [[LCUpdaterService sharedService]
                addGitHubRepoFromInput:entry[LCUpdaterSourceEntryValueKey]];
        } else {
            error = [[LCUpdaterService sharedService]
                addJSONSourceURLString:entry[LCUpdaterSourceEntryValueKey]];
        }
        if (error) {
            [failures addObject:[NSString stringWithFormat:@"%@: %@",
                entry[LCUpdaterSourceEntryValueKey] ?: @"",
                LCUpdaterLocalizedErrorMessage(error) ?: @""]];
        } else {
            added++;
        }
    }
    if (added > 0 && failures.count == 0) {
        LCUpdaterNotifyHaptic(YES);
        [self dismissViewControllerAnimated:YES completion:^{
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
              (unsigned long)added, (unsigned long)failures.count,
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
    nav.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    nav.view.opaque = YES;
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = nav.sheetPresentationController;
        sheet.detents = @[UISheetPresentationControllerDetent.largeDetent,
                          UISheetPresentationControllerDetent.mediumDetent];
        sheet.prefersGrabberVisible = YES;
    }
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
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:title message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
        style:UIAlertActionStyleDefault handler:nil]];
    LCUpdaterPresentResult(host, alert);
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
        NSUInteger added = 0;
        NSMutableArray<NSString *> *failures = [NSMutableArray array];
        for (NSDictionary *entry in addedEntries) {
            NSError *error = nil;
            if ([entry[LCUpdaterSourceEntryKindKey]
                    isEqualToString:LCUpdaterSourceEntryKindGitHub]) {
                error = [[LCUpdaterService sharedService]
                    addGitHubRepoFromInput:
                        entry[LCUpdaterSourceEntryValueKey]];
            } else {
                error = [[LCUpdaterService sharedService]
                    addJSONSourceURLString:
                        entry[LCUpdaterSourceEntryValueKey]];
            }
            if (!error) {
                added++;
            } else {
                [failures addObject:[NSString stringWithFormat:@"%@: %@",
                    entry[LCUpdaterSourceEntryValueKey] ?: @"",
                    LCUpdaterLocalizedErrorMessage(error) ?: @""]];
            }
        }
        if (added > 0) {
            LCUpdaterRefreshAfterSourceChange();
        }
        LCUpdaterShowSourceListAlert(controller,
            LCLocalized(@"Import Sources"),
            failures.count
                ? LCLocalizedFormat(
                      @"Sources added: %lu, failed: %lu\n%@",
                      (unsigned long)added,
                      (unsigned long)failures.count,
                      [failures componentsJoinedByString:@"\n"])
                : LCLocalizedFormat(@"Sources added: %lu",
                      (unsigned long)added),
            added > 0 && failures.count == 0);
    }];
    confirm.enabled = classified.addedEntries.count > 0;
    [alert addAction:confirm];
    alert.preferredAction = confirm.enabled ? confirm : nil;
    LCUpdaterPresentFromHost(host, alert);
}

