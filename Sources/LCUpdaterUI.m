// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUI.h"
#import "LCUpdaterEntry.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterService.h"
#import "LCUpdaterSelfUpdate.h"
#import <objc/runtime.h>

static const CGFloat kPillHeight = 40.0;
static const CGFloat kPillMargin = 8.0;
static NSString * const kPillSideKey = @"LCAppUpdater.pillSnapRight";
static NSString * const kPillYKey = @"LCAppUpdater.pillY";

#pragma mark - Pass-through window

@interface LCUpdaterPassThroughWindow : UIWindow
@end
@implementation LCUpdaterPassThroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *target = [super hitTest:point withEvent:event];
    if (target == self || target == self.rootViewController.view) {
        return nil;
    }
    return target;
}
@end

@interface LCUpdaterPassThroughView : UIView
@end
@implementation LCUpdaterPassThroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *target = [super hitTest:point withEvent:event];
    return target == self ? nil : target;
}
@end

#pragma mark - Helpers

static const void *kLCVersionAssocKey = &kLCVersionAssocKey;

static NSString *LCFormatDate(NSDate *date) {
    if (!date) {
        return nil;
    }
    static NSDateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        fmt.dateStyle = NSDateFormatterMediumStyle;
        fmt.timeStyle = NSDateFormatterNoStyle;
    });
    return [fmt stringFromDate:date];
}

static NSString *LCFormatSize(NSNumber *size) {
    if (!size) {
        return nil;
    }
    return [NSByteCountFormatter stringFromByteCount:size.longLongValue countStyle:NSByteCountFormatterCountStyleFile];
}

typedef NS_ENUM(NSInteger, LCPillStyle) {
    LCPillStylePrimary = 0,
    LCPillStyleSecondary,
    LCPillStyleNeutral
};

static void LCStylePillButton(UIButton *button, NSString *title, LCPillStyle style) {
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    button.layer.cornerRadius = 15.0;
    if (@available(iOS 13.0, *)) {
        button.layer.cornerCurve = kCACornerCurveContinuous;
    }
    button.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
    if (style == LCPillStylePrimary) {
        button.backgroundColor = [UIColor systemBlueColor];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else if (style == LCPillStyleSecondary) {
        button.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
        [button setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
    } else {
        button.backgroundColor = [UIColor tertiarySystemFillColor];
        [button setTitleColor:[UIColor labelColor] forState:UIControlStateNormal];
    }
}

static UIButton *LCMakePillButton(NSString *title, LCPillStyle style) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    LCStylePillButton(button, title, style);
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.widthAnchor constraintGreaterThanOrEqualToConstant:64].active = YES;
    [button.heightAnchor constraintEqualToConstant:30].active = YES;
    return button;
}

static UIBarButtonItem *LCSymbolBarItem(NSString *symbol, NSString *fallbackTitle, id target, SEL action) {
    UIImage *image = [UIImage systemImageNamed:symbol];
    if (image) {
        return [[UIBarButtonItem alloc] initWithImage:image style:UIBarButtonItemStylePlain target:target action:action];
    }
    return [[UIBarButtonItem alloc] initWithTitle:fallbackTitle style:UIBarButtonItemStylePlain target:target action:action];
}

static UIImage *LCFallbackAppIcon(void) {
    UIImage *image = [UIImage systemImageNamed:@"app.fill"];
    if (!image) {
        image = [UIImage systemImageNamed:@"square.dashed"];
    }
    return image;
}

static UIImageView *LCMakeAppIconView(void) {
    UIImageView *view = [[UIImageView alloc] init];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    view.layer.cornerRadius = 10;
    if (@available(iOS 13.0, *)) {
        view.layer.cornerCurve = kCACornerCurveContinuous;
    }
    view.clipsToBounds = YES;
    view.contentMode = UIViewContentModeScaleAspectFill;
    view.backgroundColor = [UIColor tertiarySystemFillColor];
    view.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
    view.layer.borderColor = [UIColor separatorColor].CGColor;
    return view;
}

static void LCApplyIcon(UIImageView *view, UIImage *icon) {
    if (icon) {
        view.image = icon;
        view.tintColor = nil;
        view.contentMode = UIViewContentModeScaleAspectFill;
    } else {
        view.image = LCFallbackAppIcon();
        view.tintColor = [UIColor secondaryLabelColor];
        view.contentMode = UIViewContentModeScaleAspectFit;
        view.backgroundColor = [UIColor tertiarySystemFillColor];
    }
}

static void LCDismissAndInstall(UIViewController *from, NSURL *url) {
    if (!url) {
        return;
    }
    UIViewController *modal = from;
    while (modal.presentingViewController) {
        UIViewController *presenter = modal.presentingViewController;
        if (!presenter.presentingViewController) {
            break;
        }
        modal = presenter;
    }
    UIViewController *toDismiss = modal.presentingViewController ? modal : from;
    [toDismiss dismissViewControllerAnimated:YES completion:^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[LCUpdaterService sharedService] triggerInstallOfURL:url preferURLScheme:YES];
        });
    }];
}

#pragma mark - App row cell

@interface LCUpdaterAppCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *sourceLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy) void (^actionHandler)(void);
- (void)applyIcon:(UIImage *)icon;
- (void)setActionTitle:(NSString *)title style:(LCPillStyle)style;
@end

