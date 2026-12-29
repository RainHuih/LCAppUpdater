// LCAppUpdater — compatible archive-download scheme policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCUpdaterDownloadURLDecision) {
    LCUpdaterDownloadURLDecisionAllowed = 0,
    LCUpdaterDownloadURLDecisionMissing,
    LCUpdaterDownloadURLDecisionRelative,
    LCUpdaterDownloadURLDecisionUnsupportedScheme,
    LCUpdaterDownloadURLDecisionInvalidHost,
    LCUpdaterDownloadURLDecisionLocalFileNotAllowed,
    LCUpdaterDownloadURLDecisionPrivateHostNotAllowed
};

@interface LCUpdaterDownloadURLPolicyResult : NSObject
@property (nonatomic, assign, readonly) BOOL allowed;
@property (nonatomic, assign, readonly) LCUpdaterDownloadURLDecision decision;
@property (nonatomic, strong, nullable, readonly) NSURL *resolvedURL;
@property (nonatomic, copy, readonly) NSString *reason;
@end

/// Classify an archive download URL after relative resolution.
/// HTTP and HTTPS remain supported; file is supported only when the selected
/// source is an absolute local JSON file URL, never for remote or GitHub sources.
/// The download URL is source-controlled, not user-configured, so a
/// non-public download host (private / loopback / link-local / intranet
/// name, judged by the icon policy's host rules) is allowed only when it
/// is the source's own host and effective port — a LAN source may serve
/// its own downloads, but a public (or GitHub, or missing) source must
/// not point the device at the LAN (SSRF).
FOUNDATION_EXPORT LCUpdaterDownloadURLPolicyResult *
LCUpdaterEvaluateArchiveDownloadURL(NSURL * _Nullable downloadURL,
                                    NSURL * _Nullable sourceURL,
                                    BOOL sourceIsGitHub);

/// Resolve a raw JSON/GitHub download value against its source URL first,
/// then apply the same archive-download policy.
FOUNDATION_EXPORT LCUpdaterDownloadURLPolicyResult *
LCUpdaterEvaluateRawArchiveDownloadURL(id _Nullable rawValue,
                                       NSURL * _Nullable sourceURL,
                                       BOOL sourceIsGitHub);

/// Diagnostic-only source origin for log lines. Userinfo, query, and fragment
/// are removed so exported diagnostics cannot expose credentials or signed
/// query values. This is a display/log sanitizer, not a scheme policy.
FOUNDATION_EXPORT NSString *LCUpdaterDiagnosticSourceOrigin(NSURL * _Nullable url);

/// YES when the URL itself carries a credential: non-empty userinfo, or a
/// token-like query/fragment item with a non-empty value (token, signature,
/// api key, password, signed-URL parameters, unlock code/UDID, …). A
/// credential-bearing URL must never be persisted inside an
/// NSURLSession resume blob. The redaction markers
/// (__lc_query_sha256=/__lc_userinfo_sha256=, hashes only) are not
/// credentials. Deliberately fail-closed on name shapes: a false positive
/// only costs a restart-from-scratch pause, a false negative leaks a token
/// to disk.
FOUNDATION_EXPORT BOOL LCUpdaterURLCarriesCredentials(NSURL * _Nullable url);

/// YES when one URL path segment names a credential slot
/// (unlock / token / secret / key / auth / … in any
/// separator/case spelling): the NEXT segment is then a
/// credential value (/unlock/<secret>/app.ipa) and must be
/// hashed before the path is persisted (canonical identity)
/// or judged credential-free (resume blobs).
FOUNDATION_EXPORT BOOL LCUpdaterPathSegmentIsCredentialKeyword(
    NSString * _Nullable segment);

/// Base URL for resolving a JSON source's relative
/// icon/download/unlock URLs: the final response URL after
/// redirects (a moved source's relative paths live under
/// the new location, not the configured one), with
/// userinfo, query and fragment stripped — the query may
/// carry a signature/UDID/code and this base is persisted
/// beside the source cache, so credentials must never land
/// in it; relative-path resolution does not need the query.
/// Falls back to the configured URL (likewise stripped)
/// when the response URL is missing or not http/https/file
/// with a usable host/path. Source identity stays the
/// configured URL either way; this is resolution only.
FOUNDATION_EXPORT NSURL * _Nullable LCUpdaterSourceRedirectBaseURL(
    NSURL * _Nullable responseURL,
    NSURL * _Nullable configuredURL);

