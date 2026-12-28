// LCAppUpdater — locked (paid) JSON source unlock protocol.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Protocol (verified against a live esign-ecosystem source):
//   manifest:  { unlockURL: "https://host/unlock.php?udid=",
//                payURL: "https://…", apps: [{lock: "1", downloadURL: ""}] }
//   redeem:    GET <unlockURL><UDID>&code=<unlock code>
//              -> {"code":1,"msg":"…成功…"} / {"code":0,"msg":"解锁码不存在"}
//   after redeeming, re-fetching the source with ?udid=<UDID> returns
//   the same apps with downloadURL filled in.
//
// Transport/scope rules: the UDID and unlock code only ever travel
// over HTTPS. A redeem authorizes exactly the configured source URL
// it was redeemed for (scheme/host/port/path/query) — never a
// canonical variant (http, www, proxy-prefixed) of it.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// YES for a plausible device UDID: 40 hex digits (pre-A12) or
/// 8 hex, a dash, 16 hex (A12 and later), either case, surrounding
/// whitespace ignored. Anything else — a pasted unlock code, a
/// mistyped digit — must be refused before it is stored or sent:
/// storing it would overwrite the working UDID every authorized
/// source fetches with, and redeeming would bind the code to it.
BOOL LCUpdaterUDIDIsValid(NSString * _Nullable udid);

/// lock/locked/islock values arrive as "1"/"0", 1/0 or true/false.
BOOL LCUpdaterSourceAppIsLocked(NSDictionary * _Nullable appDictionary);

/// YES only for an https URL with a host: the only transport the
/// UDID / unlock code may use.
BOOL LCUpdaterURLIsHTTPS(NSURL * _Nullable url);

/// A payURL is opened in the browser as-is, so it must be https
/// with a host; any other scheme is refused, never opened.
BOOL LCUpdaterPayURLIsAllowed(NSURL * _Nullable url);

/// Exact unlock authorization identity for a configured source URL:
/// scheme/host/port/path/query as configured (scheme and host
/// case-normalized, default port dropped, www kept, userinfo
/// refused). nil for non-https URLs, which can never be authorized
/// to receive the UDID. Legacy canonical marks (no "unlock:v1:"
/// prefix) are not authorization keys and must be ignored.
NSString * _Nullable LCUpdaterUnlockAuthorizationKey(NSURL * _Nullable url);

/// HTTPS form of a configured source URL: an http URL upgrades to
/// https on the same host/path/query (port 80 dropped, other
/// ports kept), an https URL is itself, anything else (userinfo,
/// other schemes, no host) is nil. Locked sources are commonly
/// configured over http while their unlockURL is https; the UDID
/// must still only travel over https, so authorization and the
/// ?udid= fetch use this upgraded form instead of silently
/// authorizing nothing (which consumed the code server-side and
/// left the source locked forever).
NSURL * _Nullable LCUpdaterUnlockHTTPSVariantURL(NSURL * _Nullable url);

/// Authorization key for a configured source URL, http included:
/// the exact key of its HTTPS variant. nil when no HTTPS variant
/// exists — redeem must refuse before contacting the server, so
/// a code is never consumed for a source that cannot be
/// authorized.
NSString * _Nullable LCUpdaterUnlockAuthorizationKeyForSourceURL(
    NSURL * _Nullable url);

/// Fetch URL for an authorized source: its HTTPS variant carrying
/// ?udid=. Nil when the source has no HTTPS variant or the UDID
/// is blank.
NSURL * _Nullable LCUpdaterUnlockFetchURL(NSURL * _Nullable url,
                                          NSString * _Nullable udid);

/// Recovery decision for a UDID-only check (no code): the
/// target app downloadable is the proof. Another
/// still-locked-flagged app downloadable only proves it when
/// the target app is absent from the payload (renamed/removed
/// listing); a present-but-still-locked target is not marked
/// unlocked on another app's evidence. A free app being
/// downloadable proves nothing either way.
BOOL LCUpdaterUnlockRecoveryShouldMark(
    BOOL targetAppPresent,
    BOOL targetAppDownloadable,
    BOOL anyLockedAppDownloadable);

