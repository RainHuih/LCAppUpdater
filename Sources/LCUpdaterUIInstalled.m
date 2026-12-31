// LCAppUpdater — Installed tab UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - Installed tab

/// Description collapse is by rendered lines, not
/// characters (Versions parity): >500 characters that fit
/// in 6 lines showed a Show More that changed nothing,
/// and <=500 characters of short lines displayed in
/// full. Plain-text measure at the cell font; markdown
/// styling shifts it by a line at most. Width <= 0 (not
/// laid out yet) keeps the old character fallback.
static BOOL LCDescriptionExceedsCollapsedLines(
    NSString *text, CGFloat width) {
    if (!text.length) {
        return NO;
    }
    if (width < 1.0) {
        return text.length > 500;
    }
    UIFont *font = LCScaledFont(14, UIFontWeightRegular);
    CGRect rect = [text boundingRectWithSize:
        CGSizeMake(width, CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin |
                NSStringDrawingUsesFontLeading
        attributes:@{NSFontAttributeName: font}
        context:nil];
    return ceil(CGRectGetHeight(rect) / font.lineHeight) > 6;
}

static BOOL LCUpdaterStringContainsQuery(NSString *value, NSString *query) {
    if (query.length == 0) {
        return YES;
    }
    // Case-insensitive search on the normalized field instead
    // of allocating a lowercase copy per field per item.
    NSString *field = LCUpdaterNormalizeBrowseSearchableField(value);
    return field.length > 0 &&
        [field rangeOfString:query
                     options:NSCaseInsensitiveSearch].location !=
            NSNotFound;
}

/// Incremental FNV mixers: reloadContent's identity/
/// content keys used to build O(N) formatted strings on
/// the main thread per publish/search frame (plus a
/// canonical source-key derivation per item for the
/// display identity). Hashing fields in place allocates
/// nothing; the display identity is covered by the
/// snapshot display signature mixed into the metrics
/// header (another source appearing/renaming moves the
/// sealed signature, width/layout already ride metrics).
static uint64_t LCUpdaterMixString(uint64_t hash, NSString *value) {
    hash ^= (uint64_t)value.length;
    hash *= 1099511628211ULL;
    hash ^= (uint64_t)[value hash];
    hash *= 1099511628211ULL;
    return hash;
}
static uint64_t LCUpdaterMixUInt(uint64_t hash, uint64_t value) {
    hash ^= value + 0x9e3779b97f4a7c15ULL;
    hash *= 1099511628211ULL;
    return hash;
}

/// Compact hash of every version's target-relevant fields.
/// Content keys keyed only latestVersion, but resolution may
/// target a non-latest version (prerelease/compat/channel),
/// so a correction to that version deduped the repaint away.
static NSUInteger LCUpdaterVersionsTargetHash(
    NSArray<LCSourceVersion *> *versions) {
    uint64_t hash = 1469598103934665603ULL;
    hash = LCUpdaterMixUInt(hash, versions.count);
    for (LCSourceVersion *version in versions ?: @[]) {
        hash = LCUpdaterMixString(hash, version.version);
        hash = LCUpdaterMixString(hash, version.buildVersion);
        hash = LCUpdaterMixString(hash, version.displayVersion);
        hash = LCUpdaterMixString(hash,
            version.downloadURL.absoluteString);
        hash = LCUpdaterMixUInt(hash,
            (version.size ?: version.displaySize)
                .unsignedLongLongValue);
        hash = LCUpdaterMixUInt(hash, version.prerelease ? 1 : 0);
        hash = LCUpdaterMixUInt(hash, (uint64_t)
            [version.releaseDate timeIntervalSinceReferenceDate]);
        hash = LCUpdaterMixString(hash, version.assetSHA256);
    }
    return (NSUInteger)hash;
}

static BOOL LCUpdaterMatchMatchesQuery(LCAppUpdateMatch *match, NSString *query) {
    NSString *normalized = LCUpdaterNormalizeBrowseQuery(query).lowercaseString;
    return LCUpdaterStringContainsQuery(match.installed.displayName, normalized) ||
           LCUpdaterStringContainsQuery(match.installed.bundleIdentifier, normalized) ||
           LCUpdaterStringContainsQuery(match.sourceApp.sourceName, normalized);
}


typedef NS_ENUM(NSInteger, LCUpdaterInstalledFilter) {
    LCUpdaterInstalledFilterAll = 0,
    LCUpdaterInstalledFilterUpdates,
    LCUpdaterInstalledFilterLatest,
    LCUpdaterInstalledFilterUnmatched,
};

/// Table section identity. The grid stays flat (updates
/// first, via the grouped _items order) so its index paths
/// keep mapping 1:1 onto _items; only the table is sectioned.
typedef NS_ENUM(NSInteger, LCUpdaterInstalledSectionKind) {
    LCUpdaterInstalledSectionUpdates = 0,
    LCUpdaterInstalledSectionUpToDate,
    LCUpdaterInstalledSectionUnmatched,
    LCUpdaterInstalledSectionHero,
    LCUpdaterInstalledSectionAlsoWaiting,
    LCUpdaterInstalledSectionSelf,
};

/// Recent search queries (max 8), shared by Installed/Sources.
/// Shown as search suggestions when the field is empty (iOS 16+);
/// saved on Search button / dismiss with a non-empty query.
static NSString *const kLCUpdaterSearchHistoryKey = @"LCAppUpdaterSearchHistory";
/// Per-source app list sort (Settings source management detail),
/// stored with the browse sort values but under its own key, so
/// sorting one source's apps does not reorder the Sources tab.
NSString *const kLCUpdaterSourceDetailSortKey =
    @"LCAppUpdaterSourceDetailSort";
static NSArray<NSString *> *LCUpdaterSearchHistory(void) {
    NSArray *stored = [[NSUserDefaults standardUserDefaults]
        arrayForKey:kLCUpdaterSearchHistoryKey];
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (id item in stored) {
        if ([item isKindOfClass:[NSString class]] && [item length]) {
            [result addObject:item];
        }
    }
    return result;
}
void LCUpdaterRecordSearchQuery(NSString *query) {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length < 2) return;
    NSMutableArray<NSString *> *history =
        [LCUpdaterSearchHistory() mutableCopy];
    [history removeObject:trimmed];
    [history insertObject:trimmed atIndex:0];
    while (history.count > 8) [history removeLastObject];
    [[NSUserDefaults standardUserDefaults] setObject:history
                                              forKey:kLCUpdaterSearchHistoryKey];
}
void LCUpdaterApplySearchSuggestions(UISearchController *search) {
    if (@available(iOS 16.0, *)) {
        NSMutableArray<UISearchSuggestionItem *> *items = [NSMutableArray array];
        for (NSString *query in LCUpdaterSearchHistory()) {
            UISearchSuggestionItem *item =
                [[UISearchSuggestionItem alloc] initWithLocalizedSuggestion:query];
            item.representedObject = query;
            [items addObject:item];
        }
        search.searchSuggestions = items;
    }
}


/// Installed page, rebuilt to mirror Sources: status filter dropdown,
/// one-row sort/layout/count toolbar, list/grid layouts sharing
/// the browse layout preference. Tap opens version history; the list
/// Detail header gear and long-press context menu open the Manage page.
/// C08 diffing key (see Browse): stable identity per item,
/// occurrence-suffixed for duplicates.
static uint64_t LCUpdaterInstalledItemKeysHash(NSArray *items) {
    uint64_t hash = 1469598103934665603ULL;
    hash = LCUpdaterMixUInt(hash, items.count);
    // Occurrence suffix for duplicates, as a running
    // per-identity count mixed in order (no key strings).
    NSMutableDictionary<NSString *, NSNumber *> *seen =
        [NSMutableDictionary dictionary];
    for (id item in items ?: @[]) {
        LCInstalledApp *installed = [item isKindOfClass:
            [LCAppUpdateMatch class]]
            ? ((LCAppUpdateMatch *)item).installed
            : (LCInstalledApp *)item;
        // Dictionary key is the one unavoidable string;
        // bundlePath is already a string, reuse it when
        // present instead of formatting a composite.
        NSString *base = installed.bundlePath.length
            ? installed.bundlePath
            : [NSString stringWithFormat:@"%@|%@",
                installed.bundleIdentifier ?: @"",
                installed.folderName ?: @""];
        NSUInteger n = seen[base].unsignedIntegerValue;
        seen[base] = @(n + 1);
        hash = LCUpdaterMixUInt(hash,
            [item isKindOfClass:[LCAppUpdateMatch class]] ? 1 : 0);
        hash = LCUpdaterMixString(hash, installed.bundlePath);
        hash = LCUpdaterMixString(hash,
            installed.bundleIdentifier);
        hash = LCUpdaterMixString(hash, installed.folderName);
        hash = LCUpdaterMixUInt(hash, n);
    }
    return hash;
}

/// Content counterpart (see Browse): rendered name/versions/
/// icon/state. Identity+content unchanged -> skip reload.
static uint64_t LCUpdaterInstalledContentKeysHash(
    NSArray *items, NSString *metrics) {
    uint64_t hash = 1469598103934665603ULL;
    hash = LCUpdaterMixString(hash, metrics);
    hash = LCUpdaterMixUInt(hash, items.count);
    for (id item in items ?: @[]) {
        LCAppUpdateMatch *match = [item isKindOfClass:
            [LCAppUpdateMatch class]] ? item : nil;
        LCInstalledApp *installed = match
            ? match.installed : (LCInstalledApp *)item;
        LCSourceApp *source = match.sourceApp;
        hash = LCUpdaterMixString(hash, installed.displayName);
        hash = LCUpdaterMixString(hash, installed.version);
        hash = LCUpdaterMixString(hash, installed.buildVersion);
        hash = LCUpdaterMixString(hash, installed.remark);
        hash = LCUpdaterMixUInt(hash,
            (installed.isHidden ? 1 : 0) |
            (installed.isLocked ? 2 : 0) |
            (match.hasUpdate ? 4 : 0) |
            (match.ignored ? 8 : 0) |
            (match.bound ? 16 : 0) |
            (installed.hasIcon ? 32 : 0) |
            (source.latestVersion.prerelease ? 64 : 0));
        hash = LCUpdaterMixString(hash, source.name);
        hash = LCUpdaterMixString(hash,
            source.latestVersion.displayVersion);
        hash = LCUpdaterMixString(hash,
            source.latestVersion.buildVersion);
        hash = LCUpdaterMixString(hash,
            source.latestVersion.downloadURL.absoluteString);
        hash = LCUpdaterMixString(hash, source.sourceName);
        hash = LCUpdaterMixString(hash, source.developerName);
        hash = LCUpdaterMixString(hash,
            source.iconURL.absoluteString);
        hash = LCUpdaterMixUInt(hash, match.allVersions.count);
        hash = LCUpdaterMixUInt(hash,
            (source.latestVersion.size ?:
                source.latestVersion.displaySize)
                .unsignedLongLongValue);
        hash = LCUpdaterMixUInt(hash, (uint64_t)
            [source.latestVersion.releaseDate
                timeIntervalSinceReferenceDate]);
        // All versions, not just latest: the resolution
        // target (rendered version/size/pill) may be any of
        // them, and the aggregate allVersions may differ
        // from the representative source's own list.
        hash = LCUpdaterMixUInt(hash,
            LCUpdaterVersionsTargetHash(source.versions));
        hash = LCUpdaterMixUInt(hash,
            LCUpdaterVersionsTargetHash(match.allVersions));
    }
    return hash;
}

@implementation LCUpdaterInstalledViewController {
    LCUpdaterSnapshot *_snapshot;
    NSString *_lastDisplaySignature;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    UISearchController *_search;
    UISearchBar *_searchBar;
    UISearchBar *_embeddedSearchBar;
    LCUpdaterInstalledFilter _filter;
    BOOL _sortByName;
    LCUpdaterBrowseLayout _layout;
    id<LCUpdaterPreferenceStorage> _preferenceStorage;
    NSArray *_items;
    /// Grouped view of _items for the table: _sections[i]
    /// holds the rows of section i, _sectionKinds[i] its
    /// LCUpdaterInstalledSectionKind. _items is always the
    /// concatenation of _sections (updates first), which is
    /// what the flat grid renders.
    NSArray<NSArray *> *_sections;
    NSArray<NSNumber *> *_sectionKinds;
    NSUInteger _counts[4];
    UIView *_headerContainer;
    UIView *_pageHeader;
    BOOL _pageHeaderSkeleton;
    NSString *_lastWarningToastText;
    NSDate *_lastWarningToastAt;
    NSUInteger _warningToastGeneration;
    NSUInteger _warningToastOffWindowRetries;
    UIButton *_filterMenuButton;
    UIButton *_directDownloadButton;
    LCUpdaterSortLayoutControl *_sortLayoutControl;
    UITableView *_tableView;
    UICollectionView *_collectionView;
    UIRefreshControl *_tableRefresh;
    UIRefreshControl *_collectionRefresh;
    CGFloat _lastLayoutWidth;
    LCUpdaterTopBarCollapser *_topCollapser;
    BOOL _autoLinkInFlight;
    CGFloat _cachedRowHeight;
    NSString *_cachedRowHeightCategory;
    NSSet *_updateMatchSet;
    LCUpdaterSnapshot *_updateMatchSetSnapshot;
    // C08 per-surface reload signatures: each surface remembers
    // the identity/content it last rendered, so switching
    // layout only repaints what that surface actually missed
    // (skip / visible-rows / full) instead of a stale flag
    // forcing full reloadData + layoutIfNeeded on every switch.
    // Hashes, not the key arrays (see
    // LCUpdaterInstalledKeysHash); 0 = surface never rendered.
    uint64_t _lastTableItemKeysHash;
    uint64_t _lastTableContentKeysHash;
    uint64_t _lastTableSectionKindsHash;
    uint64_t _lastCollectionItemKeysHash;
    uint64_t _lastCollectionContentKeysHash;
    // Table row-model cache: derived strings/attributed meta
    // per item pointer, stamped by snapshot/displayMap/state/
    // language/category/width. cellForRow rebuilt resolution
    // strings + meta + accessibility text on every dequeue.
    NSMutableDictionary<NSValue *, NSDictionary *> *_rowModelCache;
    NSString *_rowModelStamp;
    // Grid counterpart: cellForItem rebuilt resolution +
    // meta/accessibility strings on every dequeue.
    NSMutableDictionary<NSValue *, NSDictionary *> *_gridModelCache;
    NSString *_gridModelStamp;
    BOOL _scrollToTopOnNextReload;
    NSUInteger _searchGeneration;
    NSString *_lastFilterMenuSignature;
    // Manual-refresh spinner ownership, mirroring Browse:
    // only the owning refresh's completion (or watchdog)
    // may end the spinner.
    BOOL _manualRefreshInFlight;
    NSUInteger _manualRefreshGeneration;
    /// Set when we end a refresh control that was actually
    /// spinning; the next reload/clamp consumes it to
    /// animate the overscroll clamp instead of jumping.
    BOOL _overscrollClampAnimatedPending;
    /// Unpublished disk-cache paint (see Browse): display
    /// only, replaced by the first publish.
    BOOL _provisionalSnapshot;
    BOOL _contentLoadInFlight;
    NSDate *_lastContentLoadCompletion;
    LCUpdaterSnapshotApplyGate _snapshotGate;
    NSString *_lastWarningHeaderSignature;
    // Async search rebuild token + hashes precomputed
    // off-main for the exact items/metrics they describe.
    NSUInteger _rebuildItemsToken;
    NSArray *_precomputedHashItems;
    NSString *_precomputedHashMetrics;
    uint64_t _precomputedItemKeysHash;
    uint64_t _precomputedContentKeysHash;
    // Row-model stamp cache: rebuilt once per reloadContent
    // instead of per cell (string format + defaults read).
    NSString *_cachedRowModelStamp;
    BOOL _rowModelStampDirty;
    /// Language the chrome was last rendered in (Browse
    /// parity): a backup-restore/Gist change while covered
    /// must repaint title/menus/search and visible rows,
    /// not just dirty the row-model stamp (visible cells
    /// kept the old language, scrolled-in rows the new).
    NSString *_chromeLanguageToken;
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
    self.title = LCUpdaterIsNativeEmbedded(self)
        ? nil : LCLocalized(@"Installed");
    self.view.backgroundColor = LCUpdaterPaperColor();
    if (!LCUpdaterIsNativeEmbedded(self)) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    }
    [self refreshNavigationButtons];
    BOOL nativeEmbedded = LCUpdaterIsNativeEmbedded(self);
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
    // Locked prototype density (Updates only, cap 1.0):
    // search field h40 r16, fixed 14pt, no DT growth.
    // The shared style sets LCScaledFont(16) +
    // adjustsFontForContentSizeCategory, which double-
    // scales and let the system field reach ~51pt.
    NSMutableSet<UISearchBar *> *lockedBars =
        [NSMutableSet set];
    if (_searchBar) { [lockedBars addObject:_searchBar]; }
    if (_embeddedSearchBar) {
        [lockedBars addObject:_embeddedSearchBar];
    }
    for (UISearchBar *bar in lockedBars) {
        bar.maximumContentSizeCategory =
            UIContentSizeCategoryLarge;
        UITextField *field = bar.searchTextField;
        field.font = [UIFont systemFontOfSize:14
                                       weight:UIFontWeightRegular];
        field.adjustsFontForContentSizeCategory = NO;
        field.maximumContentSizeCategory =
            UIContentSizeCategoryLarge;
        // Field height is NOT pinned: frame-managed inside
        // UISearchBar, pinning collapsed it invisible
        // (2026-12-31). Bar/row height 40 governs.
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
    _layout = LCUpdaterLoadInstalledLayout(_preferenceStorage);
    _items = @[];
    _sections = @[];
    _sectionKinds = @[];
    _headerContainer = [[UIView alloc] init];
    _headerContainer.translatesAutoresizingMaskIntoConstraints = NO;
    _pageHeader = LCUpdaterPageHeaderViewWithInsets(
        LCLocalized(@"Updates"), LCLocalized(@"Updates"), nil,
        4, 2);
    _pageHeader.translatesAutoresizingMaskIntoConstraints = NO;
    // Status-filter dropdown + sort/layout control live on the
    // search row (Hui 2026-12-25, same as Browse); counts are
    // in the dropdown menu. Modal mode keeps a controls-only row.
    _filterMenuButton = LCUpdaterMakeAppListMenuButton(
        LCLocalized(@"Filter and Sort"),
        LCLocalized(@"Opens filter and sort options"));
    _sortLayoutControl = [[LCUpdaterSortLayoutControl alloc] init];
    [self refreshFilterMenu];
    // Updates search row + plus (Hui 2026-12-31,
    // supersedes search-only): plus opens import IPA /
    // add source, same 36 round button as Discover.
    UIButton *addButton = nil;
    if (nativeEmbedded) {
        addButton = LCUpdaterMakeGroupedPlusButton(
            [NSString stringWithFormat:@"%@ / %@",
                LCLocalized(@"Add Source"),
                LCLocalized(@"Import")]);
        [addButton addTarget:self
            action:@selector(presentPlusSheet)
            forControlEvents:UIControlEventTouchUpInside];
    }
    // Local temps: out-params are __autoreleasing, ivars are
    // __strong; passing &_tableView directly is an ARC error.
    UIStackView *topStack = nil;
    LCUpdaterTopBarCollapser *topCollapser = nil;
    LCUpdaterInstallAppListTopStack(self, nativeEmbedded, _searchBar,
        _filterMenuButton, _sortLayoutControl, addButton,
        _headerContainer, nil, _pageHeader, 8,
        &topStack, &topCollapser);
    _topCollapser = topCollapser;
    UITableView *tableView = nil;
    UICollectionView *collectionView = nil;
    UIRefreshControl *tableRefresh = nil;
    UIRefreshControl *collectionRefresh = nil;
    LCUpdaterInstallAppListSurfaces(self, topStack, 60, 24,
        &tableView, &collectionView,
        &tableRefresh, &collectionRefresh);
    _tableView = tableView;
    _tableView.sectionHeaderTopPadding = 0;
    _tableView.sectionFooterHeight = 0;
    _tableView.estimatedSectionFooterHeight = 0;
    _collectionView = collectionView;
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
    if (!_snapshot) {
        // First paint from the on-disk caches, then a TTL-respecting
        // background refresh. A full manualRefresh here re-downloaded
        // every source while the page sat on "Reading Installed Apps".
        __weak typeof(self) weakSelf = self;
        _contentLoadInFlight = YES;
        [[LCUpdaterService sharedService]
            loadCachedSnapshotWithCompletion:^(LCUpdaterSnapshot *cached) {
                LCUpdaterInstalledViewController *controller = weakSelf;
                if (cached) {
                    [controller applyProvisionalSnapshot:cached];
                }
                [[LCUpdaterService sharedService]
                    refreshAllIfNeededWithCompletion:^(LCUpdaterSnapshot *snapshot) {
                        LCUpdaterInstalledViewController *inner = weakSelf;
                        if (inner) {
                            inner->_contentLoadInFlight = NO;
                            inner->_lastContentLoadCompletion =
                                [NSDate date];
                        }
                        if (snapshot == [LCUpdaterService
                                sharedService].latestSnapshot) {
                            [[LCUpdaterUI sharedUI]
                                updateBadgeWithSnapshot:snapshot];
                        }
                        [weakSelf applySnapshot:snapshot];
                    }];
            }];
    }
    _chromeLanguageToken = [self installedLanguageToken];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(selfUpdateChanged:)
                                                 name:LCUpdaterSelfUpdateDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
    // Language changed while this page is visible
    // (background Gist sync): viewWillAppear never runs,
    // so chrome stayed stale until the next appear
    // (batch5 MINOR-5, Browse sibling).
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(defaultsDidChange:)
                                                 name:NSUserDefaultsDidChangeNotification
                                               object:[NSUserDefaults standardUserDefaults]];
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
            [strongSelf installedLanguageToken];
        if (!strongSelf->_chromeLanguageToken ||
            [languageToken isEqualToString:
                strongSelf->_chromeLanguageToken]) {
            return;
        }
        strongSelf->_chromeLanguageToken = languageToken;
        [strongSelf refreshLocalizedChrome];
    });
}
- (NSString *)installedLanguageToken {
    return [NSString stringWithFormat:@"%@|%@",
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
        LCUpdaterUILocale().localeIdentifier ?: @""];
}
/// Re-render localized chrome after a language change
/// that did not rebuild the page (backup restore / Gist
/// sync while covered). Visible rows repaint through
/// reloadContent: the content metrics key carries the
/// language, so the content hash moves and the visible
/// surface reloads instead of mixing old visible cells
/// with new-language scrolled-in rows.
- (void)refreshLocalizedChrome {
    BOOL nativeEmbedded = LCUpdaterIsNativeEmbedded(self);
    self.title = nativeEmbedded
        ? nil : LCLocalized(@"Installed");
    if (!nativeEmbedded) {
        self.navigationItem.leftBarButtonItem =
            LCSymbolBarItem(@"xmark", LCLocalized(@"Close"),
                            self, @selector(close));
    }
    [self refreshNavigationButtons];
    _filterMenuButton.accessibilityLabel =
        LCLocalized(@"Filter and Sort");
    _filterMenuButton.accessibilityHint =
        LCLocalized(@"Opens filter and sort options");
    _directDownloadButton.accessibilityLabel =
        [NSString stringWithFormat:@"%@ / %@",
            LCLocalized(@"Download IPA from URL"),
            LCLocalized(@"Import IPA from File")];
    _directDownloadButton.menu = [self directImportMenu];
    _searchBar.placeholder =
        LCLocalized(@"Search installed apps");
    @try {
        [_searchBar setValue:LCLocalized(@"Cancel")
                      forKey:@"cancelButtonText"];
    } @catch (__unused NSException *exception) {
    }
    [self refreshFilterMenu];
    [self refreshControlMenus];
    [self refreshWarningHeader];
    [self reloadContent];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    _rowModelStampDirty = YES;
    LCUpdaterSyncRootNavigationBar(self, YES, animated);
    [_topCollapser expandAnimated:NO];
    NSString *languageToken = [self installedLanguageToken];
    BOOL languageChanged = _chromeLanguageToken &&
        ![languageToken isEqualToString:_chromeLanguageToken];
    if (languageChanged) {
        _chromeLanguageToken = languageToken;
    }
    LCUpdaterBrowseLayout layout = LCUpdaterLoadInstalledLayout(_preferenceStorage);
    BOOL layoutChanged = layout != _layout;
    if (layoutChanged) {
        // Layout changed on Browse while this page was
        // covered. reloadContent swaps the surface
        // synchronously (no async compute here, unlike
        // Browse); wrap it animation-free and scroll to
        // top like the on-page menu change, so no stale
        // layout/offset frame paints on tab switch.
        _layout = layout;
        _scrollToTopOnNextReload = YES;
        [UIView performWithoutAnimation:^{
            [self refreshControlMenus];
            [_collectionView.collectionViewLayout
                invalidateLayout];
            // Keep per-surface signatures: nil'ing them here
            // defeated the whole mechanism — every layout
            // switch back forced a full reloadData even when
            // that surface had already rendered exactly this
            // identity/content. reloadContent compares against
            // the target surface's own keys (metrics include
            // layout, so a genuinely stale surface repaints
            // visible rows; an unchanged one skips).
            [self reloadContent];
            if (!_tableView.hidden) {
                [_tableView layoutIfNeeded];
            } else {
                [_collectionView layoutIfNeeded];
            }
        }];
    }
    if (languageChanged) {
        [self refreshLocalizedChrome];
    }
    [self ensureContentLoaded];
}

