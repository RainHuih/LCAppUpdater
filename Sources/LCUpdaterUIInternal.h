// LCAppUpdater — internal UI declarations shared across split UI files.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import "LCUpdaterUI.h"
#import <stdatomic.h>
#import "LCUpdaterBrowsePolicy.h"
#import "LCUpdaterCardHeightPolicy.h"
#import "LCUpdaterCollapsePolicy.h"
#import "LCUpdaterHitPolicy.h"
#import "LCUpdaterEntry.h"
#import "LCUpdaterAppDownloads.h"
#import "LCUpdaterAutoCheckPolicy.h"
#import "LCUpdaterBatchPolicy.h"
#import "LCUpdaterChangelogHighlightPolicy.h"
#import "LCUpdaterMarkdownPolicy.h"
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterDevWhitelistPolicy.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterFileHashPolicy.h"
#import "LCUpdaterDiagnosticsPolicy.h"
#import "LCUpdaterDownloadSpeedPolicy.h"
#import "LCUpdaterFallbackPolicy.h"
#import "LCUpdaterGistSync.h"
#import "LCUpdaterRangeDownloadPolicy.h"
#import "LCUpdaterBadgePolicy.h"
#import "LCUpdaterTabCapsulePolicy.h"
#import "LCUpdaterFollowPolicy.h"
#import "LCUpdaterIPAInfo.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterNotifications.h"
#import "LCUpdaterBackgroundDownloadPolicy.h"
#import "LCUpdaterPresentationPolicy.h"
#import "LCUpdaterRingPolicy.h"
#import "LCUpdaterTweakConflictPolicy.h"
#import "LCUpdaterReleaseAliasPolicy.h"
#import "LCUpdaterRollbackPolicy.h"
#import "LCUpdaterStoragePolicy.h"
#import "LCUpdaterPreferenceStorage.h"
#import "LCUpdaterService.h"
#import "LCUpdaterSnapshotSignature.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterTargetAdapter.h"
#import "LCUpdaterTokenStore.h"
#import "LCUpdaterTranslation.h"
#import "LCUpdaterUnlockPolicy.h"
#import "LCUpdaterTweaks.h"
#import "LCUpdaterUserDefaultsStorage.h"
#import "LCUpdaterVersionOrder.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <sys/stat.h>
#import <sys/utsname.h>

NS_ASSUME_NONNULL_BEGIN

/// Action-pill color semantics (Hui 2026-12-25): Primary =
/// Update (solid blue), Secondary = Install (light blue),
/// Reinstall = light orange, Neutral = Manage/other (gray).
/// Colors live in one helper in LCUpdaterUI.m; call sites pick
/// a style, never hand-write the colors.
typedef NS_ENUM(NSInteger, LCPillStyle) {
    LCPillStylePrimary = 0,
    LCPillStyleSecondary,
    LCPillStyleNeutral,
    LCPillStyleReinstall
};
/// v3 design tokens (SPEC-v3, Hui 2026-12-30): paper +
/// ink + purple accent; dark mode inverts the same layout.
UIColor *LCUpdaterPaperColor(void);
UIColor *LCUpdaterSurfaceColor(void);
UIColor *LCUpdaterInkColor(void);
/// Color tokens (SPEC-v3 2026-12-31, Hui: same element,
/// same color). One definition in LCUpdaterUI.m, every
/// page references these; no page-level hard-coded colors.
/// Light / dark pairs per SPEC dark-token table.
UIColor *LCUpdaterAccentColor(void);       // #5E5CE6 / #B8ADFF text+icon
UIColor *LCUpdaterAccentSolidColor(void);  // #5E5CE6 both (on white/hero)
UIColor *LCUpdaterAccentFillColor(void);   // #E9E5FF / #3A3454 selected+primary fill
UIColor *LCUpdaterNeutralFillColor(void);  // #EFEDE8 / #2C2C2E search/chip/secondary fill
UIColor *LCUpdaterSecondaryTextColor(void);// #8A8A94 / #98989F
UIColor *LCUpdaterSuccessTextColor(void);  // #1D9E57 / #30D158
UIColor *LCUpdaterSuccessFillColor(void);  // #E5F6EC / #123524
UIColor *LCUpdaterDangerColor(void);       // #FF453A both, badge red too
UIColor *LCUpdaterWarningBadgeFillColor(void); // #FFF1DE / #3A2A12
UIColor *LCUpdaterWarningBadgeTextColor(void); // #C93400 / #FFB340
UIColor *LCUpdaterSwitchOnColor(void);     // #30D158
UIColor *LCUpdaterSwitchOffColor(void);    // #DDD9D2 / #39393D
/// Function icon-tile colors (same function, same color;
/// app brand icons excluded). Tile purple is the only
/// #7C5CFF use besides the hero gradient.
UIColor *LCUpdaterTilePurpleColor(void);   // download/update/check/add
UIColor *LCUpdaterTileOrangeColor(void);   // key/password/ignore
UIColor *LCUpdaterTileBlueColor(void);     // cloud/link/copy/file
UIColor *LCUpdaterTileYellowColor(void);   // follow
UIColor *LCUpdaterTilePinkColor(void);
UIColor *LCUpdaterTileCyanColor(void);
UIColor *LCUpdaterHeroGradientEndColor(void); // #BF5AF2
void LCUpdaterStyleSwitch(UISwitch *toggle);
/// One density tier (Hui 2026-12-31 A full-large):
/// icon44/name16/round36/title28/row60/switch52x32
/// everywhere; Small names alias Large values.
extern const CGFloat kLCDensityLargeIcon;    // 44
extern const CGFloat kLCDensityLargeName;    // 16
extern const CGFloat kLCDensityLargeRound;   // 36
extern const CGFloat kLCDensityLargeTitle;   // 28
extern const CGFloat kLCDensityLargeRow;     // 60
extern const CGFloat kLCDensitySmallIcon;    // 44 (alias)
extern const CGFloat kLCDensitySmallName;    // 16 (alias)
extern const CGFloat kLCDensitySmallSub;     // 12
extern const CGFloat kLCDensitySmallRound;   // 36 (alias)
extern const CGFloat kLCDensitySmallTitle;   // 28 (alias)
extern const CGFloat kLCDensitySmallRow;     // 60 (alias)
extern const CGFloat kLCDensitySmallSearch;  // 40 (alias)
extern const CGFloat kLCPageMargin;          // 16 left/right line
/// v3 unified section header: 15/700 ink at page margin,
/// group gap handled by delegate height (36 titled).
UIView * _Nullable LCUpdaterSectionHeaderView(NSString * _Nullable title);
UIView * _Nullable LCUpdaterSectionHeaderViewWithTrailing(
    NSString * _Nullable title, NSString * _Nullable trailing);
/// Prototype hairline #ECEAE4 (dark: white 12%).
UIColor *LCUpdaterSeparatorColor(void);
/// Prototype list container: plain style (set at init),
/// paper background, hairline separators inset 16/16,
/// no section top padding. Call from viewDidLoad.
void LCUpdaterApplyPrototypeTableStyle(UITableView *tableView);
/// Prototype page header: kicker 12/700 ls1.4 purple,
/// title 28/800, meta 12 secondary; margins 16, top 20.
/// Update texts via LCUpdaterUpdatePageHeader.
UIView *LCUpdaterPageHeaderView(NSString * _Nullable kicker,
                                NSString * _Nullable title,
                                NSString * _Nullable meta);
/// Same header with caller top/bottom insets (Updates
/// inbox tightens both against prototype screen0;
/// other pages keep the default 12/4 above).
/// Small-tier variant: title 24, secondary pages.
UIView *LCUpdaterPageHeaderViewSmall(
    NSString * _Nullable kicker,
    NSString * _Nullable title,
    NSString * _Nullable meta);
UIView *LCUpdaterPageHeaderViewWithTitleSize(
    NSString * _Nullable kicker,
    NSString * _Nullable title,
    NSString * _Nullable meta,
    CGFloat topInset, CGFloat bottomInset,
    CGFloat titleSize);
UIView *LCUpdaterPageHeaderViewWithInsets(
    NSString * _Nullable kicker,
    NSString * _Nullable title,
    NSString * _Nullable meta,
    CGFloat topInset, CGFloat bottomInset);
void LCUpdaterInstallSecondaryPageHeader(
    UIViewController *controller);
void LCUpdaterUpdatePageHeader(UIView *header,
                               NSString * _Nullable kicker,
                               NSString * _Nullable title,
                               NSString * _Nullable meta);
/// v3 search field: h40 r16 surface fill (embedded bars
/// get the height; nav search keeps system height).
void LCUpdaterStyleSearchBar(UISearchBar *bar);
/// v3 round main action 36 (secondary 32): icon-only, verb in
/// accessibilityLabel. Symbol/colors from title+style.
UIButton *LCUpdaterMakeRoundActionButton(void);
UIButton *LCUpdaterMakeRoundActionButtonWithSize(CGFloat size);
void LCUpdaterStyleRoundActionButton(UIButton *button,
                                     NSString *title,
                                     LCPillStyle style);
/// Explicit-symbol variant (Self arrow.clockwise /
/// Unmatched link, Hui 2026-12-31); style picks colors.
void LCUpdaterStyleRoundActionButtonWithSymbol(
    UIButton *button, NSString *symbol, LCPillStyle style);
extern const CGFloat kCellMargin;
extern const CGFloat kCellPaddingY;
extern const CGFloat kTextButtonGap;
extern const CGFloat kIconTextGap;

/// Untitled inset-grouped sections: no default header/footer
/// padding (Settings gap mechanism, Hui 2026-12-26) — nil
/// header/footer views with 8/2 heights. Expand inside the
/// @implementation of a table controller whose sections are
/// all untitled; section/row counts stay per-controller.
#define LC_UPDATER_UNTITLED_SECTION_DELEGATE \
    - (UIView *)tableView:(UITableView *)tableView \
        viewForHeaderInSection:(NSInteger)section { \
        (void)tableView; (void)section; \
        return nil; \
    } \
    - (UIView *)tableView:(UITableView *)tableView \
        viewForFooterInSection:(NSInteger)section { \
        (void)tableView; (void)section; \
        return nil; \
    } \
    - (CGFloat)tableView:(UITableView *)tableView \
        heightForHeaderInSection:(NSInteger)section { \
        (void)tableView; (void)section; \
        return 8; \
    } \
    - (CGFloat)tableView:(UITableView *)tableView \
        heightForFooterInSection:(NSInteger)section { \
        (void)tableView; (void)section; \
        return 2; \
    }

/// Host tab-bar hook adapter (LCUpdaterUIHookAdapter.m): the
/// only file allowed to replace host method implementations.
/// The flag is the atomic hot-path gate kept in step by
/// syncNativeTab; installers are idempotent. Hooks only
/// filter/redirect while Hide Tweaks is on; plain Sources
/// Overlay passes host setters through untouched.
extern _Atomic BOOL LCUpdaterHideTweaksActiveFlag;
void LCUpdaterInstallNativeTabSwizzle(void);
void LCUpdaterInstallSelectionGuardForHostClass(Class _Nonnull hostClass);

