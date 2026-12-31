// LCAppUpdater — onboarding, confirm-install card and the
// download-then-install flow (split from LCUpdaterUI.m,
// structural batch 4; pure move, behavior unchanged).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - First-use onboarding

NSString * const kOnboardingSeenKey = @"LCAppUpdaterOnboardingSeen";

/// Three steps (add source / link apps / update), skippable, shown
/// once on the first manager presentation. Existing users (bindings,
/// GitHub repos, search history, or a saved layout from a previous
/// version) are marked seen silently instead of being onboarded.

@implementation LCUpdaterOnboardingViewController {
    NSInteger _step;
    BOOL _finished;
    UIImageView *_iconView;
    UILabel *_titleLabel;
    UILabel *_bodyLabel;
    UIPageControl *_dots;
    UIButton *_nextButton;
    UIButton *_skipButton;
}

- (NSArray<NSDictionary *> *)steps {
    return @[
        @{@"symbol": @"tray.full.fill",
          @"title": LCLocalized(@"Add Source"),
          @"body": LCLocalized(@"In Sources, add a JSON source or GitHub repository, or pick a recommended source.")},
        @{@"symbol": @"link",
          @"title": LCLocalized(@"Link Your Apps"),
          @"body": LCLocalized(@"Apps that don't match automatically can be linked in Installed, or with Auto-Link.")},
        @{@"symbol": @"arrow.down",
          @"title": LCLocalized(@"Update in One Tap"),
          @"body": LCLocalized(@"Tap Update to download first, then confirm before installing.")},
    ];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.modalInPresentation = NO;

    _skipButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _skipButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_skipButton setTitle:LCLocalized(@"Skip") forState:UIControlStateNormal];
    _skipButton.titleLabel.font = LCScaledFont(16, UIFontWeightRegular);
    _skipButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [_skipButton addTarget:self action:@selector(skipTapped)
          forControlEvents:UIControlEventTouchUpInside];

    UIView *iconCircle = [[UIView alloc] init];
    iconCircle.translatesAutoresizingMaskIntoConstraints = NO;
    iconCircle.backgroundColor = [LCUpdaterAccentColor() colorWithAlphaComponent:0.12];
    iconCircle.layer.cornerRadius = 44;
    iconCircle.layer.cornerCurve = kCACornerCurveContinuous;
    _iconView = [[UIImageView alloc] init];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconView.tintColor = LCUpdaterAccentColor();
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    [iconCircle addSubview:_iconView];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.font = LCScaledFont(24, UIFontWeightBold);
    _titleLabel.adjustsFontForContentSizeCategory = YES;
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    _titleLabel.numberOfLines = 0;

    _bodyLabel = [[UILabel alloc] init];
    _bodyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _bodyLabel.font = LCScaledFont(16, UIFontWeightRegular);
    _bodyLabel.adjustsFontForContentSizeCategory = YES;
    _bodyLabel.textColor = LCUpdaterSecondaryTextColor();
    _bodyLabel.textAlignment = NSTextAlignmentCenter;
    _bodyLabel.numberOfLines = 0;

    _dots = [[UIPageControl alloc] init];
    _dots.translatesAutoresizingMaskIntoConstraints = NO;
    _dots.numberOfPages = (NSInteger)[self steps].count;
    _dots.currentPageIndicatorTintColor = LCUpdaterAccentColor();
    _dots.pageIndicatorTintColor = LCUpdaterSecondaryTextColor();
    _dots.userInteractionEnabled = NO;

    _nextButton = [LCUpdaterActionButton buttonWithType:UIButtonTypeCustom];
    _nextButton.translatesAutoresizingMaskIntoConstraints = NO;
    _nextButton.backgroundColor = LCUpdaterAccentFillColor();
    [_nextButton setTitleColor:LCUpdaterAccentColor() forState:UIControlStateNormal];
    _nextButton.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    _nextButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    _nextButton.layer.cornerRadius = 14;
    _nextButton.layer.cornerCurve = kCACornerCurveContinuous;
    [_nextButton addTarget:self action:@selector(nextTapped)
          forControlEvents:UIControlEventTouchUpInside];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:
        @[iconCircle, _titleLabel, _bodyLabel]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 16;

    [self.view addSubview:_skipButton];
    [self.view addSubview:stack];
    [self.view addSubview:_dots];
    [self.view addSubview:_nextButton];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *nextPreferredWidth = [_nextButton.widthAnchor
        constraintEqualToAnchor:safe.widthAnchor constant:-32];
    nextPreferredWidth.priority = UILayoutPriorityDefaultHigh;
    nextPreferredWidth.active = YES;
    [NSLayoutConstraint activateConstraints:@[
        [_skipButton.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [_skipButton.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [_skipButton.heightAnchor constraintGreaterThanOrEqualToConstant:44],
        [iconCircle.widthAnchor constraintEqualToConstant:88],
        [iconCircle.heightAnchor constraintEqualToConstant:88],
        [_iconView.centerXAnchor constraintEqualToAnchor:iconCircle.centerXAnchor],
        [_iconView.centerYAnchor constraintEqualToAnchor:iconCircle.centerYAnchor],
        [_iconView.widthAnchor constraintEqualToConstant:44],
        [_iconView.heightAnchor constraintEqualToConstant:44],
        [_bodyLabel.widthAnchor constraintLessThanOrEqualToConstant:320],
        [stack.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor constant:-40],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:32],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-32],
        [stack.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_dots.bottomAnchor constraintEqualToAnchor:_nextButton.topAnchor constant:-16],
        [_dots.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_nextButton.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_nextButton.widthAnchor constraintLessThanOrEqualToConstant:340],
        [_nextButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16],
        [_nextButton.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16],
        [_nextButton.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16],
        [_nextButton.heightAnchor constraintGreaterThanOrEqualToConstant:LCScaledValue(48)],
    ]];

    UISwipeGestureRecognizer *left = [[UISwipeGestureRecognizer alloc]
        initWithTarget:self action:@selector(nextTapped)];
    left.direction = UISwipeGestureRecognizerDirectionLeft;
    [self.view addGestureRecognizer:left];
    UISwipeGestureRecognizer *right = [[UISwipeGestureRecognizer alloc]
        initWithTarget:self action:@selector(backTapped)];
    right.direction = UISwipeGestureRecognizerDirectionRight;
    [self.view addGestureRecognizer:right];

    [self showStep:0 animated:NO];
}

- (void)showStep:(NSInteger)step animated:(BOOL)animated {
    _step = step;
    NSDictionary *info = [self steps][(NSUInteger)step];
    void (^apply)(void) = ^{
        self->_iconView.image = [UIImage systemImageNamed:info[@"symbol"]];
        self->_titleLabel.text = info[@"title"];
        self->_bodyLabel.text = info[@"body"];
        self->_dots.currentPage = step;
        BOOL last = step == (NSInteger)[self steps].count - 1;
        [self->_nextButton setTitle:LCLocalized(last ? @"Get Started" : @"Next")
                           forState:UIControlStateNormal];
        self->_skipButton.hidden = last;
        self.view.accessibilityLabel = LCLocalizedFormat(@"Step %lu of %lu",
            (unsigned long)(step + 1), (unsigned long)[self steps].count);
    };
    // Instant step change (UI plan: no crossfade in UI paths);
    // `animated` kept for call-site compatibility.
    (void)animated;
    apply();
}

