// LCAppUpdater — read Payload/*.app/Info.plist from an IPA (zip).
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface LCUpdaterIPAInfo : NSObject
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, copy, nullable) NSString *displayName;
@property (nonatomic, copy, nullable) NSString *minimumOSVersion;
@property (nonatomic, assign) int64_t fileSize;
@end
/// Synchronous, bounded (central directory + one entry, <=4MB plist).
/// Call off main thread. Nil when not a readable IPA, when the
/// identity plist or its parent directories are symlinks or
/// non-regular entries, when a case/normalization variant of
/// an app Info.plist shares the archive (APFS would merge
/// them at extraction), when the identity bytes overlap the
/// central directory or another entry, or when the plist is
/// nested/object-heavy beyond a real Info.plist's shape.
LCUpdaterIPAInfo * _Nullable LCUpdaterReadIPAInfo(NSString *path);

typedef NS_ENUM(NSInteger, LCUpdaterIPAIdentityVerdict) {
    /// Bundle and version/build agree with the listing.
    LCUpdaterIPAIdentityOK = 0,
    /// Show a warning; install may proceed after the user confirms
    /// (a readable bundle mismatch on any install — encrypted
    /// sources may declare a synthetic bundle ID, listings go
    /// stale — a version/build mismatch against the declared
    /// tag, or identity could not be verified).
    LCUpdaterIPAIdentityWarning,
    /// Do not hand off: on a rollback/backup-guarded install
    /// (strictVersion) an unreadable IPA blocks, as does a
    /// version mismatch whose actual
    /// direction inverts the declared one against the installed
    /// version (see LCUpdaterIPAIdentityCheckWithInstalled).
    /// Self-update/tweak identity is checked separately and
    /// stays strict.
    LCUpdaterIPAIdentityBlocked
};

/// Compare an IPA's actual identity against the listing that
/// offered it. Clean version and build compare separately: a
/// declared "1.2.3 (45)" matches version 1.2.3 + build 45, and a
/// declared clean version matches any build. `declaredBuild`
/// (when set) wins over a build suffix in `declaredVersion`.
/// A version/build mismatch against the declared tag only ever
/// warns — sources routinely tag a release differently from
/// the IPA's internal version, and the confirm card shows the
/// actual version — even on rollback/backup-guarded installs.
/// A readable bundle mismatch only ever warns (the confirm
/// card shows expected vs actual; confirming binds the actual
/// bundle to the source). Strict (strictVersion) blocks only
/// a missing bundle/version/build that cannot be verified, or
/// a nil info (unreadable IPA); ordinary installs warn instead.
/// With nothing declared, strict warns (version unverifiable)
/// rather than reporting OK; a declared build matching the
/// actual build while the declared "version" is that build
/// still gets the strict direction check against the
/// installed version.
/// YES only when a valid declared size (positive integral) differs
/// from the actual byte count. A size mismatch alone warns at the
/// confirm sheet; it never rejects a download/archive by itself
/// (encrypted sources may declare rounded sizes). SHA-256 stays
/// strict wherever declared.
BOOL LCUpdaterDeclaredSizeMismatch(NSNumber * _Nullable declaredSize,
                                   int64_t actualSize);
LCUpdaterIPAIdentityVerdict LCUpdaterIPAIdentityCheck(
    LCUpdaterIPAInfo * _Nullable info,
    NSString * _Nullable expectedBundleIdentifier,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    BOOL strictVersion);

/// As above, plus direction safety against the installed
/// version/build on strict installs: a declared-vs-actual
/// version/build mismatch still warns and may proceed (a
/// rollback to an older actual, or an update to a newer actual
/// under a mismatched tag), UNLESS the actual direction inverts
/// the declared one — declared newer than installed but actual
/// older (an "update" that downgrades), or declared older than
/// installed but actual newer (a "rollback" that upgrades).
/// An inverted direction blocks; a same-version reinstall,
/// an unknown/incomparable installed version, and ordinary
/// (non-strict) installs only warn. `installedVersion` may
/// carry a " (build)" suffix when `installedBuild` is nil.
LCUpdaterIPAIdentityVerdict LCUpdaterIPAIdentityCheckWithInstalled(
    LCUpdaterIPAInfo * _Nullable info,
    NSString * _Nullable expectedBundleIdentifier,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    BOOL strictVersion,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild);
NS_ASSUME_NONNULL_END
