// LCAppUpdater — pure policy for clipboard source import/export,
// batch auto-link classification, and update-notification dedupe.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Foundation-only and side-effect free so the parsing / counting /
// dedupe decisions are unit-testable without UIKit or the network.
// Callers own persistence, alerts, and the actual linking.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One parsed source-list entry: {kind: @"json"|@"github",
/// value: URL string or @"owner/repo", key: normalized dedupe key}.
FOUNDATION_EXPORT NSString * const LCUpdaterSourceEntryKindKey;
FOUNDATION_EXPORT NSString * const LCUpdaterSourceEntryValueKey;
FOUNDATION_EXPORT NSString * const LCUpdaterSourceEntryKeyKey;
FOUNDATION_EXPORT NSString * const LCUpdaterSourceEntryKindJSON;
FOUNDATION_EXPORT NSString * const LCUpdaterSourceEntryKindGitHub;

/// Hard cap on entries one clipboard import may add. The
/// configured-source caps in the service use the same bound:
/// pasting 10k unique sources must not freeze the UI or bloat
/// defaults/refresh without limit. Excess entries are counted
/// in truncatedCount, never silently dropped.
FOUNDATION_EXPORT const NSUInteger LCUpdaterSourceListMaxEntries;

@interface LCUpdaterSourceListParseResult : NSObject
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, NSString *> *> *entries;
@property (nonatomic, assign) NSUInteger invalidCount;
/// Input past LCUpdaterSourceListMaxEntries (or past the
/// examined-input/text bounds) that was not parsed, counted
/// in unexamined items: JSON array elements and plain-text
/// lines. A line can carry several entries and a text-cap
/// cut can hide part of a line, so for plain text this is
/// a lower bound on skipped entries, never an exact count;
/// it is exact for JSON element lists.
@property (nonatomic, assign) NSUInteger truncatedCount;
@end

@interface LCUpdaterSourceListClassification : NSObject
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, NSString *> *> *addedEntries;
@property (nonatomic, assign) NSUInteger duplicateCount;
@end

/// Normalize one candidate string into an entry, or nil when it is
/// neither an http/https URL nor an owner/repo (a github.com repo URL
/// normalizes to the GitHub kind). No scheme guessing: batch import
/// validates strictly, unlike the single-add field.
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> * _Nullable
LCUpdaterSourceEntryFromString(NSString * _Nullable candidate);

/// Dedupe key for an entry kind/value pair, or nil when invalid.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterSourceEntryKey(
    NSString *kind, NSString *value);

/// Canonical identity key for a JSON source URL, or nil when the
/// value is not an http/https URL. Spellings of the same source
/// share one key: http/https, host case and a leading "www.",
/// scheme-default ports, fragments, trailing slashes, dot
/// segments, duplicate slashes, percent-encoding variants, query
/// ordering (unique keys only; repeated keys keep their order),
/// GitHub raw spellings (raw.githubusercontent.com vs
/// github.com/…/raw/…, refs/heads/ prefixes — refs/tags/ stays
/// distinct from a same-named branch — jsDelivr /gh/ mirrors) and
/// proxy-prefixed URLs (https://proxy.example/https://…) whose
/// outer URL has no query, userinfo, or non-default port. Raw /
/// jsDelivr spellings with userinfo or a non-default port, and
/// https://host:80 / http://host:443, keep their own identity.
/// Path case and the query itself still distinguish sources, so
/// tokenized URLs stay distinct. This is the one key every add /
/// import / recommended / load path dedupes by.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterCanonicalJSONSourceKey(
    NSString * _Nullable value);

/// Dedupe keys for already-configured JSON sources, for import /
/// recommended-source checks. Configured URLs key by canonical
/// identity directly — NOT through LCUpdaterSourceEntryKey, whose
/// batch-entry parsing reclassifies some configured JSON URLs
/// (e.g. a github.com/owner/repo-shaped URL) as GitHub entries and
/// would miss the duplicate. Non-http entries (local files) key by
/// exact string under a "raw:" prefix, which can never collide
/// with a canonical "json:" key.
FOUNDATION_EXPORT NSSet<NSString *> *LCUpdaterExistingJSONSourceKeys(
    NSArray<NSString *> * _Nullable urlStrings);

/// YES when `urlString` is already among the configured sources
/// whose keys LCUpdaterExistingJSONSourceKeys produced.
FOUNDATION_EXPORT BOOL LCUpdaterJSONSourceIsConfigured(
    NSString * _Nullable urlString, NSSet<NSString *> *existingKeys);

/// Merge a stored JSON-source list (the LCAltStoreSourceURLs
/// shape): one entry per canonical source at its first
/// occurrence's position, preferring an https/direct spelling
/// over an http/proxy one; later duplicates are dropped. Entries
/// that are not usable source
/// strings (non-strings, blanks, non-http URLs such as local
/// files) are preserved verbatim — the list is shared with
/// LiveContainer, so merging must never delete data it does not
/// understand; exact repeats of a non-http string still merge.
/// `changed` (when non-NULL) reports whether anything was dropped.
FOUNDATION_EXPORT NSArray *LCUpdaterMergedJSONSourceEntries(
    NSArray * _Nullable stored, BOOL * _Nullable changed);