/// YES when a source-controlled icon URL may be fetched:
/// http/https to a public host only. Plain http stays
/// allowed (http sources exist; the icon is display-only
/// and carries no credentials), but file/other schemes,
/// userinfo, localhost/.local/.home/.corp/.intranet/
/// .private/home.arpa/single-label intranet names, and
/// private/loopback/link-local/reserved IP literals —
/// including IPv4 embedded in NAT64/6to4/Teredo/
/// IPv4-compatible IPv6 forms — are rejected, so a
/// source cannot point the icon loader
/// at the device filesystem or the LAN. A public hostname
/// that resolves to a private address (DNS rebinding) is
/// judged by LCUpdaterURLHostResolvesOnlyPublic below,
/// which the loaders call before following a redirect to
/// a public-named host.
FOUNDATION_EXPORT BOOL LCUpdaterIconURLAllowed(
    NSURL * _Nullable url);

/// YES when an HTTP redirect hop may be followed. The
/// initial URL is user-configured and never judged here
/// (a LAN source/download stays legal); only where a
/// server sends the request next is checked, hop by hop
/// (`fromURL` is the previous hop, not the original, so a
/// chain cannot leave and sneak back):
/// - non-http(s) targets are refused;
/// - a cross-host hop to a non-public host (private /
///   loopback / link-local / intranet name, judged by the
///   icon policy's host rules) is refused — a public
///   source or download must not bounce the device at the
///   LAN. Same-host hops stay allowed so a configured LAN
///   service can redirect within itself, but a port change
///   on a non-public host is refused (another local
///   service is a different target);
/// - an https -> http downgrade is refused outright,
///   same-host included: the cleartext hop can be
///   intercepted and its body swapped, and "upgrade it
///   back" guesses a URL the server never offered.
FOUNDATION_EXPORT BOOL LCUpdaterHTTPRedirectAllowed(
    NSURL * _Nullable fromURL,
    NSURL * _Nullable redirectURL);

/// DNS-rebinding guard for a URL whose host is a public
/// NAME (LCUpdaterIconHostAllowed): resolves the name and
/// returns YES only when every A/AAAA answer is a public
/// address under the same rules as IP literals. A name
/// that fails to resolve, or resolves to any private /
/// loopback / link-local / reserved address, returns NO
/// (fail closed). Non-public names and IP literals return
/// YES without resolving: a configured LAN host is the
/// user's own choice, and a literal was already judged
/// by the host policy. Bounded blocking: resolution runs
/// off-queue with a 3 s budget (timeout fails closed) and
/// verdicts cache per host for 60 s; still call off the
/// main queue. Residual: NSURLSession re-resolves at
/// connect time, so a TTL-0 rebinding between this check
/// and the connect cannot be pinned away with the public
/// session API; this closes the steady-state and
/// redirect-hop cases. One exemption: https GitHub asset
/// hosts (LCUpdaterGitHubAssetURLAllowed) skip resolution —
/// the TLS certificate binds the hostname, GitHub does not
/// certify LAN addresses, and proxy fake-IP answers
/// (198.18.0.0/15) otherwise fail-closed every release-asset
/// redirect (self-update HTTP 302, 2026-12-27).
FOUNDATION_EXPORT BOOL LCUpdaterURLHostResolvesOnlyPublic(
    NSURL * _Nullable url);

/// Pure verdict over resolved A/AAAA answer literals (the
/// resolver front end above feeds it): YES when every answer
/// is public, or when EVERY answer sits in 198.18.0.0/15 —
/// the benchmarking range proxy TUNs (Clash/Loon fake-IP)
/// answer with, where the connection is intercepted by the
/// proxy and never dials a LAN service. A mixed fake-IP +
/// private answer set is refused: that is a rebinding shape,
/// not a fake-IP pool. Empty/unparseable answers refuse.
FOUNDATION_EXPORT BOOL LCUpdaterDNSAnswersAllowed(
    NSArray<NSString *> * _Nullable answers);