@implementation LCUpdaterAppCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _iconView = LCMakeAppIconView();
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.font = [UIFont systemFontOfSize:12];
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.numberOfLines = 2;
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
        _versionLabel.textColor = [UIColor secondaryLabelColor];
        _versionLabel.numberOfLines = 1;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _sourceLabel = [[UILabel alloc] init];
        _sourceLabel.font = [UIFont systemFontOfSize:12];
        _sourceLabel.textColor = [UIColor tertiaryLabelColor];
        _sourceLabel.numberOfLines = 1;
        _sourceLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _sourceLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(@"更新", LCPillStylePrimary);
        [_actionButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _versionLabel, _subtitleLabel, _sourceLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 2;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:_iconView];
        [self.contentView addSubview:text];
        [self.contentView addSubview:_actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:44],
            [_iconView.heightAnchor constraintEqualToConstant:44],
            [_iconView.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:12],
            [_iconView.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-12],
            [text.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
            [text.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
            [text.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
            [text.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-12],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [_actionButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        self.actionHandler();
    }
}
- (void)applyIcon:(UIImage *)icon {
    LCApplyIcon(self.iconView, icon);
}
- (void)setActionTitle:(NSString *)title style:(LCPillStyle)style {
    LCStylePillButton(self.actionButton, title, style);
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.iconView.image = nil;
    self.iconView.tintColor = nil;
    self.actionButton.hidden = NO;
}
@end

#pragma mark - Version history cell

@interface LCUpdaterVersionCell : UITableViewCell
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *notesLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@end

@implementation LCUpdaterVersionCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        _versionLabel.textColor = [UIColor labelColor];
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _badgeLabel = [[UILabel alloc] init];
        _badgeLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
        _badgeLabel.textColor = [UIColor systemGreenColor];
        _badgeLabel.backgroundColor = [[UIColor systemGreenColor] colorWithAlphaComponent:0.14];
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badgeLabel.text = @"当前版本";
        _badgeLabel.layer.cornerRadius = 8;
        _badgeLabel.clipsToBounds = YES;
        _badgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = [UIFont systemFontOfSize:12];
        _metaLabel.textColor = [UIColor secondaryLabelColor];
        _metaLabel.numberOfLines = 2;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _notesLabel = [[UILabel alloc] init];
        _notesLabel.font = [UIFont systemFontOfSize:13];
        _notesLabel.textColor = [UIColor secondaryLabelColor];
        _notesLabel.numberOfLines = 4;
        _notesLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(@"安装", LCPillStylePrimary);
        [_actionButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[_versionLabel, _badgeLabel]];
        header.axis = UILayoutConstraintAxisHorizontal;
        header.alignment = UIStackViewAlignmentCenter;
        header.spacing = 8;
        header.translatesAutoresizingMaskIntoConstraints = NO;
        [_versionLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_badgeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[header, _metaLabel, _notesLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 4;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:text];
        [self.contentView addSubview:_actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [_badgeLabel.heightAnchor constraintEqualToConstant:18],
            [_badgeLabel.widthAnchor constraintGreaterThanOrEqualToConstant:56],
            [text.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [text.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12],
            [text.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-12],
            [text.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-12],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [_actionButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        self.actionHandler();
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
}
@end

#pragma mark - Source row cell

@interface LCUpdaterSourceCell : UITableViewCell
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@end

@implementation LCUpdaterSourceCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _statusDot = [[UIView alloc] init];
        _statusDot.translatesAutoresizingMaskIntoConstraints = NO;
        _statusDot.layer.cornerRadius = 4.5;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _badgeLabel = [[UILabel alloc] init];
        _badgeLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightBold];
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badgeLabel.layer.cornerRadius = 4;
        _badgeLabel.clipsToBounds = YES;
        _badgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = [UIFont systemFontOfSize:12];
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.numberOfLines = 3;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        UIStackView *titleRow = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _badgeLabel]];
        titleRow.axis = UILayoutConstraintAxisHorizontal;
        titleRow.alignment = UIStackViewAlignmentCenter;
        titleRow.spacing = 8;
        titleRow.translatesAutoresizingMaskIntoConstraints = NO;
        [_titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[titleRow, _detailLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 4;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_statusDot];
        [self.contentView addSubview:text];
        [NSLayoutConstraint activateConstraints:@[
            [_statusDot.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_statusDot.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_statusDot.widthAnchor constraintEqualToConstant:9],
            [_statusDot.heightAnchor constraintEqualToConstant:9],
            [_badgeLabel.heightAnchor constraintEqualToConstant:18],
            [_badgeLabel.widthAnchor constraintGreaterThanOrEqualToConstant:40],
            [text.leadingAnchor constraintEqualToAnchor:_statusDot.trailingAnchor constant:10],
            [text.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8],
            [text.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
            [text.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10]
        ]];
    }
    return self;
}
- (void)setTypeBadge:(NSString *)text color:(UIColor *)color {
    self.badgeLabel.text = [NSString stringWithFormat:@" %@  ", text];
    self.badgeLabel.textColor = color;
    self.badgeLabel.backgroundColor = [color colorWithAlphaComponent:0.14];
}
- (void)setHealthy:(BOOL)healthy {
    self.statusDot.backgroundColor = healthy ? [UIColor systemGreenColor] : [UIColor systemRedColor];
}
@end

#pragma mark - Empty state cell

@interface LCUpdaterEmptyCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@end

@implementation LCUpdaterEmptyCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _iconView = [[UIImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.tintColor = [UIColor secondaryLabelColor];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.numberOfLines = 0;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = [UIFont systemFontOfSize:13];
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.textAlignment = NSTextAlignmentCenter;
        _detailLabel.numberOfLines = 0;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(@"添加源", LCPillStylePrimary);
        _actionButton.hidden = YES;
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, _titleLabel, _detailLabel, _actionButton]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.widthAnchor constraintEqualToConstant:32],
            [_iconView.heightAnchor constraintEqualToConstant:32],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:24],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-24],
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:20],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-20]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        self.actionHandler();
    }
}
- (void)configureSymbol:(NSString *)symbol title:(NSString *)title detail:(NSString *)detail actionTitle:(NSString *)actionTitle {
    self.iconView.image = [UIImage systemImageNamed:symbol];
    self.titleLabel.text = title;
    self.detailLabel.text = detail;
    self.actionButton.hidden = actionTitle.length == 0;
    if (actionTitle.length) {
        LCStylePillButton(self.actionButton, actionTitle, LCPillStylePrimary);
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
}
@end

#pragma mark - Forward declarations

@interface LCUpdaterVersionsViewController : UITableViewController
- (instancetype)initWithTitle:(NSString *)title
                    installed:(LCInstalledApp * _Nullable)installed
                     versions:(NSArray<LCSourceVersion *> *)versions;
@end

@interface LCUpdaterAddSourceViewController : UITableViewController
@end

@interface LCUpdaterTokenViewController : UITableViewController
@end

@interface LCUpdaterBindViewController : UITableViewController
- (instancetype)initWithRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed;
@end

#pragma mark - Versions

@implementation LCUpdaterVersionsViewController {
    NSString *_pageTitle;
    LCInstalledApp *_installed;
    NSArray<LCSourceVersion *> *_versions;
}
- (instancetype)initWithTitle:(NSString *)title
                    installed:(LCInstalledApp *)installed
                     versions:(NSArray<LCSourceVersion *> *)versions {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _pageTitle = [title copy];
        _installed = installed;
        _versions = [versions copy] ?: @[];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _pageTitle.length ? _pageTitle : @"历史版本";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 108;
    [self.tableView registerClass:[LCUpdaterVersionCell class] forCellReuseIdentifier:@"ver"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _versions.count > 0 ? (NSInteger)_versions.count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return _versions.count ? [NSString stringWithFormat:@"共 %lu 个版本", (unsigned long)_versions.count] : nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_versions.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        [empty configureSymbol:@"clock" title:@"没有可安装的版本" detail:@"这个应用在当前软件源里还没有可下载的 IPA。" actionTitle:nil];
        return empty;
    }
    LCUpdaterVersionCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ver" forIndexPath:indexPath];
    LCSourceVersion *version = _versions[indexPath.row];
    BOOL current = _installed && [version matchesInstalled:_installed];
    cell.versionLabel.text = [version displayVersion];
    cell.badgeLabel.hidden = !current;
    NSMutableArray *meta = [NSMutableArray array];
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) {
        [meta addObject:date];
    }
    NSString *size = LCFormatSize(version.size);
    if (size.length) {
        [meta addObject:size];
    }
    if (version.sourceName.length) {
        [meta addObject:version.sourceName];
    }
    if (version.assetName.length) {
        [meta addObject:version.assetName];
    }
    cell.metaLabel.text = [meta componentsJoinedByString:@" · "];
    NSString *notes = [version.localizedDescription stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (notes.length > 360) {
        notes = [[notes substringToIndex:360] stringByAppendingString:@"…"];
    }
    cell.notesLabel.text = notes.length ? notes : nil;
    cell.notesLabel.hidden = notes.length == 0;
    cell.actionButton.hidden = version.downloadURL == nil;
    LCStylePillButton(cell.actionButton, current ? @"重装" : @"安装", current ? LCPillStyleSecondary : LCPillStylePrimary);
    __weak typeof(self) weakSelf = self;
    NSURL *downloadURL = version.downloadURL;
    cell.actionHandler = ^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller || !downloadURL) {
            return;
        }
        LCDismissAndInstall(controller, downloadURL);
    };
    return cell;
}
@end