/// Whether a preflight payload is actually this source: at
/// least one parsed app, and either the unlock target itself
/// or any locked-flagged app among them. An empty / error
/// payload ({}, apps: [], an error object) parses as a
/// "successful" fetch with zero apps, and a wrong-variant
/// payload can list only unrelated free apps; neither proves
/// the post-redeem refresh will ever show the unlocked app,
/// so neither may spend a code. A renamed target is covered
/// by the locked-app leg; a target whose lock flag was
/// dropped is covered by the target leg.
BOOL LCUpdaterUnlockPreflightPayloadIsSource(
    NSUInteger appCount,
    BOOL targetAppPresent,
    BOOL anyLockedAppPresent);

/// Redeem preflight decision, for every configured scheme.
/// The preflight is the blank-code recovery fetch (https
/// variant + ?udid=, the exact fetch authorization will use)
/// run BEFORE any code is spent:
/// - already authorized for this UDID (target downloadable):
///   recover without the code. This is what stops a second
///   code being consumed when the user re-enters one after a
///   successful redeem whose refresh was cancelled / never
///   landed, on https sources exactly as on http ones — and
///   when the server authorized the UDID but the local
///   authorization was lost (removed/re-added source).
/// - fetch failed, or the payload is not actually this
///   source (above): refuse with the code untouched.
///   Redeeming first could consume the code for a source
///   whose https variant / refresh payload is dead, empty
///   or wrong, leaving it broken forever.
/// - fetchable, this source, still locked: proceed to
///   redeem. A locally-authorized source the server no
///   longer honors lands here too, so a fresh code still
///   works instead of a false "already unlocked".
typedef NS_ENUM(NSInteger, LCUpdaterUnlockPreflightDecision) {
    LCUpdaterUnlockPreflightProceedToRedeem = 0,
    LCUpdaterUnlockPreflightRecoveredWithoutCode,
    LCUpdaterUnlockPreflightRefuseCodeUntouched,
};
LCUpdaterUnlockPreflightDecision LCUpdaterUnlockPreflightDecide(
    BOOL payloadFetchable,
    BOOL payloadIsSource,
    BOOL recoveryShouldMark);

/// Recovery verdict over one fetched payload's app facts.
/// Each fact is a dictionary with optional `bundleIdentifier`
/// and `name` strings and `locked` / `downloadable` NSNumber
/// bools (downloadable already judged by the caller: a usable,
/// non-rejected download URL). Target identity is resolved
/// over the whole payload, never per app in isolation:
/// - An exact bundle-ID match (trimmed, case-insensitive) is
///   the target. When one is present, name-only matches on
///   OTHER apps contribute nothing: a same-named free app
///   listed beside the still-locked target must not prove
///   recovery and gate the redeem that would unlock it.
/// - Only when no exact-bundle app is present may a name
///   match stand in for the target, and only on a listing
///   with a blank bundle ID (the listing that has no bundle
///   identity of its own to contradict the name). A
///   different-bundle same-name app is a different app.
///   A locked downloadable blank-bundle name listing
///   proves recovery (lock flag kept, downloadURL filled).
///   A FREE downloadable one (lock flag dropped on unlock,
///   downloadURL filled) proves it only with the known
///   pre-state `targetWasLockedUndownloadable` — Unlock is
///   only offered for a currently locked, undownloadable
///   target, so that listing becoming downloadable in the
///   UDID fetch is the unlock taking effect — and only
///   when no locked undownloadable same-name twin is
///   present: that twin beside a free downloadable one is
///   the still-locked target beside its free twin, which
///   must never mark recovery or gate the redeem. Without
///   the pre-state a free listing proves nothing either
///   way, as it was downloadable before any unlock.
/// The out params report the resolved target presence and
/// whether any locked-flagged app is present, for the
/// preflight's is-this-source gate.
BOOL LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
    NSArray<NSDictionary *> * _Nullable appFacts,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable targetName,
    BOOL targetWasLockedUndownloadable,
    BOOL * _Nullable outTargetPresent,
    BOOL * _Nullable outAnyLockedPresent);