/// Redirect hop budget shared by every redirect delegate:
/// counts hops on the task (associated object) and returns
/// NO past 10, so a redirect loop dies with our log line
/// instead of NSURLSession's opaque cap. Call once per hop.
FOUNDATION_EXPORT BOOL LCUpdaterRedirectHopWithinLimit(
    NSURLSessionTask * _Nullable task);

/// YES when two http/https URLs share scheme, normalized
/// host, and effective port (explicit port, else the
/// scheme default). Same host alone is not same origin:
/// another scheme or port on a split-DNS name is another
/// (possibly LAN) service, so exemptions keyed on the
/// configured source must compare all three.
FOUNDATION_EXPORT BOOL LCUpdaterURLsShareOrigin(
    NSURL * _Nullable firstURL, NSURL * _Nullable secondURL);

/// YES when a GitHub release asset URL from an API payload may be
/// fetched: https on github.com / api.github.com /
/// *.githubusercontent.com, default port only. Asset URLs are
/// payload-controlled, so anything else (cleartext, private host,
/// lookalike) is refused even though the payload came from GitHub.
FOUNDATION_EXPORT BOOL LCUpdaterGitHubAssetURLAllowed(
    NSURL * _Nullable url);

/// Validated GitHub API release-asset endpoint for one asset of
/// `fullName` ("owner/repo"), from the payload's asset `url`
/// field, or nil. Private-repo assets 404 on the
/// browser_download_url without a token; this endpoint with
/// Authorization + Accept: application/octet-stream is the
/// documented download path. Strict shape only: https
/// api.github.com, default port, no userinfo/query/fragment,
/// path exactly /repos/<fullName>/releases/assets/<digits> —
/// a payload naming another repo's asset (or any other API
/// route) is refused, so the saved token can never be aimed
/// at an arbitrary api.github.com URL by a tampered payload.
FOUNDATION_EXPORT NSURL * _Nullable
LCUpdaterGitHubAPIReleaseAssetURL(id _Nullable rawValue,
                                  NSString * _Nullable fullName);

/// YES when `url` has the API release-asset endpoint shape
/// (any repo): such a request must carry
/// Accept: application/octet-stream, or GitHub answers with
/// the asset's JSON metadata instead of the bytes.
FOUNDATION_EXPORT BOOL LCUpdaterIsGitHubAPIReleaseAssetURL(
    NSURL * _Nullable url);

/// Direct IPA link entry (user-pasted URL, no source listing):
/// the archive identity needs a non-empty app name + version
/// before the download starts, but the IPA's actual identity
/// is only known afterwards. These pure helpers derive the
/// placeholder pair from the file name; the placeholder
/// version lives in the archive identity/slot only — confirm,
/// handoff and notifications use the actual IPA identity, and
/// the handoff carries no source key, so no release alias is
/// recorded for a direct link.
FOUNDATION_EXPORT BOOL LCUpdaterDirectIPAURLLooksLikeIPA(
    NSURL * _Nullable url);

/// Archive-download policy for a direct link: the URL is its
/// own source context, so a public http link upgrades to
/// https (same as source downloads, never a cleartext
/// fallback) and a LAN/localhost http link is allowed by the
/// same-origin exemption. file/other schemes are refused.
FOUNDATION_EXPORT LCUpdaterDownloadURLPolicyResult *
LCUpdaterEvaluateDirectIPADownloadURL(NSURL * _Nullable url);

/// Display/identity app name from the file name
/// ("My_App_1.2.3.ipa" -> "My App"); host, then "IPA", when
/// the name carries nothing usable. Bounded length.
FOUNDATION_EXPORT NSString *LCUpdaterDirectIPAAppNameForURL(
    NSURL * _Nullable url);

/// Placeholder identity version from the file name
/// ("App_1.2.3_45.ipa" -> "1.2.3 (45)"), or "direct" when the
/// name carries no version. Never a declared version.
FOUNDATION_EXPORT NSString *
LCUpdaterDirectIPAPlaceholderVersionForURL(NSURL * _Nullable url);

/// A direct link declares nothing, so the downloaded IPA must
/// prove itself: both actual bundle ID and version readable,
/// or the install is refused (stricter than a source listing,
/// where an unreadable IPA only warns).
FOUNDATION_EXPORT BOOL LCUpdaterDirectIPAActualIdentityReadable(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable version);