#pragma mark - Updates tab

@interface LCUpdaterUpdatesViewController : UITableViewController
@end

@implementation LCUpdaterUpdatesViewController {
    LCUpdaterSnapshot *_snapshot;
    UIRefreshControl *_refresh;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"更新";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", @"关闭", self, @selector(close));
    self.navigationItem.rightBarButtonItem = LCSymbolBarItem(@"arrow.clockwise", @"刷新", self, @selector(manualRefresh));
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 92;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    if (!_snapshot) {
        [self manualRefresh];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:@"LCUpdaterSnapshotDidRefresh" object:nil];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    [_refresh endRefreshing];
    [self.tableView reloadData];
    NSUInteger count = snapshot.updateCount;
    self.tabBarItem.badgeValue = count > 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)count] : nil;
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterUpdatesViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LCUpdaterSnapshotDidRefresh" object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (NSArray<LCAppUpdateMatch *> *)matchesInSection:(NSInteger)section {
    if (section == 0) {
        return _snapshot.updates ?: @[];
    }
    return _snapshot.upToDate ?: @[];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    NSUInteger count = [self matchesInSection:section].count;
    return count > 0 ? (NSInteger)count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"可更新" : @"已安装但已最新";
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSArray<LCAppUpdateMatch *> *items = [self matchesInSection:indexPath.section];
    if (items.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty"];
        if (!empty) {
            empty = [[LCUpdaterEmptyCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"empty"];
        }
        if (indexPath.section == 0) {
            [empty configureSymbol:@"checkmark.circle" title:@"暂无可用更新" detail:@"下拉即可重新检查软件源。" actionTitle:nil];
        } else {
            [empty configureSymbol:@"apps.iphone" title:@"没有已匹配的应用" detail:@"把 GitHub 仓库绑定到已安装应用后，即可在这里查看或重装。" actionTitle:nil];
        }
        return empty;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    LCAppUpdateMatch *match = items[indexPath.row];
    [cell applyIcon:match.installed.icon];
    cell.titleLabel.text = match.installed.displayName;
    cell.subtitleLabel.text = match.installed.secondaryLabel;
    NSString *latest = match.sourceApp.latestVersion.displayVersion ?: @"?";
    cell.versionLabel.text = [NSString stringWithFormat:@"%@  →  %@", match.installed.version ?: @"?", latest];
    cell.versionLabel.textColor = match.hasUpdate ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
    cell.sourceLabel.text = match.sourceApp.sourceName;
    [cell setActionTitle:match.hasUpdate ? @"更新" : @"重装" style:match.hasUpdate ? LCPillStylePrimary : LCPillStyleNeutral];
    __weak typeof(self) weakSelf = self;
    NSURL *downloadURL = match.sourceApp.latestVersion.downloadURL;
    cell.actionHandler = ^{
        LCUpdaterUpdatesViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCDismissAndInstall(controller, downloadURL);
    };
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSArray<LCAppUpdateMatch *> *items = [self matchesInSection:indexPath.section];
    if (indexPath.row >= (NSInteger)items.count) {
        return;
    }
    LCAppUpdateMatch *match = items[indexPath.row];
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:@"历史版本"
                                                                                        installed:match.installed
                                                                                         versions:match.allVersions];
    [self.navigationController pushViewController:page animated:YES];
}
@end

#pragma mark - Browse tab

@interface LCUpdaterBrowseViewController : UITableViewController <UISearchResultsUpdating>
@end

@implementation LCUpdaterBrowseViewController {
    LCUpdaterSnapshot *_snapshot;
    NSArray<LCSourceApp *> *_filtered;
    UISearchController *_search;
    UIRefreshControl *_refresh;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"软件库";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", @"关闭", self, @selector(close));
    self.navigationItem.rightBarButtonItem = LCSymbolBarItem(@"arrow.clockwise", @"刷新", self, @selector(manualRefresh));
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.automaticallyShowsCancelButton = YES;
    _search.searchBar.placeholder = @"搜索应用、包名或源名称";
    _search.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.navigationItem.searchController = _search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 92;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:@"LCUpdaterSnapshotDidRefresh" object:nil];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    [_refresh endRefreshing];
    [self applyFilter];
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LCUpdaterSnapshotDidRefresh" object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (void)applyFilter {
    NSString *query = [_search.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    NSArray<LCSourceApp *> *all = _snapshot.library ?: @[];
    if (query.length == 0) {
        _filtered = all;
    } else {
        NSMutableArray *list = [NSMutableArray array];
        for (LCSourceApp *app in all) {
            if ([app.name.lowercaseString containsString:query] ||
                [app.bundleIdentifier.lowercaseString containsString:query] ||
                [app.sourceName.lowercaseString containsString:query] ||
                [app.gitHubFullName.lowercaseString containsString:query]) {
                [list addObject:app];
            }
        }
        _filtered = list;
    }
    [self.tableView reloadData];
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self applyFilter];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (_filtered.count == 0) {
        return 1;
    }
    return (NSInteger)_filtered.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return [NSString stringWithFormat:@"%lu 个应用", (unsigned long)_filtered.count];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_filtered.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        BOOL searching = _search.searchBar.text.length > 0;
        if (searching) {
            [empty configureSymbol:@"magnifyingglass" title:@"没有匹配的应用" detail:@"试试其他关键词，或清空搜索。" actionTitle:nil];
        } else {
            [empty configureSymbol:@"square.grid.2x2" title:@"软件库还是空的" detail:@"先在「源管理」中添加 JSON 源或 GitHub 仓库。" actionTitle:nil];
        }
        return empty;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    LCSourceApp *app = _filtered[indexPath.row];
    [cell applyIcon:nil];
    cell.titleLabel.text = app.name;
    NSMutableArray *sub = [NSMutableArray array];
    if (app.bundleIdentifier.length) {
        [sub addObject:app.bundleIdentifier];
    } else if (app.isGitHub) {
        [sub addObject:@"未绑定包名（仍可浏览并安装 Release）"];
    }
    cell.subtitleLabel.text = [sub componentsJoinedByString:@" · "];
    cell.versionLabel.text = app.latestVersion.displayVersion ?: @"无可用版本";
    cell.versionLabel.textColor = [UIColor secondaryLabelColor];
    cell.sourceLabel.text = app.sourceName;
    BOOL canInstall = app.latestVersion.downloadURL != nil;
    [cell setActionTitle:@"安装" style:LCPillStylePrimary];
    cell.actionButton.hidden = !canInstall;
    __weak typeof(self) weakSelf = self;
    NSURL *downloadURL = app.latestVersion.downloadURL;
    cell.actionHandler = ^{
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCDismissAndInstall(controller, downloadURL);
    };
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_filtered.count) {
        return;
    }
    LCSourceApp *app = _filtered[indexPath.row];
    LCInstalledApp *installed = nil;
    if (app.bundleIdentifier.length) {
        NSArray *all = [(_snapshot.updates ?: @[]) arrayByAddingObjectsFromArray:_snapshot.upToDate ?: @[]];
        for (LCAppUpdateMatch *match in all) {
            if ([match.installed.bundleIdentifier caseInsensitiveCompare:app.bundleIdentifier] == NSOrderedSame) {
                installed = match.installed;
                break;
            }
        }
    }
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                        installed:installed
                                                                                         versions:app.versions];
    [self.navigationController pushViewController:page animated:YES];
}
@end

