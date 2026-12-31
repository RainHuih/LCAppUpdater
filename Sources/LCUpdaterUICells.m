// LCAppUpdater — app/source row cells, recommended sources,
// empty-state and browse grid cells (split from
// LCUpdaterUI.m, structural batch 7; pure move).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - App row cell


@implementation LCUpdaterAppCell {
    NSLayoutConstraint *_iconWidth;
    NSLayoutConstraint *_iconHeight;
    BOOL _installedListStyle;
    BOOL _installedListStyleApplied;
    BOOL _lockedPrototypeDensity;
    NSString *_actionPillTitle;
    LCPillStyle _actionPillStyle;
    BOOL _actionPillStyleApplied;
    BOOL _actionSymbolOverridden;
    /// Last meta inputs + built string: compare the cheap
    /// signature before building the attributed string,
    /// and keep both across reuse so a reload of the same
    /// row neither rebuilds nor rewrites the label.
    NSString *_metaSignature;
    NSAttributedString *_metaAttributed;
    BOOL _metaSignatureValid;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryNone;
        self.backgroundColor = LCUpdaterPaperColor();
        _iconView = LCMakeAppIconView();
        _iconView.layer.cornerRadius = 12; // 44pt icon, v3
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(kLCDensityLargeName, UIFontWeightSemibold);
        _titleLabel.textColor = LCUpdaterInkColor();
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = NO;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _versionLabel.textColor = LCUpdaterSecondaryTextColor();
        _versionLabel.numberOfLines = 1;
        _versionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _versionLabel.adjustsFontForContentSizeCategory = NO;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _subtitleLabel.textColor = LCUpdaterSecondaryTextColor();
        _subtitleLabel.numberOfLines = 1;
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleLabel.adjustsFontForContentSizeCategory = NO;
        _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _sourceLabel = [[UILabel alloc] init];
        _sourceLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _sourceLabel.textColor = LCUpdaterSecondaryTextColor();
        _sourceLabel.numberOfLines = 1;
        _sourceLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _sourceLabel.adjustsFontForContentSizeCategory = NO;
        _sourceLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCUpdaterMakeRoundActionButton();
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        // VoiceOver: the button is a separate element from the row itself.
        // Row tap opens version history; button tap installs/updates.
        _actionButton.accessibilityHint = LCLocalized(@"Downloads first, then confirms before handing off to LiveContainer");
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _metaLabel.textColor = LCUpdaterSecondaryTextColor();
        _metaLabel.numberOfLines = 1;
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.adjustsFontForContentSizeCategory = NO;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _metaLabel.hidden = YES;
        _betaBadgeLabel = [[UILabel alloc] init];
        _betaBadgeLabel.text = @"Beta";
        _betaBadgeLabel.font = LCScaledFont(11, UIFontWeightSemibold);
        _betaBadgeLabel.textColor = LCUpdaterTileOrangeColor();
        _betaBadgeLabel.backgroundColor =
            [LCUpdaterTileOrangeColor() colorWithAlphaComponent:0.14];
        _betaBadgeLabel.textAlignment = NSTextAlignmentCenter;
        _betaBadgeLabel.layer.cornerRadius = 8;
        _betaBadgeLabel.layer.cornerCurve = kCACornerCurveContinuous;
        _betaBadgeLabel.clipsToBounds = YES;
        _betaBadgeLabel.hidden = YES;
        _betaBadgeLabel.adjustsFontForContentSizeCategory = NO;
        _betaBadgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_betaBadgeLabel setContentHuggingPriority:UILayoutPriorityRequired
                                           forAxis:UILayoutConstraintAxisHorizontal];
        [_betaBadgeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                         forAxis:UILayoutConstraintAxisHorizontal];
        [_betaBadgeLabel.widthAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
        // Floor, not fixed: the font scales with Dynamic
        // Type, so a fixed 16 height clipped the glyphs at
        // AX sizes (route-D m7). Intrinsic height wins
        // past the floor; width already grows the same way.
        [_betaBadgeLabel.heightAnchor constraintGreaterThanOrEqualToConstant:16].active = YES;
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                     forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *titleRow = [[UIStackView alloc]
            initWithArrangedSubviews:@[_titleLabel, _betaBadgeLabel]];
        titleRow.axis = UILayoutConstraintAxisHorizontal;
        titleRow.alignment = UIStackViewAlignmentCenter;
        titleRow.spacing = 8.0;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[titleRow, _versionLabel, _subtitleLabel, _sourceLabel, _metaLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.alignment = UIStackViewAlignmentLeading;
        text.spacing = 4.0;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:_iconView];
        [self.contentView addSubview:text];
        [self.contentView addSubview:_actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            _iconWidth = [_iconView.widthAnchor constraintEqualToConstant:kLCDensityLargeIcon],
            _iconHeight = [_iconView.heightAnchor constraintEqualToConstant:kLCDensityLargeIcon],
            [_iconView.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:8],
            [_iconView.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [text.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:kIconTextGap],
            [text.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [text.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:8],
            [text.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_actionButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
        ]];
        _textTrailingToAction = [text.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-kTextButtonGap];
        _textTrailingToEdge = [text.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin];
        _textTrailingToAction.active = YES;
        // Separator aligned with the text column (16 + 44 + 12).
        self.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
    }
    return self;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    LCApplyIconBorder(self.iconView);
    // Dynamic Type / appearance: drop the pill-style cache
    // so the next configure restyles at the new metrics.
    // Same for the installed-list style: its title font is
    // category-scaled, and a visible cell reconfigured
    // without reuse must not keep the old category's font
    // behind the same-value gate.
    _actionPillStyleApplied = NO;
    _installedListStyleApplied = NO;
    // Beta badge: re-derive font + pill radius at the new
    // category (its height floor lets it grow past 16).
    if (!_lockedPrototypeDensity) {
        _betaBadgeLabel.font = LCScaledFont(11, UIFontWeightSemibold);
        _betaBadgeLabel.layer.cornerRadius =
            MAX(8, _betaBadgeLabel.font.lineHeight / 2);
    }
    // Meta fonts are category-scaled; a trait change
    // must not serve the old category's string.
    _metaSignatureValid = NO;
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)setMetaText:(NSString *)text {
    NSString *value = text.length ? text : nil;
    if (self.metaLabel.text != value &&
        ![self.metaLabel.text isEqualToString:value]) {
        self.metaLabel.text = value;
    }
    BOOL hidden = text.length == 0;
    if (self.metaLabel.hidden != hidden) {
        self.metaLabel.hidden = hidden;
    }
}
- (void)setBetaBadgeVisible:(BOOL)visible {
    if (self.betaBadgeLabel.hidden == visible) {
        self.betaBadgeLabel.hidden = !visible;
    }
}
- (void)setActionAccessibilityLabel:(NSString *)label {
    // e.g. "更新 WeChat 到 3.8.0" — distinct from the row, which opens history.
    self.actionButton.accessibilityLabel = label.length ? label : nil;
}
- (void)applyIcon:(UIImage *)icon {
    self.iconToken = nil;
    LCApplyIcon(self.iconView, icon);
}
- (void)applyIconURL:(NSURL *)iconURL {
    NSString *token = iconURL.absoluteString;
    // Reconfigure with same URL and a real icon showing:
    // keep it, no placeholder flash.
    if (token.length && [token isEqualToString:self.iconToken] &&
        self.iconView.image && !self.iconView.tintColor) {
        return;
    }
    self.iconToken = token;
    UIImage *cached = [[LCUpdaterIconLoader sharedLoader]
        cachedIconForURL:iconURL];
    if (cached) {
        LCApplyIcon(self.iconView, cached);
        return;
    }
    LCApplyIcon(self.iconView, nil);
    if (token.length == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
        LCUpdaterAppCell *cell = weakSelf;
        if (!cell || ![cell.iconToken isEqualToString:token]) {
            return;
        }
        LCApplyIcon(cell.iconView, image);
    }];
}
- (void)setActionTitle:(NSString *)title style:(LCPillStyle)style {
    // Restyling rewrites title/font/colors per dequeue;
    // most rows repeat the same pill (Install/Update).
    if (_actionPillStyleApplied &&
        !_actionSymbolOverridden &&
        _actionPillStyle == style &&
        [_actionPillTitle isEqualToString:title]) {
        return;
    }
    _actionSymbolOverridden = NO;
    NSString *previousTitle = _actionPillTitle;
    _actionPillStyleApplied = YES;
    _actionPillStyle = style;
    _actionPillTitle = [title copy];
    LCUpdaterStyleRoundActionButton(self.actionButton,
                                    title, style);
    if (!self.actionButton.accessibilityLabel.length ||
        [self.actionButton.accessibilityLabel
            isEqualToString:previousTitle]) {
        self.actionButton.accessibilityLabel = title;
    }
}
- (void)applyActionSymbol:(NSString *)symbol
                    style:(LCPillStyle)style {
    _actionSymbolOverridden = YES;
    LCUpdaterStyleRoundActionButtonWithSymbol(
        self.actionButton, symbol, style);
}
static NSAttributedString *LCUpdaterAppCellMetaAttributedImpl(
    NSString *from, NSString *to, BOOL emphasizeNew,
    NSString *secondary, NSString *source, BOOL locked) {
    NSMutableAttributedString *meta =
        [[NSMutableAttributedString alloc] init];
    NSAttributedString *versionText = locked
        ? LCVersionTransitionTextLocked(from, to, emphasizeNew)
        : LCVersionTransitionText(from, to, emphasizeNew);
    if ((from.length + to.length) > 0 && versionText.length) {
        [meta appendAttributedString:versionText];
    }
    NSDictionary<NSAttributedStringKey, id> *segmentAttributes = nil;
    NSString *segments[2] = {secondary, source};
    for (NSUInteger i = 0; i < 2; i++) {
        NSString *part = segments[i];
        if (!part.length) { continue; }
        if (!segmentAttributes) {
            segmentAttributes = @{
                NSFontAttributeName: locked
                    ? [UIFont systemFontOfSize:12
                                        weight:UIFontWeightRegular]
                    : LCScaledFont(12, UIFontWeightRegular),
                NSForegroundColorAttributeName:
                    LCUpdaterSecondaryTextColor()
            };
        }
        NSString *joined = meta.length
            ? [NSString stringWithFormat:@" · %@", part] : part;
        [meta appendAttributedString:[[NSAttributedString alloc]
            initWithString:joined
                attributes:segmentAttributes]];
    }
    if (versionText.length) {
        [meta addAttribute:NSFontAttributeName
                     value:locked
                         ? [UIFont monospacedDigitSystemFontOfSize:12
                                                            weight:UIFontWeightMedium]
                         : LCScaledMono(12, UIFontWeightMedium)
                     range:NSMakeRange(0, versionText.length)];
    }
    return meta.length ? meta : nil;
}
NSAttributedString *LCUpdaterAppCellMetaAttributed(
    NSString *from, NSString *to, BOOL emphasizeNew,
    NSString *secondary, NSString *source) {
    return LCUpdaterAppCellMetaAttributedImpl(
        from, to, emphasizeNew, secondary, source, NO);
}
NSAttributedString *LCUpdaterAppCellMetaAttributedLocked(
    NSString *from, NSString *to, BOOL emphasizeNew,
    NSString *secondary, NSString *source) {
    return LCUpdaterAppCellMetaAttributedImpl(
        from, to, emphasizeNew, secondary, source, YES);
}
- (void)configureTitle:(NSString *)title
           versionFrom:(NSString *)from
             versionTo:(NSString *)to
         emphasizeNew:(BOOL)emphasizeNew
            secondary:(NSString *)secondary
               source:(NSString *)source
          actionTitle:(NSString *)actionTitle
          actionStyle:(LCPillStyle)style {
    // Compare inputs first (length-prefixed so field
    // boundaries cannot alias); only build the attributed
    // string on a miss. The old form built it every
    // dequeue and compared afterwards.
    NSString *signature = [NSString stringWithFormat:
        @"%lu:%@%lu:%@%d%lu:%@%lu:%@",
        (unsigned long)from.length, from ?: @"",
        (unsigned long)to.length, to ?: @"",
        emphasizeNew ? 1 : 0,
        (unsigned long)secondary.length, secondary ?: @"",
        (unsigned long)source.length, source ?: @""];
    if (!_metaSignatureValid ||
        ![signature isEqualToString:_metaSignature]) {
        _metaSignature = signature;
        _metaSignatureValid = YES;
        _metaAttributed = _lockedPrototypeDensity
            ? LCUpdaterAppCellMetaAttributedLocked(
                  from, to, emphasizeNew, secondary, source)
            : LCUpdaterAppCellMetaAttributed(
                  from, to, emphasizeNew, secondary, source);
    }
    [self configureTitle:title
        metaAttributed:_metaAttributed
           actionTitle:actionTitle
           actionStyle:style];
}
- (void)configureTitle:(NSString *)title
      metaAttributed:(NSAttributedString *)meta
          actionTitle:(NSString *)actionTitle
          actionStyle:(LCPillStyle)style {
    // Same-value gates: a visible cell reconfigured with
    // identical content (reloadData on refresh) must not
    // rewrite label text — each write invalidates text
    // layout in the stack. Comparisons are over short
    // row strings, cheaper than the layout they skip.
    if (self.titleLabel.text != title &&
        ![self.titleLabel.text isEqualToString:title]) {
        self.titleLabel.text = title;
    }
    [self setBetaBadgeVisible:NO];
    if (self.versionLabel.attributedText != meta &&
        ![self.versionLabel.attributedText
            isEqualToAttributedString:meta]) {
        self.versionLabel.attributedText = meta;
    }
    if (meta != _metaAttributed) {
        // A caller-built string replaces the signature
        // cache, so a later versionFrom configure cannot
        // resurrect the previous row's meta.
        _metaSignatureValid = NO;
        _metaAttributed = meta;
    }
    // Hidden toggles inside a stack view invalidate
    // layout; gate same-value writes on the scroll path.
    BOOL versionHidden = meta.length == 0;
    if (self.versionLabel.hidden != versionHidden) {
        self.versionLabel.hidden = versionHidden;
    }
    if (self.subtitleLabel.text) {
        self.subtitleLabel.text = nil;
    }
    if (!self.subtitleLabel.hidden) {
        self.subtitleLabel.hidden = YES;
    }
    if (self.sourceLabel.text) {
        self.sourceLabel.text = nil;
    }
    if (!self.sourceLabel.hidden) {
        self.sourceLabel.hidden = YES;
    }
    BOOL hasAction = actionTitle.length > 0;
    if (hasAction) {
        [self setActionTitle:actionTitle style:style];
    }
    CGFloat actionAlpha = hasAction ? 1.0 : 0.0;
    if (self.actionButton.alpha != actionAlpha) {
        self.actionButton.alpha = actionAlpha;
    }
    if (self.actionButton.enabled != hasAction) {
        self.actionButton.enabled = hasAction;
    }
    if (self.actionButton.hidden == hasAction) {
        self.actionButton.hidden = !hasAction;
    }
    // Deactivate the outgoing trailing constraint before
    // activating the incoming one: both active at once is
    // an unsatisfiable pair Auto Layout logs/breaks.
    if (hasAction) {
        if (_textTrailingToEdge.active) {
            _textTrailingToEdge.active = NO;
        }
        if (!_textTrailingToAction.active) {
            _textTrailingToAction.active = YES;
        }
    } else {
        if (_textTrailingToAction.active) {
            _textTrailingToAction.active = NO;
        }
        if (!_textTrailingToEdge.active) {
            _textTrailingToEdge.active = YES;
        }
    }
    [self setMetaText:nil];
    // Round icon button: keep the verb as its name unless
    // a caller set a richer label afterwards.
    if (!hasAction && self.actionButton.accessibilityLabel) {
        self.actionButton.accessibilityLabel = nil;
    }
    NSString *actionHint = hasAction
        ? LCLocalized(@"Downloads first, then confirms before handing off to LiveContainer") : nil;
    if (self.actionButton.accessibilityHint != actionHint &&
        ![self.actionButton.accessibilityHint
            isEqualToString:actionHint]) {
        self.actionButton.accessibilityHint = actionHint;
    }
    if (self.actionButton.accessibilityElementsHidden == hasAction) {
        self.actionButton.accessibilityElementsHidden = !hasAction;
    }
}
/// Updates page only: prototype point sizes, cap 1.0.
/// Geometry already fixed (icon 44, round button 36);
/// this locks every font the row can show.
- (void)applyLockedPrototypeDensity {
    if (_lockedPrototypeDensity) { return; }
    _lockedPrototypeDensity = YES;
    _titleLabel.font = [UIFont systemFontOfSize:16
                                         weight:UIFontWeightSemibold];
    _versionLabel.font = [UIFont systemFontOfSize:12
                                           weight:UIFontWeightRegular];
    _subtitleLabel.font = _versionLabel.font;
    _sourceLabel.font = _versionLabel.font;
    _metaLabel.font = _versionLabel.font;
    _betaBadgeLabel.font = [UIFont systemFontOfSize:11
                                             weight:UIFontWeightSemibold];
    _betaBadgeLabel.layer.cornerRadius = 8;
    _metaSignatureValid = NO;
}
- (void)applyInstalledListStyle:(BOOL)installed {
    // prepareForReuse calls this on every dequeue; skip
    // the constant/font/separator writes when already in
    // the requested style (scroll path).
    if (_installedListStyle == installed &&
        _installedListStyleApplied) {
        return;
    }
    _installedListStyle = installed;
    _installedListStyleApplied = YES;
    // v3 main-page density: icon 44 r12, name 16/650
    // in both list styles.
    CGFloat icon = 44;
    _iconWidth.constant = icon;
    _iconHeight.constant = icon;
    _iconView.layer.cornerRadius = 12;
    if (!_lockedPrototypeDensity) {
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    }
    // Separator aligned with text column (16 + icon + 12).
    self.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.iconToken = nil;
    self.iconView.image = nil;
    self.iconView.tintColor = nil;
    self.actionButton.hidden = YES;
    self.actionButton.alpha = 1.0;
    self.actionButton.enabled = NO;
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.accessibilityLabel = nil;
    self.actionButton.accessibilityHint = nil;
    self.actionButton.accessibilityElementsHidden = YES;
    self.accessibilityLabel = nil;
    self.accessibilityHint = nil;
    [self setBetaBadgeVisible:NO];
    // Label texts + meta signature deliberately kept:
    // nil-ing them made every reload miss the same-value
    // gates in configure (rewrite + text relayout per
    // row). The cell is off-screen until configure runs,
    // and every configure path rewrites or clears each
    // field (subtitle/source/meta cleared there).
    self.accessoryType = UITableViewCellAccessoryNone;
    // No style reset here: resetting to NO on every dequeue
    // defeated applyInstalledListStyle's same-value gate for
    // Installed/Downloads rows (YES -> NO -> YES rewrote
    // constants/fonts/separator per cell). Reuse pools are
    // per-table and every configure path now applies its
    // style explicitly (Browse/Sources NO via the VM/pending
    // configure, Installed/Downloads YES), so the gate holds.
}
@end