@interface LCUpdaterUI (HideTweaksGuard)
/// Hide Tweaks selection guard: SwiftUI may select the
/// (filtered-out) Tweaks tab right after a rebuild; land on
/// Sources instead. Index setter passes through (index
/// meaning differs across host representations).
- (id _Nullable)guardedSelectedTab:(id _Nullable)tab
                           forHost:(UITabBarController * _Nonnull)host;
- (NSUInteger)guardedSelectedIndex:(NSUInteger)index
                           forHost:(UITabBarController * _Nonnull)host;
- (UIViewController * _Nullable)guardedSelectedViewController:
    (UIViewController * _Nullable)controller
    forHost:(UITabBarController * _Nonnull)host;
/// Sources Overlay + Hide Tweaks: filter the host Tweaks tab
/// out of an incoming setter list synchronously, so a SwiftUI
/// rebuild never renders it for a frame (poll reconcile is
/// only the backstop). nil = pass through unchanged.
- (NSArray * _Nullable)overlayFilteredNativeTabs:(NSArray * _Nullable)incoming
                                         forHost:(UITabBarController * _Nonnull)tabs;
- (NSArray<UIViewController *> * _Nullable)overlayFilteredNativeTabControllers:
    (NSArray<UIViewController *> * _Nullable)incoming
    forHost:(UITabBarController * _Nonnull)tabs;
@end
extern const CGFloat kActionPillWidth;
extern const CGFloat kActionPillHeight;
extern const CGFloat kActionPillRadius;
/// Pill button with press feedback + expanded hit area
/// (implemented in LCUpdaterUI.m).
@interface LCUpdaterActionButton : UIButton
@end
extern const CGFloat kCurrentBadgeWidth;
extern const CGFloat kCurrentBadgeHeight;
@interface LCUpdaterCardAction : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) UIAlertActionStyle style;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, copy, nullable) void (^handler)(LCUpdaterCardAction *action);
+ (instancetype)actionWithTitle:(NSString * _Nonnull)title
                          style:(UIAlertActionStyle)style
                        handler:(void (^ _Nullable)(LCUpdaterCardAction *action))handler;
@end
@interface LCUpdaterCardAlertController : UIViewController
@property (nonatomic, copy, nullable) NSString *message;
@property (nonatomic, strong, readonly) NSArray<LCUpdaterCardAction *> *actions;
@property (nonatomic, strong, readonly, nullable) NSArray<UITextField *> *textFields;
@property (nonatomic, strong, nullable) LCUpdaterCardAction *preferredAction;
+ (instancetype)alertControllerWithTitle:(NSString * _Nonnull)title
                                 message:(NSString * _Nullable)message
                          preferredStyle:(UIAlertControllerStyle)style;
- (void)addAction:(LCUpdaterCardAction *)action;
- (void)addTextFieldWithConfigurationHandler:(void (^ _Nonnull)(UITextField * _Nonnull textField))handler;
/// Dropped presentation cleanup: clear action handlers
/// without running them (breaks handler->alert cycles).
- (void)lc_discardWithoutResolving;
@end
@interface LCUpdaterTweakSourceViewController : UIViewController <UIAdaptivePresentationControllerDelegate>
- (instancetype)initWithItem:(LCUpdaterTweakItem * _Nonnull)item
                  presetKind:(nullable NSString *)kind
                   presetURL:(nullable NSString *)url
                  presetRepo:(nullable NSString *)repo;
/// Version of the tweak just imported from this source (1.5.14): recorded
/// on save so the first update check compares against it instead of
/// treating the unknown version as an update.
@property (nonatomic, copy, nullable) NSString *presetInstalledVersion;
/// Asset the tweak was just imported from (unified GitHub
/// import): prefilled so saving binds that exact .dylib/.deb
/// instead of re-resolving by file name.
@property (nonatomic, copy, nullable) NSString *presetAssetName;
/// Sibling dylibs extracted from the same multi-dylib .deb:
/// saving binds the same source to every one of them (one
/// prompt for the whole package), instead of leaving all but
/// the first unbound. Items that already have a source keep it.
@property (nonatomic, copy, nullable) NSArray<LCUpdaterTweakItem *> *additionalItems;
@property (nonatomic, copy, nullable) void (^onSaved)(void);
/// Called when the editor is dismissed either way (1.5.15): the import
/// flow chains its restart prompt behind this, so cancelling the editor
/// does not swallow the prompt. 1.5.16: also fires when the sheet is
/// dismissed interactively (swipe down), via the presentation controller
/// delegate — that path used to skip every callback.
@property (nonatomic, copy, nullable) void (^onDismissed)(void);
@end
@interface LCUpdaterTweakManageViewController : UITableViewController
- (instancetype)initWithItem:(LCUpdaterTweakItem * _Nonnull)item onChange:(nullable void (^)(void))onChange;
- (void)refreshFromDisk;
@end
@interface LCUpdaterTweaksViewController : UITableViewController <UIDocumentPickerDelegate, UISearchBarDelegate, UIGestureRecognizerDelegate>
- (instancetype)initWithFolder:(nullable NSString *)relativeFolderPath;
/// Unified GitHub import entry (Issue #30): prompt for a repo,
/// or run detection/routing for an already-entered one. The
/// Tweaks + menu, the Add Source sheet, and the Import-as-Tweak
/// actions all lead here, so there is one flow to learn.
/// Root "+" menu; native root puts the button beside its
/// search field (beta.15, like Sources), modal uses nav item.
- (void)importFromGitHubTapped;
- (void)importFromGitHubRepo:(nullable NSString *)repo;
@end
@interface LCUpdaterEmptyCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy, nullable) void (^actionHandler)(void);
@property (nonatomic, strong) UIButton *secondaryActionButton;
@property (nonatomic, copy, nullable) void (^secondaryActionHandler)(void);
/// Updates page only: fixed prototype fonts (cap 1.0).
- (void)applyLockedPrototypeDensity;
- (void)setSecondaryActionTitle:(NSString * _Nullable)title
                        handler:(void (^ _Nullable)(void))handler;
/// Opt-in per configuration, like the secondary action: configure
/// hides it again so a reused cell never leaks the list (or its
/// callback) into an unrelated empty state.
- (void)setRecommendedSourcesVisible:(BOOL)visible
                    onSourcesChanged:(void (^ _Nullable)(void))handler;
- (void)configureSymbol:(NSString *)symbol title:(NSString *)title detail:(nullable NSString *)detail actionTitle:(nullable NSString *)actionTitle;
@end
@interface LCUpdaterConfirmInstallViewController : UIViewController <UIAdaptivePresentationControllerDelegate>
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *fromVersion;
@property (nonatomic, copy, nullable) NSString *toVersion;
@property (nonatomic, copy, nullable) NSString *metaLine;
@property (nonatomic, copy, nullable) NSString *ipaInfoLine;
@property (nonatomic, assign) BOOL ipaInfoWarning;
@property (nonatomic, assign) BOOL confirmBlocked;
/// Pre-update backup status (app/tweak/self update): whether the
/// current version is kept for rollback, or honestly that no
/// backup exists. Nil for fresh installs and reinstalls.
@property (nonatomic, copy, nullable) NSString *backupStatus;
@property (nonatomic, assign) BOOL backupStatusWarning;
@property (nonatomic, strong, nullable) NSAttributedString *notesText;
/// Raw (untranslated) notes behind notesText; when set, the sheet
/// auto-translates them like detail/full-notes do (key configured +
/// language differs), replacing the excerpt in place.
@property (nonatomic, copy, nullable) NSString *notesRawText;
@property (nonatomic, copy, nullable) NSString *footnote;
@property (nonatomic, copy) NSString *confirmTitle;
@property (nonatomic, strong, nullable) UIImage *iconImage;
@property (nonatomic, strong, nullable) NSURL *iconURL;
@property (nonatomic, copy, nullable) NSString *placeholderSymbol;
@property (nonatomic, copy, nullable) void (^onConfirm)(void);
@property (nonatomic, copy, nullable) void (^onCancel)(void);
/// Presentation never happened (host busy / failed): resolve as a
/// cancel exactly once, clearing the handlers before onCancel runs so
/// a re-entrant presentation attempt cannot fire it a second time.
- (void)resolveAsCancelledWithoutPresentation;
@end

#define UIAlertController LCUpdaterCardAlertController
#define UIAlertAction LCUpdaterCardAction
NSString * _Nullable LCFormatDate(NSDate * _Nullable date);
NSString * _Nullable LCFormatDateTime(NSDate * _Nullable date);
NSString * _Nullable LCFormatSize(NSNumber * _Nullable size);
/// Last Storage grand total (bytes), cached by the Storage
/// page after a scan so the Settings Diagnostics entry can
/// show a size without scanning disk on render.
static NSString * const LCUpdaterStorageTotalBytesDefaultsKey =
    @"LCUpdaterStorageTotalBytes";
UIButton *LCMakePillButton(NSString *title, LCPillStyle style);
UIButton *LCMakeSizedPill(NSString *title, LCPillStyle style, CGFloat width, CGFloat height, CGFloat radius);
UIButton *LCMakeCTAButton(NSString *title);
/// Header cards and insetGrouped sections share the 16pt
/// inset (4-multiple scale); section inset follows the
/// table's layout margins.
static inline void LCApplyCardSectionInset(UITableView *tableView) {
    tableView.insetsLayoutMarginsFromSafeArea = NO;
    tableView.layoutMargins = UIEdgeInsetsMake(0, 16, 0, 16);
    tableView.directionalLayoutMargins =
        NSDirectionalEdgeInsetsMake(0, 16, 0, 16);
}
UIFont *LCScaledFont(CGFloat size, UIFontWeight weight);
UIFont *LCScaledMono(CGFloat size, UIFontWeight weight);
/// C05: Dynamic Type-scaled height for card/header fixed heights
/// (UIFontMetrics, clamped 0.75x-2x so AX sizes grow without the
/// sheet exploding). NOT for Hui's fixed pill/badge dimensions.
CGFloat LCScaledValue(CGFloat value);
/// Content height of a vertical card stack, summed row by
/// row. Fitting the stack itself (systemLayoutSizeFittingSize)
/// inflates: Fill distribution plus the stack's external
/// top/bottom constraints in a taller sheet stretch the
/// fitted height to the sheet, so the detent stayed tall
/// with a large blank under the buttons (Hui 2026-12-28
/// download card). Rows are measured individually instead.
CGFloat LCUpdaterStackContentHeight(UIStackView *stack, CGFloat width);
CGFloat LCUpdaterStackFrameHeight(UIStackView *stack, CGFloat width);
/// Natural (uncompressed) stack height for card detent
/// fitting. A frame read alone cannot tell natural from
/// compressed: when chromeHeight + frame height fills the
/// view, the stack may be squeezed by its bottom ceiling
/// (pre-measure frame too short, rotation into a taller
/// width at the old detent, Dynamic Type growth), and
/// caching that read locked the detent short (route-D
/// M1). In that case only, the view frame is temporarily
/// grown (on iOS <26 the origin also shifts up by the
/// same amount: the ceiling anchors to the safe-area
/// guide there, and height alone only inflates
/// safeAreaInsets.bottom without moving the guide),
/// layout forced, the stack re-read, and the frame
/// restored before returning — no display frame sees the
/// tall geometry. chromeHeight excludes safe-area top;
/// the helper adds it (the stack top anchors there).
/// *remeasuring guards the recursive
/// viewDidLayoutSubviews the forced layout triggers; the
/// caller owns the flag and must early-return its fitting
/// section while it is set.
CGFloat LCUpdaterStackNaturalHeight(UIViewController *controller,
                                    UIStackView *stack,
                                    CGFloat width,
                                    CGFloat chromeHeight,
                                    BOOL *remeasuring);