/// Mirroring Browse: a snapshot that already existed at
/// viewDidLoad (Core's disk-cache publish) skipped the
/// cold load entirely, so an errored/stale source sat
/// unretried on Installed until a manual pull, however
/// often the page appeared. Complete-and-fresh returns;
/// anything else runs the throttled cache-first load.
- (void)ensureContentLoaded {
    if (_contentLoadInFlight || _manualRefreshInFlight ||
        _autoLinkInFlight) {
        return;
    }
    // Gate first: inside the 60 s throttle the freshness
    // scan below cannot change the outcome (no load either
    // way), so repeat appearances skip the saved-source
    // reads + status walk entirely.
    if (_lastContentLoadCompletion &&
        [[NSDate date]
            timeIntervalSinceDate:_lastContentLoadCompletion] < 60) {
        return;
    }
    if (_snapshot && !_provisionalSnapshot) {
        NSUInteger savedCount =
            [[LCUpdaterService sharedService] jsonSourceURLs].count +
            [[LCUpdaterService sharedService] gitHubRepos].count;
        NSUInteger statusCount = _snapshot.jsonStatuses.count +
            _snapshot.gitHubStatuses.count;
        if (statusCount >= savedCount) {
            NSTimeInterval ttl = LCUpdaterSourceCacheTTL();
            NSDate *now = [NSDate date];
            BOOL needsRetry = NO;
            for (NSArray<LCSourceStatus *> *statuses in
                 @[_snapshot.jsonStatuses ?: @[],
                   _snapshot.gitHubStatuses ?: @[]]) {
                for (LCSourceStatus *status in statuses) {
                    if (!status.enabled) {
                        continue;
                    }
                    if (status.errorMessage.length ||
                        !status.lastRefresh || ttl <= 0 ||
                        [now timeIntervalSinceDate:
                                 status.lastRefresh] >= ttl) {
                        needsRetry = YES;
                        break;
                    }
                }
                if (needsRetry) {
                    break;
                }
            }
            if (!needsRetry) {
                return;
            }
        }
    }
    _contentLoadInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService]
        loadCachedSnapshotWithCompletion:^(LCUpdaterSnapshot *cached) {
        LCUpdaterInstalledViewController *controller = weakSelf;
        if (cached) {
            [controller applyProvisionalSnapshot:cached];
        }
        [[LCUpdaterService sharedService]
            refreshAllIfNeededWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            LCUpdaterInstalledViewController *inner = weakSelf;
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
    // Snapshot applies deferred while covered / in a
    // transition flush now that the page has settled --
    // on the next runloop turn, not synchronously inside
    // the appearance frame (rebuild + reload there landed
    // in the pop transition's last frames). The flush's
    // own gates re-check visibility/scroll on arrival.
    if (_snapshotGate.pending && !_snapshotGate.scheduled) {
        _snapshotGate.scheduled = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterInstalledViewController *controller =
                weakSelf;
            if (!controller) { return; }
            controller->_snapshotGate.scheduled = NO;
            [controller flushPendingSnapshotApply];
        });
    }
}
/// Fixed itemSize (Browse parity): every grid item is
/// the same size, so the per-item delegate made flow
/// layout ask per item on every invalidate/reload.
/// Columns always from Grid: the collection only ever
/// renders the grid. Height follows Dynamic Type, so
/// metrics changes re-run this too.
- (void)updateGridItemSize {
    CGFloat width = self.view.bounds.size.width;
    if (width < 1.0 || !_collectionView) {
        return;
    }
    UICollectionViewFlowLayout *flow =
        (UICollectionViewFlowLayout *)
            _collectionView.collectionViewLayout;
    CGFloat available = width - 32;
    NSUInteger columns =
        LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayoutGrid);
    CGFloat spacing = 12 * (CGFloat)(columns - 1);
    CGFloat itemWidth =
        floor((available - spacing) / (CGFloat)columns);
    CGSize size = CGSizeMake(MAX(itemWidth, 1),
        LCUpdaterGridCellHeightLocked(MAX(itemWidth, 1)));
    if (!CGSizeEqualToSize(flow.itemSize, size)) {
        flow.itemSize = size;
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [_topCollapser refreshMetrics];
    CGFloat width = self.view.bounds.size.width;
    if (width >= 1.0 && fabs(width - _lastLayoutWidth) > 0.5) {
        _lastLayoutWidth = width;
        _rowModelStampDirty = YES;
        [self updateGridItemSize];
        [self refreshWarningHeader];
        [self refreshFilterMenu];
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
        [self updateGridItemSize];
        [self refreshWarningHeader];
        [self reloadContent];
    }
}
- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    if (self.isViewLoaded) {
        [self updateGridItemSize];
        [self refreshWarningHeader];
        [self reloadContent];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)close {
    [[LCUpdaterUI sharedUI] closeManagerFromController:self];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}

/// The pull-to-refresh spinner is owned by the manual
/// refresh (or auto-link refresh) that started it: only
/// its completion (or watchdog) may end it. An
/// intermediate snapshot landing mid-refresh must not
/// stop the spinner while the forced build still runs.
///
/// Ending a spinning control arms the animated overscroll
/// clamp: reloadContent's offset restore preserves the
/// exact captured offset (overscroll included, so
/// progressive applies mid-pull do not fight the user),
/// and writing that overscroll back after endRefreshing
/// cancelled UIKit's bounce-back, stranding a blank gap
/// between the summary row and the list. The clamp that
/// follows the reload (or stands alone on the dedupe /
/// content-key-skip / deferred paths) closes it.
- (void)endRefreshControls {
    if (_tableRefresh.isRefreshing ||
        _collectionRefresh.isRefreshing) {
        _overscrollClampAnimatedPending = YES;
    }
    [_tableRefresh endRefreshing];
    [_collectionRefresh endRefreshing];
}
- (void)endRefreshingUnlessManualRefreshInFlight {
    if (_manualRefreshInFlight) { return; }
    [self endRefreshControls];
}

/// Clamp one list back to its resting range: never above
/// -adjustedContentInset.top (the overscroll gap), and
/// pinned to that top when the content is shorter than
/// the viewport (no other resting offset exists). Long
/// content scrolled past the bottom is left alone here —
/// that can be a live bottom bounce; reloadContent's
/// restore already caps it after a reload. Never fights
/// an active pull: a manual refresh in flight, a spinning
/// control, or a finger still down (progressive /
/// provisional applies mid-pull) all skip the clamp, and
/// the refresh completion re-arms it.
- (void)clampOverscrollForScrollView:(UIScrollView *)scrollView
                      refreshControl:(UIRefreshControl *)refreshControl
                            animated:(BOOL)animated {
    if (!scrollView || _manualRefreshInFlight ||
        refreshControl.isRefreshing || scrollView.isDragging ||
        scrollView.isTracking) {
        return;
    }
    CGFloat minY = -scrollView.adjustedContentInset.top;
    CGFloat maxY = MAX(minY, scrollView.contentSize.height -
        CGRectGetHeight(scrollView.bounds) +
        scrollView.adjustedContentInset.bottom);
    CGFloat targetY = MAX(scrollView.contentOffset.y, minY);
    if (maxY <= minY + 0.5) {
        targetY = minY;
    }
    if (fabs(targetY - scrollView.contentOffset.y) <= 0.5) {
        return;
    }
    // Animate only closing the top gap on the visible
    // list; the hidden list and short-content pinning
    // settle instantly so a layout switch never reveals
    // a half-finished offset animation.
    BOOL animate = animated && !scrollView.hidden &&
        scrollView.window &&
        scrollView.contentOffset.y < minY - 0.5;
    [scrollView setContentOffset:
        CGPointMake(scrollView.contentOffset.x, targetY)
                        animated:animate];
}

/// Clamp both lists, consuming the just-ended-refresh
/// animation flag. Safe to call after every reload and
/// on snapshot paths that skip the reload entirely.
- (void)clampOverscrollOffsets {
    BOOL animated = _overscrollClampAnimatedPending;
    _overscrollClampAnimatedPending = NO;
    [self clampOverscrollForScrollView:_tableView
                        refreshControl:_tableRefresh
                              animated:animated];
    [self clampOverscrollForScrollView:_collectionView
                        refreshControl:_collectionRefresh
                              animated:animated];
}

- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    [self applySnapshot:snapshot provisional:NO];
}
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
    // Only the published snapshot may be shown, mirroring
    // Browse: a completion can hold an unpublished
    // disk-cache paint or a snapshot a newer publish
    // already superseded. Substitute the published one;
    // with nothing published yet, keep the current page
    // (rebuilt from the snapshot already held, so first
    // paint still shows its empty state) and let the
    // publish broadcast paint when it lands.
    LCUpdaterSnapshot *latest =
        [LCUpdaterService sharedService].latestSnapshot;
    if (provisional && latest) {
        provisional = NO;
        snapshot = latest;
    }
    if (!provisional &&
        !LCUpdaterSnapshotIsPublished(snapshot, latest)) {
        if (!latest) {
            _snapshotGate.pending = nil;
            [_topCollapser refreshMetrics];
            [self rebuildItems];
            [self refreshWarningHeader];
            [self reloadContent];
            [self endRefreshingUnlessManualRefreshInFlight];
            [self clampOverscrollOffsets];
            return;
        }
        snapshot = latest;
    }
    _snapshotGate.pending = nil;
    BOOL wasProvisional = _provisionalSnapshot;
    _provisionalSnapshot = provisional;
    NSString *signature = LCUpdaterSnapshotDisplaySignatureCached(snapshot);
    [_topCollapser refreshMetrics];
    // Published replaces provisional even with an
    // identical signature (see Browse): statusOfItem:
    // identity-checks against _snapshot.updates, which
    // must be the published snapshot's objects.
    if (LCUpdaterSnapshotApplyShouldDedupe(
            wasProvisional, provisional, signature,
            _lastDisplaySignature)) {
        // Badge-poll tick with no display change. Keep the old
        // snapshot object: displayed items are its objects and
        // statusOfItem: identity-checks against _snapshot.updates.
        // No reload follows, so close a refresh-end
        // overscroll gap here.
        [self endRefreshingUnlessManualRefreshInFlight];
        [self clampOverscrollOffsets];
        return;
    }
    _snapshot = snapshot;
    _lastDisplaySignature = signature;
    _displayMap = LCUpdaterSourceDisplayMap(snapshot);
    [self rebuildItems];
    [self refreshWarningHeader];
    [self reloadContent];
    LCLogInfo(@"Installed snapshot applied: %lu items, "
                 @"manualRefresh=%d",
                 (unsigned long)_items.count,
                 _manualRefreshInFlight);
    // Spinner ends after the reload, not before it (see
    // Browse): endRefreshing first started the bounce-back
    // animation that reloadContent's offset restore fought.
    [self endRefreshingUnlessManualRefreshInFlight];
    [self clampOverscrollOffsets];
}
- (LCUpdaterInstalledFilter)statusOfItem:(id)item {
    if (![item isKindOfClass:[LCAppUpdateMatch class]]) {
        return LCUpdaterInstalledFilterUnmatched;
    }
    // Set lookup, not containsObject: this runs per cell
    // (table + grid) and the linear scan made fast
    // scrolling O(rows x updates).
    if (_updateMatchSetSnapshot != _snapshot) {
        _updateMatchSetSnapshot = _snapshot;
        _updateMatchSet = [NSSet setWithArray:_snapshot.updates ?: @[]];
    }
    return [_updateMatchSet containsObject:item]
        ? LCUpdaterInstalledFilterUpdates : LCUpdaterInstalledFilterLatest;
}
/// Pure rebuild compute over captured inputs (filter +
/// group + optional name sort): runs on the main thread
/// for snapshot/filter/sort applies and off-main for
/// large-list search, where the full sort inside the
/// search frame froze typing/scrolling.
- (NSDictionary *)computeRebuildWithSnapshot:
        (LCUpdaterSnapshot *)snapshot
                                       query:(NSString *)rawQuery
                                      filter:
    (LCUpdaterInstalledFilter)filter
                                  sortByName:(BOOL)sortByName {
    NSString *query =
        LCUpdaterNormalizeBrowseQuery(rawQuery).lowercaseString;
    NSMutableArray *updates = [NSMutableArray array];
    NSMutableArray *latest = [NSMutableArray array];
    NSMutableArray *unmatched = [NSMutableArray array];
    for (LCAppUpdateMatch *match in snapshot.updates) {
        if (LCUpdaterMatchMatchesQuery(match, query)) { [updates addObject:match]; }
    }
    for (LCAppUpdateMatch *match in snapshot.upToDate) {
        if (LCUpdaterMatchMatchesQuery(match, query)) { [latest addObject:match]; }
    }
    for (LCInstalledApp *app in snapshot.unmatchedApps) {
        BOOL matches = LCUpdaterStringContainsQuery(app.displayName, query) ||
                       LCUpdaterStringContainsQuery(app.bundleIdentifier, query) ||
                       LCUpdaterStringContainsQuery(app.remark, query);
        if (matches) { [unmatched addObject:app]; }
    }
    NSUInteger visibleUpdates = 0;
    for (LCAppUpdateMatch *match in updates) {
        if (!match.ignored) {
            visibleUpdates++;
        }
    }
    NSArray<NSNumber *> *counts = @[
        @(updates.count + latest.count + unmatched.count),
        @(visibleUpdates), @(latest.count), @(unmatched.count)];
    // Grouping composes with filter/search/sort: the query
    // already narrowed each group above, the filter picks
    // which groups show, and name sort orders within a
    // group (never across groups). Empty groups omitted.
    // Ignored updates stay in Updates under All; the
    // Updates filter keeps excluding them, as before.
    NSMutableArray *visibleUpdateItems = [NSMutableArray array];
    for (LCAppUpdateMatch *match in updates) {
        if (!match.ignored) {
            [visibleUpdateItems addObject:match];
        }
    }
    if (sortByName) {
        NSComparator byName = ^NSComparisonResult(id a, id b) {
            NSString *nameA = [a isKindOfClass:
                [LCAppUpdateMatch class]]
                ? ((LCAppUpdateMatch *)a).installed.displayName
                : ((LCInstalledApp *)a).displayName;
            NSString *nameB = [b isKindOfClass:
                [LCAppUpdateMatch class]]
                ? ((LCAppUpdateMatch *)b).installed.displayName
                : ((LCInstalledApp *)b).displayName;
            return [nameA localizedStandardCompare:nameB];
        };
        [updates sortUsingComparator:byName];
        [visibleUpdateItems sortUsingComparator:byName];
        [latest sortUsingComparator:byName];
        [unmatched sortUsingComparator:byName];
    }
    NSMutableArray<NSArray *> *sections = [NSMutableArray array];
    NSMutableArray<NSNumber *> *kinds = [NSMutableArray array];
    void (^addSection)(NSArray *, LCUpdaterInstalledSectionKind) =
        ^(NSArray *group, LCUpdaterInstalledSectionKind kind) {
            if (group.count > 0) {
                [sections addObject:[group copy]];
                [kinds addObject:@(kind)];
            }
        };
    // Prototype inbox: first waiting update is the hero
    // card, the rest gather under Also waiting. Search
    // keeps the flat Updates section (results, not inbox).
    void (^addUpdateSections)(NSArray *) = ^(NSArray *group) {
        if (query.length || group.count == 0) {
            addSection(group, LCUpdaterInstalledSectionUpdates);
            return;
        }
        NSUInteger heroIndex = NSNotFound;
        for (NSUInteger i = 0; i < group.count; i++) {
            LCAppUpdateMatch *match = group[i];
            if (!match.ignored) { heroIndex = i; break; }
        }
        if (heroIndex == NSNotFound) {
            addSection(group, LCUpdaterInstalledSectionUpdates);
            return;
        }
        NSMutableArray *rest = [group mutableCopy];
        id hero = rest[heroIndex];
        [rest removeObjectAtIndex:heroIndex];
        addSection(@[hero], LCUpdaterInstalledSectionHero);
        addSection(rest, LCUpdaterInstalledSectionAlsoWaiting);
    };
    switch (filter) {
        case LCUpdaterInstalledFilterUpdates:
            addUpdateSections(visibleUpdateItems);
            break;
        case LCUpdaterInstalledFilterLatest:
            addSection(latest, LCUpdaterInstalledSectionUpToDate);
            break;
        case LCUpdaterInstalledFilterUnmatched:
            addSection(unmatched, LCUpdaterInstalledSectionUnmatched);
            break;
        case LCUpdaterInstalledFilterAll:
        default:
            addUpdateSections(updates);
            addSection(latest, LCUpdaterInstalledSectionUpToDate);
            addSection(unmatched, LCUpdaterInstalledSectionUnmatched);
            break;
    }
    NSMutableArray *items = [NSMutableArray array];
    for (NSArray *section in sections) {
        [items addObjectsFromArray:section];
    }
    return @{@"sections": sections, @"kinds": kinds,
             @"items": items, @"counts": counts};
}
- (void)installRebuild:(NSDictionary *)computed {
    _sections = computed[@"sections"];
    _sectionKinds = computed[@"kinds"];
    _items = computed[@"items"];
    NSArray<NSNumber *> *counts = computed[@"counts"];
    for (NSUInteger i = 0; i < 4 && i < counts.count; i++) {
        _counts[i] = counts[i].unsignedIntegerValue;
    }
    [self refreshFilterMenu];
}
- (void)rebuildItems {
    // Synchronous path supersedes any async search rebuild.
    // Atomic: the background queue reads the token.
    __atomic_add_fetch(&_rebuildItemsToken, 1,
                       __ATOMIC_RELAXED);
    _precomputedHashItems = nil;
    [self installRebuild:[self computeRebuildWithSnapshot:_snapshot
        query:_searchBar.text filter:_filter
        sortByName:_sortByName]];
}
/// Search rebuild: large lists compute (filter/group/sort
/// + reload hashes) off-main and land token-validated;
/// small lists keep the exact synchronous behavior.
- (void)rebuildItemsForSearchAndReload {
    NSUInteger total = _snapshot.updates.count +
        _snapshot.upToDate.count +
        _snapshot.unmatchedApps.count;
    if (total < 1500) {
        [self rebuildItems];
        [self reloadContent];
        return;
    }
    NSUInteger token = __atomic_add_fetch(
        &_rebuildItemsToken, 1, __ATOMIC_RELAXED);
    LCUpdaterSnapshot *snapshot = _snapshot;
    NSString *query = [_searchBar.text copy];
    LCUpdaterInstalledFilter filter = _filter;
    BOOL sortByName = _sortByName;
    NSString *metrics = [self contentMetricsKey];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterInstalledViewController *queued = weakSelf;
        if (!queued ||
            __atomic_load_n(&queued->_rebuildItemsToken,
                            __ATOMIC_RELAXED) != token) {
            return;
        }
        NSDictionary *computed =
            [queued computeRebuildWithSnapshot:snapshot
                query:query filter:filter sortByName:sortByName];
        NSArray *items = computed[@"items"];
        uint64_t itemHash = LCUpdaterInstalledItemKeysHash(items);
        uint64_t contentHash =
            LCUpdaterInstalledContentKeysHash(items, metrics);
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterInstalledViewController *controller =
                weakSelf;
            // Landing validation: token + every captured
            // input still current, or a newer search/
            // snapshot/filter owns the list now.
            if (!controller ||
                controller->_rebuildItemsToken != token ||
                controller->_snapshot != snapshot ||
                controller->_filter != filter ||
                controller->_sortByName != sortByName ||
                ![controller->_searchBar.text ?: @""
                    isEqualToString:query ?: @""]) {
                return;
            }
            [controller installRebuild:computed];
            controller->_precomputedHashItems = controller->_items;
            controller->_precomputedHashMetrics = metrics;
            controller->_precomputedItemKeysHash = itemHash;
            controller->_precomputedContentKeysHash = contentHash;
            [controller reloadContent];
        });
    });
}

/// Table row -> item through the section model; nil for
/// the empty-state row or a stale index path.
- (id)itemAtTableIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section < 0 ||
        indexPath.section >= (NSInteger)_sections.count) {
        return nil;
    }
    NSArray *section = _sections[(NSUInteger)indexPath.section];
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)section.count) {
        return nil;
    }
    return section[(NSUInteger)indexPath.row];
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    LCUpdaterTabCapsuleScrollViewDidScroll(scrollView);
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
/// Fixed row height like Browse (48pt icon + 10/10
/// padding, two single-line labels, Dynamic Type via
/// scaled fonts); empty-state row stays automatic.
/// Self-sizing measurement per row was scroll churn.
- (CGFloat)installedRowHeight {
    // Locked prototype density (cap 1.0): pad 8 + icon
    // 44 + pad 8, never grows with Dynamic Type.
    return 60;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (_items.count == 0) {
        return UITableViewAutomaticDimension;
    }
    if (indexPath.section >= 0 &&
        indexPath.section < (NSInteger)_sectionKinds.count &&
        _sectionKinds[(NSUInteger)indexPath.section]
                .integerValue ==
            LCUpdaterInstalledSectionHero) {
        // Card 126 + top margin 8, locked (cap 1.0).
        return 134;
    }
    return [self installedRowHeight];
}
- (void)prefetchItemsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths
                          isTable:(BOOL)isTable {
    // Budget: prefetch is speculative — cap count and wall
    // time so a fast fling's huge index-path batch cannot
    // eat the frame. Dropped prefetches just load on display.
    NSTimeInterval deadline =
        [NSDate timeIntervalSinceReferenceDate] + 0.004;
    NSUInteger checked = 0;
    for (NSIndexPath *indexPath in indexPaths) {
        if (checked >= 32) {
            break;
        }
        // Per item, not every 8th: warming a row/grid model
        // (resolution + strings) costs far more than the
        // icon check this loop used to do alone.
        if (checked > 0 &&
            [NSDate timeIntervalSinceReferenceDate] >= deadline) {
            break;
        }
        checked++;
        id item = isTable ? [self itemAtTableIndexPath:indexPath]
            : (indexPath.item >= 0 &&
               indexPath.item < (NSInteger)_items.count
                   ? _items[(NSUInteger)indexPath.item] : nil);
        if (!item) {
            continue;
        }
        // Warm the model cellForRow/cellForItem would build
        // in the display frame (Browse prefetch parity):
        // first-pass fast scroll built every row model on
        // the frame it appeared.
        LCInstalledApp *installed = [self installedOfItem:item];
        LCAppUpdateMatch *match =
            [item isKindOfClass:[LCAppUpdateMatch class]]
                ? item : nil;
        if (isTable) {
            [self rowModelForItem:item
                        installed:installed
                            match:match];
        } else {
            [self gridModelForItem:item
                         installed:installed
                             match:match];
        }
        NSURL *iconURL = match.sourceApp.iconURL;
        if (iconURL && !installed.hasIcon &&
            ![[LCUpdaterIconLoader sharedLoader]
                cachedIconForURL:iconURL]) {
            [[LCUpdaterIconLoader sharedLoader]
                loadIconURL:iconURL completion:nil];
        }
    }
}
- (void)tableView:(UITableView *)tableView
    prefetchRowsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths {
    (void)tableView;
    [self prefetchItemsAtIndexPaths:indexPaths isTable:YES];
}
- (void)collectionView:(UICollectionView *)collectionView
    prefetchItemsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths {
    (void)collectionView;
    [self prefetchItemsAtIndexPaths:indexPaths isTable:NO];
}