#pragma mark - Source row cell




/// Deterministic letter-tile color from the source name, so
/// a source keeps its color across launches/reuse.
static UIColor *LCSourceLetterTileColor(NSString *name) {
    static NSArray<UIColor *> *palette;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        palette = @[
            LCUpdaterAccentColor(), LCUpdaterAccentColor(),
            LCUpdaterTilePurpleColor(), LCUpdaterTilePinkColor(),
            LCUpdaterDangerColor(), LCUpdaterTileOrangeColor(),
            LCUpdaterSuccessTextColor(), LCUpdaterTileCyanColor(),
        ];
    });
    NSUInteger hash = 5381;
    for (NSUInteger i = 0; i < name.length; i++) {
        hash = hash * 33 + [name characterAtIndex:i];
    }
    return palette[hash % palette.count];
}
@implementation LCUpdaterSourceCell {
    UIImageView *_iconView;
    UILabel *_letterLabel;
    NSString *_iconToken;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        self.backgroundColor = LCUpdaterPaperColor();
        // Icon tile like Browse List rows (44pt, radius 10):
        // dot + two lines alone read as empty (Hui
        // 2026-12-25, twice). Letter label sits under the
        // image view: shown while loading / no icon / load failed.
        _iconView = LCMakeAppIconView();
        _iconView.layer.cornerRadius = 12; // 44pt tile, v3
        _letterLabel = [[UILabel alloc] init];
        _letterLabel.font = LCScaledFont(20, UIFontWeightSemibold);
        _letterLabel.textColor = [UIColor whiteColor];
        _letterLabel.textAlignment = NSTextAlignmentCenter;
        _letterLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _statusDot = [[UIView alloc] init];
        _statusDot.translatesAutoresizingMaskIntoConstraints = NO;
        _statusDot.layer.cornerRadius = 5.0;
        // Ring in the row background color so the dot reads
        // as a badge on the tile corner, not part of the icon.
        _statusDot.layer.borderWidth = 1.5;
        _statusDot.layer.borderColor =
            LCUpdaterSurfaceColor().CGColor;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = LCUpdaterInkColor();
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        // No type badge: the section header already says JSON
        // vs GitHub, and the pill ate subtitle width.
        _badgeLabel = [[UILabel alloc] init];
        _badgeLabel.hidden = YES;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _detailLabel.textColor = LCUpdaterSecondaryTextColor();
        _detailLabel.numberOfLines = 1;
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        // Separator aligned with the text column, as Browse.
        self.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
        UIStackView *text = [[UIStackView alloc]
            initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.alignment = UIStackViewAlignmentLeading;
        text.spacing = 4.0;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:_iconView];
        [self.contentView addSubview:_letterLabel];
        [self.contentView addSubview:text];
        [self.contentView addSubview:_statusDot];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:kLCDensityLargeIcon],
            [_iconView.heightAnchor constraintEqualToConstant:kLCDensityLargeIcon],
            // Browse List row: 44 tile + 8/8 padding = 60.
            [_iconView.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:8],
            [_iconView.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [_letterLabel.centerXAnchor constraintEqualToAnchor:_iconView.centerXAnchor],
            [_letterLabel.centerYAnchor constraintEqualToAnchor:_iconView.centerYAnchor],
            // Health dot on the tile's bottom-right corner.
            [_statusDot.trailingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:2],
            [_statusDot.bottomAnchor constraintEqualToAnchor:_iconView.bottomAnchor constant:2],
            [_statusDot.widthAnchor constraintEqualToConstant:10],
            [_statusDot.heightAnchor constraintEqualToConstant:10],
            [text.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:kIconTextGap],
            [text.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [text.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:8],
            [text.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [text.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-4],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:60]
        ]];
    }
    return self;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    LCApplyIconBorder(_iconView);
    _statusDot.layer.borderColor =
        LCUpdaterSurfaceColor().CGColor;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    _iconToken = nil;
    // Texts/icon kept for same-value gates on reload;
    // configure rewrites title/detail and the icon path
    // (letter tile or image) before display.
    self.accessibilityLabel = nil;
}
- (void)showLetterTileForName:(NSString *)name {
    NSString *initial = @"?";
    if (name.length) {
        NSRange first = [name rangeOfComposedCharacterSequenceAtIndex:0];
        initial = [[name substringWithRange:first] uppercaseString];
    }
    if (![_letterLabel.text isEqualToString:initial]) {
        _letterLabel.text = initial;
    }
    if (_letterLabel.hidden) {
        _letterLabel.hidden = NO;
    }
    if (_iconView.image) {
        _iconView.image = nil;
    }
    if (_iconView.tintColor) {
        _iconView.tintColor = nil;
    }
    UIColor *tile = LCSourceLetterTileColor(name ?: @"");
    if (![_iconView.backgroundColor isEqual:tile]) {
        _iconView.backgroundColor = tile;
    }
    LCApplyIconBorder(_iconView);
}
- (void)applySourceIconURL:(NSURL *)iconURL name:(NSString *)name {
    NSString *token = iconURL.absoluteString;
    // Same source reconfigured with its icon already up:
    // keep it, no letter-tile flash.
    if (token.length && [token isEqualToString:_iconToken] &&
        _iconView.image && _letterLabel.hidden) {
        return;
    }
    _iconToken = token;
    UIImage *cached = [[LCUpdaterIconLoader sharedLoader]
        cachedIconForURL:iconURL];
    if (cached) {
        _letterLabel.hidden = YES;
        LCApplyIcon(_iconView, cached);
        return;
    }
    [self showLetterTileForName:name];
    if (token.length == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL
        completion:^(UIImage *image) {
        LCUpdaterSourceCell *cell = weakSelf;
        if (!cell || ![cell->_iconToken isEqualToString:token] || !image) {
            return; // stale reuse, or failure keeps letter tile
        }
        cell->_letterLabel.hidden = YES;
        LCApplyIcon(cell->_iconView, image);
    }];
}
- (void)setGitHubBadge:(BOOL)github {
    (void)github; // badge removed; section header carries the type
}
- (void)setHealth:(LCUpdaterSourceHealth)health {
    UIColor *color = LCUpdaterSuccessTextColor();
    if (health == LCUpdaterSourceHealthCached) {
        color = LCUpdaterTileOrangeColor();
    } else if (health == LCUpdaterSourceHealthFailed) {
        color = LCUpdaterDangerColor();
    }
    if (![self.statusDot.backgroundColor isEqual:color]) {
        self.statusDot.backgroundColor = color;
    }
}
@end

