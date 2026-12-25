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
/// not detectable at this layer; redirects are re-checked
/// against this same policy by the loader.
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
/// - an https -> http downgrade is refused cross-host;
///   same-host keeps the existing semantics (the host was
///   already trusted with the request, and download
///   redirects are upgraded back to https by the archive
///   policy, loopback same-origin excepted).
FOUNDATION_EXPORT BOOL LCUpdaterHTTPRedirectAllowed(
    NSURL * _Nullable fromURL,
    NSURL * _Nullable redirectURL);

/// YES when a GitHub release asset URL from an API payload may be
/// fetched: https on github.com / api.github.com /
/// *.githubusercontent.com, default port only. Asset URLs are
/// payload-controlled, so anything else (cleartext, private host,
/// lookalike) is refused even though the payload came from GitHub.
FOUNDATION_EXPORT BOOL LCUpdaterGitHubAssetURLAllowed(
    NSURL * _Nullable url);


NS_ASSUME_NONNULL_END