/// Content-key header inputs (Browse parity): metrics,
/// state generation (bindings/ignored/aliases drive
/// resolution + pill with identical item data), language,
/// layout + viewport (display-map labels measured per
/// surface/width), filter/query, empty-state kind, and
/// the snapshot display signature (covers the resolved
/// display identities the per-item hash no longer
/// re-derives).
- (NSString *)contentMetricsKey {
    NSString *metricsKey =
        self.traitCollection.preferredContentSizeCategory ?: @"";
    metricsKey = [metricsKey stringByAppendingFormat:@"|%ld",
        (long)self.traitCollection.legibilityWeight];
    metricsKey = [metricsKey stringByAppendingFormat:
        @"|%lu|%@|%@|%ld|%.0f|%ld|%@|%@",
        (unsigned long)[[LCUpdaterService sharedService]
            stateGeneration],
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
        LCUpdaterUILocale().localeIdentifier ?: @"",
        (long)_layout, self.view.bounds.size.width,
        (long)_filter,
        LCUpdaterNormalizeBrowseQuery(_searchBar.text),
        _lastDisplaySignature ?: @""];
    if (_items.count == 0) {
        metricsKey = [metricsKey stringByAppendingFormat:@"|E%@",
            !_snapshot ? @"reading"
                : (_snapshot.installedApps.count == 0
                       ? @"none" : @"nomatch")];
    }
    return metricsKey;
}
- (void)reloadContent {
    // Stamp inputs may have moved since the last reload;
    // row/grid models rebuild once against the fresh stamp.
    _rowModelStampDirty = YES;
    if (_items.count == 0) {
        [_topCollapser expandAnimated:NO];
    }
    BOOL showTable = _layout == LCUpdaterBrowseLayoutList || _items.count == 0;
    _tableView.hidden = !showTable;
    _collectionView.hidden = showTable;
    // C08: same identity/order -> visible cells only; otherwise
    // full reload (filter/sort/insert/delete/empty-state).
    // Hashes are incremental (no key strings); the async
    // search path precomputes them off-main for this exact
    // items array + metrics.
    NSString *metricsKey = [self contentMetricsKey];
    uint64_t itemKeysHash;
    uint64_t contentKeysHash;
    if (_precomputedHashItems == _items &&
        [_precomputedHashMetrics isEqualToString:metricsKey]) {
        itemKeysHash = _precomputedItemKeysHash;
        contentKeysHash = _precomputedContentKeysHash;
    } else {
        itemKeysHash = LCUpdaterInstalledItemKeysHash(_items);
        contentKeysHash =
            LCUpdaterInstalledContentKeysHash(_items, metricsKey);
    }
    uint64_t sectionKindsHash = 1469598103934665603ULL;
    for (NSNumber *kind in _sectionKinds ?: @[]) {
        sectionKindsHash ^= (uint64_t)(kind.integerValue + 1);
        sectionKindsHash *= 1099511628211ULL;
    }
    uint64_t surfaceKeysHash = showTable
        ? _lastTableItemKeysHash : _lastCollectionItemKeysHash;
    uint64_t surfaceContentKeysHash = showTable
        ? _lastTableContentKeysHash
        : _lastCollectionContentKeysHash;
    BOOL sameIdentity = surfaceKeysHash != 0 &&
        itemKeysHash == surfaceKeysHash &&
        (!showTable ||
         sectionKindsHash == _lastTableSectionKindsHash);
    // Progressive partial elsewhere / layout switch back to a
    // surface that already rendered exactly this: skip reload
    // (flicker / offset jump). Table/collection hidden state
    // set above still applies.
    if (sameIdentity && !_scrollToTopOnNextReload &&
        contentKeysHash == surfaceContentKeysHash) {
        // No reload to strand the offset, but a refresh
        // that just ended can still leave the overscroll
        // gap (and short content its pin) unclosed.
        [self clampOverscrollOffsets];
        return;
    }
    // No-animation reload + offset preservation (see Browse):
    // progressive applies during pull-refresh ghosted rows.
    CGPoint tableOffset = _tableView.contentOffset;
    CGPoint collectionOffset = _collectionView.contentOffset;
    BOOL scrollToTop = _scrollToTopOnNextReload;
    _scrollToTopOnNextReload = NO;
    // Exact captured offset, overscroll included (see Browse).
    BOOL restoreTable = !scrollToTop;
    BOOL restoreCollection = !scrollToTop;
    [UIView performWithoutAnimation:^{
        // Visible surface only (Browse parity): reloading
        // + laying out the hidden surface configured ~35
        // unseen cells per publish. The hidden surface keeps
        // its own signature and repaints only what it missed
        // when a layout switch makes it visible.
        if (sameIdentity && _items.count > 0) {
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
                    [_collectionView
                        reloadItemsAtIndexPaths:items];
                }
            }
        } else if (showTable) {
            [_tableView reloadData];
        } else {
            [_collectionView.collectionViewLayout
                invalidateLayout];
            [_collectionView reloadData];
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
        // Restore writes only on a real shift: rewriting
        // the model offset an animated overscroll clamp
        // is already heading to would cancel that
        // animation and jump. The lower bound is clamped
        // after this block (see below), once reloadData /
        // layout have settled insets and contentSize.
        if (restoreTable) {
            CGFloat maxY = MAX(
                -_tableView.adjustedContentInset.top,
                _tableView.contentSize.height -
                    CGRectGetHeight(_tableView.bounds) +
                    _tableView.adjustedContentInset.bottom);
            CGFloat targetY = MIN(tableOffset.y, maxY);
            if (fabs(targetY - _tableView.contentOffset.y) > 0.5 ||
                fabs(tableOffset.x -
                     _tableView.contentOffset.x) > 0.5) {
                _tableView.contentOffset = CGPointMake(
                    tableOffset.x, targetY);
            }
        }
        if (restoreCollection) {
            CGFloat maxY = MAX(
                -_collectionView.adjustedContentInset.top,
                _collectionView.contentSize.height -
                    CGRectGetHeight(_collectionView.bounds) +
                    _collectionView.adjustedContentInset.bottom);
            CGFloat targetY = MIN(collectionOffset.y, maxY);
            if (fabs(targetY -
                     _collectionView.contentOffset.y) > 0.5 ||
                fabs(collectionOffset.x -
                     _collectionView.contentOffset.x) > 0.5) {
                _collectionView.contentOffset = CGPointMake(
                    collectionOffset.x, targetY);
            }
        }
    }];
    if (showTable) {
        _lastTableItemKeysHash = itemKeysHash;
        _lastTableContentKeysHash = contentKeysHash;
        _lastTableSectionKindsHash = sectionKindsHash;
    } else {
        _lastCollectionItemKeysHash = itemKeysHash;
        _lastCollectionContentKeysHash = contentKeysHash;
    }
    if (scrollToTop) {
        // Filter/sort/layout already landed exactly on
        // the resting top above; drop any pending
        // animated clamp so it cannot fire on a later,
        // unrelated reload.
        _overscrollClampAnimatedPending = NO;
    } else {
        // Clamp the restored offset to
        // >= -adjustedContentInset.top — the refresh-
        // completion / final-apply case, animated when
        // the refresh control just ended. Mid-pull
        // progressive/provisional applies (and search /
        // trait reloads with no gap) skip or no-op inside
        // the clamp and keep the exact offset.
        [self clampOverscrollOffsets];
    }
}
/// Failed/cached-source warning as a toast: debounced so
/// progressive publishes merge into one toast per refresh,
/// and the same text never re-toasts.
- (void)scheduleSourceWarningToast {
    NSString *text = LCUpdaterSourceWarningText(_snapshot, nil);
    if (!text.length) {
        // Recovered: forget the last text so the same
        // warning re-toasts if it returns (Browse parity).
        _lastWarningToastText = nil;
        return;
    }
    if ([text isEqualToString:_lastWarningToastText]) {
        return;
    }
    // Same 30 s cooldown as Browse; a warning arriving
    // inside it retries at expiry with the latest text
    // instead of being swallowed.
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
            LCUpdaterSourceWarningText(strongSelf->_snapshot, nil);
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

/// Prototype Self section: table-only trailing section
/// (never in _items, so grid/hash/search stay untouched),
/// shown on the All inbox with no query.
- (BOOL)showsSelfSection {
    return _filter == LCUpdaterInstalledFilterAll &&
        _searchBar.text.length == 0 &&
        _snapshot.installedApps.count > 0;
}
- (BOOL)isSelfSection:(NSInteger)section {
    return [self showsSelfSection] &&
        section == (NSInteger)_sections.count &&
        _items.count > 0;
}
- (void)selfUpdateChanged:(__unused NSNotification *)note {
    if (!self.isViewLoaded) { return; }
    [self refreshWarningHeader];
    [_tableView reloadData];
}
/// Self row tap / round action: newer offer opens the
/// shared plugin-update card (Settings path); otherwise
/// a forced check with result toast.
- (void)tapSelfRow {
    LCUpdaterSelfUpdateInfo *info =
        [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (info.isNewer) {
        LCUpdaterPresentPluginUpdate(self);
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater]
        checkForUpdateForced:YES
        completion:^(LCUpdaterSelfUpdateInfo *checked,
                     NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) { return; }
        [strongSelf refreshWarningHeader];
        [strongSelf->_tableView reloadData];
        if (error) {
            LCUpdaterShowToastOnControllerWithOperation(
                strongSelf,
                LCUpdaterLocalizedErrorMessage(error) ?:
                    LCLocalized(@"Update Check Failed"),
                LCUpdaterToastStyleWarning,
                @"plugin-update-check");
        } else if (checked.isNewer) {
            LCUpdaterPresentPluginUpdate(strongSelf);
        } else {
            LCUpdaterShowToastOnControllerWithOperation(
                strongSelf, LCLocalized(@"Up to date"),
                LCUpdaterToastStyleSuccess,
                @"plugin-update-check");
        }
    }];
}
- (void)refreshWarningHeader {
    [self scheduleSourceWarningToast];
    // Prototype header: kicker = weekday + Checked ago
    // (snapshot.refreshedAt, read-only), meta = app/tweak
    // waiting split + unmatched + self state.
    NSDateFormatter *weekdayFormatter =
        [[NSDateFormatter alloc] init];
    weekdayFormatter.locale = LCUpdaterUILocale();
    NSString *weekday = weekdayFormatter
        .weekdaySymbols[[NSCalendar.currentCalendar
            component:NSCalendarUnitWeekday
             fromDate:[NSDate date]] - 1];
    NSString *kicker;
    NSDate *checkedAt = _snapshot.refreshedAt;
    if (checkedAt) {
        NSTimeInterval ago =
            MAX(0, -[checkedAt timeIntervalSinceNow]);
        NSString *agoText;
        if (ago < 60) {
            agoText = LCLocalized(@"Checked just now");
        } else if (ago < 3600) {
            agoText = LCLocalizedFormat(@"Checked %lum ago",
                (unsigned long)(ago / 60));
        } else if (ago < 86400) {
            agoText = LCLocalizedFormat(@"Checked %luh ago",
                (unsigned long)(ago / 3600));
        } else {
            agoText = LCLocalizedFormat(@"Checked %lud ago",
                (unsigned long)(ago / 86400));
        }
        kicker = [NSString stringWithFormat:@"%@ · %@",
            weekday, agoText];
    } else {
        kicker = _counts[1]
            ? LCLocalizedFormat(@"%@ · %lu waiting", weekday,
                  (unsigned long)_counts[1])
            : LCLocalizedFormat(@"%@ · %@", weekday,
                  LCLocalized(@"Up to date"));
    }
    NSUInteger tweakWaiting =
        [LCUpdaterTweakManager sharedManager]
            .availableTweakUpdateCount;
    BOOL selfNewer =
        [LCUpdaterSelfUpdate sharedUpdater].latestInfo.isNewer;
    if (!_snapshot) {
        // Cold-start skeleton, same height as the real
        // header: weekday kicker + placeholder meta line.
        // No fake 0 counts / "Up to date" (Hui video
        // 2026-12-31); the one loading line is the empty
        // cell's "Reading Installed Apps".
        _pageHeaderSkeleton = YES;
        _headerContainer.hidden = YES;
        LCUpdaterUpdatePageHeader(_pageHeader, weekday,
            LCLocalized(@"Updates"), @"— · — · —");
        return;
    }
    BOOL wasSkeleton = _pageHeaderSkeleton;
    _pageHeaderSkeleton = NO;
    LCUpdaterUpdatePageHeader(_pageHeader, kicker,
        LCLocalized(@"Updates"),
        LCLocalizedFormat(
            @"%lu %@ · %lu %@ · %lu unmatched · %@",
            (unsigned long)_counts[1],
            _counts[1] == 1 ? @"app" : @"apps",
            (unsigned long)tweakWaiting,
            tweakWaiting == 1 ? @"tweak" : @"tweaks",
            (unsigned long)_counts[3],
            selfNewer ? LCLocalized(@"self update")
                      : LCLocalized(@"self current")));
    if (wasSkeleton) {
        // Whole header fades in once when first data lands,
        // not kicker/meta in two steps (UI ruling).
        _pageHeader.alpha = 0;
        [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.25 animations:^{
            self->_pageHeader.alpha = 1;
        }];
    }
    // Same-value skip (Browse parity): every apply tore
    // the header down and rebuilt it unchanged.
    NSString *signature = [NSString stringWithFormat:
        @"%.0f|%@|%@|%ld|%d", self.view.bounds.size.width,
        LCUpdaterSourceWarningText(_snapshot, nil) ?: @"",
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
    UIView *header = LCMakeTabHeader(self.view.bounds.size.width, _snapshot, nil,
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
}
#pragma mark - Filter menu & toolbar
- (NSString *)titleForFilter:(LCUpdaterInstalledFilter)filter {
    switch (filter) {
        case LCUpdaterInstalledFilterUpdates: return LCLocalized(@"Updates");
        case LCUpdaterInstalledFilterLatest: return LCLocalized(@"Up to date");
        case LCUpdaterInstalledFilterUnmatched: return LCLocalized(@"No matching source");
        case LCUpdaterInstalledFilterAll:
        default: return LCLocalized(@"All");
    }
}
/// Button title = current filter name + chevron; menu lists
/// the four status filters with counts, current checked
/// (mirrors Browse's source dropdown).
- (void)refreshFilterMenu {
    if (!_filterMenuButton) {
        return;
    }
    // Signature gate: rebuildItems calls this on every
    // snapshot/search keystroke, but filter + counts +
    // localized titles usually did not change — rebuilding
    // the UIMenu + button configuration was pure churn.
    NSString *signature = [NSString stringWithFormat:
        @"%ld|%d|%ld|%lu|%lu|%lu|%lu|%@|%@|%@|%@|%@|%@|%@|%@|%@|%@|%@",
        (long)_filter, _sortByName, (long)_layout,
        (unsigned long)_counts[0], (unsigned long)_counts[1],
        (unsigned long)_counts[2], (unsigned long)_counts[3],
        [self titleForFilter:LCUpdaterInstalledFilterAll],
        [self titleForFilter:LCUpdaterInstalledFilterUpdates],
        [self titleForFilter:LCUpdaterInstalledFilterLatest],
        [self titleForFilter:LCUpdaterInstalledFilterUnmatched],
        LCLocalized(@"Filter"), LCLocalized(@"Sort"),
        LCLocalized(@"Default Order"),
        LCLocalized(@"Name A–Z"), LCLocalized(@"Layout"),
        LCLocalized(@"List"), LCLocalized(@"Grid")];
    if (_filterMenuButton.menu && _filterMenuButton.configuration &&
        [signature isEqualToString:_lastFilterMenuSignature]) {
        return;
    }
    _lastFilterMenuSignature = signature;
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *actions =
        [NSMutableArray arrayWithCapacity:4];
    for (NSInteger i = 0; i < 4; i++) {
        LCUpdaterInstalledFilter filter = (LCUpdaterInstalledFilter)i;
        UIAction *action = [UIAction
            actionWithTitle:LCLocalizedFormat(@"%@ (%lu)",
                [self titleForFilter:filter],
                (unsigned long)_counts[i])
                      image:nil
                 identifier:nil
                    handler:^(__unused UIAction *a) {
            [weakSelf selectFilter:filter];
        }];
        action.state = filter == _filter ? UIMenuElementStateOn
                                          : UIMenuElementStateOff;
        [actions addObject:action];
    }
    // Plan D: Sort is data organization like Filter, so
    // both live in this menu; Layout got its own toggle.
    NSArray<NSString *> *sortTitles = @[
        LCLocalized(@"Default Order"),
        LCLocalized(@"Name A–Z")];
    NSMutableArray<UIMenuElement *> *sortActions =
        [NSMutableArray array];
    for (NSInteger i = 0; i < 2; i++) {
        BOOL byName = i == 1;
        UIAction *action = [UIAction
            actionWithTitle:sortTitles[i]
                      image:[UIImage systemImageNamed:
                          byName ? @"textformat.abc"
                                 : @"arrow.up.arrow.down"]
                 identifier:nil
                    handler:^(__unused UIAction *a) {
            LCUpdaterInstalledViewController *controller =
                weakSelf;
            if (controller &&
                controller->_sortByName != byName) {
                controller->_sortByName = byName;
                LCUpdaterLightHaptic();
                controller->_scrollToTopOnNextReload = YES;
                [UIView performWithoutAnimation:^{
                    [controller refreshFilterMenu];
                    [controller rebuildItems];
                    [controller reloadContent];
                }];
            }
        }];
        action.state = _sortByName == byName
            ? UIMenuElementStateOn : UIMenuElementStateOff;
        [sortActions addObject:action];
    }
    UIMenu *filterMenu = [UIMenu
        menuWithTitle:LCLocalized(@"Filter")
                image:nil identifier:nil
              options:UIMenuOptionsDisplayInline
             children:actions];
    UIMenu *sortMenu = [UIMenu
        menuWithTitle:LCLocalized(@"Sort")
                image:nil identifier:nil
              options:UIMenuOptionsDisplayInline
             children:sortActions];
    // Layout + direct IPA import live here now that the
    // header is search-only (no chips/capsule, no plus).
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
    UIMenu *importMenu = [UIMenu
        menuWithTitle:LCLocalized(@"Import")
                image:nil identifier:nil
              options:UIMenuOptionsDisplayInline
             children:[self directImportMenu].children];
    _filterMenuButton.menu = [UIMenu menuWithTitle:@""
        children:@[filterMenu, sortMenu, layoutMenu,
                   importMenu]];
    // Funnel icon only; blue tint when filter or sort is
    // non-default so neither is forgotten.
    BOOL filtering = _filter != LCUpdaterInstalledFilterAll ||
        _sortByName;
    UIButtonConfiguration *config =
        [UIButtonConfiguration plainButtonConfiguration];
    config.background.backgroundColor = filtering
        ? [LCUpdaterAccentColor() colorWithAlphaComponent:0.16]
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
    _filterMenuButton.configuration = config;
    _filterMenuButton.accessibilityValue =
        LCLocalizedFormat(@"%@, %@",
            [self titleForFilter:_filter],
            sortTitles[_sortByName ? 1 : 0]);
}
- (void)showUpdatesFilter {
    if (!self.isViewLoaded) {
        _filter = LCUpdaterInstalledFilterUpdates;
        return;
    }
    [self selectFilter:LCUpdaterInstalledFilterUpdates];
}
- (void)refreshNavigationButtons {
    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray array];
    if (!LCUpdaterIsNativeEmbedded(self)) {
        [items addObject:
            LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"Refresh"), self,
                            @selector(manualRefresh))];
        // Direct IPA entries (link / local file); Add
        // Source belongs on Browse, so no source item here.
        UIBarButtonItem *plusItem = [[UIBarButtonItem alloc]
            initWithImage:[UIImage systemImageNamed:@"plus"]
                    style:UIBarButtonItemStylePlain
                   target:self
                   action:@selector(presentDirectImportSheet)];
        plusItem.accessibilityLabel =
            [NSString stringWithFormat:@"%@ / %@",
                LCLocalized(@"Download IPA from URL"),
                LCLocalized(@"Import IPA from File")];
        [items addObject:plusItem];
    }
    if (_filter == LCUpdaterInstalledFilterUnmatched) {
        UIBarButtonItem *autoLink = [[UIBarButtonItem alloc]
            initWithTitle:LCLocalized(@"Auto-Link")
                    style:UIBarButtonItemStylePlain
                   target:self
                   action:@selector(confirmAutoLinkUnmatched)];
        autoLink.accessibilityLabel = LCLocalized(@"Auto-Link Unmatched Apps?");
        [items addObject:autoLink];
    }
    self.navigationItem.rightBarButtonItems = items;
}
- (void)directDownloadTapped {
    LCUpdaterPresentDirectIPADownloadPrompt(self);
}
/// Updates "+" menu: Add Source (unified entry, same
/// flow as Discover) + direct IPA import entries.
- (void)presentPlusSheet {
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentPlusSheet(self, @[
        @{@"title": LCLocalized(@"Add Source"),
          @"sub": @"URL / GitHub", @"symbol": @"plus",
          @"handler": ^{ LCUpdaterPresentAddSource(weakSelf); }},
        @{@"title": LCLocalized(@"Download IPA from URL"),
          @"sub": LCLocalized(@"Direct .ipa link"),
          @"symbol": @"arrow.down",
          @"handler": ^{ [weakSelf directDownloadTapped]; }},
        @{@"title": LCLocalized(@"Import IPA from File"),
          @"sub": @"Files / iCloud", @"symbol": @"folder",
          @"handler": ^{
              if (weakSelf) {
                  LCUpdaterPresentLocalIPAImport(weakSelf);
              } }},
    ]);
}
- (void)presentDirectImportSheet {
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentPlusSheet(self, @[
        @{@"title": LCLocalized(@"Download IPA from URL"),
          @"sub": LCLocalized(@"Direct .ipa link"),
          @"symbol": @"arrow.down",
          @"handler": ^{ [weakSelf directDownloadTapped]; }},
        @{@"title": LCLocalized(@"Import IPA from File"),
          @"sub": @"Files / iCloud", @"symbol": @"folder",
          @"handler": ^{
              if (weakSelf) {
                  LCUpdaterPresentLocalIPAImport(weakSelf);
              } }},
    ]);
}
/// "+" menu: download an IPA from a pasted link, or import
/// a local .ipa/.tipa file. Shared by the native search-row
/// capsule and the modal navigation bar.
- (UIMenu *)directImportMenu {
    __weak typeof(self) weakSelf = self;
    return [UIMenu menuWithTitle:@"" children:@[
        [UIAction actionWithTitle:
                      LCLocalized(@"Download IPA from URL")
                            image:[UIImage systemImageNamed:
                                       @"arrow.down"]
                       identifier:nil
                          handler:^(__unused UIAction *action) {
            // Menu dismissal first (ghost frame, Hui
            // 2026-12-28 video), then the card.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                [weakSelf directDownloadTapped];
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
                LCUpdaterInstalledViewController *controller =
                    weakSelf;
                if (controller) {
                    LCUpdaterPresentLocalIPAImport(controller);
                }
            });
        }],
    ]];
}

/// Batch auto-link, effective for unmatched apps: the matcher
/// already aggregates every exact bundle-ID match in the loaded
/// library, so an unmatched app by definition has no candidate
/// there — planning against the current snapshot alone could
/// almost never link anything. Instead this first force-fetches
/// every configured source (including failed / not-yet-loaded
/// JSON sources and GitHub repos), then plans against the fresh
/// library plus the configured repo list (a repo with a stored
/// bundle ID is a candidate even if its fetch still fails; the
/// binding takes effect once it loads). Only exact, declared
/// bundle IDs count: a GitHub app whose bundle ID was merely
/// suggested from its name is not a candidate. Ambiguous apps —
/// the same bundle ID in more than one distinct source — are
/// skipped, never guessed; apps with an existing link are never
/// overwritten. Sources that still fail to load are reported, so
/// "no exact match" is not overstated.
- (void)confirmAutoLinkUnmatched {
    if (_autoLinkInFlight) {
        return;
    }
    NSMutableArray<NSString *> *originalUnmatched = [NSMutableArray array];
    for (LCInstalledApp *app in _snapshot.unmatchedApps ?: @[]) {
        if (app.bundleIdentifier.length) {
            [originalUnmatched addObject:app.bundleIdentifier];
        }
    }
    _autoLinkInFlight = YES;
    if (!_tableView.hidden) {
        [_tableRefresh beginRefreshing];
    } else if (!_collectionView.hidden) {
        [_collectionRefresh beginRefreshing];
    }
    // Own the spinner like a manual refresh: an
    // intermediate snapshot must not end it, and this
    // completion must not end a newer manual refresh's.
    NSUInteger generation = [self beginManualRefreshOwnership];
    __weak typeof(self) weakSelf = self;
    // Settled, not plain refreshAll: an early-released
    // waiter holds the pre-fetch base while the stale
    // rebuild runs, and planning from that base binds
    // apps to sources that already moved (or misses the
    // ones the rebuild is about to load).
    [[LCUpdaterService sharedService]
        refreshAllSettledWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterInstalledViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_autoLinkInFlight = NO;
        if (controller->_manualRefreshGeneration == generation) {
            controller->_manualRefreshInFlight = NO;
            // Spinner ends inside applySnapshot, after its
            // reload — ending it here started the bounce
            // the reload then fought.
        }
        // Plan only from the latest published snapshot: the
        // raw completion can be an early-released or
        // superseded snapshot, and linking from its stale
        // library binds apps to sources that already moved.
        LCUpdaterSnapshot *latest =
            [LCUpdaterService sharedService].latestSnapshot;
        if (!latest ||
            latest.stateGeneration <
                [[LCUpdaterService sharedService]
                    stateGeneration]) {
            // Nothing published, or the settled re-joins
            // exhausted against continuous state changes
            // and the latest publish still predates the
            // current configuration: planning from it
            // would bind from stale data. The publish
            // broadcast paints the page, and the user can
            // re-run Auto-Link from it.
            [controller applySnapshot:snapshot];
            return;
        }
        snapshot = latest;
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        [controller presentAutoLinkPlanForUnmatched:originalUnmatched
                                           snapshot:snapshot];
    }];
}

- (void)presentAutoLinkPlanForUnmatched:(NSArray<NSString *> *)originalUnmatched
                               snapshot:(LCUpdaterSnapshot *)snapshot {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableSet<NSString *> *stillInstalled = [NSMutableSet set];
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        if (app.bundleIdentifier.length) {
            [stillInstalled addObject:app.bundleIdentifier.lowercaseString];
        }
    }
    NSMutableArray<NSString *> *unmatched = [NSMutableArray array];
    NSMutableSet<NSString *> *alreadyLinked = [NSMutableSet set];
    for (NSString *bundleID in originalUnmatched) {
        if (![stillInstalled containsObject:bundleID.lowercaseString]) {
            continue;
        }
        [unmatched addObject:bundleID];
        if ([service appBindingForBundleIdentifier:bundleID]) {
            [alreadyLinked addObject:bundleID];
        }
    }
    NSArray<LCGitHubRepo *> *repos = [service gitHubRepos];
    NSMutableDictionary<NSString *, LCGitHubRepo *> *reposByName =
        [NSMutableDictionary dictionary];
    for (LCGitHubRepo *repo in repos) {
        reposByName[repo.fullName.lowercaseString] = repo;
    }
    NSUInteger notLoaded = 0;
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(snapshot)) {
        if (status.errorMessage.length && status.apps.count == 0) {
            notLoaded++;
        }
    }
    // Library scan (~8,000 source apps: canonical-URL +
    // lowercase per app) + planning off-main; the alert
    // presents on main with the finished plan. Inputs are
    // captured value state (snapshot is immutable once
    // published), so no service reads happen off-main.
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    for (LCSourceApp *sourceApp in snapshot.library ?: @[]) {
        if (!sourceApp.bundleIdentifier.length) {
            continue;
        }
        NSMutableDictionary *binding = [NSMutableDictionary dictionary];
        NSString *key = nil;
        if (sourceApp.isGitHub) {
            if (!sourceApp.gitHubFullName.length) {
                continue;
            }
            // Exact only: skip a bundle ID suggested from the repo
            // name; the stored bundle ID is the declared one.
            LCGitHubRepo *repo =
                reposByName[sourceApp.gitHubFullName.lowercaseString];
            if (!repo.bundleIdentifier.length ||
                [repo.bundleIdentifier
                    caseInsensitiveCompare:sourceApp.bundleIdentifier] !=
                    NSOrderedSame) {
                continue;
            }
            binding[@"kind"] = @"github";
            binding[@"repo"] = sourceApp.gitHubFullName;
            binding[@"sourceName"] = sourceApp.sourceName ?: @"";
            key = [@"github:" stringByAppendingString:
                sourceApp.gitHubFullName.lowercaseString];
        } else {
            NSString *url = LCUpdaterCanonicalArchiveURLString(
                sourceApp.sourceURL);
            if (!url.length) {
                continue;
            }
            binding[@"kind"] = @"json";
            binding[@"url"] = url;
            binding[@"sourceName"] = sourceApp.sourceName ?: @"";
            key = [NSString stringWithFormat:@"json:%@|%@",
                url, (sourceApp.name ?: @"").lowercaseString];
        }
        binding[@"appName"] = sourceApp.name ?: @"";
        [candidates addObject:@{
            @"bundleID": sourceApp.bundleIdentifier,
            @"key": key,
            @"binding": binding,
        }];
    }
    for (LCGitHubRepo *repo in repos) {
        if (!repo.bundleIdentifier.length) {
            continue;
        }
        [candidates addObject:@{
            @"bundleID": repo.bundleIdentifier,
            @"key": [@"github:" stringByAppendingString:
                repo.fullName.lowercaseString],
            @"binding": @{
                @"kind": @"github",
                @"repo": repo.fullName,
                @"sourceName": [NSString stringWithFormat:@"GitHub · %@",
                                 repo.fullName],
                @"appName": repo.displayName.length
                    ? repo.displayName : repo.repo,
            },
        }];
    }
    LCUpdaterAutoLinkPlan *plan =
        LCUpdaterPlanAutoLinks(unmatched, candidates, alreadyLinked);
    dispatch_async(dispatch_get_main_queue(), ^{
    LCUpdaterInstalledViewController *controller = weakSelf;
    if (!controller) {
        return;
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObjects:
        LCLocalized(@"Only exact bundle ID matches are linked. Ambiguous apps are skipped."),
        LCLocalizedFormat(@"Will link: %lu", (unsigned long)plan.links.count),
        LCLocalizedFormat(@"Ambiguous (skipped): %lu",
                          (unsigned long)plan.ambiguousCount),
        LCLocalizedFormat(@"No exact match: %lu",
                          (unsigned long)plan.noMatchCount),
        nil];
    if (plan.alreadyLinkedCount > 0) {
        [lines addObject:LCLocalizedFormat(@"Already linked: %lu",
            (unsigned long)plan.alreadyLinkedCount)];
    }
    if (notLoaded > 0) {
        [lines addObject:LCLocalizedFormat(@"Sources not loaded: %lu",
            (unsigned long)notLoaded)];
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Auto-Link Unmatched Apps?")
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    UIAlertAction *confirm = [UIAlertAction
        actionWithTitle:LCLocalized(@"Auto-Link")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledViewController *host = weakSelf;
        if (!host) {
            return;
        }
        for (NSDictionary *link in plan.links) {
            [[LCUpdaterService sharedService]
                saveAppBinding:link[@"binding"]
                forBundleIdentifier:link[@"bundleID"]];
        }
        LCUpdaterNotifyHaptic(YES);
        LCUpdaterRefreshAfterSourceChange();
        LCUpdaterShowToastOnController(host,
            LCLocalizedFormat(@"Linked %lu · skipped %lu",
                (unsigned long)plan.links.count,
                (unsigned long)plan.ambiguousCount),
            LCUpdaterToastStyleSuccess);
    }];
    confirm.enabled = plan.links.count > 0;
    [alert addAction:confirm];
    alert.preferredAction = confirm.enabled ? confirm : nil;
    LCUpdaterPresentFromHost(controller, alert);
    });
    });
}
- (void)selectFilter:(LCUpdaterInstalledFilter)filter {
    if (filter == _filter) { return; }
    _filter = filter;
    [self refreshNavigationButtons];
    LCUpdaterLightHaptic();
    _scrollToTopOnNextReload = YES;
    [UIView performWithoutAnimation:^{
        [self rebuildItems];
        [self reloadContent];
    }];
    [self refreshFilterMenu];
}
- (NSString *)layoutTitle:(LCUpdaterBrowseLayout)layout {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid: return LCLocalized(@"Grid");
        case LCUpdaterBrowseLayoutList:
        default: return LCLocalized(@"List");
    }
}
- (void)selectLayout:(LCUpdaterBrowseLayout)layout {
    if (layout == _layout) {
        return;
    }
    _layout = layout;
    LCUpdaterSaveInstalledLayout(_preferenceStorage, layout);
    LCUpdaterLightHaptic();
    _scrollToTopOnNextReload = YES;
    [UIView performWithoutAnimation:^{
        [_topCollapser expandAnimated:NO];
        [self refreshControlMenus];
        [self refreshFilterMenu];
        [_collectionView.collectionViewLayout
            invalidateLayout];
        // Keep per-surface signatures (see
        // viewWillAppear): the target surface
        // repaints only what it missed.
        [self reloadContent];
        [_collectionView layoutIfNeeded];
        [_tableView layoutIfNeeded];
    }];
}
- (void)refreshControlMenus {
    // Plan D: Layout is a one-tap toggle here; Sort moved
    // into the Filter menu (refreshFilterMenu).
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
            [self rebuildItemsForSearchAndReload];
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
/// Debounce typing like Browse (0.25s, generation-guarded);
/// clearing the query applies immediately. Rebuilding items
/// + reloading per keystroke churned the list mid-typing.
- (void)applySearchQueryChange {
    __weak typeof(self) weakSelf = self;
    LCUpdaterDebouncedSearchApply(_searchBar.text, &_searchGeneration,
        ^BOOL(NSUInteger generation) {
            LCUpdaterInstalledViewController *controller = weakSelf;
            return controller &&
                controller->_searchGeneration == generation;
        }, ^{
            [weakSelf rebuildItemsForSearchAndReload];
        });
}
/// Watchdog mirroring Browse: never strand the refresh
/// control spinning, but never kill it mid-refresh
/// either. Re-arm while the service reports a refresh in
/// flight, capped at 90 s total, with one 2 s grace
/// recheck on a quiet service (chained builds flip
/// refreshInFlight NO then YES between them).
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
            LCUpdaterInstalledViewController *controller = weakSelf;
            if (!controller) { return; }
            if (controller->_snapshotGate.pending) {
                [controller flushPendingSnapshotApply];
                return;
            }
            [controller endRefreshControls];
            [controller reloadContent];
        },
        ^(NSTimeInterval rearmDelay, BOOL rearmGraceRechecked) {
            [weakSelf armManualRefreshWatchdogGeneration:generation
                                               startedAt:startedAt
                                                   delay:rearmDelay
                                         graceRechecked:rearmGraceRechecked];
        });
}