- (void)finishWithGoToSources:(BOOL)goToSources {
    // Exactly once: a double tap on Get Started / Skip (or
    // tap + swipe together) used to dismiss twice and fire
    // onFinish twice.
    if (_finished) {
        return;
    }
    _finished = YES;
    _nextButton.enabled = NO;
    _skipButton.enabled = NO;
    void (^finish)(BOOL) = self.onFinish;
    self.onFinish = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (finish) { finish(goToSources); }
    }];
}
- (void)nextTapped {
    if (_finished) {
        return;
    }
    if (_step >= (NSInteger)[self steps].count - 1) {
        [self finishWithGoToSources:YES];
        return;
    }
    [self showStep:_step + 1 animated:YES];
}

- (void)backTapped {
    if (!_finished && _step > 0) {
        [self showStep:_step - 1 animated:YES];
    }
}

- (void)skipTapped {
    [self finishWithGoToSources:NO];
}
@end

NSAttributedString *LCUpdaterConfirmNotesText(NSString *rawNotes);

@implementation LCUpdaterConfirmInstallViewController {
    BOOL _resolved;
    UIStackView *_stack;
    UIStackView *_buttons;
    UITextView *_notesView;
    NSLayoutConstraint *_notesHeight;
    /// Fitting cache: viewDidLayoutSubviews runs per
    /// transition/keyboard frame; re-measuring notes text
    /// + the whole view each pass was main-thread churn.
    /// Key = width + Dynamic Type + notes identity/length
    /// + content lengths (all other rows are fixed once
    /// built; translated notes swap the attributed text).
    NSString *_fittingCacheKey;
    CGFloat _fittingCacheTotal;
    CGFloat _fittingCacheNotesHeight;
    BOOL _fittingCacheNotesScroll;
    BOOL _remeasuringFitting;
}
- (void)autoTranslateNotesIfNeeded {
    NSString *raw = self.notesRawText;
    NSString *language = LCUpdaterUsesEnglish()
        ? @"English" : @"Simplified Chinese";
    if (!LCUpdaterTranslationEnabled() || !raw.length ||
        !LCUpdaterTranslationAPIKeyRead() ||
        !LCUpdaterTextNeedsTranslation(raw, language)) {
        return;
    }
    // Translate the full raw notes: the translation layer caches by
    // text, so notes already auto-translated on the detail page hit
    // the cache instantly; the excerpt renderer caps display anyway.
    __weak typeof(self) weakSelf = self;
    LCUpdaterTranslateText(raw, language,
        ^(NSString *result, __unused NSString *error) {
        LCUpdaterConfirmInstallViewController *sheet = weakSelf;
        if (!sheet || !result.length || sheet->_resolved) {
            return; // failure keeps the original excerpt, silently
        }
        NSAttributedString *rendered = LCUpdaterConfirmNotesText(result);
        if (rendered.length) {
            sheet->_notesView.attributedText = rendered;
            [sheet.view setNeedsLayout];
        }
    });
}
- (UIView *)versionChip:(NSString *)text highlighted:(BOOL)highlighted {
    UIView *chip = [[UIView alloc] init];
    chip.translatesAutoresizingMaskIntoConstraints = NO;
    chip.backgroundColor = highlighted
        ? [LCUpdaterAccentColor() colorWithAlphaComponent:0.14]
        : LCUpdaterNeutralFillColor();
    chip.layer.cornerRadius = 14;
    chip.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = LCScaledMono(12, UIFontWeightSemibold);
    label.textColor = highlighted ? LCUpdaterAccentColor() : LCUpdaterSecondaryTextColor();
    label.numberOfLines = 1;
    label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.8;
    [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                           forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentHuggingPriority:UILayoutPriorityDefaultLow
                             forAxis:UILayoutConstraintAxisHorizontal];
    label.adjustsFontForContentSizeCategory = YES;
    label.text = text;
    [chip addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:chip.leadingAnchor constant:12],
        [label.trailingAnchor constraintEqualToAnchor:chip.trailingAnchor constant:-12],
        [label.topAnchor constraintEqualToAnchor:chip.topAnchor constant:6],
        [label.bottomAnchor constraintEqualToAnchor:chip.bottomAnchor constant:-6],
        [chip.heightAnchor constraintGreaterThanOrEqualToConstant:28]
    ]];
    chip.isAccessibilityElement = YES;
    chip.accessibilityLabel = text;
    return chip;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.presentationController.delegate = self;

    UIImageView *icon = LCMakeAppIconView();
    icon.layer.cornerRadius = 12;
    if (self.iconImage) {
        // Real icon (e.g. tweak symbol image) wins over placeholder.
        LCApplyIcon(icon, self.iconImage);
    } else if (self.placeholderSymbol.length) {
        icon.image = [UIImage systemImageNamed:self.placeholderSymbol
                             withConfiguration:[UIImageSymbolConfiguration
                                 configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]];
        icon.tintColor = LCUpdaterAccentColor();
        icon.contentMode = UIViewContentModeCenter;
        icon.backgroundColor = LCUpdaterNeutralFillColor();
        LCApplyIconBorder(icon);
    } else {
        LCApplyIcon(icon, nil);
        if (self.iconURL.absoluteString.length) {
            __weak UIImageView *weakIcon = icon;
            [[LCUpdaterIconLoader sharedLoader] loadIconURL:self.iconURL
                                                 completion:^(UIImage *image) {
                if (image) {
                    LCApplyIcon(weakIcon, image);
                }
            }];
        }
    }
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = LCUpdaterInkColor();
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = self.appName;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *subtitle = [[UILabel alloc] init];
    subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    subtitle.font = LCScaledFont(12, UIFontWeightRegular);
    subtitle.textColor = LCUpdaterSecondaryTextColor();
    subtitle.numberOfLines = 1;
    subtitle.lineBreakMode = NSLineBreakByTruncatingTail;
    subtitle.adjustsFontForContentSizeCategory = YES;
    subtitle.text = self.subtitle;
    subtitle.hidden = self.subtitle.length == 0;
    UIStackView *titleStack = [[UIStackView alloc] initWithArrangedSubviews:@[title, subtitle]];
    titleStack.axis = UILayoutConstraintAxisVertical;
    titleStack.spacing = 2;
    titleStack.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:icon];
    [header addSubview:titleStack];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:44],
        [icon.heightAnchor constraintEqualToConstant:44],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:header.topAnchor],
        [icon.bottomAnchor constraintLessThanOrEqualToAnchor:header.bottomAnchor],
        [titleStack.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [titleStack.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [titleStack.topAnchor constraintEqualToAnchor:header.topAnchor],
        [titleStack.bottomAnchor constraintEqualToAnchor:header.bottomAnchor],
        [header.heightAnchor constraintGreaterThanOrEqualToConstant:48]
    ]];

    NSMutableArray<UIView *> *rows = [NSMutableArray arrayWithObject:header];
    if (self.toVersion.length || self.fromVersion.length) {
        NSMutableArray<UIView *> *chipViews = [NSMutableArray array];
        if (self.fromVersion.length) {
            [chipViews addObject:[self versionChip:self.fromVersion highlighted:NO]];
            UIImageView *arrow = [[UIImageView alloc] initWithImage:
                [UIImage systemImageNamed:@"arrow.right"
                        withConfiguration:[UIImageSymbolConfiguration
                            configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]]];
            arrow.tintColor = LCUpdaterSecondaryTextColor();
            arrow.contentMode = UIViewContentModeScaleAspectFit;
            arrow.translatesAutoresizingMaskIntoConstraints = NO;
            [arrow.widthAnchor constraintEqualToConstant:16].active = YES;
            [chipViews addObject:arrow];
        }
        if (self.toVersion.length) {
            [chipViews addObject:[self versionChip:self.toVersion highlighted:YES]];
        }
        UIStackView *chips = [[UIStackView alloc] initWithArrangedSubviews:chipViews];
        chips.axis = UILayoutConstraintAxisHorizontal;
        chips.spacing = 8;
        chips.alignment = UIStackViewAlignmentCenter;
        chips.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *chipRow = [[UIView alloc] init];
        chipRow.translatesAutoresizingMaskIntoConstraints = NO;
        [chipRow addSubview:chips];
        NSMutableArray<NSLayoutConstraint *> *chipConstraints = [NSMutableArray arrayWithArray:@[
            [chips.leadingAnchor constraintEqualToAnchor:chipRow.leadingAnchor],
            [chips.topAnchor constraintEqualToAnchor:chipRow.topAnchor],
            [chips.bottomAnchor constraintEqualToAnchor:chipRow.bottomAnchor]
        ]];
        if (self.metaLine.length) {
            UILabel *meta = [[UILabel alloc] init];
            meta.translatesAutoresizingMaskIntoConstraints = NO;
            meta.font = LCScaledFont(12, UIFontWeightRegular);
            meta.textColor = LCUpdaterSecondaryTextColor();
            meta.numberOfLines = 1;
            meta.lineBreakMode = NSLineBreakByTruncatingTail;
            meta.adjustsFontForContentSizeCategory = YES;
            meta.text = self.metaLine;
            [meta setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                  forAxis:UILayoutConstraintAxisHorizontal];
            [meta setContentHuggingPriority:UILayoutPriorityRequired
                                    forAxis:UILayoutConstraintAxisHorizontal];
            [chipRow addSubview:meta];
            [chipConstraints addObjectsFromArray:@[
                [meta.leadingAnchor constraintGreaterThanOrEqualToAnchor:chips.trailingAnchor constant:12],
                [meta.trailingAnchor constraintEqualToAnchor:chipRow.trailingAnchor],
                [meta.centerYAnchor constraintEqualToAnchor:chipRow.centerYAnchor]
            ]];
        } else {
            [chipConstraints addObject:
                [chips.trailingAnchor constraintLessThanOrEqualToAnchor:chipRow.trailingAnchor]];
        }
        for (UIView *chipView in chipViews) {
            if (!self.metaLine.length) break;
            if ([chipView isKindOfClass:[UIImageView class]]) continue;
            [chipConstraints addObject:
                [chipView.widthAnchor constraintLessThanOrEqualToAnchor:chipRow.widthAnchor
                                                              multiplier:0.38]];
        }
        [chips setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                               forAxis:UILayoutConstraintAxisHorizontal];
        [NSLayoutConstraint activateConstraints:chipConstraints];
        [rows addObject:chipRow];
    } else if (self.metaLine.length) {
        UILabel *meta = [[UILabel alloc] init];
        meta.translatesAutoresizingMaskIntoConstraints = NO;
        meta.font = LCScaledFont(12, UIFontWeightRegular);
        meta.textColor = LCUpdaterSecondaryTextColor();
        meta.numberOfLines = 0;
        meta.adjustsFontForContentSizeCategory = YES;
        meta.text = self.metaLine;
        [rows addObject:meta];
    }
    if (self.ipaInfoLine.length) {
        UILabel *info = [[UILabel alloc] init];
        info.translatesAutoresizingMaskIntoConstraints = NO;
        info.font = LCScaledFont(12, UIFontWeightRegular);
        info.textColor = self.ipaInfoWarning ? LCUpdaterTileOrangeColor() : LCUpdaterSecondaryTextColor();
        info.numberOfLines = 0;
        info.adjustsFontForContentSizeCategory = YES;
        info.text = self.ipaInfoLine;
        [rows addObject:info];
    }
    if (self.backupStatus.length) {
        UIImageView *backupIcon = [[UIImageView alloc] initWithImage:
            [UIImage systemImageNamed:self.backupStatusWarning
                ? @"exclamationmark.triangle" : @"arrow.uturn.backward.circle"
                    withConfiguration:[UIImageSymbolConfiguration
                        configurationWithPointSize:13
                                            weight:UIImageSymbolWeightRegular]]];
        backupIcon.tintColor = self.backupStatusWarning
            ? LCUpdaterTileOrangeColor() : LCUpdaterSecondaryTextColor();
        backupIcon.contentMode = UIViewContentModeScaleAspectFit;
        backupIcon.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *backup = [[UILabel alloc] init];
        backup.translatesAutoresizingMaskIntoConstraints = NO;
        backup.font = LCScaledFont(12, UIFontWeightRegular);
        backup.textColor = self.backupStatusWarning
            ? LCUpdaterTileOrangeColor() : LCUpdaterSecondaryTextColor();
        backup.numberOfLines = 0;
        backup.adjustsFontForContentSizeCategory = YES;
        backup.text = self.backupStatus;
        UIStackView *backupRow = [[UIStackView alloc]
            initWithArrangedSubviews:@[backupIcon, backup]];
        backupRow.axis = UILayoutConstraintAxisHorizontal;
        backupRow.spacing = 8;
        backupRow.alignment = UIStackViewAlignmentTop;
        backupRow.translatesAutoresizingMaskIntoConstraints = NO;
        backupRow.isAccessibilityElement = YES;
        backupRow.accessibilityLabel = self.backupStatus;
        [rows addObject:backupRow];
    }
    UITextView *notes = nil;
    if (self.notesText.length) {
        notes = [[UITextView alloc] init];
        LCUpdaterHideScrollEdgeEffects(notes);
        notes.translatesAutoresizingMaskIntoConstraints = NO;
        notes.editable = NO;
        notes.selectable = YES;
        notes.backgroundColor = LCUpdaterSurfaceColor();
        notes.layer.cornerRadius = 16;
        notes.layer.cornerCurve = kCACornerCurveContinuous;
        notes.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
        notes.attributedText = self.notesText;
        notes.accessibilityLabel = LCLocalized(@"Release Notes");
        _notesView = notes;
        [rows addObject:notes];
        [self autoTranslateNotesIfNeeded];
    }
    if (self.footnote.length) {
        UILabel *footnote = [[UILabel alloc] init];
        footnote.translatesAutoresizingMaskIntoConstraints = NO;
        footnote.font = LCScaledFont(12, UIFontWeightRegular);
        footnote.textColor = LCUpdaterSecondaryTextColor();
        footnote.numberOfLines = 0;
        footnote.adjustsFontForContentSizeCategory = YES;
        footnote.text = self.footnote;
        [rows addObject:footnote];
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    // Only the notes card may stretch if the detent is taller than the
    // content; every other row hugs its intrinsic height (the header
    // stretching was the huge empty gap in beta.6).
    for (UIView *row in rows) {
        [row setContentHuggingPriority:UILayoutPriorityRequired
                               forAxis:UILayoutConstraintAxisVertical];
    }
    if (_notesView) {
        [_notesView setContentHuggingPriority:UILayoutPriorityDefaultLow
                                      forAxis:UILayoutConstraintAxisVertical];
        [_notesView setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                    forAxis:UILayoutConstraintAxisVertical];
    }
    _stack = stack;
    [self.view addSubview:stack];

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *cancelConfig = [UIButtonConfiguration filledButtonConfiguration];
    cancelConfig.baseBackgroundColor = LCUpdaterNeutralFillColor();
    cancelConfig.baseForegroundColor = LCUpdaterInkColor();
    cancelConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    cancelConfig.background.cornerRadius = 14;
    cancelConfig.title = LCLocalized(@"Cancel");
    cancel.configuration = cancelConfig;
    cancel.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    cancel.accessibilityLabel = LCLocalized(@"Cancel");
    [cancel addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    UIButton *confirm = [UIButton buttonWithType:UIButtonTypeSystem];
    confirm.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *confirmConfig = [UIButtonConfiguration filledButtonConfiguration];
    confirmConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    confirmConfig.background.cornerRadius = 14;
    confirmConfig.baseBackgroundColor = LCUpdaterAccentFillColor();
    confirmConfig.baseForegroundColor = LCUpdaterAccentColor();
    confirmConfig.title = self.confirmTitle;
    confirm.configuration = confirmConfig;
    confirm.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    confirm.accessibilityLabel = self.confirmTitle;
    confirm.enabled = !self.confirmBlocked;
    [confirm addTarget:self action:@selector(confirmTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[cancel, confirm]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 8;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    _buttons = buttons;
    for (UIButton *button in @[cancel, confirm]) {
        button.titleLabel.numberOfLines = 1;
        button.titleLabel.lineBreakMode = NSLineBreakByClipping;
        button.titleLabel.textAlignment = NSTextAlignmentCenter;
        button.titleLabel.adjustsFontSizeToFitWidth = YES;
        button.titleLabel.minimumScaleFactor = 0.7;
    }
    [self.view addSubview:buttons];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *buttonsPreferredWidth = [buttons.widthAnchor
        constraintEqualToAnchor:safe.widthAnchor constant:-32];
    buttonsPreferredWidth.priority = UILayoutPriorityDefaultHigh;
    buttonsPreferredWidth.active = YES;
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [buttons.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [buttons.widthAnchor constraintLessThanOrEqualToConstant:340],
        [buttons.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16],
        [buttons.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16],
        [buttons.bottomAnchor constraintEqualToAnchor:LCUpdaterCardBottomAnchor(self.view) constant:-12],
        [buttons.heightAnchor constraintGreaterThanOrEqualToConstant:LCScaledValue(48)],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:buttons.topAnchor constant:-12]
    ]];
    if (notes) {
        _notesHeight = [notes.heightAnchor constraintEqualToConstant:LCScaledValue(64)];
        // Yield when the detent is capped below the content height
        // (large Dynamic Type / short screen): the notes card shrinks
        // and scrolls instead of pushing the buttons off-sheet or
        // breaking the stack constraints.
        _notesHeight.priority = UILayoutPriorityRequired - 1;
        [constraints addObject:_notesHeight];
    }
    [NSLayoutConstraint activateConstraints:constraints];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_remeasuringFitting) {
        return; // forced tall-frame remeasure (M1 helper)
    }
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) {
        return;
    }
    NSAttributedString *notesText = _notesView.attributedText;
    // Hash the strings, not just their lengths: a
    // same-length different subtitle/version reused the
    // cached height and clipped or padded the sheet.
    // Safe-area bottom joins the key for the same reason
    // as the card alert (only known once presented).
    NSString *fittingKey = [NSString stringWithFormat:
        @"%.1f|%@|safe%.1f|%lu:%lu|%lu|%lu|%lu|%lu|%lu|%lu|%lu|%lu|%d|%d",
        width,
        self.traitCollection
            .preferredContentSizeCategory ?: @"",
        LCUpdaterCardBottomInset(self.view),
        (unsigned long)notesText.string.hash,
        (unsigned long)notesText.length,
        (unsigned long)self.appName.hash,
        (unsigned long)self.subtitle.hash,
        (unsigned long)self.metaLine.hash,
        (unsigned long)self.ipaInfoLine.hash,
        (unsigned long)self.footnote.hash,
        (unsigned long)self.backupStatus.hash,
        (unsigned long)self.fromVersion.hash,
        (unsigned long)self.toVersion.hash,
        self.confirmBlocked ? 1 : 0,
        self.iconImage || self.iconURL ? 1 : 0];
    CGFloat total;
    if ([fittingKey isEqualToString:_fittingCacheKey]) {
        total = _fittingCacheTotal;
        if (_notesView && _notesHeight) {
            BOOL scroll = _fittingCacheNotesScroll ||
                CGRectGetHeight(_notesView.bounds) <
                    _fittingCacheNotesHeight - 1;
            if (_notesView.scrollEnabled != scroll) {
                _notesView.scrollEnabled = scroll;
            }
            if (fabs(_notesHeight.constant -
                     _fittingCacheNotesHeight) > 0.5) {
                _notesHeight.constant =
                    _fittingCacheNotesHeight;
            }
        }
    } else {
        CGFloat notesHeight = 0;
        BOOL notesScroll = NO;
        if (_notesView && _notesHeight) {
            CGFloat fitting = [_notesView sizeThatFits:
                CGSizeMake(width - 32, CGFLOAT_MAX)].height;
            notesHeight = MIN(MAX(ceil(fitting),
                                  LCScaledValue(44)),
                              LCScaledValue(120));
            notesScroll = fitting > notesHeight + 1;
            _notesView.scrollEnabled = notesScroll ||
                CGRectGetHeight(_notesView.bounds) <
                    notesHeight - 1;
            if (fabs(_notesHeight.constant - notesHeight) > 0.5) {
                _notesHeight.constant = notesHeight;
                [self.view layoutIfNeeded];
            }
        }
        // Measure the stack + buttons directly: fitting the
        // whole view double-counted the safe-area insets
        // (already inside the view fitting, then added
        // again), so the detent came out far taller than
        // the content and the pinned stack stretched its
        // rows into huge gaps (Hui 2026-12-28 screenshot).
        CGFloat buttonsHeight = LCScaledValue(48);
        if (_buttons &&
            CGRectGetHeight(_buttons.bounds) > 0) {
            buttonsHeight = MAX(buttonsHeight,
                ceil(CGRectGetHeight(_buttons.bounds)));
        }
        // Natural height, not a possibly compressed frame
        // read: caching a squeezed stack locked the detent
        // short with rows clipped and no scroll (M1).
        CGFloat stackHeight = LCUpdaterStackNaturalHeight(
            self, _stack, width - 32,
            12 + 12 + buttonsHeight + 12 +
                LCUpdaterCardBottomInset(self.view),
            &_remeasuringFitting);
        // 16 top + stack + 16 gap + buttons + 16 bottom +
        // safe-area bottom (buttons anchor to it).
        total = 12 + stackHeight + 12 + buttonsHeight +
            12 + LCUpdaterCardBottomInset(self.view);
        LCUpdaterLogCardFit(@"Confirm", total,
                            stackHeight + buttonsHeight,
                            self.view);
        _fittingCacheKey = fittingKey;
        _fittingCacheTotal = total;
        _fittingCacheNotesHeight = notesHeight;
        _fittingCacheNotesScroll = notesScroll;
    }
    if (fabs(self.preferredContentSize.height - total) > 1) {
        self.preferredContentSize = CGSizeMake(width, total);
        // Rotation / Dynamic Type while presented: the custom detent
        // resolver reads preferredContentSize, but UIKit only
        // re-resolves when told the detents changed.
        if (@available(iOS 16.0, *)) {
            [self.sheetPresentationController invalidateDetents];
        }
    }
}
- (void)resolveWithConfirm:(BOOL)confirm {
    if (_resolved) {
        return;
    }
    _resolved = YES;
    void (^block)(void) = confirm ? self.onConfirm : self.onCancel;
    self.onConfirm = nil;
    self.onCancel = nil;
    if (confirm) {
        LCUpdaterLightHaptic();
    }
    // Dismiss first: callers present download progress / hand off to
    // LiveContainer from the host once confirmation returns.
    if (!self.presentingViewController && !self.isBeingPresented) {
        // Not presented (host teardown raced the tap): a
        // dismiss completion may never fire, which would
        // strand the confirm pin / backup designation.
        if (block) { block(); }
        return;
    }
    [self dismissViewControllerAnimated:YES completion:^{
        if (block) { block(); }
    }];
}
- (void)cancelTapped {
    [self resolveWithConfirm:NO];
}
- (void)confirmTapped {
    if (self.confirmBlocked) {
        return;
    }
    [self resolveWithConfirm:YES];
}
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    // Programmatic dismissal (host teardown, another flow
    // dismissing the sheet) never reaches the swipe handler:
    // resolve as cancel so the confirm pin and any backup
    // designation are released instead of leaking. Being
    // covered by another presentation is not a dismissal.
    if (!_resolved && (self.isBeingDismissed ||
                       !self.presentingViewController)) {
        [self resolveAsCancelledWithoutPresentation];
    }
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    // Swipe-down counts as cancel (e.g. tweak pin release).
    if (_resolved) {
        return;
    }
    _resolved = YES;
    void (^block)(void) = self.onCancel;
    self.onConfirm = nil;
    self.onCancel = nil;
    if (block) { block(); }
}
- (void)resolveAsCancelledWithoutPresentation {
    if (_resolved) {
        return;
    }
    _resolved = YES;
    void (^block)(void) = self.onCancel;
    self.onConfirm = nil;
    self.onCancel = nil;
    if (block) { block(); }
}
@end