#pragma mark - Bind GitHub repo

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
    self.title = @"绑定应用";
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : (NSInteger)_installed.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"当前绑定" : @"已安装的应用";
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? @"绑定后，这个仓库的 Releases 会按该包名参与更新检查。" : nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"b"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"b"];
        cell.detailTextLabel.numberOfLines = 2;
    }
    if (indexPath.section == 0) {
        cell.textLabel.text = _repo.bundleIdentifier.length ? _repo.bundleIdentifier : @"未绑定";
        cell.detailTextLabel.text = @"点击清除绑定";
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

@implementation LCUpdaterAddSourceViewController {
    UITextField *_field;
    UILabel *_hint;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"添加源";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"添加" style:UIBarButtonItemStyleDone target:self action:@selector(confirm)];
    [self.tableView registerClass:[UITableViewCell class] forCellReuseIdentifier:@"c"];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [_field becomeFirstResponder];
}
- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @"JSON 源或 GitHub 仓库";
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"支持 AltStore / SideStore 风格的 JSON 源地址，以及 GitHub 仓库链接（https://github.com/owner/repo 或 owner/repo）。系统会自动识别类型。";
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"c" forIndexPath:indexPath];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (!_field) {
        _field = [[UITextField alloc] initWithFrame:CGRectZero];
        _field.translatesAutoresizingMaskIntoConstraints = NO;
        _field.placeholder = @"https://example.com/apps.json 或 owner/repo";
        _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _field.autocorrectionType = UITextAutocorrectionTypeNo;
        _field.keyboardType = UIKeyboardTypeURL;
        _field.clearButtonMode = UITextFieldViewModeWhileEditing;
        _field.returnKeyType = UIReturnKeyDone;
        [_field addTarget:self action:@selector(textChanged) forControlEvents:UIControlEventEditingChanged];
        [_field addTarget:self action:@selector(confirm) forControlEvents:UIControlEventEditingDidEndOnExit];
        _hint = [[UILabel alloc] init];
        _hint.translatesAutoresizingMaskIntoConstraints = NO;
        _hint.font = [UIFont systemFontOfSize:12];
        _hint.textColor = [UIColor secondaryLabelColor];
        _hint.numberOfLines = 0;
        _hint.text = @"输入后将自动判断源类型。";
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_field, _hint]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
            [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
            [_field.heightAnchor constraintGreaterThanOrEqualToConstant:28]
        ]];
        objc_setAssociatedObject(self, "lc_add_cell", cell, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (_field.superview.superview != cell.contentView && _field.superview) {
        // Keep the existing input view if the table reloads this single row.
    }
    return cell;
}
- (void)textChanged {
    NSString *text = _field.text;
    if ([text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) {
        _hint.text = @"输入后将自动判断源类型。";
        _hint.textColor = [UIColor secondaryLabelColor];
        return;
    }
    if ([LCUpdaterService inputLooksLikeGitHubRepo:text]) {
        _hint.text = @"将添加为 GitHub 仓库源。";
        _hint.textColor = [UIColor systemPurpleColor];
    } else {
        _hint.text = @"将添加为 JSON 软件源。";
        _hint.textColor = [UIColor systemBlueColor];
    }
}
- (void)confirm {
    NSString *text = _field.text;
    NSError *error = [[LCUpdaterService sharedService] addSourceFromInput:text];
    if (error) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法添加"
                                                                       message:error.localizedDescription
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    [self dismissViewControllerAnimated:YES completion:^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LCUpdaterSourcesDidChange" object:nil];
    }];
}
@end

#pragma mark - Token


#pragma mark - Plugin self-update helpers

static void LCUpdaterShowRestartPrompt(UIViewController *host, NSString *message) {
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    if (!presenter) {
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"需要重启"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"稍后" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"立即重启" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSError *error = nil;
        if (![[LCUpdaterSelfUpdate sharedUpdater] restartLiveContainer:&error]) {
            UIViewController *top = LCUpdaterHostTopViewController() ?: presenter;
            UIAlertController *fail = [UIAlertController alertControllerWithTitle:@"未能自动重启"
                                                                         message:error.localizedDescription ?: @"请从多任务中划掉 LiveContainer 后再打开。"
                                                                  preferredStyle:UIAlertControllerStyleAlert];
            [fail addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [top presentViewController:fail animated:YES completion:nil];
        }
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

static void LCUpdaterStartPluginInstall(UIViewController *host) {
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    if (!presenter) {
        return;
    }
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:@"正在更新插件"
                                                                  message:@"正在下载、校验并重新签名 LCAppUpdater.dylib…"
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [presenter presentViewController:wait animated:YES completion:^{
        [[LCUpdaterSelfUpdate sharedUpdater] installLatestWithProgress:nil completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            [wait dismissViewControllerAnimated:YES completion:^{
                UIViewController *top = LCUpdaterHostTopViewController() ?: presenter;
                if (success && needsRestart) {
                    LCUpdaterShowRestartPrompt(top, message);
                    return;
                }
                UIAlertController *result = [UIAlertController alertControllerWithTitle:success ? @"更新完成" : @"更新失败"
                                                                                message:message
                                                                         preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
                [top presentViewController:result animated:YES completion:nil];
            }];
        }];
    }];
}

static void LCUpdaterPresentPluginUpdate(UIViewController *host) {
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!presenter || !info.isNewer) {
        return;
    }
    NSString *notes = info.notes.length ? info.notes : @"该版本没有提供更新说明。";
    if (notes.length > 1500) {
        notes = [[notes substringToIndex:1500] stringByAppendingString:@"…"];
    }
    NSString *body = [NSString stringWithFormat:@"当前版本 %@，新版本 %@。\n\n%@", LCUpdaterVersion, info.version, notes];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"发现插件更新"
                                                                   message:body
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"稍后" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"立即更新" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        LCUpdaterStartPluginInstall(presenter);
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

static UIView *LCUpdaterMakeSelfUpdateBanner(UIViewController *host, CGFloat width) {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!info.isNewer) {
        return nil;
    }
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 68)];
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = YES;
    button.frame = CGRectMake(20, 8, MAX(width - 40, 1), 52);
    button.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    button.layer.cornerRadius = 12;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.titleLabel.numberOfLines = 2;
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    [button setTitle:[NSString stringWithFormat:@"发现插件新版本 %@  ·  查看", info.version] forState:UIControlStateNormal];
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        LCUpdaterPresentPluginUpdate(host);
    }] forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:button];
    return header;
}