void LCUpdaterLogDetentResolve(NSString *name, CGFloat height, CGFloat maximum);
/// Bottom inset a card sheet must reserve below its buttons.
/// iOS 26 page sheets float above the home indicator, yet the
/// sheet view still reports safeAreaInsets.bottom ~= 34:
/// reserving it left a 16+34 blank under every card's buttons
/// (Hui 2026-12-28 screenshots, measured detent = content +
/// 32 + 34). Floating sheets reserve 0 and anchor to the view
/// bottom; older sheets reach the screen bottom and keep the
/// safe-area inset.
CGFloat LCUpdaterCardBottomInset(UIView *view);
NSLayoutYAxisAnchor *LCUpdaterCardBottomAnchor(UIView *view);
/// Content key for card fitting caches: width + Dynamic
/// Type category + label/button text hashes, font sizes
/// and hidden flags under the roots. Shared so every card
/// (incl. SourceEditor, route-D r2 m5) keys alike.
NSString *LCUpdaterFittingCacheKey(NSArray *roots,
                                   CGFloat width,
                                   UITraitCollection *traits);
void LCUpdaterLogCardFit(NSString *name, CGFloat detent,
                         CGFloat content, UIView *view);
void LCSizeTableHeader(UITableView * _Nullable tableView, UIView * _Nullable header);
UIBarButtonItem *LCSymbolBarItem(NSString *symbol, NSString * _Nullable fallbackTitle, id _Nullable target, SEL action);
BOOL LCUpdaterBeginWaitingOperation(NSString *key, id _Nullable alert);
void LCUpdaterConfirmEnableDespiteConflicts(
    UIViewController * _Nullable host,
    NSArray<LCUpdaterTweakConflict *> * _Nullable conflicts,
    void (^ _Nullable proceed)(void), void (^ _Nullable onCancel)(void));
NSAttributedString * _Nullable LCUpdaterConfirmNotesText(NSString * _Nullable rawNotes);
void LCUpdaterDismissWaitingAlert(UIViewController * _Nullable alert,
                                         void (^ _Nullable completion)(void));
void LCUpdaterEndWaitingOperation(id _Nullable alert);
BOOL LCUpdaterIsNativeEmbedded(UIViewController * _Nullable controller);
void LCUpdaterSyncRootNavigationBar(UIViewController * _Nullable controller, BOOL appearing, BOOL animated);
/// Max floating-tab-bar intrusion into hostView (0 when none
/// visible). Bar discovery is cached briefly: layout passes
/// land every frame during push/pop, and re-walking the whole
/// window tree per pass was main-thread drag inside the
/// transition. excludedSubtree bars never count.
CGFloat LCUpdaterTabBarOverlapInView(UIView * _Nullable hostView,
                                     UIView * _Nullable excludedSubtree);
void LCUpdaterForceRedrawView(UIView * _Nullable view);
/// Floating tab capsule (page switcher above the host tab
/// bar). The native container registers its capsule view so
/// the toast and the Tweaks batch bar can measure the real
/// capsule frame instead of hardcoding offsets; geometry
/// decisions live in LCUpdaterTabCapsulePolicy.
void LCUpdaterRegisterTabCapsuleView(UIView * _Nullable view);
/// Whether the capsule is currently faded out for the
/// Tweaks batch bar (which occupies its spot). Toast
/// placement treats that spot as occupied; a detail-push
/// fade-out does not.
void LCUpdaterSetTabCapsuleHiddenForBatchBar(BOOL hidden);
/// Whether the capsule is scroll-hidden (slid away while
/// the user scrolls up). Toast placement ignores it:
/// fixed Y above the resting spot, no jump on scroll.
void LCUpdaterSetTabCapsuleScrollHidden(BOOL hidden);
/// Root pages forward every scrollViewDidScroll here; the
/// live native container turns it into capsule scroll-hide
/// / show. Pages outside the container (modal manager)
/// forward too and are ignored by the handler.
void LCUpdaterTabCapsuleScrollViewDidScroll(
    UIScrollView *scrollView);
/// Posted when the capsule scroll-hides / shows, so a
/// toast already on screen can follow it.
extern NSString *const
    LCUpdaterTabCapsuleScrollVisibilityDidChangeNotification;
/// Distance from hostView's bottom edge to the capsule's
/// bottom edge from container-published layout inputs
/// (deterministic, no view measurement), or 0 when no
/// capsule is registered / inputs unpublished.
CGFloat LCUpdaterTabCapsuleBottomOffsetInView(
    UIView * _Nullable hostView);
/// Capsule resting rect in hostView coordinates (model
/// center + bounds, hide transform excluded), or
/// CGRectNull when no registered capsule shares
/// hostView's hierarchy.
CGRect LCUpdaterTabCapsuleRestingRectInView(
    UIView * _Nullable hostView);
/// Toast bottom constraint constant for a toast attaching
/// to hostView, against its safe area bottom: exactly 24
/// above the capsule resting top the owning container
/// published in window coordinates (16 more while the
/// batch bar owns the spot), interim -188 before first
/// publish, -120 when no capsule is registered.
/// Batch-bar bottom constant against host.bottomAnchor
/// landing its bottom on the capsule resting bottom
/// (publishedTop + 40), NaN when unpublished.
/// Diagnostic description of registered capsules (why
/// measurement returned inf); position ignores it.
NSString *LCUpdaterTabCapsuleDiagnosticDescription(
    UIView * _Nullable hostView);
CGFloat LCUpdaterToastBottomConstantForHostView(
    UIView * _Nullable hostView);
CGFloat LCUpdaterTabCapsuleBatchBarBottomConstantInView(
    UIView * _Nullable hostView);
/// Recompute the on-screen toast's bottom constant from
/// the published capsule top. Called from the container's
/// layout pass; the resting spot never moves on
/// scroll-hide, so this cannot make the toast jump.
void LCUpdaterRefreshToastBottomConstant(void);
/// Posted by the Tweaks page when its batch selection bar
/// appears / disappears; userInfo carries @"visible".
/// The native container hides the tab capsule while the
/// batch bar owns the same spot.
extern NSString *const
    LCUpdaterTweaksBatchBarVisibilityDidChangeNotification;
/// Plus button sized/styled to sit inside LCUpdaterGroupedIconCapsule.
UIButton *LCUpdaterMakeGroupedPlusButton(NSString *label);
UIView *LCUpdaterFlexibleSpacer(void);
NSString *LCUpdaterJoinSentences(NSString * _Nullable first, NSString * _Nullable second);
void LCUpdaterLightHaptic(void);
UIViewController *LCUpdaterMakeTweakDownloadCard(
    NSString *title, NSString * _Nullable version, NSString * _Nullable status);
UIViewController *LCUpdaterMakeWaitingCard(NSString *title, NSString * _Nullable message);
void LCUpdaterNotifyHaptic(BOOL success);
BOOL LCUpdaterOperationGuardBusy(NSString * _Nullable key);
void LCUpdaterPresentConfirmSheet(UIViewController *host,
                                         LCUpdaterConfirmInstallViewController *sheet);
void LCUpdaterPresentResult(UIViewController *host,
                                   UIViewController *result);
void LCUpdaterPresentWaitingAlert(UIViewController *host,
                                         UIViewController *alert,
                                         void (^ _Nullable start)(void),
                                         void (^ _Nullable onFailure)(void));
void LCUpdaterPushChoice(UIViewController *host, NSString * _Nullable title,
                                NSArray<NSString *> *options,
                                void (^ _Nullable onSelect)(NSInteger index));
void LCUpdaterPushChoiceWhenFree(UIViewController *host,
                                        NSString * _Nullable title,
                                        NSArray<NSString *> *options,
                                        void (^ _Nullable onSelect)(NSInteger index));
void LCUpdaterRefreshAfterSourceChange(void);
BOOL LCUpdaterShowRestartPrompt(UIViewController * _Nullable host, NSString * _Nullable message);
void LCUpdaterStyleManageCell(UITableViewCell *cell,
                                     NSString * _Nullable symbol,
                                     UIColor * _Nullable tint,
                                     UIColor * _Nullable titleColor);
void LCUpdaterApplySolidSheetBackground(UIViewController * _Nullable controller);
void LCUpdaterArmWaitingAlert(UIViewController * _Nullable alert);
UIViewController * _Nullable LCUpdaterPresentableHost(UIViewController * _Nullable host);
/// Whether host is the visible top page right now: in a
/// window, top of its navigation stack (through any
/// container ancestors), selected in its tab bar, and not
/// covered by a presented controller. view.window alone
/// stays non-nil for a page covered by a pushed page or a
/// modal, which let async failure alerts surface over
/// whatever replaced the page that started the work.
BOOL LCUpdaterHostIsVisibleTop(UIViewController * _Nullable host);
/// First transition coordinator on host or any ancestor
/// (parent chain, then presenting chain), or nil. A modal /
/// tab / container transition above the page is invisible to
/// host.transitionCoordinator and
/// host.navigationController.transitionCoordinator alone, yet
/// reloading the table inside it is the same re-entry (#38).
id<UIViewControllerTransitionCoordinator> _Nullable
    LCUpdaterHostTransitionCoordinator(
        UIViewController * _Nullable host);
/// Transient card that must never become a presenter (waiting /
/// download / confirm / card alert / unlock / onboarding, and
/// system alert/picker/activity controllers): a
/// sheet stacked on one dies with it. One definition for every
/// presenter (result / confirm / waiting / download / unlock /
/// generic sheet / toast host check).
BOOL LCUpdaterPresenterIsTransientCard(
    UIViewController * _Nullable presenter);
/// Unified presentation-busy verdict for a resolved presenter:
/// transient card, anything already presented, mid-present /
/// mid-dismiss, out of a window, a running transition on the
/// host or presenter chain, or a non-active app. Callers keep
/// their own retry budget / drop policy; only the verdict is
/// shared, so the definitions cannot drift apart again.
BOOL LCUpdaterPresentationBusy(UIViewController * _Nullable host,
                               UIViewController * _Nullable presenter);
/// Resign whatever is editing in the presenter's window
/// (embedded search bar, nav-bar search controller, text
/// field) right before a sheet/card presents, so the
/// keyboard never floats over / traps the sheet. Call
/// only at the actual presentation, after busy checks:
/// a queued/dropped sheet must not dismiss the keyboard
/// the user is still typing in. A sheet with its own
/// field re-focuses it on appearance.
void LCUpdaterDismissKeyboardForPresentation(
    UIViewController * _Nullable presenter);