#pragma mark - Recommended sources

/// Built-in recommended JSON sources (LCUpdaterRecommendedSources):
/// header + Add All, one row per source (name, URL, Add/Added pill).
/// Tapping a row or its pill adds that source; already-configured
/// sources show Added and are inert. Dedupe uses LCUpdaterExistingJSONSourceKeys /
/// LCUpdaterJSONSourceIsConfigured (canonical identity), so host-case / trailing-slash / default-port
/// variants of a recommended URL also count as added. Adding goes
/// through the usual source-change refresh; a host that also shows
/// manual entry (the Add Source sheet) gets onSourcesChanged so its
/// preview dedupe stays current.

@implementation LCUpdaterRecommendedSourcesView {
    NSArray<NSDictionary<NSString *, NSString *> *> *_sources;
    NSMutableArray<UIButton *> *_addButtons;
    UIButton *_addAllButton;
    UILabel *_errorLabel;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _sources = LCUpdaterRecommendedSources();
        _addButtons = [NSMutableArray array];

        UILabel *header = [[UILabel alloc] init];
        header.text = LCLocalized(@"Recommended Sources");
        header.font = LCScaledFont(14, UIFontWeightSemibold);
        header.textColor = LCUpdaterInkColor();
        header.adjustsFontForContentSizeCategory = YES;
        header.accessibilityTraits = UIAccessibilityTraitHeader;
        [header setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];
        _addAllButton = LCMakePillButton(LCLocalized(@"Add All"),
                                         LCPillStylePrimary);
        [_addAllButton addTarget:self action:@selector(addAllSources)
                forControlEvents:UIControlEventTouchUpInside];
        UIStackView *headerRow = [[UIStackView alloc]
            initWithArrangedSubviews:@[header, _addAllButton]];
        headerRow.axis = UILayoutConstraintAxisHorizontal;
        headerRow.alignment = UIStackViewAlignmentCenter;
        headerRow.spacing = 8;

        // Partial-failure report (Add / Add All): which
        // entries failed and why, instead of silently
        // counting only the successes.
        _errorLabel = [[UILabel alloc] init];
        _errorLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _errorLabel.textColor = LCUpdaterDangerColor();
        _errorLabel.numberOfLines = 0;
        _errorLabel.adjustsFontForContentSizeCategory = YES;
        _errorLabel.hidden = YES;
        NSMutableArray<UIView *> *rows = [NSMutableArray arrayWithObjects:headerRow, _errorLabel, nil];
        for (NSUInteger i = 0; i < _sources.count; i++) {
            NSDictionary<NSString *, NSString *> *source = _sources[i];
            UILabel *name = [[UILabel alloc] init];
            name.text = source[LCUpdaterRecommendedSourceNameKey];
            name.font = LCScaledFont(14, UIFontWeightSemibold);
            name.textColor = LCUpdaterInkColor();
            name.adjustsFontForContentSizeCategory = YES;
            name.lineBreakMode = NSLineBreakByTruncatingTail;
            UILabel *url = [[UILabel alloc] init];
            url.text = source[LCUpdaterRecommendedSourceURLKey];
            url.font = LCScaledFont(11, UIFontWeightRegular);
            url.textColor = LCUpdaterSecondaryTextColor();
            url.adjustsFontForContentSizeCategory = YES;
            url.lineBreakMode = NSLineBreakByTruncatingMiddle;
            for (UILabel *label in @[name, url]) {
                // The pill carries the row for VoiceOver (label +
                // URL value); the visible labels would only repeat it.
                label.accessibilityElementsHidden = YES;
                [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                       forAxis:UILayoutConstraintAxisHorizontal];
            }
            UIStackView *labels = [[UIStackView alloc]
                initWithArrangedSubviews:@[name, url]];
            labels.axis = UILayoutConstraintAxisVertical;
            labels.spacing = 1;
            UIButton *addButton = LCMakePillButton(LCLocalized(@"Add"),
                                                   LCPillStyleSecondary);
            addButton.tag = (NSInteger)i;
            [addButton addTarget:self action:@selector(addSourceFromButton:)
                forControlEvents:UIControlEventTouchUpInside];
            [_addButtons addObject:addButton];
            UIStackView *row = [[UIStackView alloc]
                initWithArrangedSubviews:@[labels, addButton]];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.alignment = UIStackViewAlignmentCenter;
            row.spacing = 8;
            row.layoutMargins = UIEdgeInsetsMake(6, 12, 6, 12);
            row.layoutMarginsRelativeArrangement = YES;
            row.backgroundColor = LCUpdaterNeutralFillColor();
            row.layer.cornerRadius = 16;
            row.layer.cornerCurve = kCACornerCurveContinuous;
            row.tag = (NSInteger)i;
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
                initWithTarget:self action:@selector(addSourceFromRow:)];
            tap.delegate = self;
            [row addGestureRecognizer:tap];
            [rows addObject:row];
        }

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(refreshState)
                name:LCUpdaterSourcesDidChangeNotification object:nil];
        [self refreshState];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