/// Merge a stored GitHub-repo list (the LCAppUpdaterGitHubRepos
/// shape, [{owner, repo, …}]): first occurrence of each
/// owner/repo (case-insensitive) wins, later duplicates are
/// dropped (a bundleIdentifier/displayName present only on a
/// dropped duplicate fills the survivor), malformed entries are
/// preserved verbatim.
FOUNDATION_EXPORT NSArray *LCUpdaterMergedGitHubRepoEntries(
    NSArray * _Nullable stored, BOOL * _Nullable changed);

/// Parse clipboard text: a JSON array of strings/objects, a JSON
/// object carrying a sources array (including this plugin's config
/// backup shape), or plain lines/tokens. Unparseable items count as
/// invalid; blank lines and #-comments are ignored.
FOUNDATION_EXPORT LCUpdaterSourceListParseResult *
LCUpdaterParseSourceListText(NSString * _Nullable text);

/// Split parsed entries into new vs duplicate, deduping both against
/// `existingKeys` and within the import itself (first wins).
FOUNDATION_EXPORT LCUpdaterSourceListClassification *
LCUpdaterClassifySourceEntries(
    NSArray<NSDictionary<NSString *, NSString *> *> *entries,
    NSSet<NSString *> *existingKeys);

/// Clipboard export text: a pretty JSON array of JSON source URLs
/// followed by owner/repo strings. Round-trips through the parser.
/// Values are copied as configured (no credential rewriting).
FOUNDATION_EXPORT NSString *LCUpdaterSourceListExportText(
    NSArray<NSString *> *jsonSourceURLs,
    NSArray<NSString *> *gitHubFullNames);

/// One recommended JSON source: {name: display name, url: source URL}.
/// Names are proper names and are not localized; the surrounding UI
/// (section title, Add / Added / Add All) is.
FOUNDATION_EXPORT NSString * const LCUpdaterRecommendedSourceNameKey;
FOUNDATION_EXPORT NSString * const LCUpdaterRecommendedSourceURLKey;

/// The built-in recommended JSON sources, in display order. Every URL
/// parses through LCUpdaterSourceEntryFromString; callers dedupe
/// them against configured sources via LCUpdaterExistingJSONSourceKeys
/// / LCUpdaterJSONSourceIsConfigured (canonical identity).
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, NSString *> *> *
LCUpdaterRecommendedSources(void);

/// Batch auto-link plan. Candidates are dictionaries
/// {bundleID, key, binding} where `key` identifies the distinct
/// source (same source listed twice is one candidate, not ambiguity)
/// and `binding` is the dictionary to persist for that app.
@interface LCUpdaterAutoLinkPlan : NSObject
/// [{bundleID, binding}] for apps with exactly one distinct candidate.
@property (nonatomic, copy) NSArray<NSDictionary *> *links;
@property (nonatomic, assign) NSUInteger ambiguousCount;
@property (nonatomic, assign) NSUInteger noMatchCount;
@property (nonatomic, assign) NSUInteger alreadyLinkedCount;
@end

/// Classify unmatched apps by exact bundle ID only. Apps that
/// already have a link are never overwritten; apps whose exact
/// bundle ID appears in more than one distinct source are skipped
/// as ambiguous. Bundle ID comparison is case-insensitive.
FOUNDATION_EXPORT LCUpdaterAutoLinkPlan *LCUpdaterPlanAutoLinks(
    NSArray<NSString *> *unmatchedBundleIdentifiers,
    NSArray<NSDictionary *> *candidates,
    NSSet<NSString *> *alreadyLinkedBundleIdentifiers);

/// Merge stored ignored-app records into the canonical per-app
/// form: keyed by trimmed lowercase bundle ID, value {appName}
/// (appName omitted when unknown). `current` is the per-app store;
/// `legacy` is the old per-version store ({version, buildVersion,
/// appName} per bundle ID) — every legacy entry migrates to a
/// whole-app ignore, dropping the version threshold, so a newer
/// version no longer reappears. Current entries win on conflict.
/// Malformed keys/entries are dropped; a legacy entry without a
/// version was never a valid ignore and is dropped too.
FOUNDATION_EXPORT NSDictionary<NSString *, NSDictionary *> *
LCUpdaterMergedIgnoredApps(NSDictionary * _Nullable current,
                           NSDictionary * _Nullable legacy);

/// Stable fingerprint of an update-identifier set (order-free).
/// Empty set fingerprints as the empty string.
FOUNDATION_EXPORT NSString *LCUpdaterUpdateSetFingerprint(
    NSArray<NSString *> *identifiers);

/// YES only when notifications are enabled, the set is non-empty,
/// and it differs from the last notified set.
FOUNDATION_EXPORT BOOL LCUpdaterShouldNotifyUpdateSet(
    BOOL enabled,
    NSArray<NSString *> *identifiers,
    NSString * _Nullable lastNotifiedFingerprint);

NS_ASSUME_NONNULL_END