void LCUpdaterPresentFromHost(UIViewController *host, UIViewController *controller);
/// Same, reporting whether the sheet actually landed (exactly
/// once; NO on every drop path). Callers holding in-flight /
/// dedupe state (full-notes) clear it from here instead of
/// guessing from a retry window.
void LCUpdaterPresentFromHostWithResolution(
    UIViewController *host, UIViewController *controller,
    void (^ _Nullable onResolved)(BOOL presented));
void LCUpdaterPresentResultWithHandlers(UIViewController *host,
                                               UIViewController *result,
                                               void (^ _Nullable onPresented)(void),
                                               void (^ _Nullable onDrop)(void));
/// PresentResult variant for results that may only show over
/// their own page (manual translation failure alerts): the
/// visible-top gate is re-checked on every queue retry, and
/// the moment host is no longer the visible top page the
/// result is dropped and onDrop fires (roll back consumed
/// alert-coalescing state there) instead of surfacing over
/// whatever covered or replaced the page.
void LCUpdaterPresentResultIfVisibleTop(UIViewController *host,
                                        UIViewController *result,
                                        void (^ _Nullable onDrop)(void));
NSString *LCUpdaterTweakSourceDescription(LCUpdaterTweakSource * _Nullable source);
UIImage * _Nullable LCUpdaterTweakSymbol(LCUpdaterTweakItem * _Nullable item);
/// Plugin page container: modal sheet uses UITabBarController,
/// overlay uses LCUpdaterPageContainerViewController (plain
/// container, only the selected page's view is in the hierarchy —
/// a nested UITabBarController with hidden bar ghosted stale
/// pages on foreground return / segment switch, beta.12 video).
@protocol LCUpdaterPageContainer <NSObject>
@property (nonatomic, assign) NSUInteger selectedIndex;
@property (nonatomic, strong, nullable) NSArray<UIViewController *> *viewControllers;
@property (nonatomic, readonly, nullable) UIViewController *selectedViewController;
@end
@interface LCUpdaterPageContainerViewController : UIViewController <LCUpdaterPageContainer>
@end
/// Nearest plugin page container above controller (modal tab
/// controller or overlay page container), never the host's.
id<LCUpdaterPageContainer> _Nullable LCUpdaterPluginContainer(UIViewController * _Nullable controller);
void LCUpdaterOpenTweakGitHubImport(id<LCUpdaterPageContainer> _Nullable tabs,
                                           NSString * _Nullable repo);
NSArray<LCUpdaterTweakItem *> *LCUpdaterAllTweakItemsOnDisk(void);

NSArray<LCUpdaterTweakConflict *> *LCUpdaterConflictsForEnablingItems(NSArray<LCUpdaterTweakItem *> * _Nullable items);

NSString * _Nullable LCFormatRefreshText(NSDate * _Nullable date);
NSString * _Nullable LCFormatRelativeAgo(NSDate * _Nullable date);
typedef NS_ENUM(NSInteger, LCUpdaterSourceHealth) {
    LCUpdaterSourceHealthHealthy = 0,
    LCUpdaterSourceHealthCached,
    LCUpdaterSourceHealthFailed
};
@interface LCUpdaterAppCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *sourceLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy, nullable) void (^actionHandler)(void);
@property (nonatomic, copy, nullable) NSString *iconToken;
@property (nonatomic, strong) UILabel *metaLabel; // size · date · notes first line
@property (nonatomic, strong) UILabel *betaBadgeLabel;
@property (nonatomic, strong) NSLayoutConstraint *textTrailingToAction;
@property (nonatomic, strong) NSLayoutConstraint *textTrailingToEdge;
- (void)applyIcon:(nullable UIImage *)icon;
- (void)applyIconURL:(nullable NSURL *)iconURL;
- (void)setActionTitle:(nullable NSString *)title style:(LCPillStyle)style;
/// Override the round-action glyph after configure
/// (Self/Unmatched); next setActionTitle restyles.
- (void)applyActionSymbol:(NSString *)symbol
                    style:(LCPillStyle)style;
- (void)setMetaText:(nullable NSString *)text;
- (void)setBetaBadgeVisible:(BOOL)visible;
/// App Store purchased-apps row variant (Installed list):
/// 60pt icon, 17pt regular title, separator at text column.
/// Reset in prepareForReuse so other lists keep 54/semibold.
- (void)applyInstalledListStyle:(BOOL)installed;
/// Updates page only (Hui/UI ruling 2026-12-31): lock
/// fonts at prototype point sizes, cap 1.0, no Dynamic
/// Type scaling. Other pages never set this.
- (void)applyLockedPrototypeDensity;
- (void)setActionAccessibilityLabel:(nullable NSString *)label;
- (void)configureTitle:(NSString *)title
           versionFrom:(nullable NSString *)from
             versionTo:(nullable NSString *)to
         emphasizeNew:(BOOL)emphasizeNew
            secondary:(nullable NSString *)secondary
               source:(nullable NSString *)source
          actionTitle:(nullable NSString *)actionTitle
          actionStyle:(LCPillStyle)style;
/// Same, with a caller-cached meta attributed string
/// (Browse VM): cell-config then skips rebuilding it on
/// every dequeue during scroll.
- (void)configureTitle:(NSString *)title
      metaAttributed:(nullable NSAttributedString *)meta
          actionTitle:(nullable NSString *)actionTitle
          actionStyle:(LCPillStyle)style;
@end
/// Updates inbox hero card (prototype final): gradient
/// card for the first waiting update, Update + What's New.
@interface LCUpdaterHeroCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UIButton *updateButton;
@property (nonatomic, strong) UIButton *notesButton;
@property (nonatomic, copy, nullable) void (^updateHandler)(void);
@property (nonatomic, copy, nullable) void (^notesHandler)(void);
- (void)applyIcon:(nullable UIImage *)icon;
- (void)applyIconURL:(nullable NSURL *)iconURL;
@end
/// The one meta-line builder (version transition ·
/// secondary · source) shared by the cell and VM caches.
NSAttributedString * _Nullable LCUpdaterAppCellMetaAttributed(
    NSString * _Nullable from, NSString * _Nullable to,
    BOOL emphasizeNew, NSString * _Nullable secondary,
    NSString * _Nullable source);
/// Locked-density variant (Updates page): fixed 12pt
/// fonts, no Dynamic Type scaling.
NSAttributedString * _Nullable
LCUpdaterAppCellMetaAttributedLocked(
    NSString * _Nullable from, NSString * _Nullable to,
    BOOL emphasizeNew, NSString * _Nullable secondary,
    NSString * _Nullable source);

void LCUpdaterApplySearchSuggestions(UISearchController *search);
/// Shared UI helpers defined in LCUpdaterUI.m (de-static'd for
/// the LCUpdaterUIConfirm.m split, structural batch 4).
BOOL LCUpdaterNotesLineIsBareLabel(NSString *trimmed);
NSString * _Nullable LCUpdaterWideSourceLabel(LCUpdaterSourceDisplayIdentity * _Nullable identity);
NSAttributedString *LCMarkdownAttributedString(NSString *notes, CGFloat maxFontSize, UIColor *textColor, BOOL highlightKeywords);
void LCApplyIconBorder(UIImageView *view);
UIImageView *LCMakeAppIconView(void);
void LCApplyIcon(UIImageView *view, UIImage * _Nullable icon);
@interface LCUpdaterBindViewController : UITableViewController
- (instancetype)initWithRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed;
@end

/// Opaque Browse cell VM (LCUpdaterUIBrowse.m) so Source
/// Detail can cache/prefetch VMs like Browse instead of
/// rebuilding one per dequeue. Build returns nil with
/// *outPending YES on large lists while the match index is
/// still building (cache nothing; configure the pending
/// placeholder and rebuild on the ready notification).
@class LCUpdaterBrowseCellVM;
LCUpdaterBrowseCellVM * _Nullable LCUpdaterBuildSourceAppCellVM(
    LCSourceApp *app,
    LCUpdaterSnapshot * _Nullable snapshot,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable displayMap,
    BOOL * _Nullable outPending);
void LCUpdaterApplySourceAppCellVM(LCUpdaterAppCell *cell,
                                   LCUpdaterBrowseCellVM *vm,
                                   UIViewController * _Nullable controller);
void LCUpdaterConfigurePendingSourceAppCell(LCUpdaterAppCell *cell,
                                            LCSourceApp *app);
void LCUpdaterConfigureSourceAppCell(LCUpdaterAppCell *cell,
                                            LCSourceApp *app,
                                            LCUpdaterSnapshot * _Nullable snapshot,
                                            NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable displayMap,
                                            UIViewController * _Nullable controller,
                                            BOOL showSourceName,
                                            LCUpdaterTargetResolution * _Nullable cachedResolution);
void LCUpdaterCopySourceListToClipboard(UIViewController * _Nullable host);
LCUpdaterSourceDisplayIdentity * _Nullable LCUpdaterDisplayIdentityForStatus(
    LCSourceStatus * _Nullable status,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable map);
NSString * _Nullable LCUpdaterEffectiveBundleForSourceApp(
    LCSourceApp *app, LCInstalledApp * _Nullable installed);
void LCUpdaterImportSourcesFromClipboard(UIViewController * _Nullable host);
LCInstalledApp * _Nullable LCUpdaterInstalledAppForSourceApp(
    LCUpdaterSnapshot * _Nullable snapshot, LCSourceApp *app);
UIView * _Nullable LCUpdaterMakeSelfUpdateBanner(UIViewController * _Nullable host, CGFloat width);
LCAppUpdateMatch * _Nullable LCUpdaterMatchForSourceApp(
    LCUpdaterSnapshot * _Nullable snapshot, LCSourceApp * _Nullable app);
/// Combined match + installed lookup for cell rendering:
/// one claims scan instead of LCUpdaterMatchForSourceApp
/// followed by LCUpdaterInstalledAppForSourceApp (which
/// rescanned claims and re-derived the declared match).
/// Either out parameter may be NULL. Semantics match
/// match = LCUpdaterMatchForSourceApp(...) with installed
/// = match.installed ?: LCUpdaterInstalledAppForSourceApp(...).
void LCUpdaterMatchAndInstalledForSourceApp(
    LCUpdaterSnapshot * _Nullable snapshot,
    LCSourceApp * _Nullable app,
    LCAppUpdateMatch * _Nullable * _Nullable outMatch,
    LCInstalledApp * _Nullable * _Nullable outInstalled);
/// Tri-state non-blocking variant for large-list cells:
/// Ready = outs filled (either may be nil, meaning no
/// match/installed); Pending = index/claims not built for
/// the current state generation — a background build is
/// scheduled (single-flight) and
/// LCUpdaterMatchIndexDidBecomeReadyNotification posts on
/// the main queue with the snapshot as object when it
/// lands; outs are nil and MUST NOT be cached as a nil
/// result. Unavailable = nil snapshot/app, nothing
/// scheduled. Never builds or waits on the caller's
/// thread.
typedef NS_ENUM(NSInteger, LCUpdaterMatchLookupState) {
    LCUpdaterMatchLookupStateUnavailable = 0,
    LCUpdaterMatchLookupStatePending,
    LCUpdaterMatchLookupStateReady,
};
FOUNDATION_EXPORT NSString * const
    LCUpdaterMatchIndexDidBecomeReadyNotification;
