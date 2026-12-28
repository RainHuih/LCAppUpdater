// LCAppUpdater — GitHub-wide candidate search policy (Foundation only).
//
// Pure pieces of "Search GitHub" binding for unmatched apps: query
// construction, search-result parsing/merging, release IPA scanning,
// and candidate scoring with machine-readable reasons (the UI turns
// the reason flags into localized text). Networking lives in
// LCUpdaterService; nothing here touches UIKit or UserDefaults, so
// Tests/LCUpdaterGitHubSearchPolicyTests.m can cover it directly.
// Own implementation; no third-party code.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Which query surfaced a candidate. A repo found by both keeps both.
typedef NS_OPTIONS(NSUInteger, LCUpdaterGitHubMatchVia) {
    LCUpdaterGitHubMatchViaNone = 0,
    LCUpdaterGitHubMatchViaBundleIdentifier = 1 << 0,
    LCUpdaterGitHubMatchViaAppName = 1 << 1,
    /// Tweak search: topic:livecontainer query.
    LCUpdaterGitHubMatchViaTopic = 1 << 2,
    /// Tweak search: user typed this exact owner/repo.
    LCUpdaterGitHubMatchViaExactRepo = 1 << 3,
};

/// Why a candidate scored the way it did. The UI localizes these;
/// order in the choice list follows the declaration order here.
typedef NS_OPTIONS(NSUInteger, LCUpdaterGitHubCandidateReason) {
    LCUpdaterGitHubCandidateReasonNone = 0,
    /// Bundle ID appears verbatim in the repo name/description/topics.
    LCUpdaterGitHubCandidateReasonBundleIdentifierInMetadata = 1 << 0,
    /// Found by the bundle-ID query but the ID is not in the metadata
    /// GitHub returned (it matched the README), so it is weaker proof.
    LCUpdaterGitHubCandidateReasonBundleIdentifierInReadme = 1 << 1,
    /// Repo name equals the app name (normalized).
    LCUpdaterGitHubCandidateReasonExactName = 1 << 2,
    /// Repo name contains / is contained by the app name (normalized).
    LCUpdaterGitHubCandidateReasonSimilarName = 1 << 3,
    /// App name appears in the repo description.
    LCUpdaterGitHubCandidateReasonNameInDescription = 1 << 4,
    /// A non-draft release carries an .ipa/.tipa asset.
    LCUpdaterGitHubCandidateReasonHasIPA = 1 << 5,
    /// Releases were checked and none carries an .ipa/.tipa asset.
    LCUpdaterGitHubCandidateReasonNoIPA = 1 << 6,
    /// Pushed to within the last ~6 months.
    LCUpdaterGitHubCandidateReasonRecentlyUpdated = 1 << 7,
    LCUpdaterGitHubCandidateReasonFork = 1 << 8,
    LCUpdaterGitHubCandidateReasonArchived = 1 << 9,
    /// Already in the user's GitHub source list.
    LCUpdaterGitHubCandidateReasonAlreadyAdded = 1 << 10,
    /// A non-draft release carries a .dylib/.deb asset, so the
    /// repo can be imported as a tweak instead of bound as an
    /// app source (Issue #30 unified import).
    LCUpdaterGitHubCandidateReasonHasTweak = 1 << 11,
    /// Name/description/topics mention LiveContainer.
    LCUpdaterGitHubCandidateReasonLiveContainer = 1 << 12,
    /// User typed this exact owner/repo (tweak search).
    LCUpdaterGitHubCandidateReasonExactRepo = 1 << 13,
};

/// One repository candidate for binding an unmatched app.
@interface LCUpdaterGitHubCandidate : NSObject
@property (nonatomic, copy) NSString *owner;
@property (nonatomic, copy) NSString *repo;
@property (nonatomic, readonly) NSString *fullName;
@property (nonatomic, copy, nullable) NSString *repoDescription;
@property (nonatomic, copy) NSArray<NSString *> *topics;
@property (nonatomic, assign) NSInteger stars;
@property (nonatomic, strong, nullable) NSDate *pushedAt;
@property (nonatomic, assign) BOOL isFork;
@property (nonatomic, assign) BOOL isArchived;
@property (nonatomic, assign) LCUpdaterGitHubMatchVia matchedVia;
/// Set by the service when the repo is already a configured source.
@property (nonatomic, assign) BOOL alreadyAdded;
/// Release check outcome: releasesChecked=NO means unknown (not yet
/// checked, or the check failed) — never present that as "no IPA".
@property (nonatomic, assign) BOOL releasesChecked;
@property (nonatomic, assign) BOOL hasIPAAsset;
/// A non-draft release carries a .dylib/.deb asset. Only
/// meaningful when releasesChecked is YES.
@property (nonatomic, assign) BOOL hasTweakAsset;
@property (nonatomic, copy, nullable) NSString *latestIPATag;
@property (nonatomic, strong, nullable) NSDate *latestIPAReleaseDate;
/// Filled by LCUpdaterScoreGitHubCandidate.
@property (nonatomic, assign) NSInteger score;
@property (nonatomic, assign) LCUpdaterGitHubCandidateReason reasons;
@end

