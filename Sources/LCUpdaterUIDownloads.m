// LCAppUpdater — Downloads UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - Downloads page (1.5.17)

/// Cached compact-summary inputs for the Settings Downloads
/// row. totalArchivedBytes queue-syncs and stats every
/// archived IPA; doing that in cellForRow on the pop
/// transition back to Settings stuttered the return (and
/// the dirty-flag reload scanned a second time). The row
/// now renders from this cache and refreshes off-main.
/// All cache state is main-queue only; the background pass
/// computes locals and stores them back on main.
static NSUInteger sDownloadsSummaryDownloading;
static NSUInteger sDownloadsSummaryPaused;
static int64_t sDownloadsSummaryTotalBytes;
static BOOL sDownloadsSummaryKnown;
static BOOL sDownloadsSummaryStale;
static BOOL sDownloadsSummaryRefreshInFlight;
static NSUInteger sDownloadsSummaryGeneration;
static NSDate *sDownloadsSummaryUpdatedAt;
static NSMutableArray<void (^)(void)> *sDownloadsSummaryCompletions;
static id sDownloadsSummaryObserverToken;

static void LCDownloadsSummaryRegisterObserverIfNeeded(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sDownloadsSummaryCompletions = [NSMutableArray array];
        sDownloadsSummaryObserverToken =
            [[NSNotificationCenter defaultCenter]
            addObserverForName:
                LCUpdaterAppDownloadsDidChangeNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            // Progress ticks change neither counts nor
            // stored size; structural posts mark the cache
            // stale (no scan here — a covered Settings page
            // must not pay for one). Posts can land
            // off-main; cache state is main-only.
            if ([note.userInfo[LCUpdaterAppDownloadsProgressKey]
                    boolValue]) {
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                sDownloadsSummaryStale = YES;
                sDownloadsSummaryGeneration++;
            });
        }];
    });
}

static void LCDownloadsSummaryStore(NSUInteger downloading,
                                    NSUInteger paused,
                                    int64_t totalBytes) {
    sDownloadsSummaryDownloading = downloading;
    sDownloadsSummaryPaused = paused;
    sDownloadsSummaryTotalBytes = totalBytes;
    sDownloadsSummaryKnown = YES;
    sDownloadsSummaryStale = NO;
    sDownloadsSummaryUpdatedAt = [NSDate date];
}

static void LCDownloadsSummaryFireCompletions(void) {
    NSArray<void (^)(void)> *completions =
        [sDownloadsSummaryCompletions copy];
    [sDownloadsSummaryCompletions removeAllObjects];
    for (void (^completion)(void) in completions) {
        completion();
    }
}

/// Recompute the cached summary off-main when unknown,
/// stale, or older than 30s (external Files-app deletes
/// post no notification). Coalesces while a pass is in
/// flight; completions run on main once the cache holds
/// values at least as fresh as this call. Main queue only.
/// Declared extern in LCUpdaterUISettings.m (its only
/// caller); move to LCUpdaterUIInternal.h when that file
/// is next in scope.
void LCUpdaterDownloadsRefreshCompactSummary(
    void (^completion)(void)) {
    LCDownloadsSummaryRegisterObserverIfNeeded();
    if (completion) {
        [sDownloadsSummaryCompletions addObject:[completion copy]];
    }
    if (sDownloadsSummaryRefreshInFlight) {
        return;
    }
    NSTimeInterval age = sDownloadsSummaryUpdatedAt
        ? [[NSDate date]
              timeIntervalSinceDate:sDownloadsSummaryUpdatedAt]
        : 1e9;
    if (sDownloadsSummaryKnown && !sDownloadsSummaryStale &&
        age < 30) {
        if (sDownloadsSummaryCompletions.count) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!sDownloadsSummaryRefreshInFlight) {
                    LCDownloadsSummaryFireCompletions();
                }
            });
        }
        return;
    }
    sDownloadsSummaryRefreshInFlight = YES;
    NSUInteger generation = sDownloadsSummaryGeneration;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        LCUpdaterAppDownloadManager *manager =
            [LCUpdaterAppDownloadManager sharedManager];
        NSUInteger downloading = 0;
        NSUInteger paused = 0;
        for (LCUpdaterAppDownload *download in
             [manager allDownloads]) {
            if (download.state ==
                LCUpdaterAppDownloadStateDownloading) {
                downloading++;
            } else if (download.state ==
                       LCUpdaterAppDownloadStatePaused) {
                paused++;
            }
        }
        int64_t total = [manager totalArchivedBytes];
        dispatch_async(dispatch_get_main_queue(), ^{
            sDownloadsSummaryRefreshInFlight = NO;
            if (generation == sDownloadsSummaryGeneration) {
                LCDownloadsSummaryStore(downloading, paused,
                                        total);
            } else if (!sDownloadsSummaryKnown ||
                       sDownloadsSummaryStale) {
                // Invalidated mid-pass and nothing fresher
                // was seeded: rerun instead of storing a
                // scan that may predate the change.
                // Queued completions stay queued.
                LCUpdaterDownloadsRefreshCompactSummary(nil);
                return;
            }
            // Superseded by a fresher seed: keep it.
            LCDownloadsSummaryFireCompletions();
        });
    });
}

/// Seed the cache from the Downloads page's own scan so
/// returning to Settings needs no second scan. Main only.
static void LCDownloadsSummarySeed(
    NSArray<LCUpdaterAppDownload *> *downloads,
    int64_t totalBytes) {
    LCDownloadsSummaryRegisterObserverIfNeeded();
    NSUInteger downloading = 0;
    NSUInteger paused = 0;
    for (LCUpdaterAppDownload *download in downloads) {
        if (download.state ==
            LCUpdaterAppDownloadStateDownloading) {
            downloading++;
        } else if (download.state ==
                   LCUpdaterAppDownloadStatePaused) {
            paused++;
        }
    }
    // Total summed on the background scan queue; no
    // second archive loop on main.
    LCDownloadsSummaryStore(downloading, paused, totalBytes);
    // Any in-flight pass started before this scan is
    // superseded by it.
    sDownloadsSummaryGeneration++;
}

/// Compact right-side text for the Settings Downloads row: just the
/// stored size ("5 MB"), prefixed by active counts when present
/// ("下载中 1 · 5 MB"); "暂无下载" when empty. Cache-only:
/// never scans; nil until the first refresh lands (the row
/// shows no detail for that beat instead of a wrong
/// "No Downloads"). Main queue only.
NSString *LCUpdaterDownloadsCompactSummary(void) {
    LCDownloadsSummaryRegisterObserverIfNeeded();
    if (!sDownloadsSummaryKnown || sDownloadsSummaryStale) {
        LCUpdaterDownloadsRefreshCompactSummary(nil);
    }
    if (!sDownloadsSummaryKnown) {
        return nil;
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (sDownloadsSummaryDownloading > 0) {
        [parts addObject:LCLocalizedFormat(@"Downloading: %lu", (unsigned long)sDownloadsSummaryDownloading)];
    }
    if (sDownloadsSummaryPaused > 0) {
        [parts addObject:LCLocalizedFormat(@"Paused: %lu", (unsigned long)sDownloadsSummaryPaused)];
    }
    NSString *stored = LCFormatSize(@(sDownloadsSummaryTotalBytes));
    if (stored.length && sDownloadsSummaryTotalBytes > 0) {
        [parts addObject:stored];
    }
    if (parts.count == 0) {
        return LCLocalized(@"No Downloads");
    }
    return [parts componentsJoinedByString:@" · "];
}

/// In-progress download row: name + version, status line, progress bar,
/// and two small text buttons (pause/resume + cancel/retry). These are
/// not the 68x30 install/update pills — those stay on install rows only.
@interface LCUpdaterDownloadCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) NSLayoutConstraint *progressHeight;
@property (nonatomic, strong) UIButton *primaryButton;
@property (nonatomic, strong) UIButton *secondaryButton;
@property (nonatomic, copy) void (^primaryHandler)(void);
@property (nonatomic, copy) void (^secondaryHandler)(void);
/// Returns YES when the row's automatic height may have changed
/// (progress bar shown/hidden, title changed, or the status
/// label's measured height changed). A status text change that
/// keeps the same line count returns NO, so progress ticks do
/// not re-measure the whole table several times a second.
- (BOOL)configureWithDownload:(LCUpdaterAppDownload *)download;
/// Progress-tick path: same download + same state updates only
/// status text / progress bar / percent, each same-value gated;
/// anything else falls back to the full configure.
- (BOOL)updateProgressWithDownload:(LCUpdaterAppDownload *)download;
@end

static void LCSetLabelTextIfChanged(UILabel *label, NSString *text) {
    if (![(label.text ?: @"") isEqualToString:text ?: @""]) {
        label.text = text;
    }
}

static void LCSetButtonTitleIfChanged(UIButton *button,
                                      NSString *title) {
    if (![[button titleForState:UIControlStateNormal]
            isEqualToString:title ?: @""]) {
        [button setTitle:title forState:UIControlStateNormal];
    }
}