LCUpdaterMatchLookupState
LCUpdaterMatchAndInstalledForSourceAppIfReady(
    LCUpdaterSnapshot * _Nullable snapshot,
    LCSourceApp * _Nullable app,
    LCAppUpdateMatch * _Nullable * _Nullable outMatch,
    LCInstalledApp * _Nullable * _Nullable outInstalled);
void LCUpdaterPresentAddSource(UIViewController * _Nullable host);
void LCUpdaterRecordSearchQuery(NSString * _Nullable query);
@interface LCUpdaterSourceCell : UITableViewCell
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *detailLabel;
- (void)setGitHubBadge:(BOOL)github;
- (void)setHealth:(LCUpdaterSourceHealth)health;
/// 44pt icon tile like Browse List rows: source iconURL via
/// the shared icon cache, letter tile (name initial on a
/// deterministic color) while loading / when none / on
/// failure. Call after titleLabel is set.
- (void)applySourceIconURL:(NSURL * _Nullable)iconURL
                      name:(NSString * _Nullable)name;
@end

NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMap(LCUpdaterSnapshot * _Nullable snapshot);
NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus * _Nullable status);
void LCUpdaterPresentFullNotes(UIViewController *host, NSString * _Nullable title, NSString * _Nullable notes, BOOL markdown);
void LCUpdaterPresentPluginUpdate(UIViewController * _Nullable host);
NSString *LCUpdaterEntryModeLabel(LCUpdaterEntryMode mode);
NSString *LCUpdaterDownloadsCompactSummary(void);
NSArray<NSString *> *LCUpdaterDiagnosticsExactSecrets(void);
@interface LCUpdaterLogViewController : UIViewController
@end
@interface LCUpdaterDownloadsViewController : UITableViewController
@end
@interface LCUpdaterStorageViewController : UITableViewController
@end
NSDictionary<NSString *, Class> *LCConfigBackupWhitelist(void);
NSSet<NSString *> *LCConfigBackupBoolKeys(void);
@interface LCUpdaterDownloadProgressViewController : UIViewController
@property (nonatomic, strong, nullable) LCUpdaterAppDownload *download;
/// Manual mode (plugin self-update): no download object, progress
/// pushed in via updateManualReceived:expected:status:.
@property (nonatomic, copy, nullable) NSString *manualTitle;
@property (nonatomic, copy, nullable) NSString *manualVersion;
@property (nonatomic, copy, nullable) void (^onPause)(void);
@property (nonatomic, copy, nullable) void (^onCancel)(void);
/// Tweak/self-update cards: button only closes card, work continues.
@property (nonatomic, assign) BOOL cancelDismissesCardOnly;
/// Background: dismiss the card only; the download keeps
/// running and its completion still reaches confirm/alert
/// (plus a notification). Distinct from Pause/Cancel, which
/// abandon the install flow.
@property (nonatomic, copy, nullable) void (^onBackground)(void);
@property (nonatomic, assign, readonly) BOOL backgrounded;
@property (nonatomic, assign, readonly) BOOL userDismissed;
/// Set the moment the download completes, before any dismissal:
/// a host-busy presentation retry must never present a stale
/// card after the download already finished.
@property (nonatomic, assign, readonly) BOOL finished;
- (void)markFinished;
- (void)refreshProgress;
- (void)updateManualReceived:(int64_t)received
                    expected:(int64_t)expected
                      status:(nullable NSString *)status;
@end
@interface LCUpdaterIconLoader : NSObject
+ (instancetype)sharedLoader;
- (void)loadIconURL:(NSURL * _Nullable)url completion:(void (^ _Nullable)(UIImage * _Nullable image))completion;
/// Memory-cache hit, synchronous (NSCache is thread-safe):
/// cells apply it immediately instead of flashing the
/// placeholder while the async path round-trips queues.
- (UIImage * _Nullable)cachedIconForURL:(NSURL * _Nullable)url;
/// Drop in-memory icons (storage page Icon Cache clean; the disk
/// files are deleted by the page, next display re-fetches).
- (void)clearMemoryCache;
@end
void LCDismissAndInstall(UIViewController * _Nullable from, NSURL *url, NSString *bundleIdentifier, NSString * _Nullable targetVersion, NSString * _Nullable targetBuildVersion);
NSString * _Nonnull LCUpdaterBackupStatusText(LCUpdaterArchivedIPA * _Nullable backup, BOOL protectedFlag, NSString * _Nullable currentVersion, BOOL * _Nullable outWarning);
void LCUpdaterConfirmInstall(UIViewController * _Nonnull host, NSString * _Nullable appName, NSString * _Nullable fromVersion, NSString * _Nullable toVersion, LCSourceVersion * _Nullable version, LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity, NSString * _Nullable confirmTitle, NSURL * _Nullable iconURL, UIImage * _Nullable iconImage, NSString * _Nullable ipaPath, NSString * _Nullable expectedBundleIdentifier, NSString * _Nullable backupStatus, BOOL backupStatusWarning, NSString * _Nullable declaredVersion, NSString * _Nullable declaredBuild, NSNumber * _Nullable declaredSize, BOOL strictIdentity, NSString * _Nullable installedBuild, void (^ _Nonnull onConfirm)(NSString * _Nullable actualBundleIdentifier), void (^ _Nullable onCancel)(void));
NSString *LCUpdaterDownloadProgressText(LCUpdaterAppDownload *download);
NSString *LCUpdaterTruncatedNameList(NSArray<NSString *> *names);
void LCUpdaterPresentDownloadProgressAttempt(UIViewController *host, LCUpdaterDownloadProgressViewController *card, NSUInteger attempt);
NSAttributedString *LCVersionTransitionText(NSString * _Nullable from, NSString * _Nullable to, BOOL emphasizeNew);
NSAttributedString *LCVersionTransitionTextLocked(NSString * _Nullable from, NSString * _Nullable to, BOOL emphasizeNew);
void LCActivateFixedSize(UIView *view, CGFloat width, CGFloat height);
/// Posted (main queue, object = render key) when a
/// background Markdown parse lands. Cell placeholders
/// are also swapped in place + visible rows reloaded
/// by the renderer itself; observe only for custom
/// surfaces.
extern NSString * const LCMarkdownDidRenderNotification;
NSAttributedString * _Nullable LCNotesAttributedString(NSString * _Nullable notes);
void LCStyleCurrentBadge(UILabel *badge);
void LCStylePillButton(UIButton *button, NSString * _Nullable title, LCPillStyle style);
LCUpdaterSourceDisplayIdentity * _Nullable LCUpdaterDisplayIdentityForVersion(LCSourceVersion * _Nullable version, NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable map);
NSString *LCUpdaterInstallAccessibilityHint(void);
LCAppUpdateMatch * _Nullable LCUpdaterMatchForBundleIdentifier(LCUpdaterSnapshot * _Nullable snapshot, NSString * _Nullable bundleIdentifier);
LCUpdaterTargetResolution * _Nullable LCUpdaterResolutionForSingleVersion(LCSourceVersion *version, LCInstalledApp * _Nullable installed);
BOOL LCUpdaterSourceAppsSameListing(LCSourceApp * _Nullable a, LCSourceApp * _Nullable b);
NSString *LCUpdaterTranslationTargetLanguage(void);

@interface LCUpdaterVersionsViewController : UITableViewController
- (instancetype)initWithTitle:(NSString * _Nonnull)title
                    installed:(LCInstalledApp * _Nullable)installed
                     versions:(NSArray<LCSourceVersion *> * _Nonnull)versions
                        match:(LCAppUpdateMatch * _Nullable)match
           bundleIdentifier:(NSString * _Nullable)bundleIdentifier
                      iconURL:(NSURL * _Nullable)iconURL;
/// 1.5.20: optional source-metadata introduction, set by the caller before
/// pushing. Shown as its own section when non-empty.
@property (nonatomic, copy, nullable) NSString *appDescription;
/// 1.5.20: optional short tagline shown under the title in the header card.
@property (nonatomic, copy, nullable) NSString *appSubtitle;
/// Set only by source-scoped Browse/Source detail. nil means aggregate scope.
@property (nonatomic, strong, nullable) LCSourceApp *selectedSourceApp;
/// All sources carrying this bundle ID (Sources "All" merged entry).
/// When more than one, the detail page shows a source picker and
/// versions / install action follow the picked source.
@property (nonatomic, copy, nullable) NSArray<LCSourceApp *> *sourceApps;
/// Source identities captured when this detail page was opened.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *sourceDisplayMap;
@end


extern NSString * const LCUpdaterSourcesDidChangeNotification;

extern NSString * const kLCUpdaterSourceDetailSortKey;


void LCUpdaterOpenSourceManagement(id<LCUpdaterPageContainer> _Nullable tabs);
void LCUpdaterOpenSourceDetail(id<LCUpdaterPageContainer> _Nullable tabs, LCSourceStatus * _Nullable status);

LCGitHubRepo * _Nullable LCUpdaterRepoForStatus(LCSourceStatus * _Nullable status);

@interface LCUpdaterBrowseViewController : UIViewController <UISearchResultsUpdating, UISearchBarDelegate, UISearchControllerDelegate, UIGestureRecognizerDelegate,
    UITableViewDataSource, UITableViewDelegate,
    UITableViewDataSourcePrefetching,
    UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
    UICollectionViewDataSourcePrefetching>
/// Discover level-2 scope (Hui 2026-12-31 A): pushed
/// from the Discover source list. scopedSourceKey nil
/// = All Apps global grid; non-nil = that source only.
/// Unscoped (legacy root) keeps the old chrome.
@property (nonatomic) BOOL scoped;
@property (nonatomic, copy, nullable) NSString *scopedSourceKey;
@property (nonatomic, copy, nullable) NSString *scopedSourceName;
/// Global-search hand-off: prefilled query, search
/// field focused on first appearance.
@property (nonatomic, copy, nullable) NSString *initialSearchQuery;
@property (nonatomic, strong, nullable) LCUpdaterSnapshot *initialSnapshot;
/// Detail page for an app in this page's scope (nil
/// while the match index is pending on large lists).
/// Lets Discover push a single-app source straight to
/// detail without showing the level-2 grid.
- (UIViewController * _Nullable)versionsPageForApp:
    (LCSourceApp * _Nonnull)app;
@end

/// Discover level-1 (Hui 2026-12-31 A): All Apps row +
/// enabled-source rows + Add Source, global search on
/// top; tapping a row pushes the scoped Browse page.
@interface LCUpdaterDiscoverViewController : UITableViewController
    <UISearchBarDelegate>
@end

@interface LCUpdaterDockButton : UIButton
@end

UIViewController * _Nullable LCUpdaterFindSelectedHostingController(UIViewController * _Nullable controller,
                                                                 BOOL * _Nullable outPushedDetail);