/// Canonical dedupe keys of the configured JSON sources.
- (NSSet<NSString *> *)existingSourceKeys {
    NSMutableArray<NSString *> *strings = [NSMutableArray array];
    for (NSURL *url in [[LCUpdaterService sharedService] jsonSourceURLs]) {
        if (url.absoluteString.length) {
            [strings addObject:url.absoluteString];
        }
    }
    return LCUpdaterExistingJSONSourceKeys(strings);
}
- (BOOL)sourceIsAdded:(NSDictionary<NSString *, NSString *> *)source
        existingKeys:(NSSet<NSString *> *)existingKeys {
    return LCUpdaterJSONSourceIsConfigured(
        source[LCUpdaterRecommendedSourceURLKey], existingKeys);
}
- (void)refreshState {
    NSSet<NSString *> *existingKeys = [self existingSourceKeys];
    BOOL allAdded = _sources.count > 0;
    for (NSUInteger i = 0; i < _sources.count; i++) {
        NSDictionary<NSString *, NSString *> *source = _sources[i];
        NSString *name = source[LCUpdaterRecommendedSourceNameKey];
        BOOL added = [self sourceIsAdded:source existingKeys:existingKeys];
        allAdded = allAdded && added;
        UIButton *button = _addButtons[i];
        LCStylePillButton(button,
            added ? LCLocalized(@"Added") : LCLocalized(@"Add"),
            added ? LCPillStyleNeutral : LCPillStyleSecondary);
        button.enabled = !added;
        button.accessibilityLabel = added
            ? LCLocalizedFormat(@"%@, %@", name, LCLocalized(@"Added"))
            : LCLocalizedFormat(@"Add %@", name);
        button.accessibilityValue =
            source[LCUpdaterRecommendedSourceURLKey];
        button.accessibilityHint = added ? nil
            : LCLocalized(@"Adds this source");
        button.accessibilityTraits = UIAccessibilityTraitButton |
            (added ? UIAccessibilityTraitNotEnabled : 0);
    }
    LCStylePillButton(_addAllButton,
        allAdded ? LCLocalized(@"Added") : LCLocalized(@"Add All"),
        allAdded ? LCPillStyleNeutral : LCPillStylePrimary);
    _addAllButton.enabled = !allAdded;
    _addAllButton.accessibilityLabel = allAdded
        ? LCLocalizedFormat(@"%@, %@",
              LCLocalized(@"Recommended Sources"), LCLocalized(@"Added"))
        : LCLocalized(@"Add all recommended sources");
    _addAllButton.accessibilityTraits = UIAccessibilityTraitButton |
        (allAdded ? UIAccessibilityTraitNotEnabled : 0);
}
/// Adds every not-yet-configured source in `indexes`; returns how
/// many were actually added and collects one failure line per
/// rejected entry. Already-added entries are skipped, so
/// a double tap (row gesture + pill) can never duplicate a source.
- (NSUInteger)addSourcesAtIndexes:(NSArray<NSNumber *> *)indexes
                         failures:(NSMutableArray<NSString *> *)failures {
    NSUInteger added = 0;
    for (NSNumber *index in indexes) {
        NSDictionary<NSString *, NSString *> *source =
            _sources[index.unsignedIntegerValue];
        if ([self sourceIsAdded:source
                   existingKeys:[self existingSourceKeys]]) {
            continue;
        }
        NSError *error = [[LCUpdaterService sharedService]
            addJSONSourceURLString:source[LCUpdaterRecommendedSourceURLKey]];
        if (!error) {
            added++;
        } else {
            [failures addObject:[NSString stringWithFormat:@"%@: %@",
                source[LCUpdaterRecommendedSourceNameKey] ?:
                    source[LCUpdaterRecommendedSourceURLKey] ?: @"",
                LCUpdaterLocalizedErrorMessage(error) ?: @""]];
        }
    }
    return added;
}
- (void)finishAdding:(NSUInteger)added
            failures:(NSArray<NSString *> *)failures {
    // Retain across the refresh: it reloads the hosting table, which
    // can release this view (empty-state cell) mid-handler.
    LCUpdaterRecommendedSourcesView *strongSelf = self;
    [strongSelf refreshState];
    if (failures.count) {
        strongSelf->_errorLabel.text = LCLocalizedFormat(
            @"Added %lu, failed %lu:\n%@",
            (unsigned long)added, (unsigned long)failures.count,
            [failures componentsJoinedByString:@"\n"]);
        strongSelf->_errorLabel.hidden = NO;
    } else {
        strongSelf->_errorLabel.hidden = YES;
    }
    if (added == 0) {
        LCUpdaterNotifyHaptic(NO);
        return;
    }
    LCUpdaterNotifyHaptic(failures.count == 0);
    if (failures.count == 0) {
        LCUpdaterShowToastGlobal(LCLocalized(@"Source added"),
                                 LCUpdaterToastStyleSuccess);
    }
    LCUpdaterRefreshAfterSourceChange();
    if (strongSelf.onSourcesChanged) {
        strongSelf.onSourcesChanged();
    }
}
- (void)addSourceAtIndex:(NSUInteger)index {
    if (index >= _sources.count) {
        return;
    }
    // Tapping an Added row is inert, not an error.
    if ([self sourceIsAdded:_sources[index]
               existingKeys:[self existingSourceKeys]]) {
        [self refreshState];
        return;
    }
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    [self finishAdding:[self addSourcesAtIndexes:@[@(index)]
                                        failures:failures]
              failures:failures];
}
- (void)addSourceFromButton:(UIButton *)button {
    [self addSourceAtIndex:(NSUInteger)button.tag];
}
- (void)addSourceFromRow:(UITapGestureRecognizer *)tap {
    [self addSourceAtIndex:(NSUInteger)tap.view.tag];
}
- (void)addAllSources {
    NSMutableArray<NSNumber *> *indexes = [NSMutableArray array];
    for (NSUInteger i = 0; i < _sources.count; i++) {
        [indexes addObject:@(i)];
    }
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    [self finishAdding:[self addSourcesAtIndexes:indexes
                                        failures:failures]
              failures:failures];
}
/// Row taps add the source; touches on the pill itself go to the
/// pill only, so one tap never fires both paths.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch {
    for (UIView *view = touch.view; view && view != gestureRecognizer.view;
         view = view.superview) {
        if ([view isKindOfClass:[UIButton class]]) {
            return NO;
        }
    }
    return YES;
}
@end

