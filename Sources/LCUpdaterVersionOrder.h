// LCAppUpdater — shared numerical version ordering and installed identity.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSComparisonResult LCUpdaterVersionCompare(NSString * _Nullable a,
                                                             NSString * _Nullable aBuild,
                                                             NSString * _Nullable b,
                                                             NSString * _Nullable bBuild);

FOUNDATION_EXPORT BOOL LCUpdaterVersionsAreComparable(NSString * _Nullable a,
                                                       NSString * _Nullable b);

FOUNDATION_EXPORT BOOL LCUpdaterVersionIsNumeric(NSString * _Nullable value);

FOUNDATION_EXPORT BOOL LCUpdaterVersionIsOlder(NSString * _Nullable installed,
                                               NSString * _Nullable installedBuild,
                                               NSString * _Nullable latest,
                                               NSString * _Nullable latestBuild);

FOUNDATION_EXPORT BOOL LCUpdaterVersionMatchesInstalled(NSString * _Nullable version,
                                                        NSString * _Nullable buildVersion,
                                                        NSString * _Nullable installedVersion,
                                                        NSString * _Nullable installedBuild);

/// Canonical spelling of one version/build component, mirroring
/// the comparator's parse exactly so identity/dedupe and ordering
/// can never disagree about a respelling: trimmed, a leading "v"
/// before a digit dropped, numeric components de-zeroed with
/// trailing zero components dropped (a version keeps at least
/// two components, a build at least one), and a clean suffix
/// reduced to its lowercased alpha/numeric tokens joined by "."
/// with numeric tokens de-zeroed — "2.0:beta", "2.0-Beta" and
/// "v2.0 beta" are all "2.0-beta"; "2.0-beta.1", "2.0-beta1"
/// and "2.0-Beta01" are all "2.0-beta.1"; a non-numeric
/// "Beta01" is "beta.1", matching "beta1". A numeric build's
/// suffix is dropped entirely ("20a" and "20b" are both "20"),
/// because the comparator ignores it. A suffix carrying
/// punctuation outside the comparator's separator set keeps its
/// exact spelling lowercased with separator edges trimmed —
/// the comparator's own dirty-suffix shape — over the same
/// normalized numeric components, so "1.0-Beta!", "v1.00-beta!"
/// and "1.0--beta!" are one identity and distinct dirty
/// suffixes never collide.
FOUNDATION_EXPORT NSString *LCUpdaterVersionCanonicalComponent(
    NSString * _Nullable value, BOOL isBuild);

/// Split a trailing " (build)" suffix off a version, the form
/// some listings carry in the version field itself
/// ("1.2.3 (45)" -> clean "1.2.3", build "45"). Only a final
/// parenthesised group with no nested parens/space inside is a
/// build; anything else is part of the version as written.
/// Non-string input yields nil/nil; a blank string yields
/// clean @"" and build nil. Callers that spell "unknown" as
/// nil (alias identity) or @"" (fallback matching) adapt the
/// clean result at their wrapper.
FOUNDATION_EXPORT void LCUpdaterVersionSplitBuildSuffix(
    NSString * _Nullable version,
    NSString * _Nullable * _Nullable outCleanVersion,
    NSString * _Nullable * _Nullable outBuildVersion);

NS_ASSUME_NONNULL_END