@implementation LCUpdaterTokenViewController {
    UITextField *_field;
    UITextField *_repoField;
    UISwitch *_floatingSwitch;
    NSString *_statusMessage;
    BOOL _checkingUpdate;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"设置";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(save)];
    [self.tableView registerClass:[UITableViewCell class] forCellReuseIdentifier:@"t"];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)selfUpdateChanged {
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 4;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 1) {
        return [LCUpdaterSelfUpdate sharedUpdater].latestInfo.isNewer ? 4 : 3;
    }
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return @"Personal Access Token";
    }
    if (section == 1) {
        return @"插件更新";
    }
    if (section == 2) {
        return @"入口";
    }
    return nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return @"未配置 Token 时，GitHub API 限制为每小时 60 次请求。本仓库若为私有，检查插件更新也会返回 404，必须填写具备 Contents: Read 权限的 Token。建议使用权限尽量小的 fine-grained token。Token 保存在 LiveContainer 的 UserDefaults（LCAppUpdaterGitHubToken）中，不是钥匙串。";
    }
    if (section == 1) {
        LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        if (_statusMessage.length) {
            return _statusMessage;
        }
        if (info.isNewer && info.notes.length) {
            NSString *notes = info.notes;
            if (notes.length > 400) {
                notes = [[notes substringToIndex:400] stringByAppendingString:@"…"];
            }
            return notes;
        }
        return @"默认从 RainHuih/LCAppUpdater 的 GitHub Releases 检查 LCAppUpdater.dylib。若你 fork 或迁移了仓库，可在此修改。更新会原子替换 Tweaks 目录中的插件并用 LiveContainer 证书重新签名，随后需重启才能生效。";
    }
    if (section == 2) {
        return @"默认通过应用列表中的「软件源更新」图标进入本界面。点「运行」会打开源管理，而不会启动访客应用。也可长按底部标签栏打开。悬浮按钮默认关闭，可在此重新打开。";
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ver"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ver"];
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            }
            cell.textLabel.text = @"当前版本";
            cell.detailTextLabel.text = LCUpdaterVersion;
            return cell;
        }
        if (indexPath.row == 1) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"repo"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"repo"];
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            }
            if (!_repoField) {
                _repoField = [[UITextField alloc] initWithFrame:CGRectZero];
                _repoField.translatesAutoresizingMaskIntoConstraints = NO;
                _repoField.placeholder = LCUpdaterSelfUpdateDefaultRepo;
                _repoField.autocapitalizationType = UITextAutocapitalizationTypeNone;
                _repoField.autocorrectionType = UITextAutocorrectionTypeNo;
                _repoField.keyboardType = UIKeyboardTypeURL;
                _repoField.clearButtonMode = UITextFieldViewModeWhileEditing;
                _repoField.text = [LCUpdaterSelfUpdate sharedUpdater].repositoryFullName;
                [cell.contentView addSubview:_repoField];
                [NSLayoutConstraint activateConstraints:@[
                    [_repoField.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                    [_repoField.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                    [_repoField.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
                    [_repoField.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
                    [_repoField.heightAnchor constraintGreaterThanOrEqualToConstant:28]
                ]];
            } else if (_repoField.superview != cell.contentView) {
                [_repoField removeFromSuperview];
                [cell.contentView addSubview:_repoField];
                [NSLayoutConstraint activateConstraints:@[
                    [_repoField.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                    [_repoField.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                    [_repoField.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
                    [_repoField.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
                    [_repoField.heightAnchor constraintGreaterThanOrEqualToConstant:28]
                ]];
            }
            return cell;
        }
        if (indexPath.row == 2) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"chk"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"chk"];
            }
            cell.textLabel.text = _checkingUpdate ? @"正在检查…" : @"检查插件更新";
            cell.textLabel.textColor = [UIColor systemBlueColor];
            LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
            if (info && !info.isNewer) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"已是最新版本 %@", info.version];
            } else if (info.isNewer) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"发现新版本 %@", info.version];
            } else {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"仓库 %@", [LCUpdaterSelfUpdate sharedUpdater].repositoryFullName];
            }
            cell.detailTextLabel.numberOfLines = 2;
            cell.selectionStyle = _checkingUpdate ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"inst"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"inst"];
        }
        LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        cell.textLabel.text = @"立即更新";
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"下载并替换为 %@", info.version ?: @"新版本"];
        return cell;
    }
    if (indexPath.section == 2) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"float"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"float"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            _floatingSwitch = [[UISwitch alloc] init];
            [_floatingSwitch addTarget:self action:@selector(toggleFloating:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = _floatingSwitch;
        }
        cell.textLabel.text = @"显示悬浮按钮";
        cell.detailTextLabel.text = @"默认关闭，入口是应用列表里的图标";
        cell.detailTextLabel.numberOfLines = 2;
        if (!_floatingSwitch && [cell.accessoryView isKindOfClass:[UISwitch class]]) {
            _floatingSwitch = (UISwitch *)cell.accessoryView;
        }
        _floatingSwitch.on = LCUpdaterFloatingButtonEnabled();
        return cell;
    }
    if (indexPath.section == 3) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"clear"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"clear"];
            cell.textLabel.textAlignment = NSTextAlignmentCenter;
        }
        cell.textLabel.text = @"清除 Token";
        cell.textLabel.textColor = [UIColor systemRedColor];
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"t" forIndexPath:indexPath];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (!_field) {
        _field = [[UITextField alloc] initWithFrame:CGRectZero];
        _field.translatesAutoresizingMaskIntoConstraints = NO;
        _field.placeholder = @"ghp_… 或 github_pat_…";
        _field.secureTextEntry = YES;
        _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _field.autocorrectionType = UITextAutocorrectionTypeNo;
        _field.clearButtonMode = UITextFieldViewModeWhileEditing;
        _field.text = [[LCUpdaterService sharedService] gitHubToken];
        [cell.contentView addSubview:_field];
        [NSLayoutConstraint activateConstraints:@[
            [_field.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [_field.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [_field.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
            [_field.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
            [_field.heightAnchor constraintGreaterThanOrEqualToConstant:28]
        ]];
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1 && indexPath.row == 2 && !_checkingUpdate) {
        [self checkPluginUpdate];
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 3) {
        [self persistRepo];
        LCUpdaterPresentPluginUpdate(self);
        return;
    }
    if (indexPath.section == 3) {
        [[LCUpdaterService sharedService] setGitHubToken:nil];
        _field.text = nil;
        [self.navigationController popViewControllerAnimated:YES];
    }
}
- (void)persistRepo {
    NSString *repo = _repoField.text.length ? _repoField.text : LCUpdaterSelfUpdateDefaultRepo;
    [LCUpdaterSelfUpdate sharedUpdater].repositoryFullName = repo;
    _repoField.text = [LCUpdaterSelfUpdate sharedUpdater].repositoryFullName;
}
- (void)checkPluginUpdate {
    [self persistRepo];
    _checkingUpdate = YES;
    _statusMessage = @"正在检查更新…";
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:YES completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_checkingUpdate = NO;
        if (error) {
            controller->_statusMessage = error.localizedDescription;
            [controller.tableView reloadData];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"检查更新失败"
                                                                           message:error.localizedDescription
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [controller presentViewController:alert animated:YES completion:nil];
            return;
        }
        if (info.isNewer) {
            controller->_statusMessage = [NSString stringWithFormat:@"发现新版本 %@。", info.version];
            [controller.tableView reloadData];
            LCUpdaterPresentPluginUpdate(controller);
            return;
        }
        controller->_statusMessage = [NSString stringWithFormat:@"已是最新版本 %@。", LCUpdaterVersion];
        [controller.tableView reloadData];
    }];
}
- (void)toggleFloating:(UISwitch *)sender {
    LCUpdaterSetFloatingButtonEnabled(sender.isOn);
}
- (void)save {
    [[LCUpdaterService sharedService] setGitHubToken:_field.text];
    [self persistRepo];
    [self.navigationController popViewControllerAnimated:YES];
}
@end

#pragma mark - Sources tab

@interface LCUpdaterSourcesViewController : UITableViewController
@end

@implementation LCUpdaterSourcesViewController {
    LCUpdaterSnapshot *_snapshot;
    UIRefreshControl *_refresh;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"源管理";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", @"关闭", self, @selector(close));
    UIBarButtonItem *add = LCSymbolBarItem(@"plus", @"添加", self, @selector(addSource));
    UIBarButtonItem *settings = LCSymbolBarItem(@"gearshape", @"设置", self, @selector(openToken));
    self.navigationItem.rightBarButtonItems = @[add, settings];
    [self.tableView registerClass:[LCUpdaterSourceCell class] forCellReuseIdentifier:@"src"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:@"LCUpdaterSnapshotDidRefresh" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sourcesChanged) name:@"LCUpdaterSourcesDidChange" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    [self refreshSelfUpdateBanner];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header) {
        CGFloat width = self.tableView.bounds.size.width;
        if (fabs(header.frame.size.width - width) > 0.5) {
            header.frame = CGRectMake(0, 0, width, header.frame.size.height);
            self.tableView.tableHeaderView = header;
        }
    }
}
- (void)selfUpdateChanged {
    [self refreshSelfUpdateBanner];
}
- (void)refreshSelfUpdateBanner {
    UIView *banner = LCUpdaterMakeSelfUpdateBanner(self, self.tableView.bounds.size.width ?: self.view.bounds.size.width);
    self.tableView.tableHeaderView = banner;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)openToken {
    LCUpdaterTokenViewController *page = [[LCUpdaterTokenViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [self.navigationController pushViewController:page animated:YES];
}
- (void)addSource {
    LCUpdaterAddSourceViewController *page = [[LCUpdaterAddSourceViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)sourcesChanged {
    [self manualRefresh];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    [_refresh endRefreshing];
    [self.tableView reloadData];
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LCUpdaterSnapshotDidRefresh" object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 1;
    }
    if (section == 1) {
        NSUInteger count = _snapshot.jsonStatuses.count;
        return count > 0 ? (NSInteger)count : 1;
    }
    NSUInteger count = _snapshot.gitHubStatuses.count;
    return count > 0 ? (NSInteger)count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return @"状态";
    }
    if (section == 1) {
        return @"JSON 软件源";
    }
    return @"GitHub 仓库";
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        NSString *token = [[LCUpdaterService sharedService] gitHubToken];
        NSString *refresh = _snapshot.refreshedAt ? [NSString stringWithFormat:@"上次刷新：%@", LCFormatDate(_snapshot.refreshedAt)] : @"尚未刷新";
        return [NSString stringWithFormat:@"%@\nGitHub Token：%@", refresh, token.length ? @"已配置" : @"未配置（每小时限 60 次）"];
    }
    if (section == 2) {
        return @"点按仓库可查看 Releases，或将其绑定到已安装应用的包名，以便参与更新检查。";
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"st"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"st"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        NSUInteger json = _snapshot.jsonStatuses.count;
        NSUInteger gh = _snapshot.gitHubStatuses.count;
        cell.textLabel.text = [NSString stringWithFormat:@"%lu 个 JSON 源 · %lu 个 GitHub 仓库", (unsigned long)json, (unsigned long)gh];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"软件库 %lu 个应用 · %lu 个可更新",
                                     (unsigned long)_snapshot.library.count, (unsigned long)_snapshot.updateCount];
        return cell;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (items.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        BOOL json = indexPath.section == 1;
        [empty configureSymbol:json ? @"doc.text" : @"chevron.left.forwardslash.chevron.right"
                         title:json ? @"还没有 JSON 软件源" : @"还没有 GitHub 仓库"
                        detail:@"添加后即可浏览应用、检查更新。"
                   actionTitle:@"添加源"];
        __weak typeof(self) weakSelf = self;
        empty.actionHandler = ^{
            [weakSelf addSource];
        };
        return empty;
    }
    LCUpdaterSourceCell *cell = [tableView dequeueReusableCellWithIdentifier:@"src" forIndexPath:indexPath];
    LCSourceStatus *status = items[indexPath.row];
    cell.titleLabel.text = status.name;
    BOOL github = indexPath.section == 2;
    [cell setTypeBadge:github ? @"GitHub" : @"JSON" color:github ? [UIColor systemPurpleColor] : [UIColor systemBlueColor]];
    [cell setHealthy:status.errorMessage.length == 0];
    NSMutableArray *lines = [NSMutableArray array];
    if (status.url.absoluteString.length) {
        [lines addObject:status.url.absoluteString];
    }
    NSMutableArray *meta = [NSMutableArray array];
    [meta addObject:[NSString stringWithFormat:@"%lu 个应用", (unsigned long)status.appCount]];
    if (status.usedCache) {
        [meta addObject:@"缓存"];
    }
    if (status.lastRefresh) {
        [meta addObject:[NSString stringWithFormat:@"刷新于 %@", LCFormatDate(status.lastRefresh)]];
    }
    if (status.boundBundleIdentifier.length) {
        [meta addObject:[NSString stringWithFormat:@"已绑定 %@", status.boundBundleIdentifier]];
    }
    if (meta.count) {
        [lines addObject:[meta componentsJoinedByString:@" · "]];
    }
    if (status.errorMessage.length) {
        [lines addObject:status.errorMessage];
    }
    cell.detailLabel.text = [lines componentsJoinedByString:@"\n"];
    cell.detailLabel.textColor = status.errorMessage.length ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        return NO;
    }
    NSArray *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    return items.count > 0;
}
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) {
        return;
    }
    if (indexPath.section == 1) {
        LCSourceStatus *status = _snapshot.jsonStatuses[indexPath.row];
        [[LCUpdaterService sharedService] removeJSONSourceURL:status.url];
    } else if (indexPath.section == 2) {
        LCSourceStatus *status = _snapshot.gitHubStatuses[indexPath.row];
        LCGitHubRepo *repo = nil;
        for (LCGitHubRepo *item in [[LCUpdaterService sharedService] gitHubRepos]) {
            if ([item.fullName isEqualToString:status.gitHubFullName]) {
                repo = item;
                break;
            }
        }
        if (repo) {
            [[LCUpdaterService sharedService] removeGitHubRepo:repo];
        }
    }
    [self manualRefresh];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 2) {
        NSArray<LCSourceStatus *> *items = _snapshot.gitHubStatuses;
        if (indexPath.row >= (NSInteger)items.count) {
            return;
        }
        LCSourceStatus *status = items[indexPath.row];
        LCSourceApp *app = nil;
        for (LCSourceApp *item in _snapshot.library) {
            if (item.isGitHub && [item.gitHubFullName isEqualToString:status.gitHubFullName]) {
                app = item;
                break;
            }
        }
        LCGitHubRepo *repo = nil;
        for (LCGitHubRepo *item in [[LCUpdaterService sharedService] gitHubRepos]) {
            if ([item.fullName isEqualToString:status.gitHubFullName]) {
                repo = item;
                break;
            }
        }
        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:status.name
                                                                       message:status.gitHubFullName
                                                                preferredStyle:UIAlertControllerStyleActionSheet];
        if (app.versions.count) {
            __weak typeof(self) weakSelf = self;
            [sheet addAction:[UIAlertAction actionWithTitle:@"查看 Releases" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                LCUpdaterSourcesViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                                    installed:nil
                                                                                                     versions:app.versions];
                [controller.navigationController pushViewController:page animated:YES];
            }]];
        }
        if (repo) {
            __weak typeof(self) weakSelf = self;
            [sheet addAction:[UIAlertAction actionWithTitle:@"绑定已安装应用" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                LCUpdaterSourcesViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                NSArray *installed = [[LCUpdaterService sharedService] scanInstalledApps];
                LCUpdaterBindViewController *page = [[LCUpdaterBindViewController alloc] initWithRepo:repo installed:installed];
                [controller.navigationController pushViewController:page animated:YES];
            }]];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        UIPopoverPresentationController *popover = sheet.popoverPresentationController;
        popover.sourceView = tableView;
        popover.sourceRect = [tableView rectForRowAtIndexPath:indexPath];
        [self presentViewController:sheet animated:YES completion:nil];
        return;
    }
    if (indexPath.section == 1) {
        NSArray<LCSourceStatus *> *items = _snapshot.jsonStatuses;
        if (indexPath.row >= (NSInteger)items.count) {
            return;
        }
        LCSourceStatus *status = items[indexPath.row];
        NSMutableArray<LCSourceApp *> *apps = [NSMutableArray array];
        for (LCSourceApp *item in _snapshot.library) {
            if (!item.isGitHub && [item.sourceURL.absoluteString isEqualToString:status.url.absoluteString]) {
                [apps addObject:item];
            }
        }
        if (apps.count == 1) {
            LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:apps[0].name
                                                                                                installed:nil
                                                                                                 versions:apps[0].versions];
            [self.navigationController pushViewController:page animated:YES];
            return;
        }
        if (apps.count > 1) {
            UIAlertController *sheet = [UIAlertController alertControllerWithTitle:status.name
                                                                           message:@"选择要查看的应用"
                                                                    preferredStyle:UIAlertControllerStyleActionSheet];
            __weak typeof(self) weakSelf = self;
            for (LCSourceApp *app in apps) {
                [sheet addAction:[UIAlertAction actionWithTitle:app.name style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                    LCUpdaterSourcesViewController *controller = weakSelf;
                    if (!controller) {
                        return;
                    }
                    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                                        installed:nil
                                                                                                         versions:app.versions];
                    [controller.navigationController pushViewController:page animated:YES];
                }]];
            }
            [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
            sheet.popoverPresentationController.sourceView = tableView;
            sheet.popoverPresentationController.sourceRect = [tableView rectForRowAtIndexPath:indexPath];
            [self presentViewController:sheet animated:YES completion:nil];
        }
    }
}
@end