#pragma mark - Empty state cell


#pragma mark - Updates hero card

@implementation LCUpdaterHeroCell {
    UIView *_card;
    CAGradientLayer *_gradient;
    NSString *_iconToken;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style
                reuseIdentifier:reuseIdentifier];
    if (!self) { return nil; }
    self.backgroundColor = [UIColor clearColor];
    self.contentView.backgroundColor = [UIColor clearColor];
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
    _card = [[UIView alloc] init];
    _card.translatesAutoresizingMaskIntoConstraints = NO;
    _card.layer.cornerRadius = 24;
    _card.layer.masksToBounds = YES;
    // Purple base under the gradient: first frame (cached
    // snapshot paint) showed white hero text on paper for
    // ~2.5s until a later reload laid the gradient out
    // (Hui cold-start video 2026-12-31). The card must
    // read purple from frame one; gradient refines it.
    _card.backgroundColor = LCUpdaterAccentSolidColor();
    _gradient = [CAGradientLayer layer];
    _gradient.actions = @{@"bounds": [NSNull null],
                          @"position": [NSNull null],
                          @"contents": [NSNull null]};
    _gradient.colors = @[
        (id)LCUpdaterAccentSolidColor().CGColor,
        (id)LCUpdaterTilePurpleColor().CGColor,
        (id)LCUpdaterHeroGradientEndColor().CGColor];
    _gradient.locations = @[@0, @0.55, @1];
    _gradient.startPoint = CGPointMake(0, 0);
    _gradient.endPoint = CGPointMake(1, 1);
    [_card.layer insertSublayer:_gradient atIndex:0];
    [self.contentView addSubview:_card];
    _iconView = LCMakeAppIconView();
    _iconView.layer.cornerRadius = 12;
    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold]; // locked prototype density (Updates only)
    _titleLabel.textColor = [UIColor whiteColor];
    _titleLabel.numberOfLines = 1;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.adjustsFontForContentSizeCategory = NO;
    _metaLabel = [[UILabel alloc] init];
    _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _metaLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    _metaLabel.textColor =
        [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    _metaLabel.numberOfLines = 1;
    _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _metaLabel.adjustsFontForContentSizeCategory = NO;
    _updateButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _updateButton.translatesAutoresizingMaskIntoConstraints = NO;
    // Configuration owns insets/background/font: the legacy
    // contentEdgeInsets is deprecated (iOS 15) and ignored
    // once a configuration is set.
    UIButtonConfiguration *updateConfig =
        [UIButtonConfiguration plainButtonConfiguration];
    updateConfig.background.backgroundColor =
        [UIColor whiteColor];
    updateConfig.background.cornerRadius = 18;
    updateConfig.baseForegroundColor =
        LCUpdaterAccentSolidColor();
    // Hero Update/Install: arrow.down + title
    // (icon unity, Hui 2026-12-31).
    updateConfig.image = [UIImage
        systemImageNamed:@"arrow.down"
        withConfiguration:[UIImageSymbolConfiguration
            configurationWithPointSize:14
                                weight:UIImageSymbolWeightBold]];
    updateConfig.imagePadding = 6;
    updateConfig.contentInsets =
        NSDirectionalEdgeInsetsMake(0, 20, 0, 20);
    updateConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *
        (NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated =
                [attributes mutableCopy];
            updated[NSFontAttributeName] =
                [UIFont systemFontOfSize:14 weight:UIFontWeightBold];
            return updated;
        };
    _updateButton.configuration = updateConfig;
    _updateButton.titleLabel.adjustsFontForContentSizeCategory = NO;
    [_updateButton addTarget:self
                      action:@selector(updateTapped)
            forControlEvents:UIControlEventTouchUpInside];
    _notesButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _notesButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *notesConfig =
        [UIButtonConfiguration plainButtonConfiguration];
    notesConfig.background.backgroundColor =
        [UIColor clearColor];
    notesConfig.background.cornerRadius = 18;
    notesConfig.background.strokeWidth = 1.5;
    notesConfig.background.strokeColor =
        [[UIColor whiteColor] colorWithAlphaComponent:0.6];
    notesConfig.baseForegroundColor = [UIColor whiteColor];
    notesConfig.contentInsets =
        NSDirectionalEdgeInsetsMake(0, 16, 0, 16);
    notesConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *
        (NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated =
                [attributes mutableCopy];
            updated[NSFontAttributeName] =
                [UIFont systemFontOfSize:14
                                  weight:UIFontWeightSemibold];
            return updated;
        };
    _notesButton.configuration = notesConfig;
    _notesButton.titleLabel.adjustsFontForContentSizeCategory = NO;
    [_notesButton addTarget:self
                     action:@selector(notesTapped)
           forControlEvents:UIControlEventTouchUpInside];
    // Hero anatomy (prototype screen0): no icon, name/meta
    // left-aligned on the card 16 line, Update/What's New
    // capsules h36 below. iconView stays off-card;
    // applyIcon: remains a harmless no-op visually.
    for (UIView *view in @[_titleLabel, _metaLabel,
                           _updateButton, _notesButton]) {
        [_card addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [_card.leadingAnchor
            constraintEqualToAnchor:self.contentView.leadingAnchor
                           constant:16],
        [_card.trailingAnchor
            constraintEqualToAnchor:self.contentView.trailingAnchor
                           constant:-16],
        // Search field bottom -> card top = 16 total:
        // row pad 6 + content inset gap 2 + this 8
        // (hero section header height is 0).
        [_card.topAnchor
            constraintEqualToAnchor:self.contentView.topAnchor
                           constant:8],
        [_card.bottomAnchor
            constraintEqualToAnchor:self.contentView.bottomAnchor
                           constant:0],
        [_titleLabel.leadingAnchor
            constraintEqualToAnchor:_card.leadingAnchor
                           constant:16],
        [_titleLabel.trailingAnchor
            constraintEqualToAnchor:_card.trailingAnchor
                           constant:-16],
        [_titleLabel.topAnchor
            constraintEqualToAnchor:_card.topAnchor constant:16],
        [_metaLabel.leadingAnchor
            constraintEqualToAnchor:_titleLabel.leadingAnchor],
        [_metaLabel.trailingAnchor
            constraintEqualToAnchor:_titleLabel.trailingAnchor],
        [_metaLabel.topAnchor
            constraintEqualToAnchor:_titleLabel.bottomAnchor
                           constant:4],
        [_updateButton.leadingAnchor
            constraintEqualToAnchor:_card.leadingAnchor
                           constant:16],
        [_updateButton.topAnchor
            constraintEqualToAnchor:_metaLabel.bottomAnchor
                           constant:16],
        [_updateButton.heightAnchor constraintEqualToConstant:36],
        [_updateButton.bottomAnchor
            constraintEqualToAnchor:_card.bottomAnchor
                           constant:-16],
        [_notesButton.leadingAnchor
            constraintEqualToAnchor:_updateButton.trailingAnchor
                           constant:8],
        [_notesButton.centerYAnchor
            constraintEqualToAnchor:_updateButton.centerYAnchor],
        [_notesButton.heightAnchor constraintEqualToConstant:36],
        [_notesButton.trailingAnchor
            constraintLessThanOrEqualToAnchor:_card.trailingAnchor
                                     constant:-16],
    ]];
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    _gradient.frame = _card.bounds;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    _iconToken = nil;
    self.updateHandler = nil;
    self.notesHandler = nil;
}
- (void)updateTapped {
    if (self.updateHandler) { self.updateHandler(); }
}
- (void)notesTapped {
    if (self.notesHandler) { self.notesHandler(); }
}
- (void)applyIcon:(UIImage *)icon {
    _iconToken = nil;
    LCApplyIcon(self.iconView, icon);
}
- (void)applyIconURL:(NSURL *)iconURL {
    NSString *token = iconURL.absoluteString;
    _iconToken = token;
    UIImage *cached = [[LCUpdaterIconLoader sharedLoader]
        cachedIconForURL:iconURL];
    LCApplyIcon(self.iconView, cached);
    if (cached || !token.length) { return; }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader]
        loadIconURL:iconURL completion:^(UIImage *image) {
            LCUpdaterHeroCell *cell = weakSelf;
            if (cell && [cell->_iconToken isEqualToString:token]) {
                LCApplyIcon(cell.iconView, image);
            }
        }];
}
@end