/// Archive-index source key stamped on direct-link downloads.
/// Deliberately not a bindable source identity (not http(s),
/// not gh:): the manager would otherwise derive the download
/// URL itself as the source key, and self-heal could bind the
/// installed app to the IPA link as if it were a JSON source
/// (recording a placeholder-version alias with it).
FOUNDATION_EXPORT NSString * const LCUpdaterDirectIPASourceKey;

/// YES when a stored source key is exactly the direct-link
/// marker (archive index / persisted outcome record). Exact
/// match only: a real source key that merely contains the
/// marker text is still a source.
FOUNDATION_EXPORT BOOL LCUpdaterIsDirectLinkSourceKey(
    NSString * _Nullable sourceKey);

/// Archive-index source key stamped on local-file imports
/// (user-picked .ipa/.tipa, no source listing). Same
/// non-bindable-marker role as the direct-link key: the
/// placeholder identity stays in the archive slot, confirm/
/// handoff use the actual IPA identity, no alias records.
FOUNDATION_EXPORT NSString * const LCUpdaterLocalImportSourceKey;

/// YES when a stored source key is exactly the local-import
/// marker. Exact match only, like the direct-link marker.
FOUNDATION_EXPORT BOOL LCUpdaterIsLocalImportSourceKey(
    NSString * _Nullable sourceKey);

/// YES for either undeclared-IPA marker (direct link or
/// local import): the archive/record carries only a
/// file-name placeholder identity, so confirm/handoff must
/// use the IPA's actual identity with no source/asset key.
FOUNDATION_EXPORT BOOL LCUpdaterIsUndeclaredIPASourceKey(
    NSString * _Nullable sourceKey);

/// Stable provenance identity URL for a local import:
/// file:///local-import/<sha256>. The picked file's own
/// path is a one-off Inbox copy (different every pick) and
/// its name changes on rename, so the slot identity keys
/// on content alone — re-importing the same bytes under
/// any name reuses its archive slot. nil unless the hash
/// is 64 lowercase hex chars and the file name ends
/// .ipa/.tipa (extension gate only; name not embedded).
FOUNDATION_EXPORT NSURL * _Nullable LCUpdaterLocalImportIdentityURL(
    NSString * _Nullable fileName,
    NSString * _Nullable sha256Hex);

/// Placeholder identity version with a caller-chosen
/// sentinel when the file name carries no version
/// ("direct" for links, "local" for file imports).
FOUNDATION_EXPORT NSString *
LCUpdaterDirectIPAPlaceholderVersionForURLWithFallback(
    NSURL * _Nullable url, NSString * _Nullable fallback);

/// Handoff facts for a direct-link archive (Downloads
/// reinstall, reconstructed outcome): YES when `sourceKey`
/// is the marker, with target version/build set to the
/// IPA's ACTUAL identity and source/asset keys cleared —
/// the placeholder declared version must never ride the
/// handoff, and with no source/asset key no release alias
/// is recorded. NO for a real source (outs cleared, caller
/// keeps its declared facts).
FOUNDATION_EXPORT BOOL LCUpdaterDirectLinkArchiveFacts(
    NSString * _Nullable sourceKey,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild,
    NSString * _Nullable * _Nullable outTargetVersion,
    NSString * _Nullable * _Nullable outTargetBuild,
    NSString * _Nullable * _Nullable outSourceKey,
    NSString * _Nullable * _Nullable outAssetKey);

/// Version text safe to show for a direct link before the
/// actual identity is known: the actual version when read,
/// else a file-name-derived placeholder, else nil — the
/// bare "direct" sentinel is an identity slot filler, never
/// a version to display on a progress card or notification.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterDirectLinkDisplayVersion(
    NSString * _Nullable actualVersion,
    NSString * _Nullable placeholderVersion);

/// Percent-encoding spelling normalization for URL identity
/// keys: decode triplets naming a character allowed literally
/// (unreserved, plus path sub-delims when `pathChars`, so
/// quantumsource%2B%2B.json keys like quantumsource++.json)
/// and uppercase the hex of the rest. Reserved triplets stay
/// encoded. Nil normalizes to @"".
FOUNDATION_EXPORT NSString *LCUpdaterPercentNormalizedString(
    NSString * _Nullable text, BOOL pathChars);

NS_ASSUME_NONNULL_END