/// Notes excerpt for the confirm sheet: drop leading bare labels
/// ("简体中文" heading), cap at 14pt. Nil when nothing meaningful.
NSAttributedString *LCUpdaterConfirmNotesText(NSString *rawNotes) {
    NSString *notes = LCUpdaterBoundedTextPrefix(rawNotes, 8192, 2000, @"…", NULL);
    if (notes.length == 0) {
        return nil;
    }
    NSMutableArray<NSString *> *keptLines = [NSMutableArray array];
    for (NSString *line in [notes componentsSeparatedByCharactersInSet:
             [NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        if (keptLines.count == 0 && LCUpdaterNotesLineIsBareLabel(trimmed)) {
            continue;
        }
        [keptLines addObject:line];
    }
    notes = [keptLines componentsJoinedByString:@"\n"];
    NSAttributedString *rendered =
        LCMarkdownAttributedString(notes, 14.0, LCUpdaterInkColor(), YES);
    return rendered.length > 3 ? rendered : nil;
}

static void LCUpdaterPresentConfirmSheetAttempt(
        UIViewController *host,
        LCUpdaterConfirmInstallViewController *sheet,
        NSUInteger attempt,
        BOOL queued,
        NSDate *deadline) {
    if (![NSThread isMainThread]) {
        __weak UIViewController *weakHost = host;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterPresentConfirmSheetAttempt(weakHost, sheet,
                                                attempt, queued,
                                                deadline);
        });
        return;
    }
    if (!sheet || sheet.presentingViewController ||
        sheet.isBeingPresented) {
        return;
    }
    // Wall-clock expiry, not just the attempt count: timers
    // pause while the app is suspended, so a queued confirm
    // could otherwise surface hours later over an unrelated
    // page, pin held the whole time. Past the deadline it
    // resolves as cancelled, releasing the pin.
    if (deadline && attempt > 0 &&
        [[NSDate date] compare:deadline] != NSOrderedAscending) {
        LCLogWarn(@"Confirm sheet not presented (stale): %@",
                     sheet.appName);
        [sheet resolveAsCancelledWithoutPresentation];
        return;
    }
    UIViewController *presenter = LCUpdaterPresentableHost(host) ?:
        (queued ? LCUpdaterPresentableHost(nil) : nil);
    // A confirm sheet is already up (double-tap): never stack a
    // second one; resolve this one as cancelled so its pin releases.
    // A queued (download-completion) confirm instead waits its turn:
    // the download already finished and notified, so cancelling it
    // would strand the install with no card waiting on return.
    if ([presenter isKindOfClass:[LCUpdaterConfirmInstallViewController class]] &&
        !queued) {
        [sheet resolveAsCancelledWithoutPresentation];
        return;
    }
    // Unified busy: transient cards (waiting / download /
    // confirm / card alert / unlock / onboarding — unlock
    // and onboarding were missing here, so a confirm could
    // stack over a half-entered unlock code), a running
    // transition, or a non-active app.
    if (LCUpdaterPresentationBusy(host, presenter)) {
        // Another modal is up. If it is already dismissing (waiting
        // alert / previous sheet), retry briefly instead of silently
        // cancelling a confirmation the user asked for; a modal that
        // is staying up resolves as cancel (pin release depends on it).
        BOOL dismissing = host.presentedViewController.isBeingDismissed ||
            presenter.presentedViewController.isBeingDismissed ||
            presenter.isBeingDismissed;
        BOOL transientBusy = dismissing ||
            [presenter isKindOfClass:
                [LCUpdaterCardAlertController class]] ||
            LCUpdaterHostTransitionCoordinator(host) != nil ||
            LCUpdaterHostTransitionCoordinator(presenter) != nil ||
            UIApplication.sharedApplication.applicationState !=
                UIApplicationStateActive;
        // An alert on top (user opened one after cancelling the
        // download/waiting card) is not dismissing yet: wait for it
        // instead of resolving the confirmation as cancelled and
        // losing the install step. ~10s cap, then cancel as before.
        if (queued && attempt < 2000) {
            // Queue like LCUpdaterPresentResult (~10 minutes):
            // host gone, another card/alert up, or mid-dismissal
            // all resolve by waiting, re-resolving the top host
            // each attempt. Only the full window drops it (as a
            // cancel, releasing the backup pin).
            __weak UIViewController *weakHost = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentConfirmSheetAttempt(
                    weakHost, sheet, attempt + 1, queued, deadline);
            });
            return;
        }
        if (transientBusy && attempt < 100) {
            __weak UIViewController *weakHost = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.1 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentConfirmSheetAttempt(
                    weakHost, sheet, attempt + 1, queued, deadline);
            });
            return;
        }
        LCLogDebug(@"Confirm sheet not presented (host busy): %@", sheet.appName);
        [sheet resolveAsCancelledWithoutPresentation];
        return;
    }
    sheet.modalPresentationStyle = UIModalPresentationPageSheet;
    // Content-sized sheet: measure at presenter width, then a custom
    // detent of exactly that height (capped by the system maximum).
    // The resolver reads the live preferredContentSize so rotation /
    // Dynamic Type re-measurement (invalidateDetents in
    // viewDidLayoutSubviews) actually moves the sheet.
    CGFloat width = CGRectGetWidth(presenter.view.bounds);
    if (width > 0) {
        // Tall pre-measure frame: content past the old
        // scaled-600 frame measured compressed and the
        // cache locked it in (M1). The natural-height
        // helper covers later rotation/DT remeasures.
        sheet.view.frame = CGRectMake(0, 0, width, 2000);
        [sheet.view layoutIfNeeded];
    }
    if (sheet.sheetPresentationController) {
        __weak LCUpdaterConfirmInstallViewController *weakSheet = sheet;
        if (@available(iOS 16.0, *)) {
            UISheetPresentationControllerDetent *detent =
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:@"LCUpdaterConfirmFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        CGFloat height = weakSheet.preferredContentSize.height;
                        LCUpdaterLogDetentResolve(@"Confirm", height,
                            context.maximumDetentValue);
                        return MIN(LCUpdaterSanitizedCardHeight(
                                       height,
                                       context.maximumDetentValue * 0.5),
                                   context.maximumDetentValue);
                    }];
            sheet.sheetPresentationController.detents = @[detent];
            sheet.sheetPresentationController
                .selectedDetentIdentifier = @"LCUpdaterConfirmFit";
        } else {
            sheet.sheetPresentationController.detents = @[
                UISheetPresentationControllerDetent.mediumDetent];
        }
        sheet.sheetPresentationController.prefersGrabberVisible = YES;
        sheet.sheetPresentationController.preferredCornerRadius = 26;
        LCUpdaterApplySolidSheetBackground(sheet);
    }
    __weak UIViewController *weakPresenter = presenter;
    __weak UIViewController *weakHost = host;
    LCUpdaterDismissKeyboardForPresentation(presenter);
    [presenter presentViewController:sheet animated:YES completion:^{
        if (weakPresenter.presentedViewController != sheet &&
            !sheet.presentingViewController) {
            if (queued && attempt < 2000) {
                LCUpdaterPresentConfirmSheetAttempt(
                    weakHost, sheet, attempt + 1, queued, deadline);
            } else {
                [sheet resolveAsCancelledWithoutPresentation];
            }
        }
    }];
}
void LCUpdaterPresentConfirmSheet(UIViewController *host,
                                         LCUpdaterConfirmInstallViewController *sheet) {
    LCUpdaterPresentConfirmSheetAttempt(
        host, sheet, 0, NO,
        [NSDate dateWithTimeIntervalSinceNow:15]);
}
static void LCUpdaterPresentConfirmSheetQueued(UIViewController *host,
                                               LCUpdaterConfirmInstallViewController *sheet) {
    LCUpdaterPresentConfirmSheetAttempt(
        host, sheet, 0, YES,
        [NSDate dateWithTimeIntervalSinceNow:600]);
}