@implementation LCUpdaterEmptyCell {
    UIStackView *_stack;
    LCUpdaterRecommendedSourcesView *_recommendedSourcesView;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = LCUpdaterPaperColor();
        _iconView = [[UIImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.tintColor = LCUpdaterSecondaryTextColor();
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = LCUpdaterInkColor();
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.numberOfLines = 0;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _detailLabel.textColor = LCUpdaterSecondaryTextColor();
        _detailLabel.textAlignment = NSTextAlignmentCenter;
        _detailLabel.numberOfLines = 0;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakeCTAButton(LCLocalized(@"Add Source"));
        _actionButton.hidden = YES;
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _secondaryActionButton = LCMakeSizedPill(LCLocalized(@"Import Sources"),
                                                 LCPillStyleNeutral, 168.0, 36.0, 18.0);
        _secondaryActionButton.hidden = YES;
        [_secondaryActionButton addTarget:self action:@selector(handleSecondaryAction) forControlEvents:UIControlEventTouchUpInside];
        _stack = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, _titleLabel, _detailLabel, _actionButton, _secondaryActionButton]];
        _stack.axis = UILayoutConstraintAxisVertical;
        _stack.alignment = UIStackViewAlignmentCenter;
        _stack.spacing = 12;
        _stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_stack];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.widthAnchor constraintEqualToConstant:40],
            [_iconView.heightAnchor constraintEqualToConstant:40],
            [_stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:24],
            [_stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-24],
            [_stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:24],
            [_stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-24]
        ]];
    }
    return self;
}
- (void)applyLockedPrototypeDensity {
    _titleLabel.font = [UIFont systemFontOfSize:16
                                         weight:UIFontWeightSemibold];
    _titleLabel.adjustsFontForContentSizeCategory = NO;
    _detailLabel.font = [UIFont systemFontOfSize:12
                                          weight:UIFontWeightRegular];
    _detailLabel.adjustsFontForContentSizeCategory = NO;
}
- (void)handleAction {
    if (self.actionHandler) {
        self.actionHandler();
    }
}
- (void)handleSecondaryAction {
    if (self.secondaryActionHandler) {
        self.secondaryActionHandler();
    }
}
- (void)setSecondaryActionTitle:(NSString *)title
                        handler:(void (^)(void))handler {
    self.secondaryActionHandler = handler;
    self.secondaryActionButton.hidden = title.length == 0;
    self.secondaryActionButton.accessibilityLabel = title;
    if (title.length) {
        LCStylePillButton(self.secondaryActionButton, title, LCPillStyleNeutral);
        self.secondaryActionButton.layer.cornerRadius = 18.0;
    }
}
- (void)configureSymbol:(NSString *)symbol title:(NSString *)title detail:(NSString *)detail actionTitle:(NSString *)actionTitle {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:40 weight:UIImageSymbolWeightRegular];
    self.iconView.image = symbol.length ? [UIImage systemImageNamed:symbol withConfiguration:config] : nil;
    self.iconView.tintColor = LCUpdaterSecondaryTextColor();
    self.titleLabel.text = title;
    self.detailLabel.text = detail;
    // Empty detail must not hold stack spacing open.
    self.detailLabel.hidden = detail.length == 0;
    self.actionButton.hidden = actionTitle.length == 0;
    if (actionTitle.length) {
        LCStylePillButton(self.actionButton, actionTitle, LCPillStylePrimary);
        self.actionButton.layer.cornerRadius = 18.0;
    }
    // Secondary action is opt-in per configuration; never leak the
    // previous row's button/handler into a reused cell.
    [self setSecondaryActionTitle:nil handler:nil];
    [self setRecommendedSourcesVisible:NO onSourcesChanged:nil];
}
- (void)setRecommendedSourcesVisible:(BOOL)visible
                    onSourcesChanged:(void (^)(void))handler {
    if (visible && !_recommendedSourcesView) {
        _recommendedSourcesView =
            [[LCUpdaterRecommendedSourcesView alloc] init];
        [_stack addArrangedSubview:_recommendedSourcesView];
        [_recommendedSourcesView.widthAnchor
            constraintEqualToAnchor:_stack.widthAnchor].active = YES;
    }
    _recommendedSourcesView.hidden = !visible;
    _recommendedSourcesView.onSourcesChanged = visible ? handler : nil;
    // Extra air above the list only while it is shown; the plain
    // empty states keep their settled 12pt stack spacing.
    // Both call sites show the secondary action above the list, so
    // this is exactly the gap above the list.
    [_stack setCustomSpacing:visible ? 16 : 12
                   afterView:_secondaryActionButton];
    if (visible) {
        [_recommendedSourcesView refreshState];
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.secondaryActionHandler = nil;
    self.secondaryActionButton.hidden = YES;
    [self setRecommendedSourcesVisible:NO onSourcesChanged:nil];
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.alpha = 1.0;
}
@end

#pragma mark - Browse grid cells (1.5.20)

/// Explicit Details region. Both touch and accessibility activation call the
/// same idempotent handler; the surrounding collection cell stays a container.
@interface LCUpdaterDetailsControl : UIControl
@property (nonatomic, copy, nullable) void (^detailsHandler)(void);
- (void)installContentView:(UIView *)content;
- (void)setDetailsAccessibilityLabel:(nullable NSString *)label;
@end

@implementation LCUpdaterDetailsControl {
    UIView *_installedContent;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityHint = LCLocalized(@"Shows version history and app details");
        [self addTarget:self action:@selector(handlePrimary) forControlEvents:UIControlEventTouchUpInside];
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintGreaterThanOrEqualToConstant:44.0],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:44.0]
        ]];
    }
    return self;
}
- (void)installContentView:(UIView *)content {
    [_installedContent removeFromSuperview];
    _installedContent = content;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    // The content covers the whole control; without this it swallows
    // every touch and TouchUpInside never fires (grid tap dead,
    // only the Install pill worked).
    content.userInteractionEnabled = NO;
    content.accessibilityElementsHidden = YES;
    [self addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:self.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:self.bottomAnchor]
    ]];
}
- (void)setDetailsAccessibilityLabel:(NSString *)label {
    self.accessibilityLabel = label.length ? label : nil;
}
- (void)handlePrimary {
    void (^handler)(void) = self.detailsHandler;
    if (handler) {
        handler();
    }
}
- (BOOL)accessibilityActivate {
    if (!self.detailsHandler) {
        return NO;
    }
    LCUpdaterLightHaptic();
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}
- (void)prepareForReuse {
    self.detailsHandler = nil;
    self.accessibilityLabel = nil;
    self.accessibilityHint = LCLocalized(@"Shows version history and app details");
    self.highlighted = NO;
}
@end