@implementation LCUpdaterDownloadCell {
    __weak LCUpdaterAppDownload *_representedDownload;
    float _shownProgress;
    NSInteger _shownState;
    NSInteger _shownPercent;
    NSString *_shownTitle;
    BOOL _shownEnglish;
    UIStackView *_buttonsStack;
    CGFloat _statusMeasuredHeight;
    CGFloat _statusMeasuredWidth;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = LCUpdaterPaperColor();
        _shownState = -1;
        _shownPercent = -2;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.numberOfLines = 0;
        _titleLabel.textColor = LCUpdaterInkColor();
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _statusLabel = [[UILabel alloc] init];
        _statusLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _statusLabel.textColor = LCUpdaterSecondaryTextColor();
        _statusLabel.numberOfLines = 0;
        _statusLabel.adjustsFontForContentSizeCategory = YES;
        _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        _progressView.translatesAutoresizingMaskIntoConstraints = NO;
        _primaryButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _primaryButton.titleLabel.font = LCScaledFont(14, UIFontWeightSemibold);
        _primaryButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_primaryButton addTarget:self action:@selector(handlePrimary) forControlEvents:UIControlEventTouchUpInside];
        _secondaryButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _secondaryButton.titleLabel.font = LCScaledFont(14, UIFontWeightRegular);
        [_secondaryButton setTitleColor:LCUpdaterDangerColor() forState:UIControlStateNormal];
        _secondaryButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_secondaryButton addTarget:self action:@selector(handleSecondary) forControlEvents:UIControlEventTouchUpInside];
        [_primaryButton.heightAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
        [_secondaryButton.heightAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
        // Long localized titles / AX fonts: wrap instead of
        // truncating (stack goes vertical at AX sizes below).
        for (UIButton *button in @[_primaryButton, _secondaryButton]) {
            button.titleLabel.numberOfLines = 0;
            button.titleLabel.lineBreakMode =
                NSLineBreakByWordWrapping;
            button.titleLabel.adjustsFontForContentSizeCategory = YES;
            [button setContentCompressionResistancePriority:
                        UILayoutPriorityDefaultLow
                forAxis:UILayoutConstraintAxisHorizontal];
        }
        _progressHeight = [_progressView.heightAnchor constraintEqualToConstant:6];
        _progressView.progressTintColor = LCUpdaterAccentColor();
        _progressView.trackTintColor = [LCUpdaterAccentColor() colorWithAlphaComponent:0.15];
        _progressView.layer.cornerRadius = 3;
        _progressView.clipsToBounds = YES;
        _progressHeight.active = YES;
        UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[_primaryButton, _secondaryButton]];
        _buttonsStack = buttons;
        buttons.axis = UILayoutConstraintAxisHorizontal;
        buttons.alignment = UIStackViewAlignmentLeading;
        buttons.spacing = 16;
        buttons.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_titleLabel];
        [self.contentView addSubview:_statusLabel];
        [self.contentView addSubview:_progressView];
        [self.contentView addSubview:buttons];
        [NSLayoutConstraint activateConstraints:@[
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_statusLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_statusLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_statusLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:4],
            [_progressView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_progressView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_progressView.topAnchor constraintEqualToAnchor:_statusLabel.bottomAnchor constant:8],
            [buttons.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [buttons.trailingAnchor constraintLessThanOrEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [buttons.topAnchor constraintEqualToAnchor:_progressView.bottomAnchor constant:8],
            [buttons.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY]
        ]];
    }
    return self;
}
/// The buttons are 32pt tall in a stack exactly one row
/// tall: their ExpandedHitButton 44pt region extends past
/// the stack bounds, where hit testing never reaches it
/// (the root view does not reroute touches that land in a
/// table). Reroute plain-area touches inside the cell to
/// a button whose expanded frame contains the point, so
/// the 44pt hit height is real. Touches on a real control
/// (the buttons themselves at their true frame) keep the
/// system result.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit || [hit isKindOfClass:[UIControl class]]) {
        return hit;
    }
    for (UIButton *button in @[_primaryButton, _secondaryButton]) {
        if (button.hidden || !button.enabled ||
            button.alpha < 0.01) {
            continue;
        }
        CGPoint local = [self convertPoint:point toView:button];
        if ([button pointInside:local withEvent:event]) {
            return button;
        }
    }
    return hit;
}
- (void)handlePrimary {
    if (self.primaryHandler) { self.primaryHandler(); }
}
- (void)handleSecondary {
    if (self.secondaryHandler) { self.secondaryHandler(); }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.primaryHandler = nil;
    self.secondaryHandler = nil;
    _representedDownload = nil;
    _shownProgress = 0;
    _shownState = -1;
    _shownPercent = -2;
    _shownTitle = nil;
    _statusMeasuredHeight = 0;
    _statusMeasuredWidth = 0;
    // No animation into the next row's value: a reused cell used to
    // sweep the bar from 0 (or the previous download's value) on
    // every reload.
    [self.progressView.layer removeAllAnimations];
    [self.progressView setProgress:0 animated:NO];
    self.primaryButton.accessibilityLabel = nil;
    self.secondaryButton.accessibilityLabel = nil;
    self.accessibilityLabel = nil;
}
- (CGFloat)statusMeasureWidth {
    CGFloat width = self.statusLabel.bounds.size.width;
    if (width <= 0) {
        width = self.contentView.bounds.size.width -
            2 * kCellMargin;
    }
    return MAX(width, 0);
}