BOOL LCUpdaterHostTitleIsAppList(NSString * _Nullable title);
BOOL LCUpdaterHostTitleIsSources(NSString * _Nullable title);
BOOL LCUpdaterHostTitleIsTweaks(NSString * _Nullable title);
BOOL LCUpdaterHostTitleMatches(NSString * _Nullable title, NSString * _Nullable key, NSString * _Nullable fallback);
@interface LCUpdaterInstalledViewController : UIViewController <UISearchResultsUpdating, UISearchBarDelegate, UISearchControllerDelegate, UIGestureRecognizerDelegate,
    UITableViewDataSource, UITableViewDelegate,
    UITableViewDataSourcePrefetching,
    UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
    UICollectionViewDataSourcePrefetching>
/// Entry: land on the Updates filter when updates exist.
- (void)showUpdatesFilter;
@end

@interface LCUpdaterOnboardingViewController : UIViewController
@property (nonatomic, copy, nullable) void (^onFinish)(BOOL goToSources);
@end

void LCUpdaterRegisterPendingDownloadOutcomes(void);
@interface LCUpdaterTranslationSettingsViewController : UITableViewController
@end
@interface LCUpdaterTokenViewController : UITableViewController <UIDocumentPickerDelegate>
@end
/// Cloud Sync page (issue #35, LCUpdaterUISync.m): enable with a
/// sync password, status/sync-now/include switches, change/reset
/// password, disable with optional remote deletion.
@interface LCUpdaterSyncViewController : UITableViewController <UITextFieldDelegate>
@end


extern NSString * const kOnboardingSeenKey;

NSAttributedString * _Nullable LCDescriptionAttributedString(NSString * _Nullable description);
UIView *LCMakeAppSummaryHeader(CGFloat width,
                                      NSString *name,
                                      LCInstalledApp * _Nullable installed,
                                      LCAppUpdateMatch * _Nullable match,
                                      LCUpdaterTargetResolution * _Nullable resolution,
                                      BOOL directSource,
                                      NSString * _Nullable bundleIdentifier,
                                      NSURL * _Nullable iconURL,
                                      NSArray<LCSourceVersion *> * _Nullable versions,
                                      NSString * _Nullable subtitle,
                                      NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable displayMap,
                                      void (^ _Nullable manageHandler)(void),
                                      NSString * _Nullable primaryTitle,
                                      LCUpdaterTargetResolution * _Nullable primaryResolution,
                                      void (^ _Nullable primaryHandler)(void),
                                      NSString * _Nullable latestLine,
                                      NSString * _Nullable fileSizeLine);
UIView * _Nonnull LCMakeTabHeader(CGFloat width,
                               LCUpdaterSnapshot * _Nonnull snapshot,
                               NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable displayMap,
                               void (^ _Nonnull warningHandler)(LCSourceStatus * _Nonnull status),
                               BOOL showReopenHint);
/// Floating toast (no layout space): auto-dismisses, tap to
/// close, replaces any toast already showing in the host.
typedef NS_ENUM(NSInteger, LCUpdaterToastStyle) {
    LCUpdaterToastStyleWarning = 0,
    LCUpdaterToastStyleSuccess,
    LCUpdaterToastStyleInfo,
    /// Progress ("Checking…"): purged/preempted only by a
    /// result toast bound to the same operation (see
    /// operationID below). Info is a result, never purged.
    LCUpdaterToastStyleProgress,
};
/// Exactly-once toast outcome (main queue): YES once the
/// toast is actually on screen (a dedupe hit on the
/// showing toast counts), NO when it is dropped unseen
/// (queue full / stale TTL / blocked host / purged
/// progress / no host). Callers that keep "already
/// warned" bookkeeping must record only on YES. The
/// outcome fires synchronously with toast state settled;
/// toast API calls made from inside it defer to the next
/// main-queue turn instead of re-entering mid-fire.
typedef void (^LCUpdaterToastOutcome)(BOOL shown);
/// Toast action (Open/Retry): purple text button at the
/// pill's trailing end, single line, tap runs + dismisses.
typedef void (^LCUpdaterToastAction)(void);
void LCUpdaterShowToast(UIView * _Nonnull hostView, NSString * _Nonnull text);
void LCUpdaterShowToastStyled(UIView * _Nonnull hostView,
                              NSString * _Nonnull text,
                              LCUpdaterToastStyle style);
/// Full form. operationID binds a Progress toast to its
/// operation: only a result carrying the same ID (or
/// LCUpdaterToastEndProgress with that ID) purges/preempts
/// it — an unrelated "Saved" must not kill "Checking…",
/// and a check result must not kill another check's
/// progress. nil operationID keeps the legacy pairing
/// (nil result ends nil progress only).
void LCUpdaterShowToastStyledWithOperation(
    UIView * _Nonnull hostView, NSString * _Nonnull text,
    LCUpdaterToastStyle style,
    NSString * _Nullable operationID,
    LCUpdaterToastOutcome _Nullable outcome);
void LCUpdaterShowToastWithAction(
    UIView * _Nonnull hostView, NSString * _Nonnull text,
    LCUpdaterToastStyle style,
    NSString * _Nullable actionTitle,
    LCUpdaterToastAction _Nullable action,
    LCUpdaterToastOutcome _Nullable outcome);
void LCUpdaterShowToastOnControllerWithOperation(
    UIViewController * _Nonnull controller,
    NSString * _Nonnull text, LCUpdaterToastStyle style,
    NSString * _Nullable operationID);
/// End one operation's progress toast without a result
/// toast (the result is a card/modal, or the page is gone).
void LCUpdaterToastEndProgress(NSString * _Nullable operationID);
/// Manual-refresh result: success only when the settled
/// snapshot has no failed/cached source; otherwise the
/// source-warning text (warning style), or "Refresh
/// failed" when there is no snapshot at all.
void LCUpdaterShowRefreshResultToast(
    UIViewController * _Nonnull controller,
    LCUpdaterSnapshot * _Nullable snapshot);
/// Toast on the controller's navigation view when present
/// (survives a pop), else its own view. Pure-notification
/// feedback only; decisions stay on card alerts.
void LCUpdaterShowToastOnController(
    UIViewController * _Nonnull controller,
    NSString * _Nonnull text, LCUpdaterToastStyle style);
/// Toast with no host controller (menus, completions):
/// attaches to the foreground key window.
void LCUpdaterShowToastGlobal(NSString * _Nonnull text,
                              LCUpdaterToastStyle style);
/// Merged failed/cached-source warning text, nil when none.
NSString * _Nullable LCUpdaterSourceWarningText(
    LCUpdaterSnapshot * _Nullable snapshot,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable displayMap);
BOOL LCTableHeaderNeedsRefresh(UITableView * _Nullable tableView, CGFloat width);
NSArray<LCSourceStatus *> *LCUpdaterAllSourceStatuses(LCUpdaterSnapshot * _Nullable snapshot);
@interface LCUpdaterBrowseGridCell : UICollectionViewCell
@property (nonatomic, copy, nullable) NSString *iconToken;
@property (nonatomic, copy, nullable) void (^detailsHandler)(void);
- (void)configureName:(NSString * _Nonnull)name
                 meta:(NSString * _Nullable)meta
            metaColor:(UIColor * _Nullable)metaColor
          updateBadge:(BOOL)updateBadge
         currentBadge:(BOOL)currentBadge
              iconURL:(NSURL * _Nullable)iconURL
                 icon:(UIImage * _Nullable)icon;
- (void)setDetailsAccessibilityLabel:(nullable NSString *)label;
/// Discover grid tail tile: accent-fill plus, Add Source.
- (void)configureAddSourceTileName:(NSString * _Nonnull)name
                              meta:(NSString * _Nullable)meta;
- (UIView *)detailsControl;
/// Updates grid only: fixed prototype fonts (cap 1.0).
- (void)applyLockedPrototypeDensity;
@end

@interface LCUpdaterDescriptionTranslator : NSObject
/// Point at the current originals; a change (source switch, refresh,
/// UI language change) drops any translation of the old text.
- (void)setDescription:(NSString * _Nullable)description
              subtitle:(NSString * _Nullable)subtitle;
@property (nonatomic, readonly) NSString * _Nullable displayDescription;
@property (nonatomic, readonly) NSString * _Nullable displaySubtitle;
/// Toggle row visibility: needs translation, showing it, or busy.
@property (nonatomic, readonly) BOOL showsToggle;
@property (nonatomic, readonly) NSString *toggleTitle;
/// Translate once on its own when eligible; failure is silent and
/// leaves the manual toggle for retry.
- (void)autoTranslateWithReload:(nullable void (^)(void))reload;
- (void)toggleFromHost:(nullable UIViewController *)host
                reload:(nullable void (^)(void))reload;
/// Abandon in-flight translation (page popped/dismissed):
/// completions drop, busy flags clear for a later return.
- (void)cancelPendingTranslation;
/// Drop the cached translated description/subtitle (memory
/// warning): the originals show again and a manual toggle
/// re-translates; no auto re-translate is armed by the clear.
- (void)clearCachedTranslation;
@end

LCUpdaterSourceDisplayIdentity * _Nullable LCUpdaterDisplayIdentityForResolutionSource(
    LCUpdaterTargetSource * _Nullable source,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable map);
LCUpdaterSourceDisplayIdentity * _Nullable LCUpdaterDisplayIdentityForSourceApp(
    LCSourceApp * _Nullable app,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable map);
LCUpdaterSourceDisplayIdentity * _Nullable LCUpdaterDisplayIdentityForSourceKey(
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable map,
    NSString * _Nullable key,
    NSString * _Nullable fallbackName,
    NSURL * _Nullable sourceURL,
    BOOL isGitHub,
    NSString * _Nullable gitHubFullName);
/// Prebuilt archived-size index + lookup (LCUpdaterUI.m):
/// build once when an archive scan lands, then per-cell
/// display sizes are dictionary lookups with exactly
/// LCUpdaterArchivedDisplaySize's matching/ambiguity rules.
NSDictionary<NSString *, NSDictionary *> * _Nonnull
LCUpdaterArchivedSizeIndex(
    NSArray<LCUpdaterArchivedIPA *> * _Nullable archives);
NSNumber * _Nullable LCUpdaterArchivedDisplaySizeFromIndex(
    NSDictionary<NSString *, NSDictionary *> * _Nullable index,
    NSString * _Nullable bundleIdentifier,
    LCSourceVersion * _Nullable version);
void LCUpdaterDownloadThenInstall(
    UIViewController * _Nonnull host,
    NSString * _Nullable appName,
    NSString * _Nullable fromVersion,
    NSString * _Nullable toVersion,
    LCSourceVersion * _Nonnull version,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable confirmTitle);
void LCUpdaterDownloadThenInstallWithOptions(
    UIViewController * _Nonnull host,
    NSString * _Nullable appName,
    NSString * _Nullable fromVersion,
    NSString * _Nullable toVersion,
    LCSourceVersion * _Nonnull version,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable confirmTitle,
    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity,
    NSURL * _Nullable iconURL, UIImage * _Nullable iconImage,
    BOOL requiresConfirmation);