/// Post-unlock rebind choice: after redeem/recovery the
/// source is refreshed and the app the user tapped must be
/// re-found in the refreshed library before anything is
/// installed. Each candidate fact is a dictionary with
/// `locked` / `exactSource` / `usable` NSNumber bools
/// (usable = has a policy-allowed download version, the
/// tapped version when one was preferred). Returns the
/// chosen candidate index, or -1 to install nothing.
/// - Bundle-ID match (nameOnlyMatch NO): identity is
///   exact, so the first usable candidate wins, exact-
///   source spellings preferred.
/// - Name-only match (blank bundle ID): same-name twins
///   are different apps until proven otherwise. The
///   locked-flagged usable candidate is the unlocked
///   target (lock flag kept, downloadURL filled) and is
///   preferred over a free downloadable twin, which must
///   never be installed in its place; a locked candidate
///   that is not usable beside only free usable twins
///   likewise installs nothing. With no locked
///   candidate at all (lock flag dropped on unlock) a single
///   usable candidate wins; several usable candidates —
///   or several locked ones — are ambiguous and refused
///   (-1) unless exactly one of them is from the exact
///   configured source spelling, which disambiguates.
NSInteger LCUpdaterUnlockRebindCandidateIndex(
    NSArray<NSDictionary *> * _Nullable candidateFacts,
    BOOL nameOnlyMatch);

/// Build the redeem URL: unlockURL may already end in "udid=" (the
/// common shape), carry other query items, or have no query at all.
/// The UDID and code are strict percent-encoded ('+' included, so a
/// PHP backend cannot decode it as a space). Returns nil when
/// unlockURL is not https or udid/code is unusable.
NSURL * _Nullable LCUpdaterUnlockRedeemURL(NSURL * _Nullable unlockURL,
                                          NSString * _Nullable udid,
                                          NSString * _Nullable code);

/// Set udid=<UDID> on a source URL, replacing any existing udid
/// value (empty or stale) instead of keeping it. The value is strict
/// percent-encoded. Returns the URL unchanged when udid is blank.
NSURL * _Nullable LCUpdaterURLByAppendingUDID(NSURL * _Nullable url,
                                             NSString * _Nullable udid);

/// Redirect guard for requests carrying the UDID / unlock code:
/// an https->http downgrade is refused whenever the original URL
/// carries a udid or code item, and a redeem (code item) may not
/// redirect cross-host at all — the disclosed unlock host is the
/// only host that receives the code. Other redirects pass.
BOOL LCUpdaterUnlockRedirectIsAllowed(NSURL * _Nullable originalURL,
                                      NSURL * _Nullable redirectURL);

/// Parse a redeem response with its HTTP status. Success requires a
/// 2xx status AND an explicit success code (strict numeric 1 / "1";
/// JSON true and 1.9 do not count), or — when the
/// server sends no code at all — an anchored exact success message
/// ("解锁成功", "success", …). Negations such as 不成功 / 未成功 /
/// unsuccessful never count, and a non-1 code always fails.
/// message receives the server msg (or nil) either way.
BOOL LCUpdaterParseUnlockResponseWithStatus(NSData * _Nullable data,
                                            NSInteger statusCode,
                                            NSString * _Nullable * _Nullable message);

/// Status-less convenience (treated as HTTP 200); production redeem
/// must use the status-aware variant.
BOOL LCUpdaterParseUnlockResponse(NSData * _Nullable data,
                                  NSString * _Nullable * _Nullable message);

/// Fetch URL for a configured source that is NOT being fetched
/// as an authorized unlock: the configured URL itself, except
/// that a udid/code query item embedded in it must never
/// travel in cleartext. An http URL embedding ?udid= (or
/// ?code=) upgrades to its https variant with the query
/// intact; when no https variant exists (userinfo, other
/// schemes) the udid/code items are stripped instead. URLs
/// without those items, and https URLs, pass through verbatim.
/// Applies to the initial fetch and to ysign refetches alike.
NSURL * _Nullable LCUpdaterSafeFetchURLForConfiguredSourceURL(
    NSURL * _Nullable url);

/// Whether a cached/previous source status may be reused for a
/// fetch that would (or would not) carry the UDID: the unlock
/// state must match exactly, and an unlocked status must carry
/// the hash of the UDID it was fetched for, equal to the
/// current fetch UDID's hash. A locked status reused after
/// redeem hides the unlock; an unlocked status reused after a
/// UDID change (or authorization removal) resurrects the old
/// UDID's payload. An unlocked status with no recorded hash
/// cannot prove which UDID it belongs to and is not reused.
BOOL LCUpdaterCachedStatusUsableForFetch(
    BOOL statusUnlockedFetch,
    NSString * _Nullable statusUnlockedUDIDHash,
    BOOL fetchUnlocked,
    NSString * _Nullable fetchUDIDHash);

NS_ASSUME_NONNULL_END