- (CGFloat)measureStatusHeight {
    CGFloat width = [self statusMeasureWidth];
    if (width <= 0) {
        return 0;
    }
    return [self.statusLabel
        sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height;
}

/// Apply a new status string; YES when the row height may
/// have changed (measured label height moved, or width is
/// not known yet so a text change cannot be cleared).
- (BOOL)applyStatusText:(NSString *)text {
    if ([(self.statusLabel.text ?: @"")
            isEqualToString:text ?: @""]) {
        return NO;
    }
    CGFloat width = [self statusMeasureWidth];
    CGFloat oldHeight = _statusMeasuredHeight;
    if (oldHeight <= 0 ||
        fabs(width - _statusMeasuredWidth) > 0.5) {
        // First measure, or rotation/resize since the
        // cached height: measure the outgoing text at
        // the current width.
        oldHeight = [self measureStatusHeight];
    }
    self.statusLabel.text = text;
    CGFloat newHeight = [self measureStatusHeight];
    _statusMeasuredHeight = newHeight;
    _statusMeasuredWidth = width;
    if (oldHeight <= 0 || newHeight <= 0) {
        return YES;
    }
    return fabs(newHeight - oldHeight) > 0.5;
}

- (void)applyProgressForDownload:(LCUpdaterAppDownload *)download
                    sameDownload:(BOOL)sameDownload {
    BOOL hidden = download.progress < 0;
    if (self.progressView.hidden != hidden) {
        self.progressView.hidden = hidden;
    }
    CGFloat height = hidden ? 0 : 6;
    if (fabs(self.progressHeight.constant - height) > 0.5) {
        self.progressHeight.constant = height;
    }
    float value = (float)MAX(0, download.progress);
    // Same-value gate: sub-0.2% moves are invisible on a
    // ~300pt bar; skip the layer/animation churn. Always
    // land the final 100%.
    if (fabsf(value - _shownProgress) >= 0.002f ||
        (value >= 1.0f && _shownProgress < 1.0f)) {
        // Animate only a genuine in-place tick of the same
        // download; first configure / reuse / state change
        // sets the value directly (no re-animation).
        BOOL animate = sameDownload && value > _shownProgress &&
            download.state ==
                LCUpdaterAppDownloadStateDownloading;
        [self.progressView setProgress:value animated:animate];
        _shownProgress = value;
    }
    NSInteger percent = download.progress >= 0
        ? (NSInteger)lround(download.progress * 100) : -1;
    if (percent != _shownPercent) {
        _shownPercent = percent;
        self.progressView.accessibilityValue = percent >= 0
            ? [NSString stringWithFormat:@"%ld%%", (long)percent]
            : nil;
    }
}

- (BOOL)updateProgressWithDownload:(LCUpdaterAppDownload *)download {
    if (_representedDownload != download ||
        _shownState != download.state ||
        download.state != LCUpdaterAppDownloadStateDownloading) {
        return [self configureWithDownload:download];
    }
    BOOL oldHidden = self.progressView.hidden;
    CGFloat oldHeight = self.progressHeight.constant;
    BOOL heightChanged =
        [self applyStatusText:LCUpdaterDownloadProgressText(download)];
    [self applyProgressForDownload:download sameDownload:YES];
    return heightChanged ||
        oldHidden != self.progressView.hidden ||
        fabs(oldHeight - self.progressHeight.constant) > 0.5;
}

- (BOOL)configureWithDownload:(LCUpdaterAppDownload *)download {
    BOOL accessibilitySize =
        UIContentSizeCategoryIsAccessibilityCategory(
            self.traitCollection.preferredContentSizeCategory);
    UILayoutConstraintAxis axis = accessibilitySize
        ? UILayoutConstraintAxisVertical
        : UILayoutConstraintAxisHorizontal;
    BOOL axisChanged = _buttonsStack.axis != axis;
    if (axisChanged) {
        _buttonsStack.axis = axis;
        _buttonsStack.spacing = accessibilitySize ? 4 : 16;
    }
    BOOL sameDownload = _representedDownload == download;
    BOOL oldProgressHidden = self.progressView.hidden;
    CGFloat oldProgressHeight = self.progressHeight.constant;
    if (!sameDownload) {
        // A different download in this cell (reuse without
        // prepareForReuse, or an in-place swap) must never
        // inherit the previous bar value or its animation.
        [self.progressView.layer removeAllAnimations];
        [self.progressView setProgress:0 animated:NO];
        _shownProgress = 0;
        _shownState = -1;
        _shownPercent = -2;
        _shownTitle = nil;
        _statusMeasuredHeight = 0;
        _statusMeasuredWidth = 0;
    }
    _representedDownload = download;
    NSString *title = download.version.length
        ? [NSString stringWithFormat:@"%@ %@", download.appName, download.version]
        : download.appName;
    BOOL titleChanged =
        ![(self.titleLabel.text ?: @"") isEqualToString:title ?: @""];
    LCSetLabelTextIfChanged(self.titleLabel, title);
    // Button titles + VoiceOver labels only move with the
    // title, the state, or the UI language; a progress
    // tick of the same download skips all of them.
    BOOL english = LCUpdaterUsesEnglish();
    BOOL chromeChanged = !sameDownload ||
        _shownState != download.state ||
        ![_shownTitle isEqualToString:title ?: @""] ||
        _shownEnglish != english;
    NSString *context = title ?: @"";
    if (chromeChanged) {
        // Buttons repeat on every row ("Pause"/"Cancel");
        // VoiceOver needs which app/version each acts on.
        self.secondaryButton.accessibilityLabel =
            LCLocalizedFormat(@"Cancel download of %@", context);
    }
    BOOL statusHeightChanged = NO;
    switch (download.state) {
        case LCUpdaterAppDownloadStateDownloading: {
            statusHeightChanged = [self applyStatusText:
                LCUpdaterDownloadProgressText(download)];
            [self applyProgressForDownload:download
                              sameDownload:sameDownload];
            if (chromeChanged) {
                LCSetButtonTitleIfChanged(self.primaryButton,
                                          LCLocalized(@"Pause"));
                self.primaryButton.accessibilityLabel =
                    LCLocalizedFormat(@"Pause %@", context);
                LCSetButtonTitleIfChanged(self.secondaryButton,
                                          LCLocalized(@"Cancel"));
            }
            break;
        }
        case LCUpdaterAppDownloadStatePaused: {
            // Unknown total (expectedBytes <= 0) must not render as
            // "x / 0 bytes"; show just what was received, if anything.
            NSString *received = download.receivedBytes > 0
                ? LCFormatSize(@(download.receivedBytes)) : nil;
            NSString *expected = download.expectedBytes > 0
                ? LCFormatSize(@(download.expectedBytes)) : nil;
            statusHeightChanged = [self applyStatusText:
                (received.length && expected.length)
                ? LCLocalizedFormat(@"Paused · %@ / %@", received, expected)
                : (received.length
                    ? LCLocalizedFormat(@"Paused · %@", received)
                    : LCLocalized(@"Paused"))];
            [self applyProgressForDownload:download
                              sameDownload:sameDownload];
            if (chromeChanged) {
                LCSetButtonTitleIfChanged(self.primaryButton,
                                          LCLocalized(@"Resume"));
                self.primaryButton.accessibilityLabel =
                    LCLocalizedFormat(@"Resume %@", context);
                LCSetButtonTitleIfChanged(self.secondaryButton,
                                          LCLocalized(@"Cancel"));
            }
            break;
        }
        case LCUpdaterAppDownloadStateFailed: {
            statusHeightChanged = [self applyStatusText:
                download.errorMessage.length
                ? LCLocalizedFormat(@"Download failed: %@", download.errorMessage)
                : LCLocalized(@"Download Failed")];
            if (!self.progressView.hidden) {
                self.progressView.hidden = YES;
            }
            if (fabs(self.progressHeight.constant) > 0.5) {
                self.progressHeight.constant = 0;
            }
            [self.progressView.layer removeAllAnimations];
            if (_shownProgress != 0) {
                [self.progressView setProgress:0 animated:NO];
            }
            if (_shownPercent != -1) {
                _shownPercent = -1;
                self.progressView.accessibilityValue = nil;
            }
            if (chromeChanged) {
                LCSetButtonTitleIfChanged(self.primaryButton,
                                          LCLocalized(@"Retry"));
                self.primaryButton.accessibilityLabel =
                    LCLocalizedFormat(@"Retry %@", context);
                LCSetButtonTitleIfChanged(self.secondaryButton,
                                          LCLocalized(@"Cancel"));
            }
            break;
        }
        default: {
            statusHeightChanged = [self applyStatusText:nil];
            if (!self.progressView.hidden) {
                self.progressView.hidden = YES;
            }
            if (fabs(self.progressHeight.constant) > 0.5) {
                self.progressHeight.constant = 0;
            }
            [self.progressView.layer removeAllAnimations];
            if (_shownProgress != 0) {
                [self.progressView setProgress:0 animated:NO];
            }
            if (_shownPercent != -1) {
                _shownPercent = -1;
                self.progressView.accessibilityValue = nil;
            }
            if (chromeChanged) {
                LCSetButtonTitleIfChanged(self.primaryButton, @"");
                LCSetButtonTitleIfChanged(self.secondaryButton, @"");
                self.primaryButton.accessibilityLabel = nil;
                self.secondaryButton.accessibilityLabel = nil;
            }
            break;
        }
    }
    if (download.state == LCUpdaterAppDownloadStateFailed ||
        download.progress < 0) {
        _shownProgress = 0;
    }
    _shownState = download.state;
    _shownTitle = [title copy];
    _shownEnglish = english;
    return titleChanged || statusHeightChanged || axisChanged ||
        oldProgressHidden != self.progressView.hidden ||
        fabs(oldProgressHeight - self.progressHeight.constant) > 0.5;
}

@end

/// Deletion-result alerts (damaged IPA, delete failure,
/// partial clear) queue through PresentResult: the old
/// 0.15s x 3 retry dropped the alert whenever a modal was
/// still up ~0.6s after the delete finished, so a failed
/// deletion could pass silently.
static void LCUpdaterPresentAlertFromController(UIViewController *preferred, UIAlertController *alert) {
    LCUpdaterPresentResult(preferred, alert);
}


/// Serial queue for the archived-install manager calls
/// that only have synchronous (manager-queue dispatch_sync)
/// forms: preparePreUpdateBackup, archiveIndexEntry,
/// begin/endConfirmPresenting, beginInstallHandoff. They
/// used to run on main at the Install tap / confirm tap,
/// stalling behind any busy manager queue (scan/prune/
/// SHA). Running them here keeps main free while the
/// serial order preserves pin -> verify -> handoff ->
/// pin-release exactly. Main-queue-only guard set drops
/// a second Install tap for the same archive while the
/// first is still preparing (the confirm sheet owns the
/// flow once presented, so the guard clears then).
static dispatch_queue_t LCDownloadsInstallQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create(
            "LCAppUpdater.downloads-install",
            DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}
static NSMutableSet<NSString *> *sDownloadsInstallPrepPaths;

/// Confirm-card subtitle identity for a direct-link archive:
/// "Direct Link · host" from the index canonical source URL
/// (host only — a signed query never reaches the card),
/// mirroring the in-memory direct flow's subtitle.
static LCUpdaterSourceDisplayIdentity *
LCDownloadsDirectLinkDisplayIdentity(NSString *canonicalSourceURL) {
    LCUpdaterSourceDisplayIdentity *identity =
        [[LCUpdaterSourceDisplayIdentity alloc] init];
    NSURL *sourceURL =
        [NSURL URLWithString:canonicalSourceURL ?: @""];
    BOOL local = sourceURL.isFileURL;
    NSString *host = local ? @"" : (sourceURL.host ?: @"");
    NSString *origin = LCLocalized(
        local ? @"Local File" : @"Direct Link");
    NSString *label = host.length
        ? [NSString stringWithFormat:@"%@ · %@", origin, host]
        : origin;
    identity.stableKey = local
        ? LCUpdaterLocalImportSourceKey
        : LCUpdaterDirectIPASourceKey;
    identity.humanName = origin;
    identity.spokenOrigin = host;
    identity.wideDisplayName = label;
    identity.gridDisplayName = label;
    identity.accessibleLabel = label;
    return identity;
}

/// Install (or roll back to) an archived IPA through the existing
/// confirm flow: backup status first, verify, then the same
/// file:// handoff as a fresh download. LiveContainer does the
/// replace and shows its own replace dialog; the plugin never
/// swaps .app folders itself. A rollback is an explicit older
/// install only — it never touches the update badge or the app's
/// ignore state. Before the confirm sheet, the archived copy of
/// the currently installed version (when one exists, and is not
/// the file being installed) is designated the protected
/// pre-update backup, so rolling back can itself be undone;
/// cancelling releases that protection. Our own confirm pin
/// is taken during preparation, before the sheet exists:
/// the sheet releases its pin as soon as the confirm
/// handler returns, and taking ours asynchronously at that
/// point would reopen the keep-0 prune window the pin
/// exists to close.
void LCUpdaterInstallArchivedIPA(
    UIViewController *host, LCUpdaterArchivedIPA *archived,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild,
    UIImage * _Nullable installedIcon,
    void (^ _Nullable onArchivesChanged)(void)) {
    if (!host || !archived.filePath.length) {
        return;
    }
    if (!sDownloadsInstallPrepPaths) {
        sDownloadsInstallPrepPaths = [NSMutableSet set];
    }
    if ([sDownloadsInstallPrepPaths containsObject:archived.filePath]) {
        return;
    }
    [sDownloadsInstallPrepPaths addObject:archived.filePath];
    LCUpdaterAppDownloadManager *manager =
        [LCUpdaterAppDownloadManager sharedManager];
    __weak UIViewController *weakHost = host;
    NSString *archivedCleanVersion = nil;
    LCUpdaterSplitArchiveVersion(archived.version,
                                 &archivedCleanVersion, NULL);
    // Whether this install replaces the installed version is
    // judged by the IPA's actual internal version when known,
    // not its declared tag (#32): a tag equal to the installed
    // version can still carry an older IPA whose install needs
    // the backup guard. The declared version still rides the
    // confirm/handoff for alias recording below.
    __block NSString *effectiveTargetVersion =
        archived.actualVersion.length
            ? archived.actualVersion
            : (archivedCleanVersion ?: archived.version);
    __block NSString *effectiveTargetBuild =
        archived.actualVersion.length
            ? archived.actualBuild : archived.buildVersion;
    __block BOOL replaces =
        LCUpdaterInstallReplacesInstalledVersionBuild(
            installedVersion, installedBuild,
            effectiveTargetVersion, effectiveTargetBuild);
    dispatch_async(LCDownloadsInstallQueue(), ^{
        NSDictionary *archiveEntry =
            [manager archiveIndexEntryForFileName:archived.fileName];
        // Direct-link archive (marker in the index sourceKey
        // slot): the index name/version are file-name
        // placeholders, so read the IPA's actual identity
        // here and drive confirm/handoff from it, exactly
        // like the in-memory direct flow — actual name and
        // version on the card, actual version with empty
        // source/asset keys at handoff, no alias recorded.
        BOOL directLink = LCUpdaterIsUndeclaredIPASourceKey(
            LCSafeString(archiveEntry[@"sourceKey"]));
        NSString *directActualName = nil;
        NSString *directActualVersion = nil;
        NSString *directActualBuild = nil;
        NSString *directActualBundle = nil;
        if (directLink) {
            LCUpdaterIPAInfo *info =
                LCUpdaterReadIPAInfo(archived.filePath);
            directActualName = info.displayName.length
                ? info.displayName : archived.appName;
            directActualVersion = info.version.length
                ? info.version
                : (archived.actualVersion.length
                       ? archived.actualVersion
                       : LCSafeString(
                             archiveEntry[@"actualVersion"]));
            directActualBuild = info.version.length
                ? info.buildVersion
                : (archived.actualVersion.length
                       ? archived.actualBuild
                       : LCSafeString(
                             archiveEntry[@"actualBuild"]));
            directActualBundle = info.bundleIdentifier.length
                ? info.bundleIdentifier
                : (archived.actualBundleIdentifier.length
                       ? archived.actualBundleIdentifier
                       : LCSafeString(
                             archiveEntry[@"actualBundleIdentifier"]));
            if (!LCUpdaterDirectIPAActualIdentityReadable(
                    directActualBundle, directActualVersion)) {
                // Nothing was ever declared for a direct
                // link, so an unreadable IPA proves nothing:
                // refuse instead of confirming a placeholder
                // (same gate as the download flow). No pin or
                // backup has been taken yet.
                LCLogWarn(
                    @"Direct-link archive identity unreadable, "
                    @"refusing reinstall: %@",
                    archived.fileName);
                dispatch_async(dispatch_get_main_queue(), ^{
                    [sDownloadsInstallPrepPaths
                        removeObject:archived.filePath];
                    UIViewController *presenter = weakHost;
                    if (presenter) {
                        LCUpdaterShowToastOnController(
                            presenter,
                            LCLocalized(@"The downloaded file is not a readable IPA. It was not handed to LiveContainer."),
                            LCUpdaterToastStyleWarning);
                    } else {
                        LCUpdaterShowToastGlobal(
                            LCLocalized(@"The downloaded file is not a readable IPA. It was not handed to LiveContainer."),
                            LCUpdaterToastStyleWarning);
                    }
                });
                return;
            }
            effectiveTargetVersion = directActualVersion;
            effectiveTargetBuild = directActualBuild;
            replaces =
                LCUpdaterInstallReplacesInstalledVersionBuild(
                    installedVersion, installedBuild,
                    effectiveTargetVersion, effectiveTargetBuild);
        }
        BOOL rollback = directLink
            ? (directActualBundle.length > 0 &&
               LCUpdaterArchiveVersionBuildIsRollback(
                   directActualVersion, directActualBuild,
                   installedVersion, installedBuild))
            : [manager isRollbackArchive:archived
                        installedVersion:installedVersion
                          installedBuild:installedBuild];
        NSString *backupPath = nil;
        NSString *backupDesignation = nil;
        NSString *backupStatus = nil;
        BOOL backupWarning = NO;
        if (replaces) {
            BOOL backupProtected = NO;
            LCUpdaterArchivedIPA *backup =
                [manager preparePreUpdateBackupForBundleIdentifier:
                             directLink
                                 ? directActualBundle
                                 : (archived.actualBundleIdentifier.length
                                        ? archived.actualBundleIdentifier
                                        : archived.bundleIdentifier)
                                                    currentVersion:
                                                        installedVersion
                                                      currentBuild:
                                                        installedBuild
                                                     targetVersion:
                                                         effectiveTargetVersion
                                                       targetBuild:
                                                         effectiveTargetBuild
                                                     excludingPath:
                                                         archived.filePath
                                                      outProtected:
                                                          &backupProtected
                                                  outDesignation:
                                                      &backupDesignation];
            backupPath = backupProtected ? backup.filePath : nil;
            if (!backupProtected) {
                backupDesignation = nil;
            }
            backupStatus = LCUpdaterBackupStatusText(
                backup, backupProtected, installedVersion,
                &backupWarning);
        }
        // Our pin, held from before the sheet presents
        // through verify until the handoff registers (or
        // cancel/failure releases it below).
        [manager beginConfirmPresentingForArchiveAtPath:
            archived.filePath];
        dispatch_async(dispatch_get_main_queue(), ^{
            [sDownloadsInstallPrepPaths
                removeObject:archived.filePath];
            UIViewController *presenter = weakHost;
            if (!presenter) {
                dispatch_async(LCDownloadsInstallQueue(), ^{
                    [manager endConfirmPresentingForArchiveAtPath:
                        archived.filePath];
                    [manager releasePreUpdateBackupAtPath:backupPath
                                              designation:backupDesignation];
                });
                return;
            }
            NSURL *fileURL = [NSURL fileURLWithPath:archived.filePath];
            void (^releasePinAndBackup)(void) = ^{
                dispatch_async(LCDownloadsInstallQueue(), ^{
                    [manager endConfirmPresentingForArchiveAtPath:
                        archived.filePath];
                    [manager releasePreUpdateBackupAtPath:backupPath
                                              designation:backupDesignation];
                });
            };
            // Ordinary Downloads install warns on bundle/version/size
            // mismatch (declared vs actual on the card) and hands off
            // with the actual bundle ID; rollback/backup-guarded stays
            // strict for unreadable/direction inversion, while bundle
            // and version tag mismatches only warn. Recorded actual
            // size/SHA verification below is integrity and stays
            // strict.
            // Archived-path intent is the IPA's ACTUAL identity: the
            // expected bundle and the confirm's declared version/build
            // are the actual ones, so a tag crossing the installed
            // version cannot direction-invert-block a rollback/
            // reinstall whose actual direction was already judged
            // above, and a declared nil/synthetic bundle cannot
            // strict-block the legit actual bundle. The declared tag
            // still rides the handoff below for alias recording, and
            // the sheet still shows it as the target version.
            // Direct-link archive: no declared tag exists — the
            // sheet shows the IPA's actual name/version (never
            // the file-name placeholder) with the direct-link
            // subtitle, and the handoff below carries the
            // actual version with empty source/asset keys.
            LCUpdaterConfirmInstall(presenter,
                directLink ? directActualName : archived.appName,
                installedVersion,
                directLink ? directActualVersion : archived.version,
                nil,
                directLink
                    ? LCDownloadsDirectLinkDisplayIdentity(
                          LCSafeString(
                              archiveEntry[@"canonicalSourceURL"]))
                    : nil,
                rollback ? LCLocalized(@"Roll Back")
                         : LCLocalized(@"Install"),
                nil, installedIcon, archived.filePath,
                directLink
                    ? directActualBundle
                    : LCUpdaterEffectiveArchiveBundleIdentifier(
                          archived.actualBundleIdentifier,
                          archived.bundleIdentifier),
                backupStatus, backupWarning,
                effectiveTargetVersion, effectiveTargetBuild,
                directLink
                    ? nil
                    : LCSafeNumber(archiveEntry[@"declaredSize"]),
                rollback || backupPath.length > 0, installedBuild,
                ^(NSString *actualBundleIdentifier) {
                UIViewController *controller = weakHost;
                if (!controller) {
                    releasePinAndBackup();
                    return;
                }
                NSDictionary *entry = archiveEntry;
                NSString *handoffBundle =
                    actualBundleIdentifier.length
                    ? actualBundleIdentifier
                    : (directLink
                           ? directActualBundle
                           : (LCUpdaterEffectiveArchiveBundleIdentifier(
                                  archived.actualBundleIdentifier,
                                  archived.bundleIdentifier).length
                                  ? LCUpdaterEffectiveArchiveBundleIdentifier(
                                        archived.actualBundleIdentifier,
                                        archived.bundleIdentifier)
                                  : LCSafeString(
                                        entry[@"bundleIdentifier"])));
                NSNumber *expectedSize =
                    LCSafeNumber(entry[@"actualSize"])
                    ?: LCSafeNumber(entry[@"size"]);
                NSString *expectedSHA =
                    LCSafeString(entry[@"actualSHA256"])
                    ?: LCSafeString(entry[@"sha256"]);
                [manager verifyArchivedFileAtPath:archived.filePath
                                     expectedSize:expectedSize
                                   expectedSHA256:expectedSHA
                                       completion:^(BOOL valid) {
                    UIViewController *strongController = weakHost;
                    if (!strongController) {
                        releasePinAndBackup();
                        return;
                    }
                    if (valid) {
                        // Alias facts from the archive index: source
                        // key + declared version/build + asset identity
                        // persisted at commit. Archives committed before
                        // that derive the source key from the canonical
                        // source URL and the asset from the canonical
                        // download URL, so a Downloads reinstall still
                        // records the alias.
                        // Direct-link archive: the index declared
                        // version is a placeholder and its source
                        // key is the marker — hand off the actual
                        // version/build with empty source/asset
                        // keys instead, so no alias is recorded
                        // under the marker.
                        NSString *targetVersion = nil;
                        NSString *targetBuild = nil;
                        NSString *sourceKey = nil;
                        NSString *assetKey = nil;
                        if (!LCUpdaterDirectLinkArchiveFacts(
                                LCSafeString(entry[@"sourceKey"]),
                                directActualVersion,
                                directActualBuild,
                                &targetVersion, &targetBuild,
                                &sourceKey, &assetKey)) {
                            NSString *entryDeclaredVersion =
                                LCSafeString(
                                    entry[@"declaredVersion"]);
                            NSString *entryDeclaredBuild =
                                LCSafeString(entry[@"declaredBuild"]);
                            targetVersion =
                                entryDeclaredVersion.length
                                    ? entryDeclaredVersion
                                    : (archivedCleanVersion
                                           ?: archived.version);
                            targetBuild =
                                entryDeclaredBuild.length
                                    ? entryDeclaredBuild
                                    : archived.buildVersion;
                            sourceKey =
                                LCSafeString(entry[@"sourceKey"])
                                ?: LCUpdaterSourceKeyFromCanonicalSourceURL(
                                       LCSafeString(
                                           entry[@"canonicalSourceURL"]));
                            assetKey =
                                LCSafeString(entry[@"assetKey"])
                                ?: LCSafeString(
                                       entry[@"canonicalDownloadURL"]);
                        }
                        // Handoff registration, then pin release,
                        // in that order on the serial queue; the
                        // dismiss/install handoff to
                        // LiveContainer only after both land.
                        dispatch_async(LCDownloadsInstallQueue(), ^{
                            [manager
                                beginInstallHandoffForPath:archived.filePath
                                          bundleIdentifier:handoffBundle
                                             targetVersion:targetVersion
                                               targetBuild:targetBuild
                                                 sourceKey:sourceKey
                                                  assetKey:assetKey
                                                backupPath:backupPath
                                         backupDesignation:backupDesignation];
                            [manager
                                endConfirmPresentingForArchiveAtPath:
                                    archived.filePath];
                            dispatch_async(
                                dispatch_get_main_queue(), ^{
                                UIViewController *installHost =
                                    weakHost;
                                if (!installHost) {
                                    LCLogInfo(
                                        @"Install handoff registered "
                                        @"with no host to dismiss: %@",
                                        archived.filePath);
                                    return;
                                }
                                LCLogInfo(
                                    @"Install handoff (archived%@): %@ %@ -> %@",
                                    rollback ? @", rollback" : @"",
                                    directLink ? directActualName
                                               : archived.appName,
                                    directLink ? directActualVersion
                                               : archived.version,
                                    archived.filePath);
                                // Badge poll target is the actual
                                // internal version
                                // (effectiveTargetVersion), never the
                                // declared tag it may differ from
                                // (#32).
                                LCDismissAndInstall(installHost, fileURL,
                                    handoffBundle,
                                    effectiveTargetVersion,
                                    effectiveTargetBuild);
                            });
                        });
                        return;
                    }
                    // S1: the archived file no longer matches its
                    // download record — never install it, but do
                    // not auto-delete what may be the only copy:
                    // ask first (global review 2026-12-26).
                    releasePinAndBackup();
                    LCLogError(@"Archived IPA failed verification: %@",
                                 archived.filePath);
                    UIAlertController *damaged = [UIAlertController
                        alertControllerWithTitle:LCLocalized(@"Downloaded File Damaged")
                                         message:LCLocalized(@"This IPA file no longer matches its download record, so it was not installed. Delete it, or keep it?")
                                  preferredStyle:UIAlertControllerStyleAlert];
                    [damaged addAction:[UIAlertAction
                        actionWithTitle:LCLocalized(@"Keep")
                                  style:UIAlertActionStyleCancel
                                handler:nil]];
                    [damaged addAction:[UIAlertAction
                        actionWithTitle:LCLocalized(@"Delete")
                                  style:UIAlertActionStyleDestructive
                                handler:^(__unused UIAlertAction *action) {
                        [manager deleteArchivedFileAtPath:archived.filePath
                                              completion:^(NSError *deleteError) {
                            if (onArchivesChanged) {
                                onArchivesChanged();
                            }
                            UIViewController *reloadController = weakHost;
                            if (deleteError && reloadController) {
                                UIAlertController *failed = [UIAlertController
                                    alertControllerWithTitle:LCLocalized(@"Unable to Delete IPA")
                                                     message:LCUpdaterLocalizedErrorMessage(deleteError)
                                              preferredStyle:UIAlertControllerStyleAlert];
                                [failed addAction:[UIAlertAction
                                    actionWithTitle:LCLocalized(@"OK")
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
                                LCUpdaterPresentAlertFromController(
                                    reloadController, failed);
                            }
                        }];
                    }]];
                    LCUpdaterPresentAlertFromController(strongController,
                                                        damaged);
                }];
            }, ^{
                releasePinAndBackup();
            });
        });
    });
}


/// Last applied Downloads scan, shared across page
/// instances (main queue only). A fresh page renders from
/// this cache instantly instead of sync-scanning
/// archivedIPAs (manager-queue sync + directory stat per
/// file) on the push transition, then refreshes off-main.
static NSArray<LCUpdaterAppDownload *> *sDownloadsCachedDownloads;
static NSArray<LCUpdaterArchivedIPA *> *sDownloadsCachedArchives;
static int64_t sDownloadsCachedArchivesTotalBytes;

/// Snapshot indexes for archived rows, built off-main.
/// Snapshots are published whole and never mutated after,
/// so reading installed/library/statuses on a utility
/// queue is safe; only the finished dictionaries cross
/// back to main.
@interface LCDownloadsSnapshotIndex : NSObject
@property (nonatomic, strong) NSDictionary<NSString *, NSString *>
    *installedVersionsByBundle;
@property (nonatomic, strong) NSDictionary<NSString *, NSString *>
    *installedBuildsByBundle;
/// Installed app by bundle, for the archived-row icon:
/// the app itself, not its icon — storing every icon
/// decoded the whole installed set on page open and
/// retained it, defeating the lazy icon cache. Rows
/// decode on display only.
@property (nonatomic, strong)
    NSDictionary<NSString *, LCInstalledApp *>
        *installedAppsByBundle;
@property (nonatomic, strong)
    NSDictionary<NSString *, LCSourceApp *> *libraryByBundle;
@property (nonatomic, strong)
    NSDictionary<NSString *, LCSourceApp *> *libraryByNameVersion;
@property (nonatomic, strong)
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *>
        *sourceDisplayMap;
@end

@implementation LCDownloadsSnapshotIndex
@end

static LCDownloadsSnapshotIndex *
LCDownloadsBuildSnapshotIndex(LCUpdaterSnapshot *snapshot) {
    LCDownloadsSnapshotIndex *index =
        [[LCDownloadsSnapshotIndex alloc] init];
    NSMutableDictionary<NSString *, NSString *> *installed =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *installedBuilds =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, LCInstalledApp *>
        *installedApps = [NSMutableDictionary dictionary];
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        if (app.bundleIdentifier.length && app.version.length) {
            installed[app.bundleIdentifier.lowercaseString] = app.version;
            if (app.buildVersion.length) {
                installedBuilds[app.bundleIdentifier.lowercaseString] =
                    app.buildVersion;
            }
        }
        // Prefer a candidate carrying an icon (duplicate
        // bundle IDs): a later icon-less entry must not
        // evict an earlier icon-bearing one. hasIcon is
        // the cheap existence check — no decode here.
        if (app.bundleIdentifier.length &&
            (app.hasIcon ||
             !installedApps[app.bundleIdentifier
                                .lowercaseString])) {
            installedApps[app.bundleIdentifier.lowercaseString] =
                app;
        }
    }
    index.installedVersionsByBundle = installed;
    index.installedBuildsByBundle = installedBuilds;
    index.installedAppsByBundle = installedApps;
    // Index the library once per snapshot (not per row):
    // bundle ID -> app, and "name|version" -> app for
    // archives whose declared/actual bundle matches no
    // library entry. Prefer candidates carrying an icon.
    NSMutableDictionary<NSString *, LCSourceApp *> *byBundle =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, LCSourceApp *> *byNameVersion =
        [NSMutableDictionary dictionary];
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        if (app.bundleIdentifier.length) {
            NSString *key = app.bundleIdentifier.lowercaseString;
            LCSourceApp *existing = byBundle[key];
            if (!existing ||
                (!existing.iconURL && app.iconURL)) {
                byBundle[key] = app;
            }
        }
        if (!app.name.length) {
            continue;
        }
        NSString *nameKey = app.name.lowercaseString;
        for (LCSourceVersion *version in app.versions ?: @[]) {
            for (NSString *text in @[version.version ?: @"",
                                     version.absoluteVersion ?: @"",
                                     version.displayVersion ?: @""]) {
                if (!text.length) {
                    continue;
                }
                NSString *key = [NSString stringWithFormat:
                    @"%@|%@", nameKey, text.lowercaseString];
                LCSourceApp *existing = byNameVersion[key];
                if (!existing ||
                    (!existing.iconURL && app.iconURL)) {
                    byNameVersion[key] = app;
                }
            }
        }
    }
    index.libraryByBundle = byBundle;
    index.libraryByNameVersion = byNameVersion;
    index.sourceDisplayMap = LCUpdaterSourceDisplayMap(snapshot);
    return index;
}

static char kLCArchiveCellStyleCategoryKey;

/// Display signature of one scan, built on the scan
/// queue: everything a row/footer/settings cell renders
/// from, except live progress (the tick path updates
/// visible download cells in place; including progress
/// would defeat dedupe for the whole download). A scan
/// whose signature matches the applied one swaps data +
/// caches but skips the full reloadData. Snapshot
/// identity is included because the index (icons,
/// installed versions, rollback labels) derives from it.
static NSString *LCDownloadsDisplaySignature(
    NSArray<LCUpdaterAppDownload *> *downloads,
    NSArray<LCUpdaterArchivedIPA *> *archives,
    int64_t totalBytes, LCUpdaterSnapshot *snapshot) {
    // Snapshot content identity, not its pointer: a freed
    // snapshot's address can be reused by the next one,
    // which made dedupe skip the reload for a changed
    // library (stale icons / installed / rollback labels).
    NSMutableString *signature = [NSMutableString stringWithFormat:
        @"%@|%lu|%lld|%lu|%d|%d",
        snapshot.displaySignature ?: @"",
        (unsigned long)snapshot.stateGeneration, totalBytes,
        (unsigned long)LCUpdaterAppArchiveKeepCount(),
        LCUpdaterMultiThreadDownloadEnabled(),
        LCUpdaterUsesEnglish()];
    for (LCUpdaterAppDownload *download in downloads) {
        // Every field the row renders or its handlers act
        // on, except live progress/received/speed (tick
        // path): source/URL/expected-size/error-key changes
        // used to dedupe into a stale row.
        [signature appendFormat:
            @"|D%@:%@:%ld:%@:%@:%@:%@:%lld:%@:%@",
            download.appName ?: @"", download.version ?: @"",
            (long)download.state, download.bundleIdentifier ?: @"",
            download.errorMessage ?: @"",
            download.errorMessageKey ?: @"",
            download.sourceName ?: @"",
            download.expectedBytes,
            download.remoteURL.absoluteString ?: @"",
            download.archivedFileURL.absoluteString ?: @""];
    }
    for (LCUpdaterArchivedIPA *archived in archives) {
        // filePath + inode/mtime identity and the build /
        // backup-for fields the rollback label reads: a
        // same-name/size/date file swapped in place, or a
        // build-only change, used to dedupe into the old
        // row (and its Install/Roll Back action).
        [signature appendFormat:
            @"|A%@:%@:%@:%@:%@:%@:%@:%@:%lld:%f:%d:%@:%@:%llu:%lld:%lld",
            archived.fileName ?: @"", archived.appName ?: @"",
            archived.version ?: @"", archived.actualVersion ?: @"",
            archived.actualBuild ?: @"",
            archived.buildVersion ?: @"",
            archived.bundleIdentifier ?: @"",
            archived.actualBundleIdentifier ?: @"",
            archived.size,
            archived.modifiedDate.timeIntervalSinceReferenceDate,
            archived.preUpdateBackup, archived.sourceLabel ?: @"",
            archived.preUpdateBackupForVersion ?: @"",
            archived.fileInode, archived.fileMtimeSec,
            archived.fileMtimeNsec];
        [signature appendFormat:@":%@", archived.filePath ?: @""];
    }
    return signature;
}

@implementation LCUpdaterDownloadsViewController {
    NSArray<LCUpdaterAppDownload *> *_downloads;
    NSArray<LCUpdaterArchivedIPA *> *_archives;
    int64_t _archivesTotalBytes;
    NSMutableSet<NSString *> *_deletingPaths;
    BOOL _clearingAll;
    /// Structural change arrived while reload was blocked
    /// (modal presented / delete in flight): reload trailing
    /// once unblocked instead of dropping it.
    BOOL _downloadsDirty;
    BOOL _trailingReloadScheduled;
    /// Async refresh state (main queue only). A force
    /// reload during a scan sets _refreshPending: the
    /// in-flight result may predate the change that asked,
    /// so it is discarded and one coalesced rescan runs.
    BOOL _refreshInFlight;
    BOOL _refreshPending;
    NSDate *_lastRefreshCompletedAt;
    /// Cached archives-footer text + its inputs.
    NSString *_footerText;
    int64_t _footerTotalBytes;
    NSUInteger _footerKeepCount;
    BOOL _footerEnglish;
    BOOL _footerValid;
    NSDictionary<NSString *, NSString *> *_installedVersionsByBundle;
    NSDictionary<NSString *, NSString *> *_installedBuildsByBundle;
    NSDictionary<NSString *, LCInstalledApp *>
        *_installedAppsByBundle;
    /// Library lookup for archived rows: archives carry no
    /// icon URL of their own, so the row icon/source name
    /// resolve through the snapshot library (bundle ID
    /// first, then name+version).
    NSDictionary<NSString *, LCSourceApp *> *_libraryByBundle;
    NSDictionary<NSString *, LCSourceApp *> *_libraryByNameVersion;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *>
        *_sourceDisplayMap;
    // Snapshot the indexes above were built from. Weak: a
    // replaced snapshot deallocs and the next reload
    // rebuilds; identity (not content) is the key because
    // snapshots are published whole, never mutated after.
    __weak LCUpdaterSnapshot *_indexedSnapshot;
    BOOL _hasSnapshotIndex;
    // Publish deferral/dedupe (main only): a scan landing
    // mid-scroll/transition stashes here and flushes when
    // settled instead of reloadData in scroll frames; a
    // signature-identical scan skips reloadData entirely.
    NSString *_lastAppliedSignature;
    BOOL _hasAppliedScan;
    NSArray<LCUpdaterAppDownload *> *_pendingDownloads;
    NSArray<LCUpdaterArchivedIPA *> *_pendingArchives;
    int64_t _pendingTotalBytes;
    LCDownloadsSnapshotIndex *_pendingIndex;
    LCUpdaterSnapshot *_pendingSnapshot;
    NSString *_pendingSignature;
    BOOL _publishFlushScheduled;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    _deletingPaths = [NSMutableSet set];
    // Render the cached scan first; the background refresh
    // below replaces it. No sync archivedIPAs on push.
    _downloads = sDownloadsCachedDownloads ?: @[];
    _archives = sDownloadsCachedArchives ?: @[];
    _archivesTotalBytes = sDownloadsCachedArchivesTotalBytes;
    self.title = LCLocalized(@"Download Manager");
    self.navigationItem.title = @"";
    self.view.backgroundColor = LCUpdaterPaperColor();
    [self.tableView registerClass:[LCUpdaterDownloadCell class] forCellReuseIdentifier:@"download"];
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = kLCDensityLargeRow;
    self.tableView.estimatedRowHeight = kLCDensityLargeRow;
    // Last section must scroll clear of the floating tab
    // capsule (40 + 12 gap + breathing room; Storage
    // subpage uses the same contentInset pattern).
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 64, 0);
    self.tableView.verticalScrollIndicatorInsets =
        UIEdgeInsetsMake(0, 0, 64, 0);
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(downloadsDidChange:) name:LCUpdaterAppDownloadsDidChangeNotification object:nil];
    [self reloadFromManager];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    BOOL wasDirty = _downloadsDirty;
    _downloadsDirty = NO;
    [[LCUpdaterAppDownloadManager sharedManager] reconcileInstallHandoffs];
    // viewDidLoad already started the scan for this
    // appearance; a second one here doubled the archive
    // scan + index build on every push. Skip while that
    // scan runs, or when one just landed (<1s, nothing
    // marked dirty since). Later returns rescan as before.
    if (!wasDirty && _refreshInFlight) {
        return;
    }
    if (!wasDirty && _lastRefreshCompletedAt &&
        [[NSDate date]
            timeIntervalSinceDate:_lastRefreshCompletedAt] < 1.0) {
        return;
    }
    [self reloadFromManager];
}
- (BOOL)downloadsReloadBlocked {
    return self.presentedViewController != nil ||
        _deletingPaths.count > 0;
}
- (void)scheduleTrailingDownloadsReload {
    if (_trailingReloadScheduled) return;
    _trailingReloadScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) return;
        controller->_trailingReloadScheduled = NO;
        if (!controller->_downloadsDirty) return;
        if ([controller downloadsReloadBlocked]) {
            [controller scheduleTrailingDownloadsReload];
            return;
        }
        controller->_downloadsDirty = NO;
        [controller reloadFromManager];
    });
}
- (void)bindHandlersForDownloadCell:(LCUpdaterDownloadCell *)cell
                           download:(LCUpdaterAppDownload *)download {
    __weak typeof(self) weakSelf = self;
    cell.primaryHandler = ^{
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
        BOOL pausing =
            download.state == LCUpdaterAppDownloadStateDownloading;
        // Outcome, not tap: verifying ignores pause, a
        // superseded/terminal row ignores resume — neither
        // may toast paused/resumed.
        void (^report)(LCUpdaterDownloadControlOutcome) =
            ^(LCUpdaterDownloadControlOutcome outcome) {
            LCUpdaterDownloadsViewController *page = weakSelf;
            if (!page) { return; }
            if (outcome == LCUpdaterDownloadControlApplied) {
                LCUpdaterShowToastOnController(page,
                    LCLocalized(pausing ? @"Download paused"
                                        : @"Download resumed"),
                    LCUpdaterToastStyleInfo);
            } else if (outcome ==
                       LCUpdaterDownloadControlIgnoredVerifying) {
                LCUpdaterShowToastOnController(page,
                    LCLocalized(@"Verifying download…"),
                    LCUpdaterToastStyleInfo);
            }
            [page reloadFromManager];
        };
        if (pausing) {
            [manager pauseDownload:download completion:report];
        } else {
            [manager resumeDownload:download completion:report];
        }
    };
    cell.secondaryHandler = ^{
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterAppDownloadManager sharedManager]
            cancelDownload:download
                completion:^(LCUpdaterDownloadControlOutcome outcome) {
            LCUpdaterDownloadsViewController *page = weakSelf;
            if (!page) { return; }
            if (outcome == LCUpdaterDownloadControlApplied) {
                LCUpdaterShowToastOnController(page,
                    LCLocalized(@"Download cancelled"),
                    LCUpdaterToastStyleInfo);
            } else if (outcome ==
                       LCUpdaterDownloadControlIgnoredVerifying) {
                LCUpdaterShowToastOnController(page,
                    LCLocalized(@"Verifying download…"),
                    LCUpdaterToastStyleInfo);
            }
            [page reloadFromManager];
        }];
    };
}
- (void)downloadsDidChange:(NSNotification *)note {
    if (!self.isViewLoaded) return;
    BOOL progressOnly =
        [note.userInfo[LCUpdaterAppDownloadsProgressKey] boolValue];
    if (progressOnly) {
        // Tick fast path: cached download objects carry the
        // live progress. Never allDownloads here — it syncs
        // on the manager queue, which the background archive
        // scan may be holding, stalling main per tick.
        // Structural posts (start/finish/pause/replace) are
        // queued on main ahead of later ticks, so identity
        // changes still reload; a tick with no cached row
        // yet is covered by that structural refresh.
        if (_downloads.count == 0) {
            return;
        }
        NSMutableArray<NSIndexPath *> *heightChangedRows =
            [NSMutableArray array];
        for (UITableViewCell *cell in self.tableView.visibleCells) {
            NSIndexPath *ip = [self.tableView indexPathForCell:cell];
            if (ip && ip.section == [self downloadsSection] && ip.row < (NSInteger)_downloads.count &&
                [cell isKindOfClass:[LCUpdaterDownloadCell class]]) {
                LCUpdaterDownloadCell *downloadCell = (LCUpdaterDownloadCell *)cell;
                LCUpdaterAppDownload *download = _downloads[(NSUInteger)ip.row];
                // Handlers already capture this download
                // (bound in cellForRow); rebinding allocated
                // two blocks per visible cell per tick.
                if ([downloadCell updateProgressWithDownload:download]) {
                    [heightChangedRows addObject:ip];
                }
            }
        }
        if (heightChangedRows.count) {
            // Only the rows whose measured height moved are
            // re-measured; begin/endUpdates re-measured the
            // whole table on every tick whose status text
            // changed (i.e. nearly every tick).
            [UIView performWithoutAnimation:^{
                [self.tableView reloadRowsAtIndexPaths:heightChangedRows
                                      withRowAnimation:UITableViewRowAnimationNone];
            }];
        }
        return;
    }
    // Structural post (archive auto-deleted after a keep-0
    // install, pruned, backup flag changed): reload
    // archives even when the downloads list is unchanged —
    // an unrelated paused/failed download still listed
    // otherwise kept the deleted IPA's row on screen.
    LCUpdaterDownloadsReloadDecision decision =
        LCUpdaterDownloadsReloadDecisionFor(
            NO, [self downloadsReloadBlocked]);
    if (decision == LCUpdaterDownloadsReloadMarkDirty) {
        _downloadsDirty = YES;
        [self scheduleTrailingDownloadsReload];
        return;
    }
    _downloadsDirty = NO;
    [self reloadFromManager];
}
/// Async refresh: archive scan + snapshot index build run
/// off-main; the cached rows stay on screen until the
/// result lands. Coalesces: a request during a scan
/// discards that scan's result (it may predate the
/// request) and runs exactly one rescan.
- (void)reloadFromManager {
    if (_refreshInFlight) {
        _refreshPending = YES;
        return;
    }
    _refreshInFlight = YES;
    LCUpdaterSnapshot *snapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    BOOL needsIndex = !_hasSnapshotIndex ||
        _indexedSnapshot != snapshot;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        LCUpdaterAppDownloadManager *manager =
            [LCUpdaterAppDownloadManager sharedManager];
        NSArray<LCUpdaterAppDownload *> *downloads =
            [manager allDownloads];
        NSArray<LCUpdaterArchivedIPA *> *archives =
            [manager archivedIPAs];
        int64_t totalBytes = 0;
        for (LCUpdaterArchivedIPA *archived in archives) {
            totalBytes += archived.size;
        }
        // Index build walks the whole snapshot (thousands
        // of apps x versions); only when a new snapshot
        // was published, and never on main.
        LCDownloadsSnapshotIndex *index = needsIndex
            ? LCDownloadsBuildSnapshotIndex(snapshot) : nil;
        NSString *signature = LCDownloadsDisplaySignature(
            downloads, archives, totalBytes, snapshot);
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterDownloadsViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_refreshInFlight = NO;
            if (controller->_refreshPending) {
                controller->_refreshPending = NO;
                [controller reloadFromManager];
                return;
            }
            controller->_lastRefreshCompletedAt = [NSDate date];
            [controller applyDownloads:downloads
                              archives:archives
                            totalBytes:totalBytes
                                 index:index
                              snapshot:snapshot
                             signature:signature];
        });
    });
}
/// Publish one scan (main): modal/delete-blocked scans
/// discard + trailing-rescan as before; scroll/transition
/// stashes latest-only and flushes when settled;
/// signature-identical scans swap data/caches/index but
/// skip reloadData (counts and row content are provably
/// unchanged, and progress ticks keep visible cells live).
- (void)applyDownloads:(NSArray<LCUpdaterAppDownload *> *)downloads
              archives:(NSArray<LCUpdaterArchivedIPA *> *)archives
            totalBytes:(int64_t)totalBytes
                 index:(LCDownloadsSnapshotIndex *)index
              snapshot:(LCUpdaterSnapshot *)snapshot
             signature:(NSString *)signature {
    if ([self downloadsReloadBlocked]) {
        // A delete/modal started after the scan: applying
        // now would reload under it. Discard and reload
        // trailing, as a structural post in this state would.
        _pendingDownloads = nil;
        _pendingArchives = nil;
        _pendingIndex = nil;
        _pendingSnapshot = nil;
        _pendingSignature = nil;
        _downloadsDirty = YES;
        [self scheduleTrailingDownloadsReload];
        return;
    }
    BOOL busy = _hasAppliedScan && self.isViewLoaded &&
        self.view.window &&
        (self.tableView.isDragging ||
         self.tableView.isDecelerating ||
         self.tableView.isTracking ||
         LCUpdaterHostTransitionCoordinator(self) != nil);
    if (busy &&
        ![signature isEqualToString:_lastAppliedSignature]) {
        _pendingDownloads = downloads;
        _pendingArchives = archives;
        _pendingTotalBytes = totalBytes;
        _pendingIndex = index;
        _pendingSnapshot = snapshot;
        _pendingSignature = signature;
        [self scheduleDownloadsPublishFlush];
        return;
    }
    _pendingDownloads = nil;
    _pendingArchives = nil;
    _pendingIndex = nil;
    _pendingSnapshot = nil;
    _pendingSignature = nil;
    BOOL dedupe = _hasAppliedScan &&
        [signature isEqualToString:_lastAppliedSignature];
    _downloads = downloads;
    _archives = archives;
    _archivesTotalBytes = totalBytes;
    if (!dedupe) {
        _footerValid = NO;
    }
    sDownloadsCachedDownloads = downloads;
    sDownloadsCachedArchives = archives;
    sDownloadsCachedArchivesTotalBytes = totalBytes;
    // This scan is the freshest summary source; seed the
    // Settings row cache so the pop back does not rescan.
    LCDownloadsSummarySeed(downloads, totalBytes);
    if (index) {
        // Even if a newer snapshot published mid-build,
        // this index matches the scan's snapshot;
        // _indexedSnapshot records that, so the next
        // reload rebuilds for the new one (same staleness
        // window as a snapshot landing right after a sync
        // reload).
        _installedVersionsByBundle =
            index.installedVersionsByBundle;
        _installedBuildsByBundle =
            index.installedBuildsByBundle;
        _installedAppsByBundle =
            index.installedAppsByBundle;
        _libraryByBundle = index.libraryByBundle;
        _libraryByNameVersion = index.libraryByNameVersion;
        _sourceDisplayMap = index.sourceDisplayMap;
        _indexedSnapshot = snapshot;
        _hasSnapshotIndex = YES;
    }
    _lastAppliedSignature = signature;
    _hasAppliedScan = YES;
    if (!dedupe) {
        [self.tableView reloadData];
    }
}
- (void)scheduleDownloadsPublishFlush {
    if (_publishFlushScheduled) {
        return;
    }
    _publishFlushScheduled = YES;
    __weak typeof(self) weakSelf = self;
    id<UIViewControllerTransitionCoordinator> coordinator =
        LCUpdaterHostTransitionCoordinator(self);
    if (coordinator) {
        [coordinator animateAlongsideTransition:nil
            completion:^(
                __unused id<UIViewControllerTransitionCoordinatorContext> context) {
            [weakSelf flushPendingDownloadsPublish];
        }];
    }
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)(0.25 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
        [weakSelf flushPendingDownloadsPublish];
    });
}
- (void)flushPendingDownloadsPublish {
    _publishFlushScheduled = NO;
    if (!_pendingSignature) {
        return;
    }
    if (_refreshInFlight) {
        // A newer scan is running; its result supersedes
        // the stash when it lands.
        [self scheduleDownloadsPublishFlush];
        return;
    }
    NSArray<LCUpdaterAppDownload *> *downloads = _pendingDownloads;
    NSArray<LCUpdaterArchivedIPA *> *archives = _pendingArchives;
    int64_t totalBytes = _pendingTotalBytes;
    LCDownloadsSnapshotIndex *index = _pendingIndex;
    LCUpdaterSnapshot *snapshot = _pendingSnapshot;
    NSString *signature = _pendingSignature;
    _pendingDownloads = nil;
    _pendingArchives = nil;
    _pendingIndex = nil;
    _pendingSnapshot = nil;
    _pendingSignature = nil;
    [self applyDownloads:downloads
                archives:archives
              totalBytes:totalBytes
                   index:index
                snapshot:snapshot
               signature:signature];
}