void LCUpdaterConfirmInstallQueued(
    UIViewController * _Nonnull host, BOOL queued,
    NSString * _Nullable appName,
    NSString * _Nullable fromVersion,
    NSString * _Nullable toVersion,
    LCSourceVersion * _Nullable version,
    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity,
    NSString * _Nullable confirmTitle,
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
    void (^ _Nonnull onConfirm)(NSString * _Nullable actualBundleIdentifier),
    void (^ _Nullable onCancel)(void));
LCUpdaterAppDownloadRequest * _Nullable LCUpdaterDownloadRequestForVersion(
    NSString * _Nullable appName,
    NSString * _Nullable bundleIdentifier,
    LCSourceVersion * _Nonnull version);
void LCUpdaterDownloadThenInstallWithSourceIdentity(
    UIViewController * _Nonnull host,
    NSString * _Nonnull appName,
    NSString * _Nonnull fromVersion,
    NSString * _Nonnull toVersion,
    LCSourceVersion * _Nonnull version,
    NSString * _Nonnull bundleIdentifier,
    NSString * _Nonnull confirmTitle,
    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity,
    NSURL * _Nullable iconURL, UIImage * _Nullable iconImage);
/// Direct IPA link entry (batch 7): paste-link card, then the
/// shared download-then-install flow with placeholder identity
/// only in the archive slot; confirm/handoff use the actual
/// IPA identity and record no source alias.
void LCUpdaterPresentDirectIPADownloadPrompt(
    UIViewController * _Nonnull host);
void LCUpdaterPresentDirectIPADownload(
    UIViewController * _Nonnull host, NSURL * _Nonnull url);
/// Local-file IPA import entry (Browse/Installed + menus):
/// document picker for one .ipa/.tipa, then the same
/// undeclared-identity flow as a direct link — archive,
/// confirm with the actual identity, handoff with no alias.
/// Provenance keys on the file content hash under the
/// local-import marker, so re-imports reuse the slot.
void LCUpdaterPresentLocalIPAImport(
    UIViewController * _Nonnull host);
@interface LCUpdaterExpandedHitButton : UIButton
@end

@interface LCUpdaterExpandedHitRootView : UIView
@end

NSString * _Nullable LCUpdaterFileSizeLine(NSNumber * _Nullable size);
NSArray<NSString *> *LCUpdaterFollowEquivalentKeysForBundle(
    NSString * _Nullable bundleIdentifier, LCUpdaterSnapshot * _Nullable snapshot);
NSString * _Nullable LCUpdaterFollowedKeyForBundle(
    NSString * _Nullable bundleIdentifier, LCUpdaterSnapshot * _Nullable snapshot);
CGFloat LCUpdaterGridCellHeight(CGFloat cellWidth);
/// Locked-density grid height (Updates page).
CGFloat LCUpdaterGridCellHeightLocked(CGFloat cellWidth);
NSString * _Nonnull LCUpdaterGridPlainVersion(LCUpdaterTargetResolution * _Nonnull resolution,
                                           LCInstalledApp * _Nullable installed,
                                           NSString * _Nullable fallback);
BOOL LCUpdaterIgnoreApp(NSString * _Nullable appName, NSString * _Nullable bundleIdentifier);
BOOL LCUpdaterIgnoreMatch(LCAppUpdateMatch * _Nullable match);
void LCUpdaterInstallArchivedIPA(
    UIViewController * _Nonnull host, LCUpdaterArchivedIPA * _Nonnull archived,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild,
    UIImage * _Nullable installedIcon,
    void (^ _Nullable onArchivesChanged)(void));
BOOL LCUpdaterMatchOrSourcesAreSelfPlugin(
    LCAppUpdateMatch * _Nullable match,
    NSArray<LCSourceApp *> * _Nullable extraSourceApps,
    LCUpdaterSnapshot * _Nullable snapshot,
    NSString * _Nullable bundleIdentifier);
/// Layout toggle icon button (Hui 2026-12-27 plan D):
/// Layout is display, Filter/Source+Sort are data
/// organization, so they no longer share a menu. Sort
/// moved into the Filter/Source menu; this button is a
/// one-tap List/Grid toggle showing the current layout.
/// Class name kept to avoid churn at call sites.
@interface LCUpdaterSortLayoutControl : UIView
@property (nonatomic, strong, readonly) UIButton *menuButton;
- (void)setLayoutSymbol:(NSString *)symbol
                  value:(nullable NSString *)value
          toggleHandler:(void (^)(void))handler;
@end
/// One gray capsule holding several icon buttons with hairline
/// separators (Hui 2026-12-25: 几个 Icon 合到一块). Buttons keep
/// their own 36x32 size; group height 32, corner 16.
UIView *LCUpdaterGroupedIconCapsule(NSArray<UIView *> *buttons);
/// C-06: shared pill scroll view + stack construction for
/// Sources/Installed (36pt row, 14pt side insets, 8pt spacing).
/// outHeight receives the activated 36pt height constraint for
/// callers that collapse the row by priority/constant.
/// iOS 26 scroll edge effects: progressive-blur bands taller
/// than small embedded scroll views overlap and blur the whole
/// content. Hide all four edges on such views.
void LCUpdaterHideScrollEdgeEffects(UIScrollView *scrollView);
/// 29x29 iOS-Settings icon tile on a stock cell. Pins the
/// imageView to 29x29: iOS 26 stock layout otherwise blows
/// the tile up far beyond its image size (device 2026-12-25).
UIImage *LCUpdaterIconTileImage(NSString *symbol, UIColor *tint);
UIImage *LCUpdaterIconTileImageSized(NSString *symbol,
                                     UIColor *tint,
                                     UIColor *glyphColor,
                                     CGFloat size,
                                     CGFloat radius);
void LCUpdaterSetCellIconTile(UITableViewCell *cell,
                              NSString *symbol, UIColor *tint);
/// Light-fill variant (Settings bricks): tint at 14% +
/// tint glyph, no saturated solid.
void LCUpdaterSetCellIconTileLight(UITableViewCell *cell,
                                   NSString *symbol, UIColor *tint);
void LCUpdaterHideCellIconTile(UITableViewCell *cell);
/// Plus-menu bottom sheet (prototype plus-menu.html, Hui
/// 2026-12-31): floating white-glass sheet r24 inset16,
/// large rows 60 / tile44 accent-fill / name16 / sub12 /
/// chevron36, Cancel 48. Items: dicts title/sub/symbol/
/// handler(block). Same sheet for every "+" entry.
void LCUpdaterPresentPlusSheet(UIViewController *host,
    NSArray<NSDictionary<NSString *, id> *> *items);
void LCUpdaterPresentPlusSheetWithCancel(UIViewController *host,
    NSArray<NSDictionary<NSString *, id> *> *items,
    void (^ _Nullable onCancel)(void));
/// Shared iOS-Settings row styling: compact margins, 16pt
/// title / 13pt detail, no stock image, tile hidden, separator
/// aligned to the text column. Call before LCUpdaterSetCellIconTile.
void LCUpdaterStyleSettingsCell(UITableViewCell *cell);
/// Shared search setup for Sources/Installed: embedded mode
/// gets a plain UISearchBar for the header stack (a manually
/// embedded UISearchController bar fights stack constraints on
/// activation, beta.20); modal mode keeps the search
/// controller with suggestions. Host must conform to
/// UISearchBarDelegate/UISearchControllerDelegate/
/// UISearchResultsUpdating. Exactly one of outSearch /
/// outEmbeddedBar is set; outBar always receives the bar.
void LCUpdaterInstallSearch(UIViewController *host, BOOL embedded,
                            UISearchController * _Nullable * _Nullable outSearch,
                            UISearchBar * _Nullable * _Nullable outEmbeddedBar,
                            UISearchBar * _Nullable * _Nullable outBar);
void LCUpdaterPushChoiceSelected(UIViewController *host, NSString * _Nullable title,
                                        NSArray<NSString *> *options,
                                        NSInteger selectedIndex,
                                        void (^ _Nullable onSelect)(NSInteger index));
void LCUpdaterRefreshAfterIgnoreChange(void);
NSString * _Nullable LCUpdaterResolutionActionTitle(LCUpdaterTargetResolution * _Nullable resolution);
NSString * _Nullable LCUpdaterResolutionCurrentVersionString(
    LCUpdaterTargetResolution * _Nullable resolution,
    LCInstalledApp * _Nullable installed);
LCUpdaterTargetResolution * _Nullable LCUpdaterResolutionForMatch(LCAppUpdateMatch * _Nullable match);
NSString * _Nonnull LCUpdaterResolutionListVersionString(
    LCUpdaterTargetResolution * _Nonnull resolution,
    LCInstalledApp * _Nonnull installed,
    NSString * _Nullable fallback);
NSString * _Nonnull LCUpdaterResolutionVersionString(LCUpdaterTargetResolution * _Nonnull resolution,
                                                  NSString * _Nullable fallback);
void LCUpdaterRestoreIgnoredBundle(NSString * _Nullable bundleIdentifier);
NSString * _Nullable LCUpdaterSnapshotDisplaySignatureCached(
    LCUpdaterSnapshot * _Nullable snapshot);

LCSourceVersion * _Nullable LCUpdaterTargetVersionForResolution(LCUpdaterTargetResolution * _Nullable resolution);
void LCUpdaterToggleFollowApp(UIViewController * _Nullable host,
                                     NSString * _Nullable appName,
                                     NSString * _Nullable bundleIdentifier,
                                     NSArray<NSString *> * _Nullable equivalentKeys,
                                     void (^ _Nullable refresh)(void));
@interface LCUpdaterTopBarCollapser : NSObject
- (instancetype)initWithStack:(UIView *)stack hostView:(UIView *)hostView
        collapsibleSearchRow:(UIView * _Nullable)searchRow;
/// Content scroll views (table + collection): both get the top
/// content inset so content rests below the expanded header and
/// scrolls under it when collapsed, and a bottom inset clearing
/// the floating tab bar (and the search keyboard while it is up):
/// the scroll views pin to the view bottom with automatic inset
/// adjustment off, so nothing else reserves that space and the
/// last row would rest underneath the bar / keyboard.
- (void)registerScrollView:(UIScrollView *)scrollView;
/// Re-measure the expanded height after layout (header rows appear
/// and disappear) and refresh content insets if it changed.
- (void)refreshMetrics;
- (void)handleScrollView:(UIScrollView *)scrollView;
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                    willDecelerate:(BOOL)decelerate
                         velocity:(CGPoint)velocity;
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView;
- (void)expandAnimated:(BOOL)animated;
@end