/// Take spinner ownership for a refresh this page starts;
/// returns its generation. The completion clears the
/// flag only if it still owns the spinner (a newer
/// manual refresh supersedes an older completion).
- (NSUInteger)beginManualRefreshOwnership {
    return LCUpdaterBeginManualRefreshOwnership(
        &_manualRefreshInFlight, &_manualRefreshGeneration,
        ^(NSUInteger generation) {
            [self armManualRefreshWatchdogGeneration:generation
                                           startedAt:[NSDate date]
                                               delay:60
                                     graceRechecked:NO];
        });
}

- (void)manualRefresh {
    // Nav-bar refresh feedback: spin the visible list's refresh control.
    if (!_tableView.hidden) {
        [_tableRefresh beginRefreshing];
    } else if (!_collectionView.hidden) {
        [_collectionRefresh beginRefreshing];
    }
    NSUInteger generation = [self beginManualRefreshOwnership];
    __weak typeof(self) weakSelf = self;
    // Settled, mirroring Browse: no spinner-down on an
    // early-released base while the rebuild runs.
    [[LCUpdaterService sharedService] refreshAllSettledWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterInstalledViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (controller->_manualRefreshGeneration == generation) {
            controller->_manualRefreshInFlight = NO;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        LCUpdaterShowRefreshResultToast(controller, snapshot);
    }];
}
#pragma mark - Item presentation
- (LCInstalledApp *)installedOfItem:(id)item {
    return [item isKindOfClass:[LCAppUpdateMatch class]]
        ? ((LCAppUpdateMatch *)item).installed : (LCInstalledApp *)item;
}
- (NSString *)statusTextOfItem:(id)item {
    switch ([self statusOfItem:item]) {
        case LCUpdaterInstalledFilterUpdates: {
            LCAppUpdateMatch *match = (LCAppUpdateMatch *)item;
            if (match.ignored) {
                return LCLocalized(@"Ignored");
            }
            LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(match);
            return LCLocalizedFormat(@"Update to %@",
                LCUpdaterResolutionVersionString(resolution, match.installed.version));
        }
        case LCUpdaterInstalledFilterLatest: {
            // Bound-but-no-IPA matches sit in Latest (not
            // Unmatched, no update) but are not up to date.
            LCAppUpdateMatch *match = (LCAppUpdateMatch *)item;
            if (LCUpdaterResolutionForMatch(match).state ==
                    LCUpdaterTargetStateNoInstallableVersion) {
                return LCLocalized(@"No installable version");
            }
            return LCLocalized(@"Up to date");
        }
        default: return LCLocalized(@"No matching source");
    }
}
- (void)openVersionsForItem:(id)item {
    NSTimeInterval detailTapStart =
        [NSDate timeIntervalSinceReferenceDate];
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:installed.displayName
                                                                                        installed:installed
                                                                                         versions:match.allVersions ?: @[]
                                                                                            match:match
                                                                                 bundleIdentifier:installed.bundleIdentifier
                                                                                          iconURL:match ? match.sourceApp.iconURL : nil];
    page.sourceDisplayMap = _displayMap;
    page.appDescription = match.sourceApp.appDescription;
    page.appSubtitle = match.sourceApp.subtitle;
    LCLogInfo(@"DetailTiming installed-tap-to-push: %.1fms",
        ([NSDate timeIntervalSinceReferenceDate] -
         detailTapStart) * 1000.0);
    [self.navigationController pushViewController:page animated:YES];
}
- (void)showManagePageForApp:(LCInstalledApp *)app match:(LCAppUpdateMatch *)match {
    NSTimeInterval manageTapStart =
        [NSDate timeIntervalSinceReferenceDate];
    LCUpdaterInstalledManageViewController *page =
        [[LCUpdaterInstalledManageViewController alloc] initWithApp:app match:match];
    page.sourceDisplayMap = _displayMap;
    LCLogInfo(@"ManageTiming installed-tap-to-push: %.1fms",
        ([NSDate timeIntervalSinceReferenceDate] -
         manageTapStart) * 1000.0);
    [self.navigationController pushViewController:page animated:YES];
}
- (void)startUpdateForMatch:(LCAppUpdateMatch *)match {
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(match);
    LCSourceVersion *version = LCUpdaterTargetVersionForResolution(resolution);
    if (!match.hasUpdate || match.ignored ||
        !resolution.hasAllowedDownload || !version) {
        return;
    }
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource,
                                                   _displayMap ?: @{});
    NSString *targetVersion =
        LCUpdaterResolutionVersionString(resolution, version.displayVersion);
    LCUpdaterDownloadThenInstallWithSourceIdentity(
        self, match.installed.displayName, match.installed.version,
        targetVersion, version, match.installed.bundleIdentifier,
        LCLocalizedFormat(@"Update to %@", targetVersion), identity,
        match.sourceApp.iconURL, match.installed.icon);
}
- (UIContextMenuConfiguration *)manageContextMenuForItem:(id)item {
    __weak typeof(self) weakSelf = self;
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        (void)suggestedActions;
        NSMutableArray<UIMenuElement *> *children = [NSMutableArray array];
        [children addObject:[UIAction actionWithTitle:LCLocalized(@"Manage")
                                               image:[UIImage systemImageNamed:@"gearshape"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            [weakSelf showManagePageForApp:installed match:match];
        }]];
        if (match && !match.ignored) {
            [children addObject:[UIAction
                actionWithTitle:LCLocalized(@"Ignore This App")
                          image:[UIImage systemImageNamed:@"bell.slash"]
                     identifier:nil
                        handler:^(__unused UIAction *action) {
                            LCUpdaterIgnoreMatch(match);
                        }]];
        }
        if (match.ignored) {
            [children addObject:[UIAction
                actionWithTitle:LCLocalized(@"Stop Ignoring")
                          image:[UIImage systemImageNamed:@"bell"]
                     identifier:nil
                        handler:^(__unused UIAction *action) {
                            LCUpdaterRestoreIgnoredBundle(
                                installed.bundleIdentifier);
                        }]];
        }
        return [UIMenu menuWithTitle:@"" children:children];
    }];
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    leadingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    id item = [self itemAtTableIndexPath:indexPath];
    if (!item) {
        return nil;
    }
    LCAppUpdateMatch *match =
        [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    LCUpdaterTargetResolution *resolution =
        match ? LCUpdaterResolutionForMatch(match) : nil;
    if (!match.hasUpdate || match.ignored ||
        !resolution.hasAllowedDownload) {
        return nil;
    }
    __weak typeof(self) weakSelf = self;
    UIContextualAction *update = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:LCLocalized(@"Update")
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completionHandler)(BOOL)) {
            [weakSelf startUpdateForMatch:match];
            completionHandler(YES);
        }];
    update.backgroundColor = LCUpdaterAccentColor();
    update.image = [UIImage systemImageNamed:@"arrow.down"];
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration configurationWithActions:@[update]];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    id item = [self itemAtTableIndexPath:indexPath];
    if (!item) {
        return nil;
    }
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match =
        [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIContextualAction *> *actions = [NSMutableArray array];
    UIContextualAction *manage = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:LCLocalized(@"Manage")
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completionHandler)(BOOL)) {
            [weakSelf showManagePageForApp:installed match:match];
            completionHandler(YES);
        }];
    manage.backgroundColor = LCUpdaterSecondaryTextColor();
    manage.image = [UIImage systemImageNamed:@"gearshape"];
    [actions addObject:manage];
    if (match && !match.ignored) {
        UIContextualAction *ignore = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleNormal
                                title:LCLocalized(@"Ignore")
                              handler:^(__unused UIContextualAction *action,
                                        __unused UIView *sourceView,
                                        void (^completionHandler)(BOOL)) {
                LCUpdaterIgnoreMatch(match);
                completionHandler(YES);
            }];
        ignore.backgroundColor = LCUpdaterTileOrangeColor();
        ignore.image = [UIImage systemImageNamed:@"bell.slash"];
        [actions addObject:ignore];
    } else if (match.ignored) {
        UIContextualAction *restore = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleNormal
                                title:LCLocalized(@"Restore")
                              handler:^(__unused UIContextualAction *action,
                                        __unused UIView *sourceView,
                                        void (^completionHandler)(BOOL)) {
                LCUpdaterRestoreIgnoredBundle(installed.bundleIdentifier);
                completionHandler(YES);
            }];
        restore.backgroundColor = LCUpdaterSecondaryTextColor();
        restore.image = [UIImage systemImageNamed:@"bell"];
        // Short title for width; VoiceOver gets the full verb.
        restore.accessibilityLabel = LCLocalized(@"Stop Ignoring");
        [actions addObject:restore];
    }
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration configurationWithActions:actions];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}
#pragma mark - Table
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    // One headerless section carries the empty state.
    if (_items.count == 0) { return 1; }
    return (NSInteger)_sections.count +
        ([self showsSelfSection] ? 1 : 0);
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (_items.count == 0) {
        return 1;
    }
    if ([self isSelfSection:section]) { return 1; }
    if (section < 0 || section >= (NSInteger)_sections.count) {
        return 0;
    }
    return (NSInteger)_sections[(NSUInteger)section].count;
}
- (NSString *)tableView:(UITableView *)tableView
    titleForHeaderInSection:(NSInteger)section {
    if ([self isSelfSection:section]) {
        return LCLocalized(@"Self");
    }
    if (_items.count == 0 || section < 0 ||
        section >= (NSInteger)_sectionKinds.count) {
        return nil;
    }
    switch ((LCUpdaterInstalledSectionKind)
                _sectionKinds[(NSUInteger)section].integerValue) {
        case LCUpdaterInstalledSectionHero:
            // Prototype: hero card stands alone, no
            // section title above it.
            return nil;
        case LCUpdaterInstalledSectionUpdates:
            return LCLocalized(@"Updates Available");
        case LCUpdaterInstalledSectionAlsoWaiting:
            return LCLocalized(@"Also waiting");
        case LCUpdaterInstalledSectionUpToDate:
            return LCLocalized(@"Installed");
        case LCUpdaterInstalledSectionUnmatched:
            return LCLocalized(@"Unmatched");
        case LCUpdaterInstalledSectionSelf:
            return LCLocalized(@"Self");
    }
    return nil;
}
// Delegate heights are authoritative: insetGrouped otherwise
// keeps default header padding, widening the pill-to-card gap
// past Browse's. Titled sections match Settings (24 scaled);
// the headerless empty state matches Browse (12).
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    if (![self tableView:tableView
            titleForHeaderInSection:section].length) {
        // Hero section: no header block at all, the card
        // top margin alone sets search->hero = 16.
        NSInteger kind = section >= 0 &&
                section < (NSInteger)_sectionKinds.count
            ? _sectionKinds[(NSUInteger)section].integerValue
            : -1;
        return kind == LCUpdaterInstalledSectionHero
            ? CGFLOAT_MIN : 12; // grouped: 0 = default header height (blank row under search)
    }
    // Updates inbox kicker line above the section title.
    NSInteger kind = section >= 0 &&
            section < (NSInteger)_sectionKinds.count
        ? _sectionKinds[(NSUInteger)section].integerValue : -1;
    BOOL updates = kind == LCUpdaterInstalledSectionUpdates ||
        kind == LCUpdaterInstalledSectionHero;
    (void)updates;
    return 40;
}
// Estimated must match actual: surfaces estimate 40, so
// the headerless hero section reserved a blank row at
// first paint under the search field.
- (CGFloat)tableView:(UITableView *)tableView
    estimatedHeightForHeaderInSection:(NSInteger)section {
    return [self tableView:tableView
        heightForHeaderInSection:section];
}
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    NSString *title = [self tableView:tableView
        titleForHeaderInSection:section];
    if (!title.length || section < 0) {
        return nil;
    }
    // Prototype section right side: row count (Installed
    // adds its state, Unmatched its hint). Self is the
    // trailing section at index _sections.count, so it
    // must be handled before the bounds guard below.
    if ([self isSelfSection:section]) {
        BOOL newer = [LCUpdaterSelfUpdate sharedUpdater]
            .latestInfo.isNewer;
        return LCUpdaterSectionHeaderViewWithTrailing(title,
            newer ? LCLocalized(@"Update available")
                  : LCLocalized(@"Current"));
    }
    if (section >= (NSInteger)_sections.count) {
        return nil;
    }
    NSUInteger rows = _sections[(NSUInteger)section].count;
    NSInteger kind = section < (NSInteger)_sectionKinds.count
        ? _sectionKinds[(NSUInteger)section].integerValue : -1;
    NSString *trailing;
    if (kind == LCUpdaterInstalledSectionUpToDate) {
        trailing = LCLocalizedFormat(@"%lu · %@",
            (unsigned long)rows, LCLocalized(@"All current"));
    } else if (kind == LCUpdaterInstalledSectionUnmatched) {
        trailing = LCLocalizedFormat(@"%lu · %@",
            (unsigned long)rows,
            LCLocalized(@"Bind to track"));
    } else {
        trailing = [NSString stringWithFormat:@"%lu",
            (unsigned long)rows];
    }
    return LCUpdaterSectionHeaderViewWithTrailing(
        title, trailing);
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    // Prototype .sec margin-top 16 lives in the next
    // header's label top inset; a footer would stack.
    // CGFLOAT_MIN, not 0: grouped reads 0 as default.
    return CGFLOAT_MIN;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}

/// Shared stamp for the table/grid row-model caches.
/// Cached: rebuilding it (format + defaults/language
/// reads) ran on every cell dequeue. Invalidated by
/// reloadContent, width change, and appearance -- every
/// path that can move its inputs; scroll hits are O(1).
- (NSString *)rowModelStamp {
    if (!_rowModelStampDirty && _cachedRowModelStamp) {
        return _cachedRowModelStamp;
    }
    _rowModelStampDirty = NO;
    _cachedRowModelStamp = [NSString stringWithFormat:
        @"%p|%p|%lu|%@|%@|%@|%.0f",
        _snapshot, _displayMap,
        (unsigned long)[[LCUpdaterService sharedService]
            stateGeneration],
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
        LCUpdaterUILocale().localeIdentifier ?: @"",
        self.traitCollection.preferredContentSizeCategory ?: @"",
        self.view.bounds.size.width];
    return _cachedRowModelStamp;
}