#pragma mark - Overlay + pill

@interface LCUpdaterUI ()
@property (nonatomic, strong) LCUpdaterPassThroughWindow *window;
@property (nonatomic, strong) UIView *pill;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *badge;
@property (nonatomic, assign) BOOL hiddenUntilRelaunch;
@property (nonatomic, assign) NSUInteger badgeCount;
@end

@implementation LCUpdaterUI

+ (instancetype)sharedUI {
    static LCUpdaterUI *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterUI alloc] init];
    });
    return instance;
}

- (void)installOverlay {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self installOverlay];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    if (!LCUpdaterFloatingButtonEnabled()) {
        [self removeOverlay];
        return;
    }
    if (self.hiddenUntilRelaunch) {
        return;
    }
    UIWindowScene *scene = LCUpdaterActiveScene();
    if (!scene) {
        return;
    }
    if (_window && _window.windowScene != scene) {
        _window.hidden = YES;
        _window.rootViewController = nil;
        _window = nil;
        _pill = nil;
    }
    if (!_window) {
        LCUpdaterPassThroughWindow *window = [[LCUpdaterPassThroughWindow alloc] initWithWindowScene:scene];
        window.frame = scene.coordinateSpace.bounds;
        window.backgroundColor = UIColor.clearColor;
        window.windowLevel = UIWindowLevelNormal + 75;
        UIViewController *root = [[UIViewController alloc] init];
        LCUpdaterPassThroughView *view = [[LCUpdaterPassThroughView alloc] initWithFrame:window.bounds];
        view.backgroundColor = UIColor.clearColor;
        view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        root.view = view;
        window.rootViewController = root;
        _window = window;
        [self buildPillInView:view];
        window.hidden = NO;
    } else {
        [self layoutPillInBounds:_window.bounds animated:NO];
    }
}