/// Backup-status line for the confirm sheet. A protected exact
/// copy of the installed version is kept for rollback; an existing
/// but unprotectable copy is named as such; otherwise the sheet
/// says plainly that no backup exists — the installed app cannot
/// be extracted into an IPA, so none is fabricated.
NSString *LCUpdaterBackupStatusText(
    LCUpdaterArchivedIPA * _Nullable backup, BOOL protectedFlag,
    NSString * _Nullable currentVersion, BOOL * _Nullable outWarning) {
    if (outWarning) {
        *outWarning = NO;
    }
    // Name the version the backup actually restores, not its
    // declared tag when the two differ (#32).
    NSString *backupVersion = backup.actualVersion.length
        ? backup.actualVersion : backup.version;
    if (backup && protectedFlag) {
        return LCLocalizedFormat(
            @"Backup: %@ kept for rollback", backupVersion);
    }
    if (backup) {
        if (outWarning) {
            *outWarning = YES;
        }
        return LCLocalizedFormat(
            @"Backup: %@ in Downloads, not protected from cleanup",
            backupVersion);
    }
    if (outWarning) {
        *outWarning = YES;
    }
    return LCLocalizedFormat(
        @"No backup of %@ in Downloads; the installed app cannot be extracted.",
        currentVersion.length ? currentVersion : @"?");
}