/// Cached table row model (see _rowModelCache): everything
/// cellForRow derives from item+snapshot+state+language+
/// category+width, built once per stamp instead of on every
/// dequeue. Action handler/icon stay per-configure (cheap,
/// identity-bound). Ignored/hasUpdate ride in the key: they
/// can flip on the same match object without a new snapshot.
/// Prototype subtitle is version · size · source name
/// only: an .ipa/.tipa asset filename riding in the
/// source identity (direct-link sources) or version
/// string never shows. Drops whole " · " segments that
/// are filenames; a lone filename yields nil.
static NSString *LCUpdaterMetaPartWithoutIPAFileName(
        NSString *part) {
    if (!part.length) { return part; }
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (NSString *segment in
         [part componentsSeparatedByString:@" · "]) {
        NSString *lower = segment.lowercaseString;
        if ([lower hasSuffix:@".ipa"] ||
            [lower hasSuffix:@".tipa"]) {
            continue;
        }
        [kept addObject:segment];
    }
    return kept.count
        ? [kept componentsJoinedByString:@" · "] : nil;
}
- (NSDictionary *)rowModelForItem:(id)item
                        installed:(LCInstalledApp *)installed
                            match:(LCAppUpdateMatch *)match {
    NSString *stamp = [self rowModelStamp];
    if (![stamp isEqualToString:_rowModelStamp]) {
        _rowModelStamp = stamp;
        _rowModelCache = [NSMutableDictionary dictionary];
    }
    // Identity key + validation fields in the model:
    // formatting a key string per dequeue was allocation
    // churn on the scroll path.
    NSValue *key = [NSValue valueWithNonretainedObject:item];
    NSDictionary *cached = _rowModelCache[key];
    // The model retains its item (below), so the pointer
    // key cannot be recycled by a different item while
    // cached; identity check is the belt to that brace.
    if (cached && cached[@"item"] == item &&
        [cached[@"ignored"] boolValue] == match.ignored &&
        [cached[@"hasUpdate"] boolValue] == match.hasUpdate &&
        [cached[@"version"] isEqualToString:
            installed.version ?: @""]) {
        return cached;
    }
    LCUpdaterTargetResolution *resolution =
        match ? LCUpdaterResolutionForMatch(match) : nil;
    BOOL isUpdate = [self statusOfItem:item] ==
        LCUpdaterInstalledFilterUpdates;
    LCUpdaterSourceDisplayIdentity *identity = resolution
        ? LCUpdaterDisplayIdentityForResolutionSource(
              resolution.targetSource, _displayMap) : nil;
    LCSourceVersion *targetVersion =
        LCUpdaterTargetVersionForResolution(resolution);
    NSString *sizeText = LCFormatSize(targetVersion.size
                                          ?: targetVersion.displaySize);
    NSMutableArray<NSString *> *sourceParts = [NSMutableArray array];
    // Version + size complete, source name last and
    // truncatable (prototype subtitle order).
    if (sizeText.length) { [sourceParts addObject:sizeText]; }
    NSString *sourceName =
        LCUpdaterMetaPartWithoutIPAFileName(
            identity.wideDisplayName);
    if (sourceName.length) {
        [sourceParts addObject:sourceName];
    }
    // No real launch/open action exists for LC-hosted apps,
    // so the gray pill is Manage; Update only when actually
    // downloadable.
    BOOL canUpdate = isUpdate && match && !match.ignored &&
        resolution.hasAllowedDownload && targetVersion;
    NSAttributedString *meta = LCUpdaterAppCellMetaAttributedLocked(
        isUpdate ? (installed.version ?: @"?") : nil,
        match ? (LCUpdaterMetaPartWithoutIPAFileName(
                     LCUpdaterResolutionListVersionString(
                         resolution, installed,
                         installed.version))
                     ?: @"?")
              : (installed.version ?: @"?"),
        isUpdate && !match.ignored,
        match.ignored ? LCLocalized(@"Ignored") : nil,
        [sourceParts componentsJoinedByString:@" · "]);
    NSMutableArray<NSString *> *accessibleParts =
        [NSMutableArray arrayWithObject:installed.displayName ?: @""];
    [accessibleParts addObject:[self statusTextOfItem:item]];
    if (isUpdate && !match.ignored) {
        [accessibleParts addObject:[NSString stringWithFormat:
            @"%@ → %@", installed.version ?: @"?",
            LCUpdaterResolutionVersionString(resolution,
                                             installed.version)
                ?: @"?"]];
    } else if (match &&
               resolution.state == LCUpdaterTargetStateCurrent) {
        [accessibleParts addObject:
            LCUpdaterResolutionCurrentVersionString(resolution,
                                                    installed)];
    } else {
        [accessibleParts addObject:installed.version ?: @"?"];
    }
    if (identity.accessibleLabel.length) {
        [accessibleParts addObject:identity.accessibleLabel];
    }
    NSDictionary *model = @{
        @"item": item,
        @"ignored": @(match.ignored),
        @"hasUpdate": @(match.hasUpdate),
        @"version": installed.version ?: @"",
        @"meta": meta ?: [NSNull null],
        @"actionTitle": canUpdate ? LCLocalized(@"Update")
                                  : LCLocalized(@"Manage"),
        @"actionStyle": @(canUpdate ? LCPillStylePrimary
                                    : LCPillStyleNeutral),
        // Same Beta rule as Browse: the resolution target
        // or the latest version being a prerelease. Latest-
        // only hid the badge when the target was beta but
        // a newer stable existed (and vice versa Browse
        // showed it).
        @"beta": @(targetVersion.prerelease ||
                   match.sourceApp.latestVersion.prerelease),
        @"canUpdate": @(canUpdate),
        @"accessibilityLabel":
            [accessibleParts componentsJoinedByString:@", "],
        @"actionAccessibilityLabel": [NSString stringWithFormat:
            @"%@ %@",
            canUpdate ? LCLocalized(@"Update")
                      : LCLocalized(@"Manage"),
            installed.displayName ?: @""],
    };
    if (_rowModelCache.count >= 2000) {
        [_rowModelCache removeAllObjects];
    }
    _rowModelCache[key] = model;
    return model;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if ([self isSelfSection:indexPath.section]) {
        LCUpdaterAppCell *selfCell = [tableView
            dequeueReusableCellWithIdentifier:@"app"
                                 forIndexPath:indexPath];
        selfCell.backgroundColor = LCUpdaterPaperColor();
        selfCell.accessoryType =
            UITableViewCellAccessoryNone;
        [selfCell applyInstalledListStyle:YES];
        [selfCell applyLockedPrototypeDensity];
        [selfCell applyIconURL:nil];
        LCUpdaterSelfUpdateInfo *info =
            [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        NSInteger channel = LCUpdaterSelfUpdateChannel();
        NSString *channelText = channel == 2
            ? LCLocalized(@"Dev channel")
            : channel == 1 ? LCLocalized(@"Beta channel")
                           : LCLocalized(@"Stable channel");
        NSString *meta = info.isNewer
            ? LCLocalizedFormat(@"%@ → %@ · %@",
                  LCUpdaterVersion, info.version ?: @"",
                  channelText)
            : [NSString stringWithFormat:@"%@ · %@",
                  LCUpdaterVersion, channelText];
        [selfCell configureTitle:@"LCAppUpdater"
                  metaAttributed:[[NSAttributedString alloc]
                      initWithString:meta]
                     actionTitle:info.isNewer
                         ? LCLocalized(@"Update")
                         : LCLocalized(@"Manage")
                     actionStyle:info.isNewer
                         ? LCPillStylePrimary
                         : LCPillStyleNeutral];
        if (!info.isNewer) {
            // Self check action (Hui 2026-12-31):
            // arrow.clockwise 36 neutral fill, not check.
            [selfCell applyActionSymbol:@"arrow.clockwise"
                                  style:LCPillStyleNeutral];
        }
        [selfCell setBetaBadgeVisible:info.isPrerelease];
        __weak typeof(self) weakSelf = self;
        selfCell.actionHandler = ^{ [weakSelf tapSelfRow]; };
        [selfCell setActionAccessibilityLabel:info.isNewer
            ? LCLocalizedFormat(@"Update to %@",
                  info.version ?: @"")
            : LCLocalized(@"Check Updates")];
        selfCell.accessibilityLabel =
            [NSString stringWithFormat:@"LCAppUpdater, %@",
                meta];
        selfCell.accessibilityHint = nil;
        return selfCell;
    }
    id item = [self itemAtTableIndexPath:indexPath];
    if (!item) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        empty.backgroundColor = LCUpdaterPaperColor();
        [empty applyLockedPrototypeDensity];
        if (!_snapshot) {
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"Reading Installed Apps") detail:nil actionTitle:nil];
        } else if (_snapshot.installedApps.count == 0) {
            [empty configureSymbol:@"apps.iphone" title:LCLocalized(@"No Installed Apps") detail:nil actionTitle:nil];
        } else {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"No matching apps") detail:LCLocalized(@"Clear the search or try another keyword.") actionTitle:nil];
        }
        return empty;
    }
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    if (indexPath.section >= 0 &&
        indexPath.section < (NSInteger)_sectionKinds.count &&
        _sectionKinds[(NSUInteger)indexPath.section]
                .integerValue ==
            LCUpdaterInstalledSectionHero) {
        LCUpdaterHeroCell *hero = [tableView
            dequeueReusableCellWithIdentifier:@"hero"
                                 forIndexPath:indexPath];
        if (installed.icon) {
            [hero applyIcon:installed.icon];
        } else {
            [hero applyIconURL:match.sourceApp.iconURL];
        }
        NSDictionary *heroModel = [self rowModelForItem:item
                                              installed:installed
                                                  match:match];
        hero.titleLabel.text = installed.displayName;
        id heroMeta = heroModel[@"meta"];
        hero.metaLabel.text =
            heroMeta == [NSNull null] ? nil
                : [heroMeta string];
        [hero.updateButton
            setTitle:heroModel[@"actionTitle"]
                    ?: LCLocalized(@"Update")
            forState:UIControlStateNormal];
        [hero.notesButton setTitle:LCLocalized(@"What's New")
                          forState:UIControlStateNormal];
        __weak typeof(self) weakSelf = self;
        hero.updateHandler = ^{
            [weakSelf startUpdateForMatch:match];
        };
        hero.notesHandler = ^{
            [weakSelf openVersionsForItem:item];
        };
        hero.accessibilityLabel =
            heroModel[@"accessibilityLabel"];
        return hero;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    cell.backgroundColor = LCUpdaterPaperColor();
    // App Store purchased-apps style: no chevron, pill is the
    // affordance (Update blue filled, otherwise gray Manage).
    cell.accessoryType = UITableViewCellAccessoryNone;
    [cell applyInstalledListStyle:YES];
    [cell applyLockedPrototypeDensity];
    if (installed.icon) {
        [cell applyIcon:installed.icon];
    } else {
        [cell applyIconURL:match.sourceApp.iconURL];
    }
    NSDictionary *model = [self rowModelForItem:item
                                      installed:installed
                                          match:match];
    BOOL canUpdate = [model[@"canUpdate"] boolValue];
    id meta = model[@"meta"];
    [cell configureTitle:installed.displayName
          metaAttributed:meta == [NSNull null] ? nil : meta
             actionTitle:model[@"actionTitle"]
             actionStyle:(LCPillStyle)
                 [model[@"actionStyle"] integerValue]];
    [cell setBetaBadgeVisible:[model[@"beta"] boolValue]];
    __weak typeof(self) weakSelf = self;
    if (canUpdate) {
        cell.actionHandler = ^{ [weakSelf startUpdateForMatch:match]; };
    } else {
        cell.actionButton.accessibilityHint =
            LCLocalized(@"Open source linking, archives, and app options");
        cell.actionHandler = ^{
            [weakSelf showManagePageForApp:installed match:match];
        };
    }
    BOOL unmatched = indexPath.section >= 0 &&
        indexPath.section < (NSInteger)_sectionKinds.count &&
        _sectionKinds[(NSUInteger)indexPath.section]
                .integerValue ==
            LCUpdaterInstalledSectionUnmatched;
    if (unmatched && !canUpdate) {
        // Unmatched bind action (Hui 2026-12-31): link
        // 36 neutral fill, tap opens Manage/bind.
        [cell applyActionSymbol:@"link"
                          style:LCPillStyleNeutral];
        cell.actionButton.accessibilityHint =
            LCLocalized(@"Bind to track");
    }
    [cell setActionAccessibilityLabel:
        unmatched && !canUpdate
            ? [NSString stringWithFormat:@"%@ %@",
                  LCLocalized(@"Bind to track"),
                  installed.displayName ?: @""]
            : model[@"actionAccessibilityLabel"]];
    cell.accessibilityLabel = model[@"accessibilityLabel"];
    cell.accessibilityHint =
        LCLocalized(@"Shows version history and app details");
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self isSelfSection:indexPath.section]) {
        [self tapSelfRow];
        return;
    }
    id item = [self itemAtTableIndexPath:indexPath];
    if (item) {
        [self openVersionsForItem:item];
    } else {
        // Empty-state row (also the VoiceOver path, where
        // the blank-area tap gesture never fires).
        [_searchBar resignFirstResponder];
    }
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    (void)point;
    id item = [self itemAtTableIndexPath:indexPath];
    if (!item) { return nil; }
    return [self manageContextMenuForItem:item];
}
#pragma mark - Collection
/// Cached grid model (see _gridModelCache), same stamp/key
/// discipline as the table row model.
- (NSDictionary *)gridModelForItem:(id)item
                         installed:(LCInstalledApp *)installed
                             match:(LCAppUpdateMatch *)match {
    NSString *stamp = [self rowModelStamp];
    if (![stamp isEqualToString:_gridModelStamp]) {
        _gridModelStamp = stamp;
        _gridModelCache = [NSMutableDictionary dictionary];
    }
    NSValue *key = [NSValue valueWithNonretainedObject:item];
    NSDictionary *cached = _gridModelCache[key];
    if (cached && cached[@"item"] == item &&
        [cached[@"ignored"] boolValue] == match.ignored &&
        [cached[@"hasUpdate"] boolValue] == match.hasUpdate &&
        [cached[@"version"] isEqualToString:
            installed.version ?: @""]) {
        return cached;
    }
    NSString *status = [self statusTextOfItem:item];
    LCUpdaterTargetResolution *resolution = match
        ? LCUpdaterResolutionForMatch(match) : nil;
    LCUpdaterInstalledFilter itemStatus = [self statusOfItem:item];
    BOOL gridUpdate =
        itemStatus == LCUpdaterInstalledFilterUpdates &&
        match && !match.ignored;
    NSString *gridMeta;
    UIColor *gridMetaColor = nil;
    if (gridUpdate) {
        gridMeta = [NSString stringWithFormat:@"→ %@",
            LCUpdaterGridPlainVersion(resolution,
                                      installed, installed.version)];
        gridMetaColor = LCUpdaterAccentColor();
    } else if (match && match.ignored) {
        gridMeta = LCLocalized(@"Ignored");
    } else if (itemStatus ==
                   LCUpdaterInstalledFilterLatest && match) {
        NSString *v = installed.version ?: @"?";
        gridMeta = [v hasPrefix:@"v"] ? v
            : [NSString stringWithFormat:@"v%@", v];
    } else {
        gridMeta = status;
    }
    NSString *gridVersion =
        resolution.state == LCUpdaterTargetStateCurrent
            ? LCUpdaterResolutionCurrentVersionString(resolution,
                                                      installed)
            : (installed.version ?: @"?");
    NSDictionary *model = @{
        @"item": item,
        @"ignored": @(match.ignored),
        @"hasUpdate": @(match.hasUpdate),
        @"version": installed.version ?: @"",
        @"meta": gridMeta ?: [NSNull null],
        @"metaColor": gridMetaColor ?: [NSNull null],
        @"updateBadge": @(gridUpdate),
        @"currentBadge": @(itemStatus ==
                               LCUpdaterInstalledFilterLatest &&
                           match != nil),
        @"accessibilityLabel": LCLocalizedFormat(
            @"%@, %@, %@", installed.displayName, status,
            gridVersion),
    };
    if (_gridModelCache.count >= 2000) {
        [_gridModelCache removeAllObjects];
    }
    _gridModelCache[key] = model;
    return model;
}
- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)_items.count;
}
- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.item < 0 ||
        indexPath.item >= (NSInteger)_items.count) {
        // Stale index path (reload raced a count shrink):
        // blank cell instead of an out-of-bounds crash.
        LCUpdaterBrowseGridCell *blank = [collectionView
            dequeueReusableCellWithReuseIdentifier:@"grid"
                                      forIndexPath:indexPath];
        [blank applyLockedPrototypeDensity];
        [blank configureName:@"" meta:nil metaColor:nil
                 updateBadge:NO currentBadge:NO
                     iconURL:nil icon:nil];
        [blank setDetailsAccessibilityLabel:@""];
        blank.detailsHandler = nil;
        return blank;
    }
    id item = _items[indexPath.item];
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    __weak typeof(self) weakSelf = self;
    NSDictionary *model = [self gridModelForItem:item
                                       installed:installed
                                           match:match];
    id meta = model[@"meta"];
    id metaColor = model[@"metaColor"];
    LCUpdaterBrowseGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"grid" forIndexPath:indexPath];
    [cell applyLockedPrototypeDensity];
    [cell configureName:installed.displayName
                   meta:meta == [NSNull null] ? nil : meta
              metaColor:metaColor == [NSNull null] ? nil : metaColor
            updateBadge:[model[@"updateBadge"] boolValue]
           currentBadge:[model[@"currentBadge"] boolValue]
                iconURL:installed.icon ? nil : match.sourceApp.iconURL
                   icon:installed.icon];
    [cell setDetailsAccessibilityLabel:model[@"accessibilityLabel"]];
    cell.detailsHandler = ^{ [weakSelf openVersionsForItem:item]; };
    return cell;
}
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.item < (NSInteger)_items.count) {
        [self openVersionsForItem:_items[indexPath.item]];
    }
}
- (UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView
    contextMenuConfigurationForItemAtIndexPath:(NSIndexPath *)indexPath
                                         point:(CGPoint)point {
    (void)point;
    if (indexPath.item >= (NSInteger)_items.count) { return nil; }
    return [self manageContextMenuForItem:_items[indexPath.item]];
}
@end

/// Normalized name for bind-candidate matching: lowercase, alphanumeric
/// only — "My App!" and "myapp" compare equal.
static NSString *LCBindNormalizedName(NSString *name) {
    NSString *text = LCSafeString(name).lowercaseString;
    if (text.length == 0) {
        return @"";
    }
    NSCharacterSet *keep = [NSCharacterSet alphanumericCharacterSet];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([keep characterIsMember:c]) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

typedef NS_ENUM(NSInteger, LCUpdaterManageSectionKind) {
    LCUpdaterManageSectionActions = 0,
    LCUpdaterManageSectionSource,
    LCUpdaterManageSectionDescription,
    LCUpdaterManageSectionInfo,
    LCUpdaterManageSectionDanger,
};

typedef NS_ENUM(NSInteger, LCUpdaterManageActionRow) {
    LCUpdaterManageActionUpdate = 0,
    LCUpdaterManageActionReinstall,
    LCUpdaterManageActionRollback,
    LCUpdaterManageActionFollow,
    LCUpdaterManageActionUnfollow,
    LCUpdaterManageActionIgnore,
    LCUpdaterManageActionRestoreIgnored,
};

typedef NS_ENUM(NSInteger, LCUpdaterManageSourceRow) {
    LCUpdaterManageSourceStatus = 0,
    LCUpdaterManageSourceBind,
    LCUpdaterManageSourceChange,
    LCUpdaterManageSourceUnbind,
    LCUpdaterManageSourceSearchGitHub,
};

static BOOL LCUpdaterSameInstalledApp(LCInstalledApp *a, LCInstalledApp *b) {
    if (!a || !b) {
        return NO;
    }
    if (a == b) {
        return YES;
    }
    if (a.bundlePath.length && b.bundlePath.length) {
        return [a.bundlePath isEqualToString:b.bundlePath];
    }
    NSString *aFolder = a.folderName ?: @"";
    NSString *bFolder = b.folderName ?: @"";
    return a.bundleIdentifier.length && b.bundleIdentifier.length &&
        [a.bundleIdentifier caseInsensitiveCompare:b.bundleIdentifier] == NSOrderedSame &&
        [aFolder isEqualToString:bFolder];
}

static BOOL LCUpdaterSourceNameLooksLikeRawValue(NSString *text,
                                                 NSURL *url,
                                                 NSString *repo) {
    if (text.length == 0) {
        return YES;
    }
    if (url && [text isEqualToString:url.absoluteString]) {
        return YES;
    }
    if (repo.length && [text caseInsensitiveCompare:repo] == NSOrderedSame) {
        return YES;
    }
    NSString *trimmed =
        [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSURLComponents *components = [NSURLComponents componentsWithString:trimmed];
    return components.scheme.length > 0 &&
        (components.host.length > 0 || components.path.length > 0);
}

static LCUpdaterSourceDisplayIdentity *
LCUpdaterDisplayIdentityForBinding(NSDictionary *binding,
                                   NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (![binding isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSString *kind = LCSafeString(binding[@"kind"]);
    NSString *repo = LCSafeString(binding[@"repo"]);
    NSString *urlString = LCSafeString(binding[@"url"]);
    NSURL *url = urlString.length ? LCSafeURL(urlString, nil) : nil;
    BOOL isGitHub = [kind isEqualToString:@"github"] || repo.length > 0;
    NSString *storedName = LCSafeString(binding[@"sourceName"]);
    if (isGitHub) {
        NSString *fullName = repo;
        if (fullName.length == 0 && url) {
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            for (NSString *part in [url.path componentsSeparatedByString:@"/"]) {
                if (part.length) {
                    [parts addObject:part];
                }
            }
            if (parts.count >= 2) {
                fullName = [NSString stringWithFormat:@"%@/%@",
                            parts[parts.count - 2], parts.lastObject];
            }
        }
        NSString *key = LCUpdaterGitHubSourceKey(fullName) ?: @"";
        LCUpdaterSourceDisplayIdentity *mapped = key.length ? map[key] : nil;
        if (mapped) {
            return mapped;
        }
        NSURL *sourceURL = url ?: (fullName.length
            ? [NSURL URLWithString:[@"https://github.com/" stringByAppendingString:fullName]]
            : nil);
        BOOL rawName = LCUpdaterSourceNameLooksLikeRawValue(storedName, url, fullName);
        NSString *humanName = rawName ? @"" : storedName;
        LCUpdaterSourceDisplayIdentity *probe =
            LCUpdaterDisplayIdentityForSourceKey(@{}, key, @"", sourceURL, YES, fullName);
        if (rawName) {
            humanName = sourceURL ? probe.spokenOrigin : LCLocalized(@"Unnamed Source");
        }
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForSourceKey(@{}, key, humanName, sourceURL, YES, fullName);
        if (rawName && identity && [identity.humanName isEqualToString:identity.spokenOrigin]) {
            identity.accessibleLabel = identity.spokenOrigin;
        }
        return identity;
    }
    NSString *key = LCUpdaterCanonicalArchiveURLString(url) ?: LCUpdaterNormalizedSourceKey(urlString) ?: @"";
    LCUpdaterSourceDisplayIdentity *mapped = key.length ? map[key] : nil;
    if (mapped) {
        return mapped;
    }
    BOOL rawName = LCUpdaterSourceNameLooksLikeRawValue(storedName, url, repo);
    LCUpdaterSourceDisplayIdentity *probe =
        LCUpdaterDisplayIdentityForSourceKey(@{}, key, @"", url, NO, nil);
    NSString *humanName = rawName ? (url ? probe.spokenOrigin : LCLocalized(@"Unnamed Source"))
                                  : storedName;
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceKey(@{}, key, humanName, url, NO, nil);
    if (rawName && identity && [identity.humanName isEqualToString:identity.spokenOrigin]) {
        identity.accessibleLabel = identity.spokenOrigin;
    }
    return identity;
}

void LCUpdaterStyleManageCell(UITableViewCell *cell,
                                     NSString *symbol,
                                     UIColor *tint,
                                     UIColor *titleColor) {
    // Settings-style icon tile (Hui 2026-12-26: detail /
    // Manage pages should match Settings, plain glyphs
    // were the leftover). Status rows pass
    // secondaryLabelColor; a tile needs a saturated fill.
    // Shared style first: it would otherwise clobber the
    // 13pt detail font below back to 12pt.
    LCUpdaterStyleSettingsCell(cell);
    cell.textLabel.font = LCScaledFont(kLCDensityLargeName, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.textColor = titleColor ?: LCUpdaterInkColor();
    cell.detailTextLabel.font = LCScaledFont(12, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = LCUpdaterSecondaryTextColor();
    cell.detailTextLabel.numberOfLines = 2;
    if (symbol.length) {
        UIColor *tileTint = tint ?: LCUpdaterAccentColor();
        // isEqual, not pointer equality: dynamic system
        // colors are not guaranteed singleton instances.
        if ([tileTint isEqual:LCUpdaterSecondaryTextColor()]) {
            tileTint = LCUpdaterSecondaryTextColor();
        }
        LCUpdaterSetCellIconTile(cell, symbol, tileTint);
    } else {
        LCUpdaterHideCellIconTile(cell);
        cell.imageView.image = nil;
        cell.imageView.tintColor = nil;
        // StyleSettingsCell aligned the separator to the
        // tile text column; a no-icon row's text starts at
        // the plain margin, so its separator must too
        // (also clears a reused tile row's inset).
        cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    }
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
}

static BOOL LCManageHasDescription(LCAppUpdateMatch *match) {
    return [match.sourceApp.appDescription stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0;
}

@implementation LCUpdaterInstalledManageViewController {
    LCInstalledApp *_app;
    LCAppUpdateMatch *_match;
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, id> *_binding;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    NSMutableArray<NSNumber *> *_sections;
    BOOL _searchingGitHub;
    /// Bind-picker scan/present in flight: double-tapping
    /// the row stacked two scans and two pickers/alerts.
    BOOL _bindPickerInFlight;
    LCUpdaterDescriptionTranslator *_descriptionTranslator;
    /// Archived previous version for one-tap rollback, refreshed
    /// with the snapshot and on archive changes. Nil hides the row
    /// (same presentation as tweak Manage's backup row).
    LCUpdaterArchivedIPA *_rollbackArchive;
    NSDate *_lastDownloadsReload;
    /// Same lazy actual-size fallback cache as the detail page:
    /// scanned once, only when a declared size is missing.
    NSArray<LCUpdaterArchivedIPA *> *_archivedIPAsCache;
    /// Size index prebuilt when the archive scan lands:
    /// displaySizeForVersion: lookups, not archive scans.
    NSDictionary<NSString *, NSDictionary *> *_archivedSizeIndex;
    BOOL _archivedIPAsLoaded;
    /// Coalesced-reload state (#38), ported from the Versions
    /// page: description auto-translate, snapshot arrivals and
    /// layout/trait changes never rebuild the header or
    /// reloadData synchronously (layout/transition re-entry).
    /// They mark dirty + schedule one flush, gated on appeared /
    /// no transition / no modal / app active / not dragging.
    /// A snapshot stages until the flush so the model applies
    /// atomically with the reload that publishes it (no stale
    /// section/row index against a shrunken model).
    BOOL _pendingReloadData;
    BOOL _pendingHeaderRebuild;
    BOOL _pendingDownloadsRefresh;
    BOOL _coalescedReloadScheduled;
    /// Blocked-flush 0.4s polls already spent (capped in
    /// flushCoalescedReload; viewDidAppear / a successful
    /// flush resets). Uncapped, a covered/modal page
    /// polled forever.
    NSUInteger _coalescedFlushPollCount;
    BOOL _downloadsRetryScheduled;
    BOOL _transitionFlushHooked;
    BOOL _viewAppeared;
    BOOL _hasPainted;
    BOOL _hasAppearedOnce;
    NSTimeInterval _manageTimingStart;
    // Async archive lookup (rollback + size index): the
    // directory scan + verification used to run sync on the
    // push path (dispatch_sync into the downloads queue),
    // twice with the post-transition re-apply. Generation
    // guards stale arrivals; rows/header repaint on arrival
    // only when something actually changed.
    NSUInteger _archiveLookupGeneration;
    BOOL _archiveLookupInFlight;
    LCUpdaterSnapshot *_pendingSnapshot;
    /// Cached actionRows: numberOfRows / cellForRow /
    /// didSelect each recomputed resolution + follow +
    /// ignore lookups per call. Invalidated by
    /// rebuildSections / refreshRollbackArchive / the follow
    /// toggle — every path that can change its inputs while
    /// this page is alive (snapshot arrivals rebuild).
    NSArray<NSNumber *> *_cachedActionRows;
    /// Signature of the last applied Manage model: an
    /// identical re-broadcast/return appearance dedupes
    /// instead of rebuilding sections + header + reload +
    /// archive rescan per snapshot.
    NSString *_lastManageApplySignature;
    /// Description markdown render cache (text identity +
    /// category): cell config re-parsed the full text on
    /// every dequeue.
    NSString *_descriptionCacheText;
    NSString *_descriptionCacheCategory;
    NSAttributedString *_descriptionCacheAttributed;
    NSString *_descriptionCacheBounded;
    /// Description collapse (Versions parity): long
    /// descriptions fold to 6 lines + Show More/Less
    /// instead of pushing Info/Danger sections a full
    /// 20k-character cell away. Long verdict cached by
    /// text identity + width + category (numberOfRows
    /// asks repeatedly; measuring 20k chars per ask was
    /// the cost the cache exists to avoid).
    BOOL _descriptionExpanded;
    NSString *_descriptionLongCacheText;
    CGFloat _descriptionLongCacheWidth;
    NSString *_descriptionLongCacheCategory;
    BOOL _descriptionLongCacheValue;
}

- (instancetype)initWithApp:(LCInstalledApp *)app match:(LCAppUpdateMatch *)match {
    _manageTimingStart = [NSDate timeIntervalSinceReferenceDate];
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _app = app;
        _match = match;
        _snapshot = [LCUpdaterService sharedService].latestSnapshot;
        // _displayMap resolved in viewDidLoad: callers pass the
        // list/detail map via sourceDisplayMap, rebuilding it
        // here scanned the whole library on the push path.
        // _binding likewise loads in applySnapshotModel:
        // looking it up here too sanitized every stored
        // binding twice on the push path.
        _sections = [NSMutableArray array];
        _descriptionTranslator = [[LCUpdaterDescriptionTranslator alloc] init];
    }
    return self;
}

- (void)logManageTiming:(NSString *)stage {
    if (_manageTimingStart > 0) {
        LCLogDebug(@"ManageTiming %@: %.1fms", stage,
            ([NSDate timeIntervalSinceReferenceDate] -
             _manageTimingStart) * 1000.0);
    }
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    [self logManageTiming:@"viewDidLoad-super"];
    self.title = LCLocalized(@"Manage");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    LCApplyCardSectionInset(self.tableView);
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(snapshotArrived:)
                                                 name:LCUpdaterSnapshotDidRefreshNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(downloadsChanged:)
                                                 name:LCUpdaterAppDownloadsDidChangeNotification
                                               object:nil];
    _displayMap = self.sourceDisplayMap ?:
        LCUpdaterSourceDisplayMap(_snapshot);
    [self applySnapshot:_snapshot];
    [self logManageTiming:@"viewDidLoad-done"];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    // Title was set once in viewDidLoad; a language change
    // while covered (restore/sync) left it stale. The
    // apply signature already carries the language, so
    // rows/header repaint through the normal apply.
    self.title = LCLocalized(@"Manage");
    _viewAppeared = NO;
    [self logManageTiming:@"viewWillAppear"];
    if (!_hasAppearedOnce && _hasPainted) {
        // First push: viewDidLoad just applied this snapshot.
        // Staging it again below re-ran the whole model
        // (installed/match scan, binding, archive scan,
        // header, double reloadData) in the post-transition
        // flush — the Manage entry delay. Settle the header
        // at final width before the transition instead
        // (Detail parity), then let the transition run.
        [self.view layoutIfNeeded];
        if (LCTableHeaderNeedsRefresh(
                self.tableView,
                self.tableView.bounds.size.width)) {
            [self refreshHeader];
            _pendingHeaderRebuild = NO;
            [self.view layoutIfNeeded];
            self.tableView.contentOffset = CGPointMake(
                0, -self.tableView.adjustedContentInset.top);
        }
        LCUpdaterSnapshot *latest =
            [LCUpdaterService sharedService].latestSnapshot;
        if (!latest || latest == _snapshot) {
            if (_pendingSnapshot == _snapshot) {
                _pendingSnapshot = nil;
                _pendingReloadData = NO;
                _pendingHeaderRebuild = NO;
            }
            return;
        }
        // A newer snapshot landed between load and appear:
        // stage it through the normal coalesced path below.
    }
    if (animated || LCUpdaterHostTransitionCoordinator(self)) {
        // Inside a push/pop transition, applying the snapshot
        // + header + reload synchronously re-enters table
        // layout mid-transition (#38): stage it in the
        // coalesced flush, which waits for viewDidAppear +
        // visible-top + no ancestor transition.
        LCUpdaterSnapshot *latest =
            [LCUpdaterService sharedService].latestSnapshot;
        if (latest) {
            _pendingSnapshot = latest;
        }
        [self scheduleCoalescedReloadData:YES header:YES];
        return;
    }
    // Appearance reloads in full below, satisfying any work
    // dirtied while covered; the latest snapshot applies
    // immediately (pre-appearance, same turn as its reload).
    _pendingSnapshot = nil;
    _pendingReloadData = NO;
    _pendingHeaderRebuild = NO;
    _pendingDownloadsRefresh = NO;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    _viewAppeared = YES;
    _hasAppearedOnce = YES;
    [self logManageTiming:@"viewDidAppear"];
    // Auto-translate starts only after appearance (gated in
    // syncDescriptionTranslation); viewWillAppear / header
    // rebuilds during the push must not start it (#38).
    [self syncDescriptionTranslation];
    _coalescedFlushPollCount = 0;
    if (_pendingReloadData || _pendingHeaderRebuild ||
        _pendingDownloadsRefresh || _pendingSnapshot) {
        [self scheduleCoalescedReloadData:NO header:NO];
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    _viewAppeared = NO;
    if (self.isMovingFromParentViewController ||
        self.isBeingDismissed) {
        [_descriptionTranslator cancelPendingTranslation];
        _pendingSnapshot = nil;
    }
}
- (BOOL)coalescedReloadCanRun {
    return self.isViewLoaded && self.view.window && _viewAppeared &&
        LCUpdaterHostIsVisibleTop(self) &&
        UIApplication.sharedApplication.applicationState ==
            UIApplicationStateActive &&
        !self.presentedViewController &&
        !LCUpdaterHostTransitionCoordinator(self) &&
        !self.tableView.isDragging &&
        !self.tableView.isDecelerating &&
        !self.tableView.isTracking;
}
- (void)scheduleCoalescedReloadData:(BOOL)reloadData
                             header:(BOOL)header {
    if (!self.isViewLoaded) {
        return;
    }
    _pendingReloadData = _pendingReloadData || reloadData;
    _pendingHeaderRebuild = _pendingHeaderRebuild || header;
    if (_coalescedReloadScheduled) {
        return;
    }
    _coalescedReloadScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_coalescedReloadScheduled = NO;
        [controller flushCoalescedReload];
    });
}
- (void)flushCoalescedReload {
    if (!self.isViewLoaded ||
        (!_pendingReloadData && !_pendingHeaderRebuild &&
         !_pendingDownloadsRefresh && !_pendingSnapshot)) {
        return;
    }
    if (![self coalescedReloadCanRun]) {
        // Cap the 0.4s poll (~10s): a page held covered /
        // modal / dragging past that stops polling; the
        // pending flags stay set and viewDidAppear (or any
        // later schedule, whose flush re-checks the gate)
        // re-arms it. Transition completion below is the
        // other wakeup and is not capped.
        if (_viewAppeared && self.view.window &&
            _coalescedFlushPollCount < 25) {
            _coalescedFlushPollCount++;
            __weak typeof(self) weakRetry = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.4 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterInstalledManageViewController *controller =
                    weakRetry;
                if (controller &&
                    (controller->_pendingReloadData ||
                     controller->_pendingHeaderRebuild ||
                     controller->_pendingDownloadsRefresh ||
                     controller->_pendingSnapshot)) {
                    [controller scheduleCoalescedReloadData:NO
                                                     header:NO];
                }
            });
        }
        id<UIViewControllerTransitionCoordinator> coordinator =
            LCUpdaterHostTransitionCoordinator(self);
        if (coordinator && !_transitionFlushHooked) {
            _transitionFlushHooked = YES;
            __weak typeof(self) weakSelf = self;
            [coordinator animateAlongsideTransition:nil
                                         completion:^(
                __unused id<UIViewControllerTransitionCoordinatorContext> context) {
                LCUpdaterInstalledManageViewController *controller =
                    weakSelf;
                if (!controller) {
                    return;
                }
                controller->_transitionFlushHooked = NO;
                if (controller->_pendingReloadData ||
                    controller->_pendingHeaderRebuild ||
                    controller->_pendingDownloadsRefresh ||
                    controller->_pendingSnapshot) {
                    [controller scheduleCoalescedReloadData:NO
                                                     header:NO];
                }
            }];
        }
        return;
    }
    _coalescedFlushPollCount = 0;
    BOOL reloadData = _pendingReloadData;
    BOOL header = _pendingHeaderRebuild;
    BOOL downloads = _pendingDownloadsRefresh;
    _pendingReloadData = NO;
    _pendingHeaderRebuild = NO;
    _pendingDownloadsRefresh = NO;
    LCUpdaterSnapshot *staged = _pendingSnapshot;
    _pendingSnapshot = nil;
    if (staged) {
        // Model + sections + header + reload in one turn.
        [self applySnapshotModel:staged];
        return;
    }
    if (downloads) {
        // Archive mutation: rescan off-main (see
        // scheduleArchiveLookup); its arrival repaints if
        // the rollback/size actually changed. Clearing the
        // size cache here would blank the header size line
        // until arrival, so keep it until replaced.
        [self scheduleArchiveLookup];
        header = YES;
        reloadData = YES;
    }
    // Order reloadData -> header -> reloadData (#38), but
    // deduped: the pre-header reload publishes changed
    // counts; the post-header reload only re-runs when it
    // has new work — no pre-reload happened, or the header
    // rebuild itself changed counts (translation toggle).
    // Both reloads firing was a full extra reloadData +
    // layout per flush.
    BOOL preReloaded = NO;
    if (reloadData && ![self tableCountsMatchModel]) {
        [self.tableView reloadData];
        preReloaded = YES;
    }
    if (header) {
        NSString *descBefore =
            _descriptionTranslator.displayDescription;
        BOOL toggleBefore = _descriptionTranslator.showsToggle;
        [self refreshHeader];
        BOOL translatorMoved =
            (descBefore !=
                 _descriptionTranslator.displayDescription &&
             ![descBefore isEqualToString:
                 _descriptionTranslator.displayDescription]) ||
            toggleBefore != _descriptionTranslator.showsToggle;
        if (!preReloaded || translatorMoved ||
            ![self tableCountsMatchModel]) {
            [self.tableView reloadData];
        }
    } else if (reloadData && !preReloaded) {
        [self.tableView reloadData];
    }
    [self logManageTiming:@"coalesced-flush"];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // Layout only marks the header dirty (#38): rebuilding
    // assigns tableHeaderView / adjusts contentOffset, which
    // re-enters layout when done inside a layout pass.
    if (LCTableHeaderNeedsRefresh(self.tableView, self.tableView.bounds.size.width)) {
        [self scheduleCoalescedReloadData:NO header:YES];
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
        [self scheduleCoalescedReloadData:NO header:YES];
    }
}
- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    if (self.isViewLoaded) {
        [self scheduleCoalescedReloadData:NO header:YES];
    }
}

- (void)dealloc {
    [_descriptionTranslator cancelPendingTranslation];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    // Drop retained translation/archive caches; the coalesced
    // reload republishes originals. No auto re-translate is
    // armed by the clear (manual toggle still works).
    [_descriptionTranslator clearCachedTranslation];
    _descriptionCacheText = nil;
    _descriptionCacheAttributed = nil;
    _descriptionCacheBounded = nil;
    _archivedIPAsCache = nil;
    _archivedSizeIndex = nil;
    _archivedIPAsLoaded = NO;
    [self scheduleCoalescedReloadData:YES header:YES];
}

/// Stage a snapshot for the coalesced flush (atomic model +
/// reload, gated on appeared/no-transition/no-modal), or
/// apply immediately before first paint. Every post-paint
/// arrival routes here — notification and the
/// refreshAfterSourceChange completion alike — so no path
/// swaps the model synchronously under a transition, modal,
/// or scroll (#38).
- (void)stageSnapshotForCoalescedApply:
        (LCUpdaterSnapshot *)snapshot {
    if (!snapshot) {
        return;
    }
    if (!_hasPainted) {
        [self applySnapshot:snapshot];
        return;
    }
    _pendingSnapshot = snapshot;
    [self scheduleCoalescedReloadData:YES header:YES];
}

- (void)snapshotArrived:(NSNotification *)note {
    if (![note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        return;
    }
    // Identity guard: a stale re-post must not roll the page
    // back past the service's latest published snapshot.
    if (note.object !=
        [LCUpdaterService sharedService].latestSnapshot) {
        return;
    }
    [self stageSnapshotForCoalescedApply:note.object];
}

- (void)scheduleDownloadsRetryAfter:(NSTimeInterval)delay {
    if (_downloadsRetryScheduled) {
        return;
    }
    _downloadsRetryScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterInstalledManageViewController *controller =
            weakSelf;
        if (!controller) { return; }
        controller->_downloadsRetryScheduled = NO;
        [controller downloadsChanged:nil];
    });
}
- (void)downloadsChanged:(__unused NSNotification *)note {
    // Progress ticks post several times a second while a download
    // runs; the rollback archive cannot change until it finishes.
    // Throttled / still-downloading ticks are not dropped:
    // a trailing retry re-checks after the throttle window
    // (the finish transition's own post can land inside the
    // window or while another download still runs, and the
    // old early return then stranded a stale rollback row
    // until the next unrelated change). Off-window parks
    // the refresh as pending for viewDidAppear's flush.
    if (!self.isViewLoaded) {
        return;
    }
    if (!self.view.window) {
        _pendingDownloadsRefresh = YES;
        return;
    }
    NSTimeInterval sinceReload = _lastDownloadsReload
        ? [[NSDate date] timeIntervalSinceDate:_lastDownloadsReload]
        : 3.0;
    if (sinceReload < 3.0) {
        [self scheduleDownloadsRetryAfter:3.0 - sinceReload + 0.05];
        return;
    }
    for (LCUpdaterAppDownload *download in
         [[LCUpdaterAppDownloadManager sharedManager] allDownloadsCached]) {
        if (download.state == LCUpdaterAppDownloadStateDownloading) {
            [self scheduleDownloadsRetryAfter:3.0];
            return;
        }
    }
    _lastDownloadsReload = [NSDate date];
    // Async probe (scheduleArchiveLookup): the sync
    // rollbackArchive… call scanned + verified the archive
    // directory on the main thread per notification. The
    // async arrival already no-ops when the rollback is
    // unchanged and sizes are loaded, and publishes model +
    // coalesced reload atomically when something changed
    // (#38), so no separate probe/pending flag is needed.
    [self scheduleArchiveLookup];
}

/// Table cached section/row counts vs the current model.
- (BOOL)tableCountsMatchModel {
    if ([self.tableView numberOfSections] !=
        (NSInteger)_sections.count) {
        return NO;
    }
    for (NSInteger section = 0;
         section < (NSInteger)_sections.count; section++) {
        NSInteger rows;
        switch ([self sectionKind:section]) {
            case LCUpdaterManageSectionActions:
                rows = (NSInteger)[self actionRows].count; break;
            case LCUpdaterManageSectionSource:
                rows = (NSInteger)[self sourceRows].count; break;
            case LCUpdaterManageSectionDescription:
                rows = 1 + ([self descriptionIsLong] ? 1 : 0)
                    + (_descriptionTranslator.showsToggle
                           ? 1 : 0); break;
            case LCUpdaterManageSectionInfo:
            case LCUpdaterManageSectionDanger:
            default:
                rows = 1; break;
        }
        if ([self.tableView numberOfRowsInSection:section] != rows) {
            return NO;
        }
    }
    return YES;
}

/// Rollback archive + archived-size index, off-main: both
/// scan the archive directory (rollback also verifies
/// candidates) behind a dispatch_sync, which blocked the
/// push transition when run in applySnapshotModel. First
/// paint shows every other row correctly; the rollback row
/// / size line insert on arrival only if they changed.
/// The size index rides the same job so displaySizeForVersion
/// never scans on the main thread either.
- (void)scheduleArchiveLookup {
    NSUInteger generation = ++_archiveLookupGeneration;
    _archiveLookupInFlight = YES;
    NSString *bundle = _app.bundleIdentifier;
    NSString *version = _app.version;
    NSString *build = _app.buildVersion;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterAppDownloadManager *manager =
            [LCUpdaterAppDownloadManager sharedManager];
        LCUpdaterArchivedIPA *rollback =
            [manager rollbackArchiveForBundleIdentifier:bundle
                                       installedVersion:version
                                         installedBuild:build];
        NSArray<LCUpdaterArchivedIPA *> *archives =
            [manager archivedIPAs];
        NSDictionary *sizeIndex =
            LCUpdaterArchivedSizeIndex(archives);
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterInstalledManageViewController *controller =
                weakSelf;
            if (!controller ||
                controller->_archiveLookupGeneration !=
                    generation) {
                return;
            }
            controller->_archiveLookupInFlight = NO;
            BOOL sameRollback =
                (controller->_rollbackArchive.filePath ==
                     rollback.filePath ||
                 [controller->_rollbackArchive.filePath
                     isEqualToString:rollback.filePath]) &&
                (controller->_rollbackArchive.version ==
                     rollback.version ||
                 [controller->_rollbackArchive.version
                     isEqualToString:rollback.version]);
            BOOL sizeWasLoaded = controller->_archivedIPAsLoaded;
            // A changed size index alone (archive added /
            // pruned, rollback untouched) must repaint the
            // header size line; the old gate swapped the
            // index in silently and left the old size up.
            BOOL sizeChanged =
                (controller->_archivedSizeIndex == nil) !=
                    (sizeIndex == nil) ||
                (sizeIndex &&
                 ![controller->_archivedSizeIndex
                     isEqual:sizeIndex]);
            controller->_rollbackArchive = rollback;
            controller->_archivedIPAsCache = archives;
            controller->_archivedSizeIndex = sizeIndex;
            controller->_archivedIPAsLoaded = YES;
            [controller logManageTiming:@"archive-lookup"];
            if (!sameRollback || !sizeWasLoaded || sizeChanged) {
                [controller rebuildSections];
                [controller scheduleCoalescedReloadData:YES
                                                 header:YES];
            }
        });
    });
}

- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    [self applySnapshotModel:snapshot];
}
- (void)applySnapshotModel:(LCUpdaterSnapshot *)snapshot {
    // Published-only, like the tab pages: substitute the
    // published snapshot for an unpublished/superseded
    // one; with nothing published, keep the page as held
    // (the rebuild below still runs for first paint).
    LCUpdaterSnapshot *latest =
        [LCUpdaterService sharedService].latestSnapshot;
    if (!LCUpdaterSnapshotIsPublished(snapshot, latest)) {
        snapshot = latest;
    }
    BOOL sameSnapshot = snapshot && snapshot == _snapshot;
    _binding = [[LCUpdaterService sharedService] appBindingForBundleIdentifier:_app.bundleIdentifier];
    // Dedupe: signature over everything this page renders
    // or acts on -- snapshot display signature + state
    // generation, app/match identity fields, binding,
    // rollback/archive state, translator display, and
    // header metrics. Equal = skip the display-map
    // rebuild, installed/match scans, section rebuild,
    // header, reload, and archive rescan entirely.
    NSString *applySignature = snapshot
        ? [NSString stringWithFormat:
            @"%@|%lu|%@|%@|%@|%d|%d|%d|%@|%@|%@|%d|%@|%@|%@|%d|%.0f|%@|%d",
            snapshot.displaySignature ?: @"",
            (unsigned long)snapshot.stateGeneration,
            _app.bundleIdentifier ?: @"", _app.version ?: @"",
            _app.buildVersion ?: @"", _app.isShared,
            _match.hasUpdate, _match.ignored,
            _match.sourceApp.name ?: @"",
            _match.sourceApp.latestVersion.displayVersion ?: @"",
            [_binding description] ?: @"",
            _archivedIPAsLoaded,
            _rollbackArchive.filePath ?: @"",
            _rollbackArchive.version ?: @"",
            _descriptionTranslator.displayDescription ?: @"",
            _descriptionTranslator.showsToggle,
            self.tableView.bounds.size.width,
            self.traitCollection
                .preferredContentSizeCategory ?: @"",
            LCUpdaterUsesEnglish()]
        : nil;
    if (_hasPainted && applySignature.length &&
        snapshot.displaySignature.length &&
        [applySignature isEqualToString:
            _lastManageApplySignature]) {
        [self logManageTiming:@"apply-dedupe"];
        return;
    }
    if (snapshot) {
        // Reuse the presenting page's map for the snapshot it
        // was built from; only a genuinely new snapshot needs
        // the library-wide rebuild.
        _snapshot = snapshot;
        if (!sameSnapshot || !_displayMap) {
            _displayMap = LCUpdaterSourceDisplayMap(snapshot);
        }
        if (sameSnapshot && _match) {
            // Presenter resolved app+match out of this exact
            // snapshot: the installed/matches scans below
            // would only re-find the same objects (and
            // allocate a merged matches array) on the push
            // path. A nil match still scans: the detail page
            // can present a direct-source app whose match
            // only the snapshot knows.
            _app = _match.installed ?: _app;
        } else {
            for (LCInstalledApp *app in snapshot.installedApps) {
                if (LCUpdaterSameInstalledApp(app, _app)) {
                    _app = app;
                    break;
                }
            }
            _match = nil;
            for (LCAppUpdateMatch *match in
                 snapshot.updates ?: @[]) {
                if (LCUpdaterSameInstalledApp(match.installed,
                                              _app)) {
                    _match = match;
                    _app = match.installed;
                    break;
                }
            }
            if (!_match) {
                for (LCAppUpdateMatch *match in
                     snapshot.upToDate ?: @[]) {
                    if (LCUpdaterSameInstalledApp(match.installed,
                                                  _app)) {
                        _match = match;
                        _app = match.installed;
                        break;
                    }
                }
            }
        }
    }
    // Archive state survives snapshot applies (downloads
    // changes rescan via scheduleArchiveLookup); clearing it
    // here forced a directory rescan per apply. Kick the
    // async lookup only when nothing is loaded/in flight,
    // or the app identity changed under a new snapshot.
    if (!_archivedIPAsLoaded && !_archiveLookupInFlight) {
        [self scheduleArchiveLookup];
    }
    // Loaded archive state is not rescanned per apply:
    // downloadsChanged owns archive mutations.
    [self rebuildSections];
    // reloadData -> header -> reloadData (#38), deduped
    // like the flush: post-header reload only when no
    // pre-reload ran or the header changed counts.
    BOOL preReloaded = NO;
    if (![self tableCountsMatchModel]) {
        [self.tableView reloadData];
        preReloaded = YES;
    }
    NSString *descBefore =
        _descriptionTranslator.displayDescription;
    BOOL toggleBefore = _descriptionTranslator.showsToggle;
    [self refreshHeader];
    BOOL translatorMoved =
        (descBefore != _descriptionTranslator.displayDescription &&
         ![descBefore isEqualToString:
             _descriptionTranslator.displayDescription]) ||
        toggleBefore != _descriptionTranslator.showsToggle;
    if (!preReloaded || translatorMoved ||
        ![self tableCountsMatchModel]) {
        [self.tableView reloadData];
    }
    _lastManageApplySignature = applySignature;
    _hasPainted = YES;
    [self logManageTiming:@"applySnapshotModel"];
}

- (void)rebuildSections {
    _cachedActionRows = nil;
    [_sections removeAllObjects];
    if ([self actionRows].count) {
        [_sections addObject:@(LCUpdaterManageSectionActions)];
    }
    [_sections addObject:@(LCUpdaterManageSectionSource)];
    if (LCManageHasDescription(_match)) {
        [_sections addObject:@(LCUpdaterManageSectionDescription)];
    }
    if (_app.bundleIdentifier.length) {
        [_sections addObject:@(LCUpdaterManageSectionInfo)];
    }
    if (!_app.isShared) {
        [_sections addObject:@(LCUpdaterManageSectionDanger)];
    }
}

- (LCUpdaterManageSectionKind)sectionKind:(NSInteger)section {
    if (section < 0 || section >= (NSInteger)_sections.count) {
        return LCUpdaterManageSectionInfo;
    }
    return (LCUpdaterManageSectionKind)
        _sections[(NSUInteger)section].integerValue;
}

- (BOOL)descriptionIsLong {
    NSString *text = _descriptionTranslator.displayDescription;
    // Card inset 20/side + cell text margin 16/side.
    CGFloat width = self.tableView.bounds.size.width - 72;
    NSString *category = UIApplication.sharedApplication
        .preferredContentSizeCategory ?: @"";
    if (_descriptionLongCacheText == text &&
        fabs(_descriptionLongCacheWidth - width) < 0.5 &&
        [_descriptionLongCacheCategory
            isEqualToString:category]) {
        return _descriptionLongCacheValue;
    }
    _descriptionLongCacheText = text;
    _descriptionLongCacheWidth = width;
    _descriptionLongCacheCategory = category;
    _descriptionLongCacheValue =
        LCDescriptionExceedsCollapsedLines(text, width);
    return _descriptionLongCacheValue;
}

- (LCSourceVersion *)updateVersion {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    return resolution.state == LCUpdaterTargetStateUpdate && resolution.hasAllowedDownload
        ? LCUpdaterTargetVersionForResolution(resolution) : nil;
}

- (LCSourceVersion *)reinstallVersion {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    BOOL installable = resolution.state == LCUpdaterTargetStateCurrent ||
        resolution.state == LCUpdaterTargetStateInstall;
    return installable && resolution.hasAllowedDownload
        ? LCUpdaterTargetVersionForResolution(resolution) : nil;
}

- (NSArray<NSNumber *> *)actionRows {
    if (_cachedActionRows) {
        return _cachedActionRows;
    }
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    if ([self updateVersion]) {
        [rows addObject:@(LCUpdaterManageActionUpdate)];
    }
    if ([self reinstallVersion]) {
        [rows addObject:@(LCUpdaterManageActionReinstall)];
    }
    // Rollback is independent of update/ignore state: an ignored
    // app can still roll back, and rolling back neither sets nor
    // clears the ignore.
    if (_rollbackArchive) {
        [rows addObject:@(LCUpdaterManageActionRollback)];
    }
    // Follow is independent of update/ignore state (an unmatched
    // app can be followed by bundle ID and alerts when a source
    // later matches it; an ignored app still priority-alerts).
    // Same gate as the detail page: no entry for a blank bundle
    // ID, and none when any matched/target/bound source is
    // LCAppUpdater itself (announced by the self-update check).
    BOOL followSelfPlugin = LCUpdaterMatchOrSourcesAreSelfPlugin(
            _match, nil, _snapshot, _app.bundleIdentifier) ||
        LCUpdaterAppMatchIsSelfPlugin(
            LCSafeString(_binding[@"repo"]),
            LCSafeString(_binding[@"url"]));
    if (LCUpdaterFollowEntryVisible(_app.bundleIdentifier,
                                    followSelfPlugin)) {
        BOOL followed = LCUpdaterFollowedKeyForBundle(
            _app.bundleIdentifier, _snapshot) != nil;
        [rows addObject:@(followed ? LCUpdaterManageActionUnfollow
                                   : LCUpdaterManageActionFollow)];
    }
    NSDictionary *ignoredEntry = [[LCUpdaterService sharedService]
        ignoredEntryForBundleIdentifier:_app.bundleIdentifier];
    if (!ignoredEntry && _app.bundleIdentifier.length) {
        [rows addObject:@(LCUpdaterManageActionIgnore)];
    }
    if (ignoredEntry) {
        [rows addObject:@(LCUpdaterManageActionRestoreIgnored)];
    }
    _cachedActionRows = [rows copy];
    return _cachedActionRows;
}

- (NSArray<NSNumber *> *)sourceRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(LCUpdaterManageSourceStatus)];
    // A stale binding whose source vanished still needs
    // Change/Unlink entry even when a declared-bundle match
    // exists: otherwise it can never be removed.
    BOOL bound = _match.bound || _binding != nil;
    if (bound) {
        [rows addObject:@(LCUpdaterManageSourceChange)];
        [rows addObject:@(LCUpdaterManageSourceUnbind)];
    } else if (!_match && _app.bundleIdentifier.length) {
        [rows addObject:@(LCUpdaterManageSourceBind)];
    }
    // Unmatched apps (no match at all, including a saved link whose
    // source vanished) can search all of GitHub for a repo to bind.
    if (!_match && _app.bundleIdentifier.length) {
        [rows addObject:@(LCUpdaterManageSourceSearchGitHub)];
    }
    return rows;
}

/// Same description auto-translation as the detail page.
- (void)syncDescriptionTranslation {
    [_descriptionTranslator setDescription:_match.sourceApp.appDescription
                                  subtitle:_match.sourceApp.subtitle];
    if (!_viewAppeared) {
        // Originals/toggle state set for first paint; auto
        // start waits for viewDidAppear (#38).
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_descriptionTranslator autoTranslateWithReload:^{
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller || !controller.isViewLoaded) {
            return;
        }
        // Coalesced + deferred past layout/transition (#38),
        // like the Versions page.
        [controller scheduleCoalescedReloadData:YES header:YES];
    }];
}
- (NSNumber *)displaySizeForVersion:(LCSourceVersion *)version {
    if (!version) {
        return nil;
    }
    NSNumber *declared = LCUpdaterNormalizedDeclaredSize(version.size) ?:
        LCUpdaterNormalizedDeclaredSize(version.displaySize);
    if (declared) {
        return declared;
    }
    if (!_archivedIPAsLoaded) {
        // Never scan the archive directory on the main
        // thread for a size line: the async lookup fills
        // the index and repaints the header on arrival.
        if (!_archiveLookupInFlight) {
            [self scheduleArchiveLookup];
        }
        return nil;
    }
    return LCUpdaterArchivedDisplaySizeFromIndex(
        _archivedSizeIndex, _app.bundleIdentifier, version);
}
- (void)refreshHeader {
    [self syncDescriptionTranslation];
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    LCUpdaterTargetResolution *resolution = _match
        ? LCUpdaterResolutionForMatch(_match)
        : LCUpdaterResolveAggregateTarget(@[], _app.version, _app.buildVersion);
    // Labeled file size for the target/latest downloadable
    // version, falling back to the latest version (same rule as
    // the detail header); hidden when no size is known.
    LCSourceVersion *sizeVersion =
        (resolution.hasAllowedDownload
            ? LCUpdaterTargetVersionForResolution(resolution) : nil)
        ?: _match.allVersions.firstObject;
    NSString *fileSizeLine = LCUpdaterFileSizeLine(
        [self displaySizeForVersion:sizeVersion]);
    UIView *header = LCMakeAppSummaryHeader(width,
                                            _app.displayName,
                                            _app,
                                            _match,
                                            resolution,
                                            NO,
                                            _app.bundleIdentifier,
                                            _match.sourceApp.iconURL,
                                            _match.allVersions ?: @[],
                                            _descriptionTranslator.displaySubtitle,
                                            _displayMap ?: @{},
                                            nil, nil, nil, nil, nil,
                                            fileSizeLine);
    LCSizeTableHeader(self.tableView, header);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)_sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterManageSectionActions:
            return (NSInteger)[self actionRows].count;
        case LCUpdaterManageSectionSource:
            return (NSInteger)[self sourceRows].count;
        case LCUpdaterManageSectionDescription:
            return 1 + ([self descriptionIsLong] ? 1 : 0)
                + (_descriptionTranslator.showsToggle ? 1 : 0);
        case LCUpdaterManageSectionInfo:
        case LCUpdaterManageSectionDanger:
            return 1;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterManageSectionActions:
            return LCLocalized(@"Update & Install");
        case LCUpdaterManageSectionSource:
            return LCLocalized(@"Update Source");
        case LCUpdaterManageSectionDescription:
            return LCLocalized(@"Description");
        case LCUpdaterManageSectionInfo:
            return LCLocalized(@"App Info");
        case LCUpdaterManageSectionDanger:
            return LCLocalized(@"Danger Zone");
    }
    return nil;
}

// Prototype section header (16/700 ink, non-sticky
// grouped): title-only system headers rendered gray
// uppercase and, in plain style, frosted sticky.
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
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return nil;
}

- (NSString *)sourceStatusTitle {
    if (_match.bound) {
        return LCLocalized(@"Linked");
    }
    if (!_match && _binding) {
        return LCLocalized(@"Link unavailable");
    }
    if (_match) {
        return LCLocalized(@"Auto-matched");
    }
    return LCLocalized(@"Not Linked");
}

- (NSString *)matchedSourceDisplayName {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(
            resolution.metadataSource ?: resolution.targetSource, _displayMap);
    if (identity.wideDisplayName.length) {
        return identity.wideDisplayName;
    }
    return resolution.metadataSourceName ?: resolution.targetSource.sourceName
        ?: _match.sourceApp.sourceName;
}

- (NSString *)matchedSourceAccessibleName {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(
            resolution.metadataSource ?: resolution.targetSource, _displayMap);
    if (identity.accessibleLabel.length) {
        return identity.accessibleLabel;
    }
    return [self matchedSourceDisplayName] ?: @"";
}

- (NSString *)sourceStatusDetail {
    LCUpdaterSourceDisplayIdentity *bindingIdentity =
        LCUpdaterDisplayIdentityForBinding(_binding, _displayMap);
    NSString *bindingName = bindingIdentity.wideDisplayName ?: @"";
    if (_match.bound) {
        return bindingName.length
            ? bindingName
            : ([self matchedSourceDisplayName] ?: @"");
    }
    if (!_match && _binding) {
        return bindingName;
    }
    if (_match) {
        return [self matchedSourceDisplayName] ?: @"";
    }
    return LCLocalized(@"Not Linked");
}

- (NSString *)sourceStatusAccessibleDetail {
    LCUpdaterSourceDisplayIdentity *bindingIdentity =
        LCUpdaterDisplayIdentityForBinding(_binding, _displayMap);
    NSString *bindingName = bindingIdentity.accessibleLabel ?: @"";
    if (_match.bound) {
        return bindingName.length
            ? bindingName
            : ([self matchedSourceAccessibleName] ?: @"");
    }
    if (!_match && _binding) {
        return bindingName;
    }
    if (_match) {
        return [self matchedSourceAccessibleName] ?: @"";
    }
    return LCLocalized(@"Not Linked");
}

