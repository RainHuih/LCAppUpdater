// LCAppUpdater — Dev-channel whitelist policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// The Dev row in Settings is shown to whitelisted GitHub
// accounts (plus anyone who already enabled the Dev channel).
// The list lives in a secret gist Hui controls —
// whitelist.json: {"users":["rainhuih"]} — so granting or
// revoking access is a gist edit, not a release. The gist raw
// URL is not a secret (anyone with the link can read a secret
// gist); the private dev repo stays owner-only, so a listed
// account still needs repo access + a token to download.
//
// Failure handling is fail-open for the owner only: a fetch
// failure falls back to the last cached list while that
// cache is still usable (see LCUpdaterDevWhitelistCacheUsable),
// and with no usable cache to the hardcoded owner, so a gist
// outage can never lock Hui out of his own Dev channel —
// but a removed account cannot keep the Dev row forever on
// a stale cache when fetches keep failing. A successfully
// fetched list governs as-is.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Raw URL of the whitelist gist (whitelist.json). Empty
/// until the gist exists: fetching is skipped and the owner
/// fallback applies. Fill with the gist's raw URL
/// (https://gist.githubusercontent.com/<user>/<id>/raw/whitelist.json).
FOUNDATION_EXPORT NSString * const LCUpdaterDevWhitelistURLString;

/// Hardcoded owner fallback, used only when no list has ever
/// been fetched successfully.
FOUNDATION_EXPORT NSString * const LCUpdaterDevWhitelistOwner;

/// Parse whitelist JSON data into a set of lowercase GitHub
/// logins. Accepts {"users":[...]}; anything else (wrong
/// shape, non-string entries only, oversized) returns nil so
/// the caller keeps its cache instead of trusting garbage.
/// Individual invalid entries are dropped; an explicitly
/// empty users array parses to an empty set (revoke-all is a
/// valid list, distinct from a parse failure).
NSSet<NSString *> * _Nullable
LCUpdaterDevWhitelistUsersFromData(NSData * _Nullable data);

/// Case-insensitive membership; nil/empty account never matches.
BOOL LCUpdaterDevWhitelistContains(NSSet<NSString *> * _Nullable users,
                                   NSString * _Nullable account);

/// Whether a fetch is due: never fetched, last success older
/// than the TTL, or a future timestamp (clock moved back).
/// A recent failed attempt also throttles retries.
BOOL LCUpdaterDevWhitelistFetchDue(NSDate * _Nullable lastSuccess,
                                   NSDate * _Nullable lastAttempt,
                                   NSDate *now);

/// Whether a cached list fetched at `fetchedAt` may still be
/// trusted at `now` when refetching fails. Bounded both
/// ways: older than the max cache age (30 days) is expired —
/// revocation must eventually take effect even if the gist
/// stays unreachable — and a fetch stamp far in the future
/// (clock moved back beyond skew tolerance) is untrustworthy.
/// No fetch stamp at all is never usable. Expiry only drops
/// to the owner fallback, never locks the owner out.
BOOL LCUpdaterDevWhitelistCacheUsable(NSDate * _Nullable fetchedAt,
                                      NSDate *now);

/// Effective Dev-row visibility. `users` is the best known
/// list (fresh or usable cache), nil when none is available:
/// then only the owner fallback matches. A token is required
/// to newly enable (the private repo needs it). An
/// already-enabled Dev channel always shows the row,
/// whitelist or not: the row carries the off switch, and
/// hiding it would strand a revoked account on the Dev
/// channel with no way back. The row is only a UI gate —
/// downloading still needs the private repo's ACL + token,
/// which is the actual access control.
BOOL LCUpdaterDevRowVisible(BOOL devChannelEnabled,
                            BOOL hasToken,
                            NSString * _Nullable account,
                            NSSet<NSString *> * _Nullable users);

/// Best known whitelist, fetching synchronously when due.
/// Call off-main only (Settings entry-summary refresh does).
/// Returns nil when no list was ever fetched or the cached
/// list has expired and refetching failed (owner fallback
/// then applies in LCUpdaterDevRowVisible).
NSSet<NSString *> * _Nullable LCUpdaterDevWhitelistUsers(void);

NS_ASSUME_NONNULL_END