// Pre-install confirmation for apps: name/source header, version
// chips, size/date meta, backup status, notes excerpt. Nothing
// installs without this tap; the handoff itself is unchanged.
// onCancel releases the prepared pre-update backup protection.
void LCUpdaterConfirmInstallQueued(UIViewController *host, BOOL queued,
                                    NSString *appName,
                                    NSString *fromVersion,
                                    NSString *toVersion,
                                    LCSourceVersion * _Nullable version,
                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity,
                                    NSString *confirmTitle,
                                    NSURL * _Nullable iconURL,
                                    UIImage * _Nullable iconImage,
                                    NSString * _Nullable ipaPath,
                                    NSString * _Nullable expectedBundleIdentifier,
                                    NSString * _Nullable backupStatus,
                                    BOOL backupStatusWarning,
                                    NSString * _Nullable declaredVersion,
                                    NSString * _Nullable declaredBuild,
                                    NSNumber * _Nullable declaredSize,
                                    BOOL strictIdentity,
                                    NSString * _Nullable installedBuild,
                                    NSString * _Nullable footnote,
                                    void (^onConfirm)(NSString * _Nullable actualBundleIdentifier),
                                    void (^ _Nullable onCancel)(void)) {
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *size = LCFormatSize(
        LCUpdaterNormalizedDeclaredSize(version.size) ?:
        LCUpdaterNormalizedDeclaredSize(version.displaySize));
    if (size.length) { [meta addObject:size]; }
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) { [meta addObject:date]; }
    LCUpdaterConfirmInstallViewController *sheet =
        [[LCUpdaterConfirmInstallViewController alloc] init];
    sheet.appName = appName.length ? appName : LCLocalized(@"Install App");
    sheet.subtitle = sourceIdentity.wideDisplayName.length
        ? LCUpdaterWideSourceLabel(sourceIdentity) : nil;
    sheet.fromVersion = fromVersion.length ? fromVersion : nil;
    sheet.toVersion = toVersion.length ? toVersion : @"?";
    sheet.metaLine = meta.count ? [meta componentsJoinedByString:@" · "] : nil;
    sheet.notesText = version ? LCUpdaterConfirmNotesText(version.localizedDescription) : nil;
    sheet.notesRawText = version.localizedDescription;
    // Keep 0 deletes uninstalled archives too: the footnote
    // must not promise Cancel keeps the IPA in that mode.
    sheet.footnote = footnote.length ? footnote
        : (LCUpdaterAppArchiveKeepCount() == 0
            ? LCLocalized(@"Download complete. Confirm to hand off to LiveContainer; the result is up to LiveContainer. Keep IPAs is 0, so this archive is deleted whether or not you install it.")
            : LCLocalized(@"Download complete. Confirm to hand off to LiveContainer; the result is up to LiveContainer. Cancel to keep it in Settings > Download Manager."));
    sheet.confirmTitle = confirmTitle.length ? confirmTitle : LCLocalized(@"Update");
    sheet.backupStatus = backupStatus;
    sheet.backupStatusWarning = backupStatusWarning;
    sheet.iconURL = iconURL;
    sheet.iconImage = iconImage;
    // The handoff uses the IPA's actual bundle ID (encrypted
    // sources declare synthetic ones); filled in below before
    // the sheet is presented, nil when unreadable.
    __block NSString *actualBundleIdentifier = nil;
    // One live confirm per archive: endFlow releases the
    // install guard before the card is answered, so a
    // second tap / stale notification could queue a twin
    // card and hand the same IPA off twice.
    static NSMutableSet<NSString *> *liveConfirmPaths;
    static dispatch_once_t liveConfirmOnce;
    dispatch_once(&liveConfirmOnce, ^{
        liveConfirmPaths = [NSMutableSet set];
    });
    BOOL alreadyLive = NO;
    if (ipaPath.length) {
        @synchronized (liveConfirmPaths) {
            alreadyLive =
                [liveConfirmPaths containsObject:ipaPath];
            if (!alreadyLive) {
                [liveConfirmPaths addObject:ipaPath];
            }
        }
    }
    if (alreadyLive) {
        LCLogWarn(@"Confirm dropped (already live): %@",
                     ipaPath.lastPathComponent);
        if (onCancel) { onCancel(); }
        return;
    }
    // Pin the archive while the confirm card is queued/on
    // screen: keep-0 prune (launch/foreground/Download
    // Manager) must not delete the IPA before the user
    // answers. Released exactly once, after the handler
    // runs (confirm hands off first, so handoff protection
    // takes over without a gap).
    if (ipaPath.length) {
        [[LCUpdaterAppDownloadManager sharedManager]
            beginConfirmPresentingForArchiveAtPath:ipaPath];
    }
    __block BOOL confirmPinReleased = NO;
    void (^releaseConfirmPin)(void) = ^{
        if (confirmPinReleased || !ipaPath.length) { return; }
        confirmPinReleased = YES;
        [[LCUpdaterAppDownloadManager sharedManager]
            endConfirmPresentingForArchiveAtPath:ipaPath];
    };
    __block BOOL confirmAnswered = NO;
    sheet.onConfirm = ^{
        if (confirmAnswered) { return; }
        confirmAnswered = YES;
        if (ipaPath.length) {
            @synchronized (liveConfirmPaths) {
                [liveConfirmPaths removeObject:ipaPath];
            }
        }
        if (onConfirm) {
            onConfirm(actualBundleIdentifier);
        }
        releaseConfirmPin();
    };
    sheet.onCancel = ^{
        if (confirmAnswered) { return; }
        confirmAnswered = YES;
        if (ipaPath.length) {
            @synchronized (liveConfirmPaths) {
                [liveConfirmPaths removeObject:ipaPath];
            }
        }
        if (onCancel) {
            onCancel();
        }
        releaseConfirmPin();
    };
    if (!ipaPath.length) {
        if (queued) {
            LCUpdaterPresentConfirmSheetQueued(host, sheet);
        } else {
            LCUpdaterPresentConfirmSheet(host, sheet);
        }
        return;
    }
    // Pre-install IPA info: parse the actual package (bounded, off
    // main) so bundle/version/size shown are the file's, not only
    // what the source declared; flag mismatches.
    // Timeout: a hung parse (stalled filesystem / pathological
    // archive) used to strand the sheet forever — never
    // presented, pin and live-confirm entry held, onCancel
    // never fired. Past the timeout the sheet presents with
    // the unreadable-IPA warning (blocked under strict
    // identity, like any unreadable IPA) and the pin releases
    // through the normal answer / cancel / drop paths; a
    // late parse result is discarded.
    __block BOOL parseResolved = NO;
    void (^presentWithInfo)(LCUpdaterIPAInfo *) =
        ^(LCUpdaterIPAInfo *info) {
            {
                NSMutableArray<NSString *> *lines = [NSMutableArray array];
                // Clean version/build compared separately: a
                // build-carrying install no longer false-warns.
                // A version/build mismatch against the declared
                // tag warns here (declared vs actual) and
                // proceeds on confirm, even rollback/backup-
                // guarded; a readable bundle mismatch likewise
                // only warns (expected vs actual below), strict
                // blocks only an unreadable IPA or a direction
                // inversion against the installed version.
                LCUpdaterIPAIdentityVerdict verdict =
                    LCUpdaterIPAIdentityCheckWithInstalled(
                        info, expectedBundleIdentifier,
                        declaredVersion.length ? declaredVersion
                                               : toVersion,
                        declaredBuild, strictIdentity,
                        fromVersion, installedBuild);
                actualBundleIdentifier =
                    info.bundleIdentifier.length
                        ? info.bundleIdentifier : nil;
                NSNumber *normalizedDeclaredSize =
                    LCUpdaterNormalizedDeclaredSize(declaredSize);
                BOOL sizeMismatch = info &&
                    LCUpdaterDeclaredSizeMismatch(
                        normalizedDeclaredSize, info.fileSize);
                BOOL warning =
                    verdict != LCUpdaterIPAIdentityOK ||
                    sizeMismatch;
                sheet.confirmBlocked =
                    verdict == LCUpdaterIPAIdentityBlocked;
                if (!info || (expectedBundleIdentifier.length && !info.bundleIdentifier.length) ||
                    (toVersion.length && !info.version.length)) {
                    [lines addObject:LCLocalized(@"Warning: could not verify this IPA against the source listing.")];
                }
                if (info) {
                if (info.bundleIdentifier.length) {
                    [lines addObject:LCLocalizedFormat(@"Bundle ID: %@", info.bundleIdentifier)];
                }
                NSMutableArray<NSString *> *ver = [NSMutableArray array];
                if (info.version.length) { [ver addObject:info.version]; }
                if (info.buildVersion.length && ![info.buildVersion isEqualToString:info.version]) {
                    [ver addObject:[NSString stringWithFormat:@"(%@)", info.buildVersion]];
                }
                NSString *size = LCFormatSize(@(info.fileSize));
                if (size.length) { [ver addObject:size]; }
                if (info.minimumOSVersion.length) {
                    [ver addObject:LCLocalizedFormat(@"iOS %@+", info.minimumOSVersion)];
                }
                if (ver.count) {
                    [lines addObject:LCLocalizedFormat(@"IPA: %@", [ver componentsJoinedByString:@" · "])];
                }
                if (expectedBundleIdentifier.length && info.bundleIdentifier.length &&
                    ![info.bundleIdentifier.lowercaseString isEqualToString:expectedBundleIdentifier.lowercaseString]) {
                    [lines addObject:LCLocalizedFormat(@"Warning: IPA bundle ID %@ differs from the source listing %@.", info.bundleIdentifier, expectedBundleIdentifier)];
                }
                // Compare clean versions: a GitHub tag's v
                // prefix or a " (build)" suffix is not a
                // version mismatch and must not warn.
                NSString *declaredClean = nil;
                LCUpdaterSplitArchiveVersion(declaredVersion,
                                             &declaredClean, NULL);
                NSString *declaredBare = declaredClean;
                if (declaredBare.length > 1 &&
                    ([declaredBare hasPrefix:@"v"] ||
                     [declaredBare hasPrefix:@"V"]) &&
                    [declaredBare characterAtIndex:1] >= '0' &&
                    [declaredBare characterAtIndex:1] <= '9') {
                    declaredBare =
                        [declaredBare substringFromIndex:1];
                }
                if (verdict != LCUpdaterIPAIdentityOK &&
                    info.version.length &&
                    declaredBare.length &&
                    [info.version caseInsensitiveCompare:declaredBare] != NSOrderedSame) {
                    [lines addObject:LCLocalizedFormat(@"Warning: IPA version %@ differs from the source listing %@.", info.version, declaredVersion)];
                }
                if (sizeMismatch) {
                    [lines addObject:LCLocalizedFormat(@"Warning: IPA size %@ differs from the source listing %@.",
                        LCFormatSize(@(info.fileSize)) ?: @"?",
                        LCFormatSize(normalizedDeclaredSize) ?: @"?")];
                }
                }
                if (sheet.confirmBlocked) {
                    [lines addObject:LCLocalized(@"Install is blocked because this IPA does not match the listing.")];
                }
                sheet.ipaInfoLine = [lines componentsJoinedByString:@"\n"];
                sheet.ipaInfoWarning = warning;
            }
            if (queued) {
                LCUpdaterPresentConfirmSheetQueued(host, sheet);
            } else {
                LCUpdaterPresentConfirmSheet(host, sheet);
            }
        };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(20 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (parseResolved) {
            return;
        }
        parseResolved = YES;
        LCLogWarn(@"Confirm IPA parse timed out: %@",
                     ipaPath.lastPathComponent);
        presentWithInfo(nil);
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterIPAInfo *info = LCUpdaterReadIPAInfo(ipaPath);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (parseResolved) {
                return; // timed out already; sheet is up
            }
            parseResolved = YES;
            presentWithInfo(info);
        });
    });
}