- (UITableViewCell *)actionCellForTableView:(UITableView *)tableView
                                        row:(LCUpdaterManageActionRow)row {
    // Follow/ignore dequeue their own reuse identifiers
    // below; dequeuing manage-action first pulled a cell
    // out of the reuse pool only to discard it.
    if (row == LCUpdaterManageActionFollow ||
        row == LCUpdaterManageActionUnfollow) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-follow"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                          reuseIdentifier:@"manage-follow"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        BOOL unfollow = row == LCUpdaterManageActionUnfollow;
        LCUpdaterStyleManageCell(cell,
                                 unfollow ? @"star.fill" : @"star",
                                 LCUpdaterTileYellowColor(),
                                 LCUpdaterTileYellowColor());
        cell.textLabel.text = unfollow
            ? LCLocalized(@"Unfollow")
            : LCLocalized(@"Follow");
        cell.detailTextLabel.text = unfollow
            ? LCLocalized(@"Priority update alerts are on for this app.")
            : LCLocalized(@"Get a priority alert when this app updates.");
        cell.accessibilityLabel = nil;
        return cell;
    }
    if (row == LCUpdaterManageActionIgnore ||
        row == LCUpdaterManageActionRestoreIgnored) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-ignore"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                          reuseIdentifier:@"manage-ignore"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        BOOL restore = row == LCUpdaterManageActionRestoreIgnored;
        LCUpdaterStyleManageCell(cell,
                                 restore ? @"bell" : @"bell.slash",
                                 restore ? LCUpdaterSuccessTextColor()
                                         : LCUpdaterTileOrangeColor(),
                                 restore ? LCUpdaterSuccessTextColor()
                                         : LCUpdaterTileOrangeColor());
        cell.textLabel.text = restore
            ? LCLocalized(@"Stop Ignoring")
            : LCLocalized(@"Ignore This App");
        cell.detailTextLabel.text = restore
            ? LCLocalized(@"Updates for this app are ignored.")
            : LCLocalized(@"Ignore all updates for this app.");
        cell.accessibilityLabel = nil;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-action"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"manage-action"];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    if (row == LCUpdaterManageActionRollback) {
        // Same presentation as tweak Manage's backup row; the
        // detail names the archived previous version it installs.
        LCUpdaterStyleManageCell(cell, @"arrow.uturn.backward",
                                 LCUpdaterAccentColor(),
                                 LCUpdaterAccentColor());
        cell.textLabel.text =
            LCLocalized(@"Roll Back to Previous Version");
        // Name the actual previous version it installs, not
        // the archive's declared tag (#32).
        NSString *rollbackVersion =
            _rollbackArchive.actualVersion.length
                ? _rollbackArchive.actualVersion
                : _rollbackArchive.version;
        NSMutableArray<NSString *> *meta = [NSMutableArray array];
        if (rollbackVersion.length) {
            [meta addObject:rollbackVersion];
        }
        if (_rollbackArchive.preUpdateBackup) {
            [meta addObject:LCLocalized(@"Pre-update backup")];
        }
        NSString *date = LCFormatDate(_rollbackArchive.modifiedDate);
        if (date.length) {
            [meta addObject:date];
        }
        if (_rollbackArchive.sourceLabel.length) {
            [meta addObject:_rollbackArchive.sourceLabel];
        }
        cell.detailTextLabel.text =
            [meta componentsJoinedByString:@" · "];
        cell.accessibilityLabel = LCLocalizedFormat(
            @"Roll back %@ to %@", _app.displayName,
            rollbackVersion);
        return cell;
    }
    LCSourceVersion *version = row == LCUpdaterManageActionUpdate
        ? [self updateVersion]
        : [self reinstallVersion];
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    NSString *targetVersion = LCUpdaterResolutionVersionString(resolution, version.displayVersion);
    NSString *title = row == LCUpdaterManageActionUpdate
        ? LCLocalizedFormat(@"Update to %@", targetVersion)
        : LCUpdaterResolutionActionTitle(resolution);
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    if (targetVersion.length) {
        [meta addObject:targetVersion];
    }
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap ?: @{});
    if (identity.wideDisplayName.length) {
        [meta addObject:identity.wideDisplayName];
    }
    NSString *size = LCFormatSize([self displaySizeForVersion:version]);
    if (size.length) {
        [meta addObject:size];
    }
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) {
        [meta addObject:date];
    }
    LCUpdaterStyleManageCell(cell,
                             row == LCUpdaterManageActionUpdate ? @"arrow.down" : @"arrow.clockwise",
                             LCUpdaterAccentColor(),
                             LCUpdaterAccentColor());
    cell.textLabel.text = title;
    cell.detailTextLabel.text = [meta componentsJoinedByString:@" · "];
    // A reused rollback cell must not keep its rollback label.
    cell.accessibilityLabel = nil;
    return cell;
}

- (UITableViewCell *)sourceCellForTableView:(UITableView *)tableView
                                        row:(LCUpdaterManageSourceRow)row {
    if (row == LCUpdaterManageSourceStatus) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-source-status"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                          reuseIdentifier:@"manage-source-status"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        LCUpdaterStyleManageCell(cell, @"link", LCUpdaterSecondaryTextColor(), LCUpdaterInkColor());
        cell.textLabel.text = LCLocalized(@"Current Update Source");
        NSString *statusTitle = [self sourceStatusTitle];
        NSString *statusDetail = [self sourceStatusDetail];
        NSString *accessibleDetail = [self sourceStatusAccessibleDetail];
        cell.detailTextLabel.text = statusDetail.length
            ? [NSString stringWithFormat:@"%@ · %@", statusTitle, statusDetail]
            : statusTitle;
        cell.accessibilityLabel = accessibleDetail.length
            ? LCLocalizedFormat(@"%@, %@", statusTitle, accessibleDetail)
            : statusTitle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-source-action"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"manage-source-action"];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    BOOL destructive = row == LCUpdaterManageSourceUnbind;
    BOOL searchRow = row == LCUpdaterManageSourceSearchGitHub;
    NSString *symbol = searchRow ? @"magnifyingglass"
        : (row == LCUpdaterManageSourceBind ? @"plus.circle"
        : (row == LCUpdaterManageSourceChange ? @"arrow.triangle.2.circlepath" : @"minus.circle"));
    NSString *title = searchRow
        ? (_searchingGitHub ? LCLocalized(@"Searching GitHub…")
                            : LCLocalized(@"Search GitHub"))
        : (row == LCUpdaterManageSourceBind ? LCLocalized(@"Link Update Source")
        : (row == LCUpdaterManageSourceChange ? LCLocalized(@"Change Link") : LCLocalized(@"Unlink")));
    LCUpdaterStyleManageCell(cell,
                             symbol,
                             destructive ? LCUpdaterDangerColor() : LCUpdaterAccentColor(),
                             destructive ? LCUpdaterDangerColor() : LCUpdaterAccentColor());
    cell.textLabel.text = title;
    LCUpdaterSourceDisplayIdentity *bindingIdentity =
        LCUpdaterDisplayIdentityForBinding(_binding, _displayMap);
    // Change/Unlink carry no visible subtitle: the repo
    // already shows on Current (and Reinstall) above
    // (Hui 2026-12-28). Identity stays in the
    // accessibility label only.
    NSString *visibleDetail = searchRow
        ? LCLocalized(@"Search all of GitHub by bundle ID and app name.")
        : (row == LCUpdaterManageSourceBind
        ? LCLocalized(@"Choose a source or enter a repository/URL manually.")
        : nil);
    NSString *accessibleDetail = (searchRow || row == LCUpdaterManageSourceBind)
        ? visibleDetail
        : (bindingIdentity.accessibleLabel
               ?: bindingIdentity.wideDisplayName);
    cell.selectionStyle = (searchRow && _searchingGitHub)
        ? UITableViewCellSelectionStyleNone
        : UITableViewCellSelectionStyleDefault;
    cell.detailTextLabel.text = visibleDetail;
    cell.accessibilityLabel = accessibleDetail.length
        ? LCLocalizedFormat(@"%@, %@", title, accessibleDetail)
        : title;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterManageSectionActions: {
            NSArray<NSNumber *> *rows = [self actionRows];
            if (indexPath.row < 0 ||
                indexPath.row >= (NSInteger)rows.count) {
                return [[UITableViewCell alloc] init];
            }
            return [self actionCellForTableView:tableView
                                            row:(LCUpdaterManageActionRow)rows[(NSUInteger)indexPath.row].integerValue];
        }
        case LCUpdaterManageSectionSource: {
            NSArray<NSNumber *> *rows = [self sourceRows];
            if (indexPath.row < 0 ||
                indexPath.row >= (NSInteger)rows.count) {
                return [[UITableViewCell alloc] init];
            }
            return [self sourceCellForTableView:tableView
                                            row:(LCUpdaterManageSourceRow)rows[(NSUInteger)indexPath.row].integerValue];
        }
        case LCUpdaterManageSectionDescription: {
            if (indexPath.row == 1 && [self descriptionIsLong]) {
                // Show More/Less under the collapsed
                // description (Versions parity).
                UITableViewCell *toggle = [tableView dequeueReusableCellWithIdentifier:@"manage-description-expand"];
                toggle.backgroundColor = LCUpdaterPaperColor();
                if (!toggle) {
                    toggle = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                    reuseIdentifier:@"manage-description-expand"];
                    toggle.backgroundColor = LCUpdaterPaperColor();
                }
                toggle.selectionStyle = UITableViewCellSelectionStyleDefault;
                toggle.textLabel.numberOfLines = 1;
                toggle.textLabel.font = LCScaledFont(15, UIFontWeightRegular);
                toggle.textLabel.textColor = LCUpdaterAccentColor();
                toggle.textLabel.adjustsFontForContentSizeCategory = YES;
                toggle.textLabel.text = LCLocalized(
                    _descriptionExpanded ? @"Show Less" : @"Show More");
                toggle.detailTextLabel.text = nil;
                toggle.imageView.image = nil;
                toggle.accessoryType = UITableViewCellAccessoryNone;
                return toggle;
            }
            if (indexPath.row > 0) {
                UITableViewCell *toggle = [tableView dequeueReusableCellWithIdentifier:@"manage-description-translate"];
                toggle.backgroundColor = LCUpdaterPaperColor();
                if (!toggle) {
                    toggle = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                    reuseIdentifier:@"manage-description-translate"];
                    toggle.backgroundColor = LCUpdaterPaperColor();
                }
                toggle.selectionStyle = UITableViewCellSelectionStyleDefault;
                toggle.textLabel.numberOfLines = 1;
                toggle.textLabel.font = LCScaledFont(15, UIFontWeightRegular);
                toggle.textLabel.textColor = LCUpdaterAccentColor();
                toggle.textLabel.adjustsFontForContentSizeCategory = YES;
                toggle.textLabel.text = _descriptionTranslator.toggleTitle;
                toggle.detailTextLabel.text = nil;
                toggle.imageView.image = nil;
                toggle.accessoryType = UITableViewCellAccessoryNone;
                return toggle;
            }
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-description"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                              reuseIdentifier:@"manage-description"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.numberOfLines =
                (!_descriptionExpanded && [self descriptionIsLong])
                    ? 6 : 0;
            cell.textLabel.lineBreakMode =
                NSLineBreakByTruncatingTail;
            cell.textLabel.font = LCScaledFont(14, UIFontWeightRegular);
            cell.textLabel.textColor = LCUpdaterInkColor();
            cell.textLabel.adjustsFontForContentSizeCategory = YES;
            NSString *displayDescription = _descriptionTranslator.displayDescription;
            // Markdown render cached by text identity +
            // category: full-text parse per dequeue was
            // the description cell's scroll cost.
            NSString *category = UIApplication.sharedApplication
                .preferredContentSizeCategory ?: @"";
            if (_descriptionCacheText != displayDescription ||
                ![_descriptionCacheCategory
                    isEqualToString:category]) {
                _descriptionCacheText = displayDescription;
                _descriptionCacheCategory = category;
                _descriptionCacheAttributed =
                    LCDescriptionAttributedString(displayDescription);
                _descriptionCacheBounded = nil;
            }
            NSAttributedString *notes =
                _descriptionCacheAttributed;
            if (notes.length) {
                if (cell.textLabel.attributedText != notes) {
                    cell.textLabel.attributedText = notes;
                }
            } else {
                // Bounded like the Versions page: the plain
                // fallback must not hand UIKit an unbounded
                // source-metadata string to lay out (#38).
                if (!_descriptionCacheBounded) {
                    _descriptionCacheBounded =
                        [LCUpdaterBoundedTextPrefix(
                            displayDescription, 30000, 20000,
                            @"…", NULL)
                            stringByTrimmingCharactersInSet:
                                [NSCharacterSet
                                    whitespaceAndNewlineCharacterSet]];
                }
                if (![cell.textLabel.text isEqualToString:
                        _descriptionCacheBounded]) {
                    cell.textLabel.text =
                        _descriptionCacheBounded;
                }
            }
            cell.accessoryType = UITableViewCellAccessoryNone;
            return cell;
        }
        case LCUpdaterManageSectionInfo: {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-copy"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                              reuseIdentifier:@"manage-copy"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            LCUpdaterStyleManageCell(cell, @"doc.on.doc", LCUpdaterAccentColor(), LCUpdaterAccentColor());
            cell.textLabel.text = LCLocalized(@"Copy bundle ID");
            cell.detailTextLabel.text = _app.bundleIdentifier;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        case LCUpdaterManageSectionDanger: {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-danger"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                              reuseIdentifier:@"manage-danger"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            LCUpdaterStyleManageCell(cell, @"trash", LCUpdaterDangerColor(), LCUpdaterDangerColor());
            cell.textLabel.text = LCLocalized(@"Uninstall");
            return cell;
        }
    }
    return [[UITableViewCell alloc] init];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCUpdaterLightHaptic();
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterManageSectionActions: {
            NSArray<NSNumber *> *rows = [self actionRows];
            if (indexPath.row < 0 ||
                indexPath.row >= (NSInteger)rows.count) {
                return;
            }
            LCUpdaterManageActionRow row =
                (LCUpdaterManageActionRow)rows[(NSUInteger)indexPath.row].integerValue;
            if (row == LCUpdaterManageActionFollow ||
                row == LCUpdaterManageActionUnfollow) {
                __weak typeof(self) weakSelf = self;
                LCUpdaterToggleFollowApp(self, _app.displayName,
                    _app.bundleIdentifier,
                    LCUpdaterFollowEquivalentKeysForBundle(
                        _app.bundleIdentifier, _snapshot), ^{
                    LCUpdaterInstalledManageViewController *controller =
                        weakSelf;
                    // Async completion: coalesced reload, never
                    // a direct reloadData under whatever is on
                    // screen now (#38). Sections are unchanged
                    // (Follow <-> Unfollow keeps the row); only
                    // the cached action rows are stale.
                    controller->_cachedActionRows = nil;
                    [controller scheduleCoalescedReloadData:YES
                                                     header:NO];
                });
                return;
            }
            if (row == LCUpdaterManageActionIgnore) {
                if (LCUpdaterIgnoreApp(_app.displayName, _app.bundleIdentifier)) {
                    _match.ignored = YES;
                    [self rebuildSections];
                    [self.tableView reloadData];
                }
                return;
            }
            if (row == LCUpdaterManageActionRestoreIgnored) {
                LCUpdaterRestoreIgnoredBundle(_app.bundleIdentifier);
                _match.ignored = NO;
                [self rebuildSections];
                [self.tableView reloadData];
                return;
            }
            if (row == LCUpdaterManageActionRollback) {
                // One tap into the existing confirm flow with the
                // archived previous version. Badge/ignore state is
                // deliberately untouched.
                __weak typeof(self) weakSelf = self;
                LCUpdaterInstallArchivedIPA(self, _rollbackArchive,
                                            _app.version, _app.buildVersion,
                                            _app.icon, ^{
                    LCUpdaterInstalledManageViewController *controller =
                        weakSelf;
                    if (!controller) {
                        return;
                    }
                    // Async completion: stage the rollback
                    // refresh for the coalesced flush instead
                    // of mutating the model + direct reloadData
                    // under a transition/modal (#38).
                    controller->_pendingDownloadsRefresh = YES;
                    [controller scheduleCoalescedReloadData:YES
                                                     header:YES];
                });
                return;
            }
            LCSourceVersion *version = row == LCUpdaterManageActionUpdate
                ? [self updateVersion]
                : [self reinstallVersion];
            LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
            if (!resolution.hasAllowedDownload || !version) {
                return;
            }
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap ?: @{});
            NSString *targetVersion = LCUpdaterResolutionVersionString(resolution, version.displayVersion);
            NSString *action = row == LCUpdaterManageActionUpdate
                ? LCLocalizedFormat(@"Update to %@", targetVersion)
                : LCUpdaterResolutionActionTitle(resolution);
            LCUpdaterDownloadThenInstallWithSourceIdentity(self,
                                                           _app.displayName,
                                                           _app.version,
                                                           targetVersion,
                                                           version,
                                                           _app.bundleIdentifier,
                                                           action,
                                                           identity,
                                                           _match.sourceApp.iconURL,
                                                           _app.icon);
            return;
        }
        case LCUpdaterManageSectionSource: {
            NSArray<NSNumber *> *rows = [self sourceRows];
            if (indexPath.row < 0 ||
                indexPath.row >= (NSInteger)rows.count) {
                return;
            }
            LCUpdaterManageSourceRow row =
                (LCUpdaterManageSourceRow)rows[(NSUInteger)indexPath.row].integerValue;
            if (row == LCUpdaterManageSourceStatus) {
                return;
            }
            if (row == LCUpdaterManageSourceBind || row == LCUpdaterManageSourceChange) {
                [self showBindPickerForApp:_app indexPath:indexPath];
            } else if (row == LCUpdaterManageSourceSearchGitHub) {
                [self searchGitHubForApp:_app];
            } else if (row == LCUpdaterManageSourceUnbind) {
                [self unbindApp:_app];
            }
            return;
        }
        case LCUpdaterManageSectionDescription:
            if (indexPath.row == 1 && [self descriptionIsLong]) {
                _descriptionExpanded = !_descriptionExpanded;
                [self scheduleCoalescedReloadData:YES
                                         header:NO];
                return;
            }
            if (indexPath.row > 0) {
                __weak typeof(self) weakSelf = self;
                [_descriptionTranslator toggleFromHost:self reload:^{
                    LCUpdaterInstalledManageViewController *controller = weakSelf;
                    if (!controller) {
                        return;
                    }
                    [controller scheduleCoalescedReloadData:YES
                                                     header:YES];
                }];
            }
            return;
        case LCUpdaterManageSectionInfo:
            [UIPasteboard generalPasteboard].string = _app.bundleIdentifier;
            [self showManageAlertWithTitle:LCLocalized(@"Copied")
                                   message:_app.bundleIdentifier
                                      popOnOK:NO];
            return;
        case LCUpdaterManageSectionDanger:
            [self confirmUninstallApp:_app];
            return;
    }
}

- (void)showManageAlertWithTitle:(NSString *)title
                         message:(NSString *)message
                        popOnOK:(BOOL)popOnOK {
    // Copied / no-candidates / uninstalled are pure
    // notifications: toast (on the nav view, so it survives
    // the uninstall pop). Failures keep the card.
    BOOL isFailure = [title isEqualToString:
                          LCLocalized(@"Uninstall Failed")] ||
        [title isEqualToString:LCLocalized(@"Linking Failed")] ||
        [title isEqualToString:
            LCLocalized(@"GitHub Search Failed")];
    if (!isFailure) {
        NSString *text = message.length
            ? [NSString stringWithFormat:@"%@: %@", title, message]
            : title;
        LCUpdaterShowToastOnController(self, text,
            [title isEqualToString:LCLocalized(@"Copied")] ||
            [title isEqualToString:LCLocalized(@"Uninstalled")]
                ? LCUpdaterToastStyleSuccess
                : LCUpdaterToastStyleInfo);
        if (popOnOK) {
            [self.navigationController
                popViewControllerAnimated:YES];
        }
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                             style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        if (!popOnOK) {
            return;
        }
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        [controller.navigationController popViewControllerAnimated:YES];
    }]];
    LCUpdaterPresentResult(self, alert);
}

- (void)refreshAfterSourceChange {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            // Coalesced staging like every other snapshot
            // arrival: applying synchronously here swapped
            // sections/header/reloadData under whatever
            // transition/modal/scroll was running when the
            // refresh landed (#38). Stage the published
            // snapshot, never a superseded completion value.
            LCUpdaterSnapshot *published =
                [LCUpdaterService sharedService].latestSnapshot;
            [controller stageSnapshotForCoalescedApply:
                published ?: snapshot];
        }
    }];
}

/// Candidate source apps that plausibly ARE this app: same bundle ID or
/// same normalized name. Apps with no bundle ID are excluded — they can
/// never match updates, so binding one would be a dead link. One
/// candidate → confirm; several → pick; none → manual entry of a GitHub
/// repo or JSON source URL.
- (void)showBindPickerForApp:(LCInstalledApp *)app indexPath:(NSIndexPath *)indexPath {
    if (_bindPickerInFlight || !app) {
        return;
    }
    _bindPickerInFlight = YES;
    [self showBindPickerForApp:app indexPath:indexPath
                       attempt:0 coveredRetries:0];
}
- (void)showBindPickerForApp:(LCInstalledApp *)app
                   indexPath:(NSIndexPath *)indexPath
                     attempt:(NSUInteger)attempt
              coveredRetries:(NSUInteger)coveredRetries {
    (void)indexPath;
    // Library scan (~8,000 apps, normalized-name per app)
    // + display-map build off-main; picker presents on main.
    LCUpdaterSnapshot *snapshot = _snapshot;
    NSArray<LCSourceApp *> *library = snapshot.library ?: @[];
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *capturedMap =
        _displayMap;
    NSDictionary<NSString *, id> *binding = _binding;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap =
        capturedMap ?: LCUpdaterSourceDisplayMap(snapshot);
    NSString *wantedName = LCBindNormalizedName(app.displayName);
    NSMutableArray<LCSourceApp *> *candidates = [NSMutableArray array];
    for (LCSourceApp *sourceApp in library) {
        BOOL sameID = sourceApp.bundleIdentifier.length &&
            app.bundleIdentifier.length &&
            [sourceApp.bundleIdentifier caseInsensitiveCompare:app.bundleIdentifier] == NSOrderedSame;
        BOOL sameName = wantedName.length && [LCBindNormalizedName(sourceApp.name) isEqualToString:wantedName];
        // Name-matched listings with no declared bundle are
        // linkable by source+name; excluding them dead-ended
        // relinking for nil-bundle listings.
        if (sameID || sameName) {
            [candidates addObject:sourceApp];
        }
    }
    BOOL hasBinding = binding != nil;
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (LCSourceApp *candidate in candidates) {
        LCUpdaterSourceDisplayIdentity *identity = LCUpdaterDisplayIdentityForSourceApp(candidate, displayMap);
        NSString *sourceLabel = identity.wideDisplayName.length
            ? [NSString stringWithFormat:@"%@ · %@", identity.wideDisplayName, identity.spokenOrigin]
            : identity.accessibleLabel;
        [titles addObject:sourceLabel.length
            ? [NSString stringWithFormat:@"%@ · %@", candidate.name ?: @"", sourceLabel]
            : (candidate.name ?: @"")];
    }
    NSInteger boundIndex = -1;
    if (hasBinding) {
        NSString *boundRepo = LCSafeString(binding[@"repo"]);
        NSString *boundURL = LCSafeString(binding[@"url"]);
        for (NSUInteger i = 0; i < candidates.count; i++) {
            LCSourceApp *candidate = candidates[i];
            BOOL repoMatch = boundRepo.length &&
                candidate.gitHubFullName.length &&
                [boundRepo caseInsensitiveCompare:
                    candidate.gitHubFullName] == NSOrderedSame;
            BOOL urlMatch = boundURL.length &&
                candidate.sourceURL &&
                [boundURL isEqualToString:
                    candidate.sourceURL.absoluteString];
            if (repoMatch || urlMatch) {
                boundIndex = (NSInteger)i;
                break;
            }
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (!controller.view.window) {
            controller->_bindPickerInFlight = NO;
            return;
        }
        if (!LCUpdaterHostIsVisibleTop(controller) ||
            controller.presentedViewController ||
            LCUpdaterHostTransitionCoordinator(controller)) {
            // Covered by a push/modal/transition: window
            // alone let the picker push/present over the
            // covering page. Wait bounded (~9s) for the
            // page to surface, then drop the stale intent.
            if (coveredRetries >= 20) {
                controller->_bindPickerInFlight = NO;
            }
            if (coveredRetries < 20) {
                // Poll visibility only; rescan once the
                // page surfaces, not per poll.
                [controller retryBindPickerForApp:app
                                          attempt:attempt
                                   coveredRetries:
                                       coveredRetries + 1];
            }
            return;
        }
        if (controller->_snapshot != snapshot && attempt < 2) {
            // Library moved under the scan: rescan fresh
            // rather than offer stale candidates -- but
            // bounded: progressive publishes replace the
            // snapshot every ~150ms, faster than an
            // 8000-app scan, so an unbounded rescan never
            // presented at all. After 2 rescans the scanned
            // candidates (name/bundle matches) present as-is.
            [controller showBindPickerForApp:app indexPath:nil
                                     attempt:attempt + 1
                              coveredRetries:0];
            return;
        }
        // Terminal presentation: release the guard first so
        // a later tap (after this picker/alert resolves)
        // can start a fresh scan.
        controller->_bindPickerInFlight = NO;
        if (candidates.count == 0 && !hasBinding) {
            [controller showManualBindEntryForApp:app];
            return;
        }
        if (candidates.count == 1 && !hasBinding) {
            [controller confirmBindApp:app
                          toSourceApp:candidates.firstObject];
            return;
        }
        [titles addObject:LCLocalized(@"Enter manually…")];
        LCUpdaterPushChoiceSelected(controller,
            LCLocalized(@"Link Update Source"), titles, boundIndex,
            ^(NSInteger index) {
            LCUpdaterInstalledManageViewController *host = weakSelf;
            if (!host) return;
            if (index == (NSInteger)candidates.count) {
                [host showManualBindEntryForApp:app];
            } else if (index >= 0 &&
                       index < (NSInteger)candidates.count) {
                [host confirmBindApp:app
                         toSourceApp:candidates[(NSUInteger)index]];
            }
        });
    });
    });
}

- (void)retryBindPickerForApp:(LCInstalledApp *)app
                      attempt:(NSUInteger)attempt
               coveredRetries:(NSUInteger)coveredRetries {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterInstalledManageViewController *controller =
            weakSelf;
        if (!controller) {
            return;
        }
        if (!controller.view.window) {
            controller->_bindPickerInFlight = NO;
            return;
        }
        if (!LCUpdaterHostIsVisibleTop(controller) ||
            controller.presentedViewController ||
            LCUpdaterHostTransitionCoordinator(controller)) {
            if (coveredRetries < 20) {
                [controller retryBindPickerForApp:app
                                          attempt:attempt
                                   coveredRetries:
                                       coveredRetries + 1];
            } else {
                controller->_bindPickerInFlight = NO;
            }
            return;
        }
        [controller showBindPickerForApp:app indexPath:nil
                                 attempt:attempt
                          coveredRetries:0];
    });
}
- (void)confirmBindApp:(LCInstalledApp *)app toSourceApp:(LCSourceApp *)sourceApp {
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap =
        _displayMap ?: LCUpdaterSourceDisplayMap(_snapshot);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(sourceApp, displayMap);
    NSString *sourceLabel = identity.wideDisplayName.length
        ? [NSString stringWithFormat:@"%@ · %@",
           identity.wideDisplayName, identity.spokenOrigin]
        : identity.accessibleLabel;
    NSString *detail = sourceLabel.length
        ? [NSString stringWithFormat:@"%@ · %@", sourceApp.name ?: @"", sourceLabel]
        : (sourceApp.name ?: @"");
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:LCLocalized(@"Link this update source?")
                                                                     message:[NSString stringWithFormat:@"%@\n%@", app.displayName, detail]
                                                              preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Link") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller bindApp:app toSourceApp:sourceApp];
        }
    }]];
    LCUpdaterPresentFromHost(self, confirm);
}

- (void)bindApp:(LCInstalledApp *)app toSourceApp:(LCSourceApp *)sourceApp {
    NSMutableDictionary *binding = [NSMutableDictionary dictionary];
    if (sourceApp.isGitHub) {
        binding[@"kind"] = @"github";
        binding[@"repo"] = sourceApp.gitHubFullName ?: @"";
        binding[@"sourceName"] = sourceApp.sourceName ?: @"";
    } else {
        binding[@"kind"] = @"json";
        binding[@"url"] = LCUpdaterCanonicalArchiveURLString(sourceApp.sourceURL) ?: @"";
        binding[@"sourceName"] = sourceApp.sourceName ?: @"";
    }
    binding[@"appName"] = sourceApp.name ?: @"";
    [[LCUpdaterService sharedService] saveAppBinding:binding forBundleIdentifier:app.bundleIdentifier];
    LCUpdaterShowToastOnController(self,
        LCLocalized(@"Source bound"), LCUpdaterToastStyleSuccess);
    [self refreshAfterSourceChange];
}