- (void)buildPillInView:(UIView *)view {
    UIView *pill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 92, kPillHeight)];
    if (@available(iOS 13.0, *)) {
        UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
        blur.frame = pill.bounds;
        blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        blur.layer.cornerRadius = kPillHeight / 2.0;
        blur.clipsToBounds = YES;
        [pill addSubview:blur];
    } else {
        pill.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.72];
    }
    pill.layer.cornerRadius = kPillHeight / 2.0;
    pill.layer.shadowColor = [UIColor blackColor].CGColor;
    pill.layer.shadowOpacity = 0.22;
    pill.layer.shadowRadius = 8;
    pill.layer.shadowOffset = CGSizeMake(0, 2);
    pill.userInteractionEnabled = YES;

    UILabel *title = [[UILabel alloc] init];
    title.text = @"更新";
    title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    title.textAlignment = NSTextAlignmentCenter;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [pill addSubview:title];

    UILabel *badge = [[UILabel alloc] init];
    badge.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightBold];
    badge.textColor = UIColor.whiteColor;
    badge.backgroundColor = [UIColor systemRedColor];
    badge.textAlignment = NSTextAlignmentCenter;
    badge.layer.cornerRadius = 9;
    badge.clipsToBounds = YES;
    badge.hidden = YES;
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    [pill addSubview:badge];

    [NSLayoutConstraint activateConstraints:@[
        [title.centerXAnchor constraintEqualToAnchor:pill.centerXAnchor constant:-4],
        [title.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor],
        [badge.leadingAnchor constraintEqualToAnchor:title.trailingAnchor constant:4],
        [badge.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [badge.heightAnchor constraintEqualToConstant:18],
        [badge.widthAnchor constraintGreaterThanOrEqualToConstant:18],
        [badge.trailingAnchor constraintLessThanOrEqualToAnchor:pill.trailingAnchor constant:-8]
    ]];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(presentManager)];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    hold.minimumPressDuration = 0.75;
    hold.allowableMovement = 8;
    [pill addGestureRecognizer:tap];
    [pill addGestureRecognizer:pan];
    [pill addGestureRecognizer:hold];
    [view addSubview:pill];
    _pill = pill;
    _titleLabel = title;
    _badge = badge;
    [self updateBadgeLabel];
    [self layoutPillInBounds:view.bounds animated:NO];
}