void LCUpdaterConfirmInstall(UIViewController *host,
                                    NSString *appName,
                                    NSString *fromVersion,
                                    NSString *toVersion,
                                    LCSourceVersion * _Nullable version,
                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity,
                                    NSString *confirmTitle,
                                    NSURL * _Nullable iconURL,
                                    UIImage * _Nullable iconImage,
                                    NSString * _Nullable ipaPath,
                                    NSString * _Nullable expectedBundleIdentifier,
                                    NSString * _Nullable backupStatus,
                                    BOOL backupStatusWarning,
                                    NSString * _Nullable declaredVersion,
                                    NSString * _Nullable declaredBuild,
                                    NSNumber * _Nullable declaredSize,
                                    BOOL strictIdentity,
                                    NSString * _Nullable installedBuild,
                                    void (^onConfirm)(NSString * _Nullable actualBundleIdentifier),
                                    void (^ _Nullable onCancel)(void)) {
    LCUpdaterConfirmInstallQueued(host, NO, appName, fromVersion, toVersion,
        version, sourceIdentity, confirmTitle, iconURL, iconImage, ipaPath,
        expectedBundleIdentifier, backupStatus, backupStatusWarning,
        declaredVersion, declaredBuild, declaredSize, strictIdentity,
        installedBuild, nil, onConfirm, onCancel);
}