/// Library app behind an archived IPA, when the snapshot
/// still carries it: bundle ID (actual, then declared)
/// first, then exact name+version. nil when the source was
/// removed or never matched — the row then falls back to
/// the installed icon / placeholder glyph.
- (LCSourceApp *)libraryAppForArchivedIPA:(LCUpdaterArchivedIPA *)archived {
    for (NSString *bundle in @[archived.actualBundleIdentifier ?: @"",
                               archived.bundleIdentifier ?: @""]) {
        if (!bundle.length) {
            continue;
        }
        LCSourceApp *app = _libraryByBundle[bundle.lowercaseString];
        if (app) {
            return app;
        }
    }
    if (!archived.appName.length) {
        return nil;
    }
    NSString *cleanVersion = nil;
    LCUpdaterSplitArchiveVersion(archived.version, &cleanVersion, NULL);
    for (NSString *version in @[archived.actualVersion ?: @"",
                                archived.version ?: @"",
                                cleanVersion ?: @""]) {
        if (!version.length) {
            continue;
        }
        NSString *key = [NSString stringWithFormat:@"%@|%@",
            archived.appName.lowercaseString,
            version.lowercaseString];
        LCSourceApp *app = _libraryByNameVersion[key];
        if (app) {
            return app;
        }
    }
    return nil;
}
/// Human source name for the meta line: the matched
/// library source's display name when available; the
/// archive's own label only when it is not a bare host
/// ("raw.githubusercontent.com" says nothing — omit it).
/// An "owner/repo" label is kept as-is.
- (NSString *)sourceDisplayLabelForArchivedIPA:(LCUpdaterArchivedIPA *)archived
                                   libraryApp:(LCSourceApp *)libraryApp {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (libraryApp) {
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForSourceApp(libraryApp,
                                                 _sourceDisplayMap);
        if (identity.wideDisplayName.length) {
            [candidates addObject:identity.wideDisplayName];
        }
        if (libraryApp.sourceName.length) {
            [candidates addObject:libraryApp.sourceName];
        }
        if (libraryApp.gitHubFullName.length) {
            [candidates addObject:libraryApp.gitHubFullName];
        }
    }
    if (archived.sourceLabel.length) {
        [candidates addObject:archived.sourceLabel];
    }
    for (NSString *label in candidates) {
        BOOL bareHost = [label containsString:@"."] &&
            ![label containsString:@"/"] &&
            ![label containsString:@" "];
        if (!bareHost) {
            return label;
        }
    }
    return nil;
}
// Section model (relayout 2026-12-27): In Progress only
// when downloads exist (no empty card), then Downloaded,
// then Settings (multi-thread/keep), then Clear All at
// the very bottom (archives only). Indices derive from
// presence, never hardcoded:
//   downloads x archives -> sections
//   0 x 0: Downloaded, Settings
//   0 x 1: Downloaded, Settings, Clear
//   1 x 0: In Progress, Downloaded, Settings
//   1 x 1: In Progress, Downloaded, Settings, Clear
- (NSInteger)downloadsSection {
    return _downloads.count > 0 ? 0 : -1;
}
- (NSInteger)archivesSection {
    return _downloads.count > 0 ? 1 : 0;
}
- (NSInteger)settingsSection {
    return [self archivesSection] + 1;
}
- (NSInteger)clearSection {
    return _archives.count > 0 ? [self settingsSection] + 1 : -1;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return [self settingsSection] + 1 +
        (_archives.count > 0 ? 1 : 0);
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == [self downloadsSection]) {
        return (NSInteger)_downloads.count;
    }
    if (section == [self archivesSection]) {
        return MAX(1, (NSInteger)_archives.count);
    }
    if (section == [self settingsSection]) {
        return 2;
    }
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == [self downloadsSection]) {
        return LCLocalized(@"In Progress");
    }
    if (section == [self archivesSection]) {
        return LCLocalized(@"Downloaded");
    }
    if (section == [self settingsSection]) {
        return LCLocalized(@"Settings");
    }
    return nil;
}
// Untitled sections keep no default header padding
// (Settings gap mechanism, Hui 2026-12-26).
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
- (UIView *)tableView:(UITableView *)tableView
    viewForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    if ([self tableView:tableView
            titleForHeaderInSection:section].length) {
        return 40;
    }
    // Clear All is a destructive outlier: 32 of air above
    // it separates it from Settings (spacing scale).
    return section == [self clearSection] ? 32 : 8;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section {
    return [self tableView:tableView
        titleForFooterInSection:section].length
        ? UITableViewAutomaticDimension : 2;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == [self archivesSection] && _archives.count > 0) {
        // Total summed once on the background scan queue
        // (_archivesTotalBytes); the formatted footer is
        // cached on its inputs. heightForFooter + the
        // table's own query used to re-sum every archive
        // and re-format twice per layout pass.
        NSUInteger keep = LCUpdaterAppArchiveKeepCount();
        BOOL english = LCUpdaterUsesEnglish();
        if (_footerValid &&
            _footerTotalBytes == _archivesTotalBytes &&
            _footerKeepCount == keep &&
            _footerEnglish == english) {
            return _footerText;
        }
        NSString *size = LCFormatSize(@(_archivesTotalBytes));
        NSString *text = nil;
        if (size.length) {
            text = keep == 0
                ? LCLocalizedFormat(@"Total: %@ · 2 GB cap", size)
                : LCLocalizedFormat(@"Total: %@ · Keep %lu per app · 2 GB cap", size, (unsigned long)keep);
        }
        _footerText = text;
        _footerTotalBytes = _archivesTotalBytes;
        _footerKeepCount = keep;
        _footerEnglish = english;
        _footerValid = YES;
        return text;
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == [self settingsSection]) {
        BOOL multi = indexPath.row == 0;
        UITableViewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:
                multi ? @"multithread" : @"archivekeep"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:multi ? UITableViewCellStyleSubtitle
                                    : UITableViewCellStyleValue1
              reuseIdentifier:multi ? @"multithread" : @"archivekeep"];
        }
        LCUpdaterStyleSettingsCell(cell);
        LCUpdaterSetCellIconTile(cell,
            multi ? @"arrow.triangle.branch"
                  : @"tray.and.arrow.down",
            LCUpdaterAccentColor());
        if (multi) {
            cell.textLabel.text =
                LCLocalized(@"Multi-Thread Download");
            UISwitch *toggle =
                [cell.accessoryView
                    isKindOfClass:[UISwitch class]]
                    ? (UISwitch *)cell.accessoryView
                    : [[UISwitch alloc] init];
            LCUpdaterStyleSwitch(toggle);
            toggle.on = LCUpdaterMultiThreadDownloadEnabled();
            toggle.accessibilityLabel =
                LCLocalized(@"Multi-Thread Download");
            [toggle removeTarget:nil action:NULL
                forControlEvents:UIControlEventValueChanged];
            [toggle addTarget:self
                       action:@selector(multiThreadDownloadToggled:)
             forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            cell.textLabel.text = LCLocalized(@"Keep IPAs");
            NSUInteger keep = LCUpdaterAppArchiveKeepCount();
            cell.detailTextLabel.text = keep == 0
                ? LCLocalized(@"Delete All")
                : [NSString stringWithFormat:@"%lu",
                      (unsigned long)keep];
            cell.accessoryType =
                UITableViewCellAccessoryDisclosureIndicator;
        }
        return cell;
    }
    if (indexPath.section == [self downloadsSection]) {
        LCUpdaterDownloadCell *cell = [tableView dequeueReusableCellWithIdentifier:@"download" forIndexPath:indexPath];
        cell.backgroundColor = LCUpdaterPaperColor();
        LCUpdaterAppDownload *download = _downloads[indexPath.row];
        [cell configureWithDownload:download];
        [self bindHandlersForDownloadCell:cell download:download];
        return cell;
    }
    if (indexPath.section == [self archivesSection]) {
        if (_archives.count == 0) {
            LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
            empty.backgroundColor = LCUpdaterPaperColor();
            [empty configureSymbol:@"tray.and.arrow.down" title:LCLocalized(@"No Downloaded IPAs") detail:nil actionTitle:nil];
            return empty;
        }
        LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
        cell.backgroundColor = LCUpdaterPaperColor();
        LCUpdaterArchivedIPA *archived = _archives[indexPath.row];
        NSString *effectiveBundle =
            LCUpdaterEffectiveArchiveBundleIdentifier(
                archived.actualBundleIdentifier,
                archived.bundleIdentifier);
        NSString *installedVersion = effectiveBundle.length
            ? _installedVersionsByBundle[
                  effectiveBundle.lowercaseString] : nil;
        NSString *installedBuild = effectiveBundle.length
            ? _installedBuildsByBundle[
                  effectiveBundle.lowercaseString] : nil;
        BOOL rollback = [[LCUpdaterAppDownloadManager sharedManager]
            isRollbackArchive:archived
             installedVersion:installedVersion
               installedBuild:installedBuild];
        NSString *displayVersion = archived.actualVersion.length
            ? archived.actualVersion : archived.version;
        // Archives store no icon URL: resolve through the
        // library match, then the installed app, else the
        // placeholder glyph. This row used to configure no
        // icon at all, leaving the blank gray tile (Browse/
        // Installed/detail all apply one explicitly).
        LCSourceApp *libraryApp =
            [self libraryAppForArchivedIPA:archived];
        if (libraryApp.iconURL) {
            [cell applyIconURL:libraryApp.iconURL];
        } else {
            // Lazy decode for this displayed row only.
            LCInstalledApp *installedApp = effectiveBundle.length
                ? _installedAppsByBundle[
                      effectiveBundle.lowercaseString] : nil;
            [cell applyIcon:installedApp.icon];
        }
        NSString *sourceLabel =
            [self sourceDisplayLabelForArchivedIPA:archived
                                        libraryApp:libraryApp];
        [cell configureTitle:archived.appName
                 versionFrom:nil
                   versionTo:displayVersion
               emphasizeNew:NO
                  secondary:nil
                     source:nil
                actionTitle:rollback ? LCLocalized(@"Roll Back")
                                     : LCLocalized(@"Install")
                actionStyle:LCPillStylePrimary];
        NSMutableArray<NSString *> *meta = [NSMutableArray array];
        if (archived.preUpdateBackup) {
            [meta addObject:LCLocalized(@"Pre-update backup")];
        }
        NSString *size = LCFormatSize(@(archived.size));
        if (size.length) {
            [meta addObject:size];
        }
        NSString *date = LCFormatDate(archived.modifiedDate);
        if (date.length) {
            [meta addObject:date];
        }
        if (sourceLabel.length) {
            [meta addObject:sourceLabel];
        }
        [cell setMetaText:[meta componentsJoinedByString:@" · "]];
        // Same app/version can be archived from several sources;
        // the install button must say which source this copy is from.
        [cell setActionAccessibilityLabel:rollback
            ? (sourceLabel.length
                ? LCLocalizedFormat(@"Roll back %@ to %@ from %@",
                                   archived.appName, displayVersion,
                                   sourceLabel)
                : LCLocalizedFormat(@"Roll back %@ to %@",
                                   archived.appName, displayVersion))
            : (sourceLabel.length
                ? LCLocalizedFormat(@"Install %@ %@ from %@",
                                   archived.appName, displayVersion,
                                   sourceLabel)
                : LCLocalizedFormat(@"Install %@ %@", archived.appName,
                                    archived.version))];
        NSMutableArray<NSString *> *accessible =
            [NSMutableArray arrayWithObject:
                [NSString stringWithFormat:@"%@ %@", archived.appName,
                                           displayVersion]];
        [accessible addObjectsFromArray:meta];
        cell.accessibilityLabel =
            [accessible componentsJoinedByString:@", "];
        // Tighter archive row (relayout): 48 icon via the
        // installed-list variant, 4pt text-stack gaps,
        // 8pt vertical padding, compact 56x24 Install
        // pill. The shared cell's stack/constraints are
        // reached by guarded traversal so Browse/Installed
        // rows keep their settled metrics; this table's
        // cells never serve another list. The traversal +
        // font/constant writes run once per cell (keyed by
        // Dynamic Type category, the only input that can
        // stale the scaled fonts); reuse hits skip it.
        NSString *styleCategory =
            self.traitCollection.preferredContentSizeCategory;
        if (![objc_getAssociatedObject(
                  cell, &kLCArchiveCellStyleCategoryKey)
                isEqualToString:styleCategory]) {
            objc_setAssociatedObject(
                cell, &kLCArchiveCellStyleCategoryKey,
                styleCategory, OBJC_ASSOCIATION_COPY_NONATOMIC);
            [cell applyInstalledListStyle:YES];
            cell.titleLabel.font =
                LCScaledFont(16, UIFontWeightSemibold);
            UIView *titleRow = cell.titleLabel.superview;
            UIView *textStack = titleRow.superview;
            if ([textStack isKindOfClass:[UIStackView class]]) {
                ((UIStackView *)textStack).spacing = 4;
                for (NSLayoutConstraint *constraint in
                     cell.contentView.constraints) {
                    BOOL involvesText =
                        constraint.firstItem == textStack ||
                        constraint.secondItem == textStack;
                    BOOL involvesIcon =
                        constraint.firstItem == cell.iconView ||
                        constraint.secondItem == cell.iconView;
                    if (!involvesText && !involvesIcon) {
                        continue;
                    }
                    if (constraint.firstAttribute ==
                            NSLayoutAttributeTop &&
                        constraint.relation ==
                            NSLayoutRelationGreaterThanOrEqual) {
                        constraint.constant = 8;
                    } else if (constraint.firstAttribute ==
                                   NSLayoutAttributeBottom &&
                               constraint.relation ==
                                   NSLayoutRelationLessThanOrEqual) {
                        constraint.constant = -8;
                    }
                }
            }
            for (NSLayoutConstraint *constraint in
                 cell.actionButton.constraints) {
                if (constraint.firstItem != cell.actionButton) {
                    continue;
                }
                if (constraint.firstAttribute ==
                    NSLayoutAttributeWidth) {
                    constraint.constant = 56;
                } else if (constraint.firstAttribute ==
                           NSLayoutAttributeHeight) {
                    constraint.constant = 24;
                }
            }
            cell.actionButton.layer.cornerRadius = 12;
            cell.actionButton.titleLabel.font =
                LCScaledFont(12, UIFontWeightSemibold);
            // Pill size is fixed (56x24): long localized /
            // AX titles shrink to fit instead of truncating;
            // the full action stays in the accessibility label.
            cell.actionButton.titleLabel.adjustsFontSizeToFitWidth = YES;
            cell.actionButton.titleLabel.minimumScaleFactor = 0.7;
            cell.actionButton.titleLabel.numberOfLines = 1;
        }
        __weak typeof(self) weakSelf = self;
        cell.actionHandler = ^{
            LCUpdaterDownloadsViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            [controller installArchivedIPA:archived];
        };
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"clear"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"clear"];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    LCUpdaterStyleSettingsCell(cell);
    LCUpdaterSetCellIconTile(cell, @"trash", LCUpdaterDangerColor());
    cell.textLabel.text = LCLocalized(@"Clear All Downloads");
    cell.textLabel.textColor = _clearingAll
        ? LCUpdaterSecondaryTextColor() : LCUpdaterDangerColor();
    cell.selectionStyle = _clearingAll
        ? UITableViewCellSelectionStyleNone
        : UITableViewCellSelectionStyleDefault;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    return cell;
}
- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    // Swipe to delete an archived IPA (the in-progress rows have their
    // own Cancel button; the Clear All row is not deletable).
    return indexPath.section == [self archivesSection] && _archives.count > 0;
}
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete || indexPath.section != [self archivesSection] || indexPath.row >= (NSInteger)_archives.count) {
        return;
    }
    LCUpdaterArchivedIPA *archived = _archives[indexPath.row];
    [self deleteArchivedIPA:archived];
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != [self archivesSection] || indexPath.row >= (NSInteger)_archives.count) {
        return nil;
    }
    LCUpdaterArchivedIPA *archived = _archives[indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
        title:LCLocalized(@"Delete")
        handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
            [weakSelf deleteArchivedIPA:archived];
            completionHandler(YES);
        }];
    UIContextualAction *share = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
        title:LCLocalized(@"Share")
        handler:^(__unused UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
            [weakSelf shareArchivedIPA:archived sourceView:sourceView];
            completionHandler(YES);
        }];
    // Icon + title like every other swipe action in the
    // app: title-only actions render as oversized blocks
    // against these tall archive rows; the standard
    // stacked icon/title keeps each action ~74pt wide.
    deleteAction.image = [UIImage systemImageNamed:@"trash"];
    share.image = [UIImage systemImageNamed:@"square.and.arrow.up"];
    share.backgroundColor = LCUpdaterAccentColor();
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration configurationWithActions:@[deleteAction, share]];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point {
    if (indexPath.section != [self archivesSection] || indexPath.row >= (NSInteger)_archives.count) {
        return nil;
    }
    LCUpdaterArchivedIPA *archived = _archives[indexPath.row];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggestedActions) {
            UIAction *share = [UIAction actionWithTitle:LCLocalized(@"Share")
                image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                identifier:nil
                handler:^(__unused UIAction *action) {
                    // Delay past the context-menu dismissal:
                    // presenting into it ghosted one frame
                    // (Hui 2026-12-28).
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                                 (int64_t)(0.35 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
                        [weakSelf shareArchivedIPA:archived sourceView:cell ?: tableView];
                    });
                }];
            UIAction *deleteAction = [UIAction actionWithTitle:LCLocalized(@"Delete")
                image:[UIImage systemImageNamed:@"trash"]
                identifier:nil
                handler:^(__unused UIAction *action) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                                 (int64_t)(0.35 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        [weakSelf deleteArchivedIPA:archived];
                    });
                }];
            deleteAction.attributes = UIMenuElementAttributesDestructive;
            return [UIMenu menuWithTitle:@"" children:@[share, deleteAction]];
        }];
}
- (void)shareArchivedIPA:(LCUpdaterArchivedIPA *)archived sourceView:(UIView *)sourceView {
    if (!archived.filePath.length ||
        ![[NSFileManager defaultManager] fileExistsAtPath:archived.filePath]) {
        return;
    }
    NSURL *fileURL = [NSURL fileURLWithPath:archived.filePath];
    UIActivityViewController *activity =
        [[UIActivityViewController alloc] initWithActivityItems:@[fileURL]
                                          applicationActivities:nil];
    activity.popoverPresentationController.sourceView = sourceView ?: self.view;
    activity.popoverPresentationController.sourceRect =
        (sourceView ?: self.view).bounds;
    LCUpdaterPresentFromHost(self, activity);
}
- (void)clearDeletingPath:(NSString *)path {
    if (path.length) {
        [_deletingPaths removeObject:path];
    }
}
- (void)deleteArchivedIPA:(LCUpdaterArchivedIPA *)archived {
    if (!archived.filePath.length || [_deletingPaths containsObject:archived.filePath]) {
        return;
    }
    [_deletingPaths addObject:archived.filePath];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterAppDownloadManager sharedManager] deleteArchivedIPA:archived completion:^(NSError *error) {
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [controller clearDeletingPath:archived.filePath];
        [controller reloadFromManager];
        if (error) {
            [controller presentArchiveDeleteError:error forArchived:archived];
        } else {
            LCUpdaterShowToastOnController(controller,
                LCLocalized(@"Deleted"), LCUpdaterToastStyleSuccess);
        }
    }];
}
- (void)presentArchiveDeleteError:(NSError *)error forArchived:(LCUpdaterArchivedIPA *)archived {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Unable to Delete IPA")
                                                                   message:LCUpdaterLocalizedErrorMessage(error)
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    BOOL retryable = [error.domain isEqualToString:LCUpdaterAppDownloadsDeleteErrorDomain] &&
        (error.code == LCUpdaterAppDownloadsDeleteErrorBusy || error.code == LCUpdaterAppDownloadsDeleteErrorFailed);
    if (retryable && archived) {
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Retry") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [weakSelf deleteArchivedIPA:archived];
        }]];
    }
    LCUpdaterPresentAlertFromController(self, alert);
}
- (void)multiThreadDownloadToggled:(UISwitch *)toggle {
    LCUpdaterSetMultiThreadDownloadEnabled(toggle.on);
    LCUpdaterShowToastOnController(self, LCLocalized(@"Saved"),
                                   LCUpdaterToastStyleSuccess);
}
- (void)pickArchiveKeepCount {
    NSUInteger current = LCUpdaterAppArchiveKeepCount();
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    for (NSUInteger value = 0; value <= 3; value++) {
        [labels addObject:value == 0
            ? LCLocalized(@"None")
            : (value == 1 ? LCLocalized(@"1 IPA")
                          : LCLocalizedFormat(@"%lu IPAs",
                                              (unsigned long)value))];
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPushChoiceSelected(self, LCLocalized(@"Keep IPAs"),
        labels, (NSInteger)MIN(current, 3), ^(NSInteger index) {
            void (^apply)(void) = ^{
                [[NSUserDefaults standardUserDefaults]
                    setObject:@(index)
                       forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
                [[LCUpdaterAppDownloadManager sharedManager]
                    pruneArchivesNow];
                [weakSelf.tableView reloadData];
            };
            if (index >= (NSInteger)current) {
                apply();
                return;
            }
            // Lowering prunes stored archives immediately:
            // confirm the deletion, do not spring it.
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Keep Fewer IPAs?")
                                 message:LCLocalized(@"Archived IPAs above the new limit will be deleted now.")
                          preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Cancel")
                          style:UIAlertActionStyleCancel
                        handler:nil]];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Delete")
                          style:UIAlertActionStyleDestructive
                        handler:^(__unused UIAlertAction *a) {
                            apply();
                        }]];
            if (weakSelf) {
                LCUpdaterPresentFromHost(weakSelf, alert);
            }
        });
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == [self settingsSection]) {
        if (indexPath.row == 1) { [self pickArchiveKeepCount]; }
        return;
    }
    if (indexPath.section == [self clearSection]) {
        [self confirmClearAll];
    }
}
- (void)installArchivedIPA:(LCUpdaterArchivedIPA *)archived {
    NSString *installedVersion = nil;
    NSString *installedBuild = nil;
    UIImage *installedIcon = nil;
    LCUpdaterSnapshot *snapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    NSString *effectiveBundle =
        LCUpdaterEffectiveArchiveBundleIdentifier(
            archived.actualBundleIdentifier,
            archived.bundleIdentifier);
    if (effectiveBundle.length) {
        for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
            if ([app.bundleIdentifier
                    caseInsensitiveCompare:effectiveBundle] ==
                NSOrderedSame) {
                installedVersion = app.version;
                installedBuild = app.buildVersion;
                installedIcon = app.icon;
                break;
            }
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterInstallArchivedIPA(self, archived, installedVersion,
                                installedBuild, installedIcon, ^{
        [weakSelf reloadFromManager];
    });
}
- (void)confirmClearAll {
    if (_clearingAll || self.presentedViewController) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Clear All Downloads?")
                                                                   message:LCLocalized(@"Deletes all downloaded IPAs, including pre-update backups. Files an install in progress still needs are kept, with an explanation.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Clear") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller || controller->_clearingAll) {
            return;
        }
        controller->_clearingAll = YES;
        [controller.tableView reloadData];
        [[LCUpdaterAppDownloadManager sharedManager] clearAllArchivesWithCompletion:^(NSUInteger deletedCount, NSArray<NSString *> *skippedMessages) {
            LCUpdaterDownloadsViewController *strongController = weakSelf;
            if (!strongController) {
                return;
            }
            strongController->_clearingAll = NO;
            [strongController reloadFromManager];
            if (skippedMessages.count == 0) {
                LCUpdaterShowToastOnController(strongController,
                    LCLocalized(@"Cleared"),
                    LCUpdaterToastStyleSuccess);
            }
            if (skippedMessages.count > 0) {
                NSString *details = LCUpdaterTruncatedNameList(skippedMessages);
                NSString *message = deletedCount > 0
                    ? LCLocalizedFormat(@"Files deleted: %lu. Not deleted:\n%@", (unsigned long)deletedCount, details)
                    : LCLocalizedFormat(@"Not deleted:\n%@", details);
                NSString *title = deletedCount > 0
                    ? LCLocalized(@"Some Files Were Not Deleted")
                    : LCLocalized(@"Unable to Delete IPA");
                UIAlertController *partial = [UIAlertController alertControllerWithTitle:title
                                                                                 message:message
                                                                          preferredStyle:UIAlertControllerStyleAlert];
                [partial addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                LCUpdaterPresentAlertFromController(strongController, partial);
            }
        }];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
@end