/// Search query for a bundle ID, or nil when there is nothing to
/// search for. Phrase-quoted so GitHub matches the dotted ID as one
/// term across name/description/README; forks included (sideload IPA
/// repos are often forks) and penalized in scoring instead.
NSString *_Nullable LCUpdaterGitHubBundleIdentifierQuery(
    NSString *_Nullable bundleIdentifier);

/// Search query for an app name, or nil when the name is too short or
/// generic to search (under 2 alphanumeric characters after trimming
/// quotes). Phrase-quoted across name/description.
NSString *_Nullable LCUpdaterGitHubAppNameQuery(NSString *_Nullable appName);

/// api.github.com repository-search URL for a query string.
NSURL *_Nullable LCUpdaterGitHubSearchURL(NSString *query);

/// Parses one `items[]` entry of a repository-search response.
/// Returns nil for entries without a usable owner/repo.
LCUpdaterGitHubCandidate *_Nullable LCUpdaterGitHubCandidateFromSearchItem(
    id _Nullable item, LCUpdaterGitHubMatchVia matchedVia);

/// Merges candidates from several queries: one entry per repo
/// (case-insensitive full name), matchedVia OR-ed, the richer
/// metadata kept. Input order is preserved for first sightings.
NSArray<LCUpdaterGitHubCandidate *> *LCUpdaterMergeGitHubCandidates(
    NSArray<LCUpdaterGitHubCandidate *> *candidates);

/// Scans a raw `releases` array (newest first, as the API returns)
/// for .ipa/.tipa assets on non-draft, non-prerelease releases
/// (install selection is stable-only, so latestIPATag names
/// what would actually install; tweak assets still count from
/// prereleases) and records the outcome on the candidate,
/// marking releasesChecked. A nil or
/// malformed payload (no recognizable release objects) is a
/// failed fetch, not a check: releasesChecked stays NO. An
/// empty array is a genuine no-releases answer and marks it.
void LCUpdaterApplyGitHubReleasesToCandidate(
    LCUpdaterGitHubCandidate *candidate, NSArray *_Nullable releases);

/// Scores a candidate 0–100 against the app and fills `score` and
/// `reasons`. `now` is injected so recency is testable. Safe to call
/// again after the release check to fold the IPA result in.
void LCUpdaterScoreGitHubCandidate(LCUpdaterGitHubCandidate *candidate,
                                   NSString *_Nullable appName,
                                   NSString *_Nullable bundleIdentifier,
                                   NSDate *now);

/// Scores every candidate and returns them best-first (score, then
/// stars, then most recently pushed), capped at `limit` and dropping
/// anything below `minimumScore`.
NSArray<LCUpdaterGitHubCandidate *> *LCUpdaterRankGitHubCandidates(
    NSArray<LCUpdaterGitHubCandidate *> *candidates,
    NSString *_Nullable appName,
    NSString *_Nullable bundleIdentifier,
    NSDate *now,
    NSInteger minimumScore,
    NSUInteger limit);

/// Tweak search input that is exactly owner/repo, a
/// github.com repo URL (including a known repo subpage such
/// as /tree/main or /releases, with query/fragment dropped),
/// or an SSH clone address (git@github.com:owner/repo.git):
/// normalized "owner/repo", else nil.
NSString *_Nullable LCUpdaterGitHubExactRepoFromInput(
    NSString *_Nullable input);

/// Bounded tweak-search queries for a keyword (empty keyword
/// = browse LiveContainer tweaks). At most 3 queries:
/// topic-qualified, LiveContainer-qualified phrase, and a
/// general tweak query. All exclude forks/archived server-side.
NSArray<NSString *> *LCUpdaterGitHubTweakQueries(
    NSString *_Nullable keyword);

/// Tweak ranking: drops archived/forks and stale zero-star
/// noise (exact-repo matches always kept), scores tweak
/// asset / LiveContainer mention / keyword match / stars /
/// recency, best-first, capped at `limit`.
NSArray<LCUpdaterGitHubCandidate *> *LCUpdaterRankGitHubTweakCandidates(
    NSArray<LCUpdaterGitHubCandidate *> *candidates,
    NSString *_Nullable keyword,
    NSDate *now,
    NSUInteger limit);

NS_ASSUME_NONNULL_END