// 1.5.17: download-then-install. Every install entry point (Updates row,
// Versions page, Installed Manage) goes through here instead of handing
// the remote URL straight to LiveContainer:
// - the exact version is already archived -> confirm as before, install
//   from the archive file (no network, no re-download);
// - otherwise -> confirm as before, then download with a progress alert
//   (percent, pause, cancel) and hand the local file to the same
//   LCDismissAndInstall handoff once it lands. The file URL is built by
//   NSURLComponents queryItems in triggerInstallOfURL:, which
//   percent-encodes the path (spaces, &, #) and LiveContainer decodes it
//   — a hand-built query string would not survive the round-trip.
/// Archive version string for a source version: "version" plus the
/// build number when present ("8.0.60 (123)"). displayVersion also
/// appends the asset name, which would leak into file names
/// ("WeChat_8.0.60_WeChat_8.0.60.ipa.ipa", N4) — never use it for
/// archive names or lookups.
static NSString *LCUpdaterArchiveVersionForSourceVersion(LCSourceVersion *version) {
    if (!version) {
        return @"";
    }
    if (version.buildVersion.length) {
        return [NSString stringWithFormat:@"%@ (%@)", version.version ?: @"", version.buildVersion];
    }
    return version.version ?: @"";
}

LCUpdaterAppDownloadRequest *LCUpdaterDownloadRequestForVersion(NSString *appName,
                                                                       NSString *bundleIdentifier,
                                                                       LCSourceVersion *version) {
    if (!version.downloadURL) { return nil; }
    LCUpdaterDownloadURLPolicyResult *policy =
        LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL, version.sourceURL, version.isGitHub);
    if (!policy.allowed) { return nil; }
    LCUpdaterAppDownloadRequest *request =
        [LCUpdaterAppDownloadRequest requestWithAppName:appName
                                       bundleIdentifier:bundleIdentifier
                                                version:LCUpdaterArchiveVersionForSourceVersion(version)
                                              remoteURL:policy.resolvedURL
                                              sourceURL:version.sourceURL
                                         sourceIsGitHub:version.isGitHub
                                           expectedSize:version.size
                                         expectedSHA256:version.assetSHA256];
    // Private-repo fetch target; remoteURL above stays the
    // archive identity (see LCSourceVersion.apiAssetURL).
    request.apiAssetURL = version.isGitHub
        ? version.apiAssetURL : nil;
    request.sourceName = version.sourceName;
    request.sourceKey = LCUpdaterNormalizedSourceKey(version.sourceKey);
    // Archive index records the source-declared bundle, not
    // the effective installed bundle above: stamping the
    // installed bundle made a declared-nil source look
    // declared-correct and broke auto-binding on repack.
    // @"" = source declared none.
    request.declaredBundleIdentifier =
        version.declaredBundleIdentifier ?: @"";
    return request;
}