- (void)layoutPillInBounds:(CGRect)bounds animated:(BOOL)animated {
    if (!_pill) {
        return;
    }
    UIEdgeInsets insets = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) {
        insets = _window.safeAreaInsets;
    }
    CGFloat width = 96;
    if (_badgeCount > 0) {
        width = _badgeCount > 9 ? 108 : 100;
    }
    CGFloat height = kPillHeight;
    CGFloat minY = insets.top + kPillMargin;
    CGFloat maxY = CGRectGetHeight(bounds) - insets.bottom - height - kPillMargin;
    if (maxY < minY) {
        maxY = minY;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL snapRight = YES;
    if ([defaults objectForKey:kPillSideKey]) {
        snapRight = [defaults boolForKey:kPillSideKey];
    }
    CGFloat y = [defaults objectForKey:kPillYKey] ? [defaults floatForKey:kPillYKey] : (minY + (maxY - minY) * 0.28);
    y = MIN(MAX(y, minY), maxY);
    CGFloat x = snapRight ? (CGRectGetWidth(bounds) - insets.right - width - kPillMargin) : (insets.left + kPillMargin);
    CGRect frame = CGRectMake(x, y, width, height);
    void (^apply)(void) = ^{
        self.pill.frame = frame;
    };
    if (animated) {
        [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.4 options:UIViewAnimationOptionCurveEaseInOut animations:apply completion:nil];
    } else {
        apply();
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *view = _window.rootViewController.view;
    if (!view || !_pill) {
        return;
    }
    CGPoint translation = [pan translationInView:view];
    if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint center = _pill.center;
        center.x += translation.x;
        center.y += translation.y;
        _pill.center = center;
        [pan setTranslation:CGPointZero inView:view];
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGRect bounds = view.bounds;
        BOOL snapRight = _pill.center.x > CGRectGetMidX(bounds);
        [[NSUserDefaults standardUserDefaults] setBool:snapRight forKey:kPillSideKey];
        [[NSUserDefaults standardUserDefaults] setFloat:(float)_pill.frame.origin.y forKey:kPillYKey];
        [[NSUserDefaults standardUserDefaults] synchronize];
        [self layoutPillInBounds:bounds animated:YES];
    }
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) {
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"隐藏更新按钮"
                                                                   message:@"本次启动期间不再显示悬浮按钮。重新打开 LiveContainer 后会再出现。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"隐藏" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        [weakSelf hidePillUntilNextLaunch];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    UIViewController *host = LCUpdaterHostTopViewController();
    if (host) {
        [host presentViewController:alert animated:YES completion:nil];
    }
}

- (void)removeOverlay {
    _window.hidden = YES;
    _window.rootViewController = nil;
    _window = nil;
    _pill = nil;
    _titleLabel = nil;
    _badge = nil;
}

- (void)hidePillUntilNextLaunch {
    self.hiddenUntilRelaunch = YES;
    [self removeOverlay];
}

- (void)reloadOverlayPreference {
    if (LCUpdaterFloatingButtonEnabled()) {
        self.hiddenUntilRelaunch = NO;
        [self installOverlay];
    } else {
        [self removeOverlay];
    }
}

- (void)updateBadgeWithSnapshot:(LCUpdaterSnapshot *)snapshot {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateBadgeWithSnapshot:snapshot];
        });
        return;
    }
    _badgeCount = snapshot.updateCount;
    [self updateBadgeLabel];
    LCUpdaterUpdateEntryRemark(_badgeCount);
    if (_pill && _window) {
        [self layoutPillInBounds:_window.bounds animated:YES];
    }
}

- (void)updateBadgeLabel {
    if (!_badge) {
        return;
    }
    if (_badgeCount == 0) {
        _badge.hidden = YES;
        _badge.text = nil;
    } else {
        _badge.hidden = NO;
        _badge.text = _badgeCount > 99 ? @"99+" : [NSString stringWithFormat:@" %lu ", (unsigned long)_badgeCount];
    }
}

- (void)presentManager {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self presentManager];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    UIViewController *host = LCUpdaterHostTopViewController();
    if (!host) {
        return;
    }
    if ([host.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [host.tabBarController.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) {
        return;
    }
    UITabBarController *tabs = [self makeTabBar];
    tabs.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        if (tabs.sheetPresentationController) {
            tabs.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
            tabs.sheetPresentationController.prefersGrabberVisible = YES;
        }
    }
    [host presentViewController:tabs animated:YES completion:nil];
    if (![LCUpdaterService sharedService].latestSnapshot) {
        [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
            [[NSNotificationCenter defaultCenter] postNotificationName:@"LCUpdaterSnapshotDidRefresh" object:snapshot];
        }];
    }
    [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:NO completion:nil];
}

- (UITabBarController *)makeTabBar {
    UITabBarController *tabs = [[UITabBarController alloc] init];
    tabs.restorationIdentifier = @"LCUpdaterRoot";
    LCUpdaterUpdatesViewController *updates = [[LCUpdaterUpdatesViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    LCUpdaterBrowseViewController *browse = [[LCUpdaterBrowseViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    LCUpdaterSourcesViewController *sources = [[LCUpdaterSourcesViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UIImage *img0 = [UIImage systemImageNamed:@"arrow.down.circle"];
    UIImage *img1 = [UIImage systemImageNamed:@"square.grid.2x2"];
    UIImage *img2 = [UIImage systemImageNamed:@"tray.full"];
    updates.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"更新" image:img0 tag:0];
    browse.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"软件库" image:img1 tag:1];
    sources.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"源管理" image:img2 tag:2];
    UINavigationController *n1 = [[UINavigationController alloc] initWithRootViewController:updates];
    UINavigationController *n2 = [[UINavigationController alloc] initWithRootViewController:browse];
    UINavigationController *n3 = [[UINavigationController alloc] initWithRootViewController:sources];
    n1.navigationBar.prefersLargeTitles = YES;
    n2.navigationBar.prefersLargeTitles = YES;
    n3.navigationBar.prefersLargeTitles = YES;
    tabs.viewControllers = @[n1, n2, n3];
    if (_badgeCount > 0) {
        updates.tabBarItem.badgeValue = [NSString stringWithFormat:@"%lu", (unsigned long)_badgeCount];
    }
    return tabs;
}

@end