/// Shared snapshot-apply gate state (Browse / Installed /
/// Sources list / SourceDetail): progressive publishes land
/// ~every 150ms during a refresh, and each apply rebuilds
/// menu/header + reloads the list. Landing one mid push/pop
/// (or under a pushed detail page / modal) re-laid-out the
/// covered list inside the transition — garbled overlap —
/// and back-to-back reloads during pull-refresh ghosted
/// rows. Defer to the latest snapshot only: stash while a
/// transition runs, while covered, or off-window (repeat
/// paints), coalesce bursts to >=400ms, flush on transition
/// completion / viewDidAppear / timer. First paint (no
/// snapshot yet, off-window, no transition) still applies
/// synchronously so header metrics exist before first
/// layout. Each page keeps one gate struct as an ivar and
/// supplies its own busy inputs + apply/end-refreshing
/// actions; provisionalBypassesThrottle is YES only on the
/// Sources list (its provisional cold paint on a settled
/// visible page applies synchronously).
typedef struct {
    LCUpdaterSnapshot * _Nullable pending;
    BOOL pendingProvisional;
    BOOL scheduled;
    BOOL applying;
    NSDate * _Nullable lastApplyAt;
} LCUpdaterSnapshotApplyGate;
BOOL LCUpdaterSnapshotApplyCanRun(UIViewController *host);
void LCUpdaterSnapshotGateScheduleFlush(
    UIViewController *host, LCUpdaterSnapshotApplyGate *gate,
    NSTimeInterval delay, void (^flush)(void));
void LCUpdaterSnapshotGateFlush(
    UIViewController *host, LCUpdaterSnapshotApplyGate *gate,
    BOOL busy, BOOL provisionalBypassesThrottle,
    void (^apply)(LCUpdaterSnapshot *pending, BOOL provisional),
    void (^flush)(void));
/// Returns YES when the snapshot was stashed for later.
BOOL LCUpdaterSnapshotGateDefer(
    UIViewController *host, LCUpdaterSnapshotApplyGate *gate,
    LCUpdaterSnapshot * _Nullable snapshot, BOOL provisional,
    BOOL hasSnapshot, BOOL manualRefreshInFlight, BOOL scrolling,
    BOOL provisionalBypassesThrottle,
    void (^endRefreshing)(void), void (^flush)(void));

/// Shared manual-refresh watchdog: never strand the refresh
/// control spinning, but never kill it mid-refresh either.
/// Re-arm while the service reports a refresh in flight,
/// capped at 240 s total, with one 2 s grace recheck on a
/// quiet service (chained builds flip refreshInFlight NO
/// then YES between them). inFlight/generation point at the
/// host's ivars and are only dereferenced while the host is
/// alive; rearm/onExpire must capture the host weakly.
void LCUpdaterArmManualRefreshWatchdog(
    UIViewController *host, BOOL *inFlight,
    NSUInteger *generation, NSUInteger generationValue,
    NSDate *startedAt, NSTimeInterval delay, BOOL graceRechecked,
    BOOL (^serviceRefreshing)(void), void (^onExpire)(void),
    void (^rearm)(NSTimeInterval delay, BOOL graceRechecked));
/// Take spinner ownership: set in-flight, bump + return the
/// generation, arm the watchdog (90 s) via the block. The
/// completion clears the flag only if it still owns the
/// spinner (a newer manual refresh supersedes an older one).
NSUInteger LCUpdaterBeginManualRefreshOwnership(
    BOOL *inFlight, NSUInteger *generation,
    void (^arm)(NSUInteger generation));

/// Shared search-bar delegate handling (Browse / Installed /
/// SourceDetail). Each page supplies its own apply action
/// (applyFilter / rebuild+reload) and generation ivar; the
/// debounce apply block must capture the host weakly.
void LCUpdaterSearchBarTextDidChange(UISearchBar *searchBar,
                                    UISearchBar * _Nullable embeddedBar,
                                    void (^applyQueryChange)(void));
void LCUpdaterSearchBarDidBeginEditing(UISearchBar *searchBar,
                                      UISearchBar * _Nullable embeddedBar);
void LCUpdaterSearchBarDidEndEditing(UISearchBar *searchBar,
                                    UISearchBar * _Nullable embeddedBar);
void LCUpdaterSearchBarCancelClicked(UISearchBar *searchBar,
                                    UISearchBar * _Nullable embeddedBar,
                                    UISearchController * _Nullable search,
                                    NSUInteger *generation,
                                    void (^apply)(void));
void LCUpdaterSearchBarSearchClicked(UISearchBar *searchBar,
                                    UISearchController * _Nullable search);
void LCUpdaterSearchControllerDidDismiss(
    UISearchController *searchController,
    UISearchController * _Nullable search);
void LCUpdaterSearchControllerDidSelectSuggestion(
    UISearchController *searchController,
    UISearchSuggestionItem *searchSuggestion,
    void (^updateResults)(UISearchController *searchController))
    API_AVAILABLE(ios(16.0));
/// Debounce typing (0.25s, generation-guarded); clearing
/// the query applies immediately.
void LCUpdaterDebouncedSearchApply(NSString * _Nullable queryText,
                                  NSUInteger *generation,
                                  BOOL (^isCurrent)(NSUInteger generation),
                                  void (^apply)(void));
/// Blank-area tap resigns the search bar; a tap on a real
/// row/item does not. The empty-state row counts as blank
/// (it has no navigation of its own; its action buttons
/// still fire: this tap never consumes touches).
void LCUpdaterHandleSearchBlankTap(UITapGestureRecognizer *tap,
                                  UISearchBar * _Nullable searchBar);

/// Shared app-list chrome (Browse / Installed): menu button,
/// search/controls top stack with collapser, table +
/// collection surfaces with refresh controls, blank-tap
/// resign, and their constraints. Layout values are the
/// pages' existing ones; the few that differ (controls-row
/// spacing, estimated row height, section header height,
/// Browse's extra error row) are parameters, passed
/// literally by each page. Host must implement
/// manualRefresh / handleBlankTap: and conform to the
/// table/collection data-source + delegate protocols.
UIButton *LCUpdaterMakeAppListMenuButton(NSString *accessibilityLabel,
                                        NSString *accessibilityHint);
void LCUpdaterInstallAppListTopStack(
    UIViewController *host, BOOL nativeEmbedded,
    UISearchBar *searchBar, UIButton *menuButton,
    UIView *sortLayoutControl, UIButton * _Nullable addButton,
    UIView *headerContainer, UIView * _Nullable extraRow,
    UIView * _Nullable pageHeader,
    CGFloat controlsRowSpacing,
    UIStackView * _Nullable * _Nullable outTopStack,
    LCUpdaterTopBarCollapser * _Nullable * _Nullable outCollapser);
void LCUpdaterInstallAppListSurfaces(
    UIViewController *host, UIStackView *topStack,
    CGFloat estimatedRowHeight, CGFloat sectionHeaderHeight,
    UITableView * _Nullable * _Nullable outTableView,
    UICollectionView * _Nullable * _Nullable outCollectionView,
    UIRefreshControl * _Nullable * _Nullable outTableRefresh,
    UIRefreshControl * _Nullable * _Nullable outCollectionRefresh);


@interface LCUpdaterInstalledManageViewController : UITableViewController
- (instancetype)initWithApp:(LCInstalledApp * _Nonnull)app match:(LCAppUpdateMatch * _Nullable)match;
/// Source identities captured by the presenting page; nil rebuilds.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *sourceDisplayMap;
@end

/// Shared bundle-identifier list page (Ignored / Followed
/// apps): gated reload, remove-all confirmation, empty
/// state, swipe-to-remove. Subclasses supply only the
/// strings, symbols, colors and service actions below.
@interface LCUpdaterBundleListViewController : UITableViewController
- (NSString *)bundleListTitle;
- (NSDictionary<NSString *, NSDictionary *> *)bundleListEntries;
- (NSString *)bundleListRemoveAllTitle;
- (NSString *)bundleListConfirmTitle;
- (NSString *)bundleListConfirmMessageForCount:(NSUInteger)count;
- (void (^)(void))bundleListRemoveAllAction;
- (void (^)(void))bundleListAfterRemoveAllAction;
- (NSString *)bundleListEmptySymbol;
- (NSString *)bundleListEmptyTitle;
- (NSString *)bundleListCellReuseIdentifier;
- (NSString *)bundleListIconSymbol;
- (UIColor *)bundleListIconColor;
- (NSString *)bundleListSwipeTitle;
- (UIColor *)bundleListSwipeColor;
- (NSString *)bundleListSwipeSymbol;
- (void (^)(NSString *bundleIdentifier))bundleListRemoveEntryAction;
@end

@interface LCUpdaterIgnoredAppsViewController : LCUpdaterBundleListViewController
@end

@interface LCUpdaterFollowedAppsViewController : LCUpdaterBundleListViewController
@end

BOOL LCUpdaterAppNeedsUnlock(LCSourceApp * _Nullable app);
NSString * _Nonnull LCUpdaterDetailsAccessibilityLabel(NSString * _Nonnull appName,
                                                    NSString * _Nonnull version,
                                                    LCUpdaterTargetResolution * _Nonnull resolution,
                                                    LCInstalledApp * _Nullable installed,
                                                    NSString * _Nullable subtitle,
                                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity);
NSString * _Nonnull LCUpdaterInstallAccessibilityLabel(LCUpdaterTargetResolution * _Nonnull resolution,
                                                    NSString * _Nonnull appName,
                                                    NSString * _Nonnull version,
                                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity);
NSUInteger LCUpdaterMeasuredGridMarkerBudget(UIFont * _Nullable font, CGFloat width, NSUInteger lines);
NSDictionary<NSString *, NSString *> *
LCUpdaterMeasuredSourceHeads(LCUpdaterSnapshot * _Nullable snapshot, UIFont * _Nullable font, CGFloat width);
void LCUpdaterPresentUnlock(UIViewController *host,
                                   LCSourceApp *app,
                                   NSString * _Nullable installedVersion,
                                   NSString * _Nullable bundleIdentifier,
                                   NSURL * _Nullable iconURL, UIImage * _Nullable iconImage,
                                   LCSourceVersion * _Nullable preferredVersion);
@interface LCUpdaterRecommendedSourcesView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, copy, nullable) void (^onSourcesChanged)(void);
- (void)refreshState;
@end

LCPillStyle LCUpdaterResolutionActionStyle(LCUpdaterTargetResolution * _Nullable resolution);
LCUpdaterTargetResolution * _Nullable LCUpdaterResolutionForSourceApp(LCSourceApp * _Nullable app,
                                                                  LCUpdaterSnapshot * _Nullable snapshot);
NSString * _Nullable LCUpdaterResolutionGridStatus(LCUpdaterTargetResolution * _Nullable resolution,
                                               LCInstalledApp * _Nullable installed);
NSString * _Nullable LCUpdaterResolutionHeaderStatus(LCUpdaterTargetResolution * _Nullable resolution,
                                                 LCInstalledApp * _Nullable installed);
NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nonnull
LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
    LCUpdaterSnapshot * _Nonnull snapshot,
    NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> * _Nullable gridMarkerBudgets);
extern const CGFloat kAppIconSize;

@interface LCUpdaterAddSourceViewController : UIViewController <UITextViewDelegate>
/// Tabs the sheet was presented from, captured at presentation
/// time: routing a tweak repo dismisses the sheet and opens
/// the unified import on the Tweaks tab, and a dismissed sheet
/// can no longer reach the tabs through its presenter chain.
@property (nonatomic, weak, nullable) id<LCUpdaterPageContainer> hostTabs;
@end

NS_ASSUME_NONNULL_END
