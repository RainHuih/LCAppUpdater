// LCAppUpdater — host app-list parsing policy (Foundation only).
//
// LiveContainer's LCUITweakHelper exposes +apps / +hiddenApps
// (LCAppModel elements). The element shape is not a stable public
// contract for us, so parsing is defensive: dictionaries and model
// objects are both accepted, fields are probed by alias through
// KVC/selector checks inside @try, and anything unrecognised is
// dropped. Callers always keep their own filesystem scan as the
// fallback; host records only annotate/supplement it.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCUpdaterHostAppRecord : NSObject
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *displayName;
/// Data-container folder name / UUID when the host exposes it.
@property (nonatomic, copy, nullable) NSString *containerFolder;
/// Absolute .app path when the host exposes it (NSString or NSURL).
@property (nonatomic, copy, nullable) NSString *bundlePath;
@property (nonatomic, copy, nullable) NSString *version;
@property (nonatomic, assign) BOOL hidden;
/// YES when `hidden` came from the record itself, not the list
/// default (apps vs hiddenApps).
@property (nonatomic, assign) BOOL hasHiddenValue;
@end

/// Parse a host apps/hiddenApps value into records. Non-array
/// values, non-dict/non-object elements, and elements with no
/// recognisable identity field are skipped; never throws.
/// At most 2000 elements are parsed; `stats` then carries a
/// `truncated` count so the cap is visible, not silent.
/// `stats`, when given, also receives: elementClass (first
/// element), parsed/skipped counts, and per-field hit counts
/// keyed hit.bundleIdentifier / hit.displayName /
/// hit.containerFolder / hit.bundlePath / hit.version /
/// hit.hidden.
NSArray<LCUpdaterHostAppRecord *> *
LCUpdaterHostAppRecordsFromValue(id _Nullable value,
                                BOOL defaultHidden,
                                NSMutableDictionary *_Nullable stats);

/// Strict identity match against a scanned app: equal bundle
/// path ("/private/var" and "/var" spellings folded), or
/// container folder matching the .app folder name with the
/// bundle identifiers also agreeing. The container name
/// alone — exact ("Foo.app") or bare ("Foo") — is
/// clone-ambiguous: private/shared clones share it, and
/// first-scan-wins claimed the wrong clone's hidden state.
/// Differing bundle identifiers never match. Bundle-id-only
/// matching is deliberately NOT strict (clones share a
/// bundle id); callers may apply it when unique.
BOOL LCUpdaterHostRecordMatchesInstalled(
    LCUpdaterHostAppRecord *record,
    NSString *_Nullable bundleIdentifier,
    NSString *_Nullable folderName,
    NSString *_Nullable bundlePath);

NS_ASSUME_NONNULL_END