/// Subtle card grid: fixed 44pt icon, one-line name, one short
/// meta line (5 columns, Hui 2026-12-25). Height is
/// width-independent so rows align.
CGFloat LCUpdaterGridCellHeight(CGFloat cellWidth) {
    (void)cellWidth;
    CGFloat height = 52 + 4;
    height += ceil(LCScaledFont(12, UIFontWeightSemibold).lineHeight);
    height += 4 + ceil(LCScaledFont(12, UIFontWeightRegular).lineHeight);
    return height;
}
CGFloat LCUpdaterGridCellHeightLocked(CGFloat cellWidth) {
    (void)cellWidth;
    CGFloat height = 52 + 4;
    height += ceil([UIFont systemFontOfSize:12
                                     weight:UIFontWeightSemibold]
                       .lineHeight);
    height += 4 + ceil([UIFont systemFontOfSize:12
                                          weight:UIFontWeightRegular]
                           .lineHeight);
    return height;
}

@implementation LCUpdaterBrowseGridCell {
    UIImageView *_iconView;
    UIView *_updateDot;
    UILabel *_nameLabel;
    UILabel *_metaLabel;
    LCUpdaterDetailsControl *_detailsControl;
    void (^_detailsHandler)(void);
    /// Current-badge attributed meta cache: compare the
    /// plain meta first instead of building + comparing
    /// attributed strings per dequeue.
    NSString *_badgeMetaText;
    NSAttributedString *_badgeMetaAttributed;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        self.layer.cornerRadius = 0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        _iconView = LCMakeAppIconView();
        _updateDot = [[UIView alloc] init];
        _updateDot.backgroundColor = LCUpdaterAccentColor();
        _updateDot.layer.cornerRadius = 5;
        _updateDot.layer.borderWidth = 1.5;
        _updateDot.layer.borderColor =
            LCUpdaterSurfaceColor().CGColor;
        _updateDot.hidden = YES;
        _updateDot.translatesAutoresizingMaskIntoConstraints = NO;
        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = [UIFont systemFontOfSize:12
                                            weight:UIFontWeightSemibold];
        _nameLabel.textColor = LCUpdaterInkColor();
        _nameLabel.textAlignment = NSTextAlignmentCenter;
        _nameLabel.numberOfLines = 1;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _nameLabel.adjustsFontForContentSizeCategory = NO;
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = [UIFont systemFontOfSize:12
                                            weight:UIFontWeightRegular];
        _metaLabel.textColor = LCUpdaterSecondaryTextColor();
        _metaLabel.textAlignment = NSTextAlignmentCenter;
        _metaLabel.numberOfLines = 1;
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.adjustsFontForContentSizeCategory = NO;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        UIStackView *text = [[UIStackView alloc]
            initWithArrangedSubviews:@[_nameLabel, _metaLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 4;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *content = [[UIView alloc] init];
        content.backgroundColor = [UIColor clearColor];
        _iconView.layer.cornerRadius = 16;
        [content addSubview:_iconView];
        [content addSubview:_updateDot];
        [content addSubview:text];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.topAnchor constraintEqualToAnchor:content.topAnchor constant:0],
            [_iconView.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:52],
            [_iconView.heightAnchor constraintEqualToConstant:52],
            [_updateDot.widthAnchor constraintEqualToConstant:10],
            [_updateDot.heightAnchor constraintEqualToConstant:10],
            [_updateDot.topAnchor constraintEqualToAnchor:_iconView.topAnchor constant:-2],
            [_updateDot.trailingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:2],
            [text.topAnchor constraintEqualToAnchor:_iconView.bottomAnchor constant:4],
            [text.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:4],
            [text.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-4],
            [text.bottomAnchor constraintLessThanOrEqualToAnchor:content.bottomAnchor constant:0]
        ]];
        _detailsControl = [[LCUpdaterDetailsControl alloc] initWithFrame:CGRectZero];
        [_detailsControl installContentView:content];
        [self.contentView addSubview:_detailsControl];
        [NSLayoutConstraint activateConstraints:@[
            [_detailsControl.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_detailsControl.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_detailsControl.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_detailsControl.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor]
        ]];
        self.isAccessibilityElement = NO;
        self.accessibilityElements = @[_detailsControl];
    }
    return self;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    LCApplyIconBorder(_iconView);
    _updateDot.layer.borderColor =
        LCUpdaterSurfaceColor().CGColor;
}
- (void)configureName:(NSString *)name
                 meta:(NSString *)meta
            metaColor:(UIColor *)metaColor
          updateBadge:(BOOL)updateBadge
         currentBadge:(BOOL)currentBadge
              iconURL:(NSURL *)iconURL
                 icon:(UIImage *)icon {
    if (_nameLabel.text != name &&
        ![_nameLabel.text isEqualToString:name]) {
        _nameLabel.text = name;
    }
    if (currentBadge && meta.length) {
        if (![meta isEqualToString:_badgeMetaText]) {
            _badgeMetaText = [meta copy];
            NSMutableAttributedString *text =
                [[NSMutableAttributedString alloc] initWithString:
                    [NSString stringWithFormat:@"\u25CF %@", meta]];
            [text addAttribute:NSForegroundColorAttributeName
                         value:LCUpdaterSuccessTextColor()
                         range:NSMakeRange(0, 1)];
            [text addAttribute:NSForegroundColorAttributeName
                         value:LCUpdaterSecondaryTextColor()
                         range:NSMakeRange(1, text.length - 1)];
            _badgeMetaAttributed = text;
        }
        if (_metaLabel.attributedText != _badgeMetaAttributed) {
            _metaLabel.attributedText = _badgeMetaAttributed;
        }
    } else {
        NSString *metaText = meta.length ? meta : nil;
        // UILabel synthesizes attributedText from plain
        // text, so compare strings: a previous current-
        // badge string ("\u25CF ...") never equals the
        // plain meta and is replaced; identical plain
        // meta skips the rewrite.
        NSString *shown = _metaLabel.attributedText.string;
        if ((shown || metaText) &&
            ![shown isEqualToString:metaText]) {
            _metaLabel.text = metaText;
        }
        // Only resolve the default color when no explicit
        // meta color was supplied.
        UIColor *color = metaColor
            ?: LCUpdaterSecondaryTextColor();
        if (![_metaLabel.textColor isEqual:color]) {
            _metaLabel.textColor = color;
        }
    }
    BOOL metaHidden = meta.length == 0;
    if (_metaLabel.hidden != metaHidden) {
        _metaLabel.hidden = metaHidden;
    }
    // Add Source tail tile cleared the details hint.
    if (!_detailsControl.accessibilityHint.length) {
        _detailsControl.accessibilityHint =
            LCLocalized(@"Shows version history and app details");
    }
    if (_updateDot.hidden == updateBadge) {
        _updateDot.hidden = !updateBadge;
    }
    if (icon) {
        self.iconToken = nil;
        LCApplyIcon(_iconView, icon);
        return;
    }
    NSString *token = iconURL.absoluteString;
    if (token.length && [token isEqualToString:self.iconToken] &&
        _iconView.image && !_iconView.tintColor) {
        return;
    }
    self.iconToken = token;
    UIImage *cached = [[LCUpdaterIconLoader sharedLoader]
        cachedIconForURL:iconURL];
    if (cached) {
        LCApplyIcon(_iconView, cached);
        return;
    }
    LCApplyIcon(_iconView, nil);
    if (token.length == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
        LCUpdaterBrowseGridCell *cell = weakSelf;
        if (!cell || ![cell.iconToken isEqualToString:token]) {
            return;
        }
        LCApplyIcon(cell->_iconView, image);
    }];
}
- (void)setDetailsAccessibilityLabel:(NSString *)label {
    [_detailsControl setDetailsAccessibilityLabel:label];
}
/// Discover grid tail tile (prototype grid4 last cell):
/// accent-fill 52 tile with accent plus, name + meta.
/// Reuse back to an app cell goes through configureName,
/// whose LCApplyIcon resets fill/tint/content mode.
- (void)configureAddSourceTileName:(NSString *)name
                              meta:(NSString *)meta {
    self.iconToken = nil;
    _nameLabel.text = name;
    _metaLabel.attributedText = nil;
    _metaLabel.text = meta.length ? meta : nil;
    _metaLabel.hidden = meta.length == 0;
    _metaLabel.textColor = LCUpdaterSecondaryTextColor();
    _badgeMetaText = nil;
    _badgeMetaAttributed = nil;
    _updateDot.hidden = YES;
    _iconView.backgroundColor = LCUpdaterAccentFillColor();
    _iconView.tintColor = LCUpdaterAccentColor();
    _iconView.contentMode = UIViewContentModeCenter;
    _iconView.image = [UIImage systemImageNamed:@"plus"
        withConfiguration:[UIImageSymbolConfiguration
            configurationWithPointSize:20
                                weight:UIImageSymbolWeightSemibold]];
    _detailsControl.accessibilityHint = nil;
    [self setDetailsAccessibilityLabel:name];
}
- (void (^)(void))detailsHandler {
    return _detailsHandler;
}
- (void)setDetailsHandler:(void (^)(void))detailsHandler {
    _detailsHandler = [detailsHandler copy];
    _detailsControl.detailsHandler = _detailsHandler;
}
- (UIView *)detailsControl {
    return _detailsControl;
}
- (void)applyLockedPrototypeDensity {
    _nameLabel.font = [UIFont systemFontOfSize:12
                                        weight:UIFontWeightSemibold];
    _nameLabel.adjustsFontForContentSizeCategory = NO;
    _metaLabel.font = [UIFont systemFontOfSize:12
                                        weight:UIFontWeightRegular];
    _metaLabel.adjustsFontForContentSizeCategory = NO;
    _badgeMetaText = nil;
    _badgeMetaAttributed = nil;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.iconToken = nil;
    self.detailsHandler = nil;
    // Name/meta/icon kept for same-value gates; configure
    // rewrites each before display. Only state that must
    // not leak (handler, token, dot) resets here.
    if (!_updateDot.hidden) {
        _updateDot.hidden = YES;
    }
    [_detailsControl prepareForReuse];
}
@end