- (void)showManualBindEntryForApp:(LCInstalledApp *)app {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Link Update Source")
                                                                   message:LCLocalized(@"Enter a GitHub repository (owner/repo) or a JSON source URL. It will be added as a source first, then linked to this app.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = LCLocalized(@"owner/repo or https://example.com/apps.json");
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.keyboardType = UIKeyboardTypeURL;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Link") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        NSString *input = alert.textFields.firstObject.text;
        if (!controller || !input.length) {
            return;
        }
        LCUpdaterService *service = [LCUpdaterService sharedService];
        NSMutableDictionary *binding = [NSMutableDictionary dictionary];
        if ([LCUpdaterService inputLooksLikeGitHubRepo:input]) {
            NSString *owner = nil;
            NSString *repoName = nil;
            if (![LCGitHubRepo parseInput:input owner:&owner repo:&repoName]) {
                [controller showBindError:LCLocalized(@"Could not recognize a GitHub repository. Use https://github.com/owner/repo or owner/repo.")];
                return;
            }
            NSError *addError = [service addGitHubRepoFromInput:input];
            if (addError && addError.code != 5) {
                [controller showBindError:LCUpdaterLocalizedErrorMessage(addError)];
                return;
            }
            binding[@"kind"] = @"github";
            binding[@"repo"] = [NSString stringWithFormat:@"%@/%@", owner, repoName];
            binding[@"sourceName"] = [NSString stringWithFormat:@"GitHub · %@/%@", owner, repoName];
        } else {
            NSError *addError = [service addJSONSourceURLString:input];
            if (addError && addError.code != 3) {
                [controller showBindError:LCUpdaterLocalizedErrorMessage(addError)];
                return;
            }
            NSURL *url = LCSafeURL([input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]], nil);
            binding[@"kind"] = @"json";
            binding[@"url"] = LCUpdaterCanonicalArchiveURLString(url) ?: @"";
            binding[@"sourceName"] = url.host.length ? url.host : LCLocalized(@"JSON Source");
        }
        binding[@"appName"] = app.displayName ?: @"";
        [service saveAppBinding:binding forBundleIdentifier:app.bundleIdentifier];
        [controller refreshAfterSourceChange];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}

#pragma mark - Search GitHub (unmatched apps)

/// Localized reason line for a search candidate, e.g.
/// "Bundle ID in description · IPA in Releases · ★ 1.2k".
- (NSString *)gitHubCandidateReasonText:(LCUpdaterGitHubCandidate *)candidate {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    LCUpdaterGitHubCandidateReason reasons = candidate.reasons;
    if (reasons & LCUpdaterGitHubCandidateReasonBundleIdentifierInMetadata) {
        [parts addObject:LCLocalized(@"Bundle ID in repo info")];
    } else if (reasons & LCUpdaterGitHubCandidateReasonBundleIdentifierInReadme) {
        [parts addObject:LCLocalized(@"Bundle ID found on GitHub")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonExactName) {
        [parts addObject:LCLocalized(@"Name matches")];
    } else if (reasons & LCUpdaterGitHubCandidateReasonSimilarName) {
        [parts addObject:LCLocalized(@"Similar name")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonNameInDescription) {
        [parts addObject:LCLocalized(@"Name in description")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonHasIPA) {
        [parts addObject:candidate.latestIPATag.length
            ? LCLocalizedFormat(@"IPA %@ in Releases", candidate.latestIPATag)
            : LCLocalized(@"IPA in Releases")];
    } else if (reasons & LCUpdaterGitHubCandidateReasonNoIPA) {
        [parts addObject:LCLocalized(@"No IPA in Releases")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonHasTweak) {
        [parts addObject:LCLocalized(@"Tweak in Releases")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonRecentlyUpdated) {
        [parts addObject:LCLocalized(@"Recently updated")];
    }
    if (candidate.stars > 0) {
        NSString *stars = candidate.stars >= 1000
            ? [NSString stringWithFormat:@"%.1fk", candidate.stars / 1000.0]
            : [NSString stringWithFormat:@"%ld", (long)candidate.stars];
        [parts addObject:[NSString stringWithFormat:@"★ %@", stars]];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonFork) {
        [parts addObject:LCLocalized(@"Fork")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonArchived) {
        [parts addObject:LCLocalized(@"Archived")];
    }
    if (reasons & LCUpdaterGitHubCandidateReasonAlreadyAdded) {
        [parts addObject:LCLocalized(@"Already added")];
    }
    return [parts componentsJoinedByString:@" · "];
}

- (void)searchGitHubForApp:(LCInstalledApp *)app {
    if (_searchingGitHub || !app.bundleIdentifier.length) {
        return;
    }
    _searchingGitHub = YES;
    [self scheduleCoalescedReloadData:YES header:NO];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService]
        searchGitHubCandidatesForAppName:app.displayName
                        bundleIdentifier:app.bundleIdentifier
                              completion:^(NSArray<LCUpdaterGitHubCandidate *> *candidates,
                                           NSError *error) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_searchingGitHub = NO;
        // Async completion: coalesced reload (#38), the
        // alert/choice below queues for a free host itself.
        [controller scheduleCoalescedReloadData:YES header:NO];
        if (error) {
            [controller showManageAlertWithTitle:LCLocalized(@"GitHub Search Failed")
                                         message:LCUpdaterLocalizedErrorMessage(error)
                                        popOnOK:NO];
            return;
        }
        if (candidates.count == 0) {
            [controller showManageAlertWithTitle:LCLocalized(@"No GitHub Candidates")
                                         message:LCLocalizedFormat(
                                             @"No repository matching %@ or %@ was found on GitHub.",
                                             app.bundleIdentifier,
                                             app.displayName ?: @"")
                                        popOnOK:NO];
            return;
        }
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (LCUpdaterGitHubCandidate *candidate in candidates) {
            NSString *reasonText = [controller gitHubCandidateReasonText:candidate];
            [titles addObject:[NSString stringWithFormat:@"%@ · %ld\n%@",
                candidate.fullName, (long)candidate.score, reasonText]];
        }
        // Async completion: a dialog may be up by now; queue
        // for a free host instead of the short retry.
        LCUpdaterPushChoiceWhenFree(controller, LCLocalized(@"Search GitHub"), titles,
            ^(NSInteger index) {
                LCUpdaterInstalledManageViewController *host = weakSelf;
                if (host && index >= 0 && index < (NSInteger)candidates.count) {
                    [host confirmBindApp:app
                     toGitHubCandidate:candidates[(NSUInteger)index]];
                }
            });
    }];
}

/// Confirm before binding a search result — a wrong repo would feed
/// this app someone else's IPA, so the score/reasons (and the no-IPA
/// warning) are shown again here, not just in the list.
- (void)confirmBindApp:(LCInstalledApp *)app
   toGitHubCandidate:(LCUpdaterGitHubCandidate *)candidate {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"%@\n%@ · %ld",
        app.displayName, candidate.fullName, (long)candidate.score]];
    NSString *reasonText = [self gitHubCandidateReasonText:candidate];
    if (reasonText.length) {
        [lines addObject:reasonText];
    }
    if (candidate.repoDescription.length) {
        [lines addObject:candidate.repoDescription];
    }
    BOOL tweakOnly = (candidate.reasons &
                      LCUpdaterGitHubCandidateReasonNoIPA) &&
                     (candidate.reasons &
                      LCUpdaterGitHubCandidateReasonHasTweak);
    if (candidate.reasons & LCUpdaterGitHubCandidateReasonNoIPA) {
        [lines addObject:tweakOnly
            ? LCLocalized(@"This repository has no .ipa in its recent releases, so linking it won't provide updates yet. It has tweak files — import it as a tweak instead?")
            : LCLocalized(@"This repository has no .ipa in its recent releases, so linking it won't provide updates yet.")];
    }
    [lines addObject:LCLocalized(
        @"The repository will be added as a GitHub source, then linked to this app.")];
    UIAlertController *confirm = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Link this update source?")
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                                 style:UIAlertActionStyleCancel
                                               handler:nil]];
    if (tweakOnly) {
        [confirm addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Import as Tweak")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                LCUpdaterOpenTweakGitHubImport(
                    LCUpdaterPluginContainer(controller), candidate.fullName);
            }
        }]];
    }
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Link")
                                                 style:UIAlertActionStyleDefault
                                               handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller bindApp:app toGitHubCandidate:candidate];
        }
    }]];
    LCUpdaterPresentFromHost(self, confirm);
}

/// Same binding mechanism as manual entry: add the repo as a GitHub
/// source (already-added is fine), then save the app binding. The
/// repo's own bundleIdentifier/displayName are deliberately left
/// alone, so Unlink fully unmatches the app again.
- (void)bindApp:(LCInstalledApp *)app
    toGitHubCandidate:(LCUpdaterGitHubCandidate *)candidate {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSError *addError = [service addGitHubRepoFromInput:candidate.fullName];
    if (addError && addError.code != 5) {
        [self showBindError:LCUpdaterLocalizedErrorMessage(addError)];
        return;
    }
    NSDictionary *binding = @{
        @"kind": @"github",
        @"repo": candidate.fullName,
        @"sourceName": [NSString stringWithFormat:@"GitHub · %@", candidate.fullName],
        @"appName": app.displayName ?: @"",
    };
    [service saveAppBinding:binding forBundleIdentifier:app.bundleIdentifier];
    LCUpdaterShowToastOnController(self,
        LCLocalized(@"Source bound"), LCUpdaterToastStyleSuccess);
    [self refreshAfterSourceChange];
}

- (void)unbindApp:(LCInstalledApp *)app {
    [[LCUpdaterService sharedService] removeAppBindingForBundleIdentifier:app.bundleIdentifier];
    LCUpdaterShowToastOnController(self, LCLocalized(@"Unbound"),
                                   LCUpdaterToastStyleSuccess);
    [self refreshAfterSourceChange];
}

- (void)showBindError:(NSString *)message {
    [self showManageAlertWithTitle:LCLocalized(@"Linking Failed") message:message popOnOK:NO];
}

- (void)confirmUninstallApp:(LCInstalledApp *)app {
    NSArray<NSString *> *containers = [[LCUpdaterService sharedService] dataContainerPathsForApp:app];
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:LCLocalizedFormat(@"Uninstall %@?", app.displayName)
                                                                     message:LCLocalized(@"This deletes the app itself. LiveContainer's app list refreshes on next open.")
                                                              preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Uninstall") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (containers.count == 0) {
            [controller runUninstallApp:app deleteData:NO];
            return;
        }
        UIAlertController *data = [UIAlertController alertControllerWithTitle:LCLocalized(@"Also delete app data?")
                                                                      message:LCLocalizedFormat(@"Data folders found: %lu (saves, settings, etc.). Deleted data cannot be recovered; keychain leftovers cannot be removed from the plugin.", (unsigned long)containers.count)
                                                               preferredStyle:UIAlertControllerStyleAlert];
        [data addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Keep Data") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                [controller runUninstallApp:app deleteData:NO];
            }
        }]];
        [data addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Delete Data") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                [controller runUninstallApp:app deleteData:YES];
            }
        }]];
        LCUpdaterPresentResult(controller, data);
    }]];
    LCUpdaterPresentFromHost(self, confirm);
}

- (void)runUninstallApp:(LCInstalledApp *)app deleteData:(BOOL)deleteData {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] uninstallInstalledApp:app deleteData:deleteData completion:^(BOOL success, NSString *message) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (success) {
            [controller refreshAfterSourceChange];
        }
        [controller showManageAlertWithTitle:success ? LCLocalized(@"Uninstalled") : LCLocalized(@"Uninstall Failed")
                                    message:message
                                   popOnOK:success];
    }];
}

@end

#pragma mark - Ignored / Followed apps lists

@implementation LCUpdaterBundleListViewController {
    NSArray<NSString *> *_bundleIdentifiers;
    NSDictionary<NSString *, NSDictionary *> *_entries;
    NSString *_entriesLanguage;
    BOOL _entriesLoaded;
    BOOL _pendingEntriesReload;
    // Read-only view of the latest published snapshot, keyed
    // by lowercased bundle ID: real icon + version/status
    // for rows whose app is installed/matched. Opening this
    // page never triggers a check; no snapshot (or app not
    // in it) falls back to name + bundle ID only.
    LCUpdaterSnapshot *_snapshotUsed;
    NSDictionary<NSString *, LCInstalledApp *> *_installedByBundle;
    NSDictionary<NSString *, LCAppUpdateMatch *> *_matchByBundle;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.title = [self bundleListTitle];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = LCUpdaterPaperColor();
    [self.tableView registerClass:[LCUpdaterEmptyCell class]
           forCellReuseIdentifier:@"empty"];
    [self.tableView registerClass:[LCUpdaterAppCell class]
           forCellReuseIdentifier:@"bundleapp"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(reloadEntries)
            name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [self reloadEntries];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    [self reloadEntries];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (_pendingEntriesReload) {
        _pendingEntriesReload = NO;
        [self reloadEntries];
    }
}
- (void)reloadEntries {
    // Title set once in viewDidLoad goes stale on a
    // covered language change; rows/right button already
    // re-derive below under the language gate.
    self.title = [self bundleListTitle];
    NSDictionary<NSString *, NSDictionary *> *entries =
        [self bundleListEntries];
    NSString *language = [NSString stringWithFormat:@"%@|%@",
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
        LCUpdaterUILocale().localeIdentifier ?: @""];
    // Gate: snapshot notifications + every appearance
    // used to reloadData unconditionally (covered, mid-
    // scroll, unchanged). Unchanged entries+language
    // dedupe; a real change while covered/transitioning/
    // dragging parks until viewDidAppear.
    LCUpdaterSnapshot *snapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    if (_entriesLoaded && [entries isEqual:_entries] &&
        [language isEqualToString:_entriesLanguage] &&
        snapshot == _snapshotUsed) {
        return;
    }
    if (_entriesLoaded && self.isViewLoaded &&
        self.view.window &&
        (!LCUpdaterHostIsVisibleTop(self) ||
         LCUpdaterHostTransitionCoordinator(self) ||
         self.tableView.isDragging ||
         self.tableView.isDecelerating ||
         self.tableView.isTracking)) {
        _pendingEntriesReload = YES;
        return;
    }
    _entries = entries;
    _entriesLanguage = language;
    _entriesLoaded = YES;
    _snapshotUsed = snapshot;
    NSMutableDictionary<NSString *, LCInstalledApp *> *installedByBundle =
        [NSMutableDictionary dictionary];
    for (LCInstalledApp *app in snapshot.installedApps) {
        NSString *key = app.bundleIdentifier.lowercaseString;
        if (key.length && !installedByBundle[key]) {
            installedByBundle[key] = app;
        }
    }
    NSMutableDictionary<NSString *, LCAppUpdateMatch *> *matchByBundle =
        [NSMutableDictionary dictionary];
    for (NSArray<LCAppUpdateMatch *> *matches in
         @[snapshot.updates ?: @[], snapshot.upToDate ?: @[]]) {
        for (LCAppUpdateMatch *match in matches) {
            NSString *key =
                match.installed.bundleIdentifier.lowercaseString;
            if (key.length && !matchByBundle[key]) {
                matchByBundle[key] = match;
            }
        }
    }
    _installedByBundle = [installedByBundle copy];
    _matchByBundle = [matchByBundle copy];
    _bundleIdentifiers = [_entries.allKeys sortedArrayUsingComparator:
        ^NSComparisonResult(NSString *a, NSString *b) {
            NSString *nameA = _entries[a][@"appName"] ?: a;
            NSString *nameB = _entries[b][@"appName"] ?: b;
            return [nameA localizedStandardCompare:nameB];
        }];
    self.navigationItem.rightBarButtonItem = _bundleIdentifiers.count
        ? [[UIBarButtonItem alloc] initWithTitle:[self bundleListRemoveAllTitle]
                                          style:UIBarButtonItemStylePlain
                                         target:self
                                         action:@selector(confirmRemoveAllEntries)]
        : nil;
    [self.tableView reloadData];
}
- (void)confirmRemoveAllEntries {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:[self bundleListConfirmTitle]
        message:[self bundleListConfirmMessageForCount:
            _bundleIdentifiers.count]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    void (^removeAll)(void) = [self bundleListRemoveAllAction];
    void (^afterRemoveAll)(void) = [self bundleListAfterRemoveAllAction];
    [alert addAction:[UIAlertAction actionWithTitle:[self bundleListRemoveAllTitle]
        style:UIAlertActionStyleDestructive
        handler:^(__unused UIAlertAction *action) {
            removeAll();
            LCUpdaterNotifyHaptic(YES);
            afterRemoveAll();
            [weakSelf reloadEntries];
        }]];
    LCUpdaterPresentFromHost(self, alert);
}
- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return _bundleIdentifiers.count > 0
        ? (NSInteger)_bundleIdentifiers.count : 1;
}
- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_bundleIdentifiers.count == 0) {
        LCUpdaterEmptyCell *empty =
            [tableView dequeueReusableCellWithIdentifier:@"empty"
                                            forIndexPath:indexPath];
        [empty configureSymbol:[self bundleListEmptySymbol]
                         title:[self bundleListEmptyTitle]
                        detail:nil
                   actionTitle:nil];
        return empty;
    }
    NSString *bundleID = _bundleIdentifiers[indexPath.row];
    NSDictionary *entry = _entries[bundleID];
    NSString *key = bundleID.lowercaseString;
    LCInstalledApp *installed = _installedByBundle[key];
    LCAppUpdateMatch *match = _matchByBundle[key];
    if (!installed && match) {
        installed = match.installed;
    }
    // Same row as Installed (real icon, version meta,
    // Manage pill) instead of the old symbol tile + name +
    // bundle ID, which read as an empty page (Hui
    // 2026-12-30). Data is snapshot-only; nothing here
    // starts a check.
    LCUpdaterAppCell *cell = [tableView
        dequeueReusableCellWithIdentifier:@"bundleapp"
                              forIndexPath:indexPath];
    cell.accessoryType = UITableViewCellAccessoryNone;
    [cell applyInstalledListStyle:YES];
    if (installed.icon) {
        [cell applyIcon:installed.icon];
    } else if (match.sourceApp.iconURL) {
        [cell applyIconURL:match.sourceApp.iconURL];
    } else {
        [cell applyIcon:LCUpdaterIconTileImage(
            [self bundleListIconSymbol],
            [self bundleListIconColor])];
    }
    NSString *from = nil;
    NSString *to = nil;
    BOOL emphasize = NO;
    NSString *secondary = nil;
    if (installed && match && match.hasUpdate && !match.ignored) {
        LCUpdaterTargetResolution *resolution =
            LCUpdaterResolutionForMatch(match);
        from = installed.version ?: @"?";
        to = LCUpdaterResolutionListVersionString(
            resolution, installed, installed.version) ?: @"?";
        emphasize = YES;
    } else if (installed && match) {
        to = installed.version ?: @"?";
        secondary = match.ignored
            ? LCLocalized(@"Ignored")
            : LCLocalized(@"Up to date");
    } else if (installed) {
        to = installed.version ?: @"?";
        secondary = LCLocalized(@"No matching source");
    }
    NSString *title = entry[@"appName"]
        ?: installed.displayName ?: bundleID;
    [cell configureTitle:title
             versionFrom:from
               versionTo:to
           emphasizeNew:emphasize
              secondary:secondary
                 source:bundleID
            actionTitle:installed ? LCLocalized(@"Manage") : nil
            actionStyle:LCPillStyleNeutral];
    [cell setBetaBadgeVisible:
        match.sourceApp.latestVersion.prerelease];
    __weak typeof(self) weakSelf = self;
    cell.actionHandler = installed ? ^{
        [weakSelf openManageForBundleID:bundleID];
    } : nil;
    [cell setActionAccessibilityLabel:installed
        ? [NSString stringWithFormat:@"%@ %@",
              LCLocalized(@"Manage"), title] : nil];
    cell.accessibilityLabel = title;
    cell.accessibilityHint = installed
        ? LCLocalized(@"Shows version history and app details")
        : nil;
    cell.selectionStyle = installed
        ? UITableViewCellSelectionStyleDefault
        : UITableViewCellSelectionStyleNone;
    return cell;
}
- (void)openManageForBundleID:(NSString *)bundleID {
    NSString *key = bundleID.lowercaseString;
    LCAppUpdateMatch *match = _matchByBundle[key];
    LCInstalledApp *installed =
        _installedByBundle[key] ?: match.installed;
    if (!installed) {
        return;
    }
    LCUpdaterInstalledManageViewController *page =
        [[LCUpdaterInstalledManageViewController alloc]
            initWithApp:installed match:match];
    [self.navigationController pushViewController:page
                                         animated:YES];
}
- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_bundleIdentifiers.count) {
        return;
    }
    NSString *bundleID = _bundleIdentifiers[indexPath.row];
    NSString *key = bundleID.lowercaseString;
    LCAppUpdateMatch *match = _matchByBundle[key];
    LCInstalledApp *installed =
        _installedByBundle[key] ?: match.installed;
    if (!installed) {
        return;
    }
    LCUpdaterVersionsViewController *page =
        [[LCUpdaterVersionsViewController alloc]
            initWithTitle:installed.displayName
                installed:installed
                 versions:match.allVersions ?: @[]
                    match:match
         bundleIdentifier:installed.bundleIdentifier
                  iconURL:match ? match.sourceApp.iconURL : nil];
    page.appDescription = match.sourceApp.appDescription;
    page.appSubtitle = match.sourceApp.subtitle;
    [self.navigationController pushViewController:page
                                         animated:YES];
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row >= (NSInteger)_bundleIdentifiers.count) {
        return nil;
    }
    NSString *bundleID = _bundleIdentifiers[indexPath.row];
    __weak typeof(self) weakSelf = self;
    void (^removeEntry)(NSString *) = [self bundleListRemoveEntryAction];
    UIContextualAction *remove = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:[self bundleListSwipeTitle]
                          handler:^(__unused UIContextualAction *action,
                                    __unused UIView *sourceView,
                                    void (^completionHandler)(BOOL)) {
            removeEntry(bundleID);
            [weakSelf reloadEntries];
            completionHandler(YES);
        }];
    remove.backgroundColor = [self bundleListSwipeColor];
    remove.image = [UIImage systemImageNamed:[self bundleListSwipeSymbol]];
    return [UISwipeActionsConfiguration configurationWithActions:@[remove]];
}
// Subclass hooks; the base page is never shown directly.
- (NSString *)bundleListTitle { return @""; }
- (NSDictionary<NSString *, NSDictionary *> *)bundleListEntries { return @{}; }
- (NSString *)bundleListRemoveAllTitle { return @""; }
- (NSString *)bundleListConfirmTitle { return @""; }
- (NSString *)bundleListConfirmMessageForCount:(__unused NSUInteger)count { return @""; }
- (void (^)(void))bundleListRemoveAllAction { return ^{}; }
- (void (^)(void))bundleListAfterRemoveAllAction { return ^{}; }
- (NSString *)bundleListEmptySymbol { return @""; }
- (NSString *)bundleListEmptyTitle { return @""; }
- (NSString *)bundleListCellReuseIdentifier { return @""; }
- (NSString *)bundleListIconSymbol { return @""; }
- (UIColor *)bundleListIconColor { return [UIColor clearColor]; }
- (NSString *)bundleListSwipeTitle { return @""; }
- (UIColor *)bundleListSwipeColor { return [UIColor clearColor]; }
- (NSString *)bundleListSwipeSymbol { return @""; }
- (void (^)(NSString *))bundleListRemoveEntryAction {
    return ^(__unused NSString *bundleIdentifier) {};
}
@end

@implementation LCUpdaterIgnoredAppsViewController
- (NSString *)bundleListTitle { return LCLocalized(@"Ignored Apps"); }
- (NSDictionary<NSString *, NSDictionary *> *)bundleListEntries {
    return [[LCUpdaterService sharedService] ignoredApps];
}
- (NSString *)bundleListRemoveAllTitle { return LCLocalized(@"Restore All"); }
- (NSString *)bundleListConfirmTitle {
    return LCLocalized(@"Stop Ignoring All Apps?");
}
- (NSString *)bundleListConfirmMessageForCount:(NSUInteger)count {
    return LCLocalizedFormat(@"Ignored apps: %lu", (unsigned long)count);
}
- (void (^)(void))bundleListRemoveAllAction {
    return ^{ [[LCUpdaterService sharedService] removeAllIgnoredApps]; };
}
- (void (^)(void))bundleListAfterRemoveAllAction {
    return ^{ LCUpdaterRefreshAfterIgnoreChange(); };
}
- (NSString *)bundleListEmptySymbol { return @"bell.slash"; }
- (NSString *)bundleListEmptyTitle { return LCLocalized(@"No Ignored Apps"); }
- (NSString *)bundleListCellReuseIdentifier { return @"ignored"; }
- (NSString *)bundleListIconSymbol { return @"bell.slash"; }
- (UIColor *)bundleListIconColor { return LCUpdaterTileOrangeColor(); }
- (NSString *)bundleListSwipeTitle { return LCLocalized(@"Restore"); }
- (UIColor *)bundleListSwipeColor { return LCUpdaterSuccessTextColor(); }
- (NSString *)bundleListSwipeSymbol { return @"bell"; }
- (void (^)(NSString *))bundleListRemoveEntryAction {
    return ^(NSString *bundleIdentifier) {
        LCUpdaterRestoreIgnoredBundle(bundleIdentifier);
    };
}
@end

@implementation LCUpdaterFollowedAppsViewController
- (NSString *)bundleListTitle { return LCLocalized(@"Followed Apps"); }
- (NSDictionary<NSString *, NSDictionary *> *)bundleListEntries {
    return [[LCUpdaterService sharedService] followedApps];
}
- (NSString *)bundleListRemoveAllTitle { return LCLocalized(@"Unfollow All"); }
- (NSString *)bundleListConfirmTitle {
    return LCLocalized(@"Unfollow All Apps?");
}
- (NSString *)bundleListConfirmMessageForCount:(NSUInteger)count {
    return LCLocalizedFormat(@"Followed apps: %lu", (unsigned long)count);
}
- (void (^)(void))bundleListRemoveAllAction {
    return ^{ [[LCUpdaterService sharedService] removeAllFollowedApps]; };
}
- (NSString *)bundleListEmptySymbol { return @"star"; }
- (NSString *)bundleListEmptyTitle { return LCLocalized(@"No Followed Apps"); }
- (NSString *)bundleListCellReuseIdentifier { return @"followed"; }
- (NSString *)bundleListIconSymbol { return @"star.fill"; }
- (UIColor *)bundleListIconColor { return LCUpdaterTileYellowColor(); }
- (NSString *)bundleListSwipeTitle { return LCLocalized(@"Unfollow"); }
- (UIColor *)bundleListSwipeColor { return LCUpdaterTileOrangeColor(); }
- (NSString *)bundleListSwipeSymbol { return @"star.slash"; }
- (void (^)(NSString *))bundleListRemoveEntryAction {
    return ^(NSString *bundleIdentifier) {
        // Swipe unfollows the app, not just this row's
        // identity: binding equivalents recorded as a dual
        // follow go together, baselines included.
        [[LCUpdaterService sharedService]
            removeFollowedAppsForBundleIdentifiers:
                LCUpdaterFollowEquivalentKeysForBundle(
                    bundleIdentifier,
                    [LCUpdaterService sharedService]
                        .latestSnapshot)];
        LCUpdaterNotifyHaptic(YES);
    };
}
@end
