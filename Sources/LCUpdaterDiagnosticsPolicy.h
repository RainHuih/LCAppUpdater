// LCAppUpdater — diagnostics bundle redaction policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Pure, host-testable rules for the Settings > Data diagnostics
// export. The bundle is meant to be shared (issue reports), so every
// value passes through here first:
//
// - URLs reduce to scheme + host (+ port). Userinfo, path, query and
//   fragment are dropped — a private source's path or signed query
//   can itself be a credential. GitHub sources are the one exception
//   the UI makes: it passes "github.com/owner/repo" as plain text
//   (repo identity is the diagnostic), never a URL with credentials.
// - Free text (the log) is scrubbed for known credential shapes:
//   GitHub/OpenAI-style tokens, Bearer/Authorization values,
//   token/api-key/secret/password/UDID/unlock-code assignments,
//   UDIDs (legacy 40-hex and modern grouped form), UUIDs, e-mail
//   addresses, container paths and credential-bearing URLs.
//   Percent-encoded forms are judged by their decoded text, so a
//   whole encoded URL or assignment cannot slip past the literal
//   patterns. Exact secret values the caller knows (saved token,
//   translation key, device UDID) can be passed in and are removed
//   first in every spelling: verbatim, JSON/\u-escaped,
//   percent-encoded (either hex case), base64 (standard and
//   URL-safe, padded or not, folded), hex, and partially
//   \u-escaped forms; base64/hex tokens are also judged by
//   their decoded bytes, so a secret embedded at any offset
//   inside a longer encoded blob is removed whole.
// - Settings are filtered through the config-backup whitelist the
//   caller supplies, then sanitized recursively; a key that merely
//   looks like a credential is dropped even if whitelisted, so a
//   future whitelist addition cannot leak one into the bundle.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// How many trailing log lines the bundle carries.
FOUNDATION_EXTERN const NSUInteger LCUpdaterDiagnosticsLogLineLimit;

/// scheme://host[:port] for a raw URL string; "file://<local>" for
/// file URLs, "<redacted-url>" when nothing safe can be shown.
/// Userinfo, path, query and fragment never survive.
FOUNDATION_EXPORT NSString *LCUpdaterDiagnosticsRedactedURLString(
    NSString * _Nullable rawURL);

/// Scrub free text (log lines, setting values) of credential shapes
/// and credential-bearing URLs. Idempotent: scrubbing scrubbed text
/// returns it unchanged.
FOUNDATION_EXPORT NSString *LCUpdaterDiagnosticsScrubbedText(
    NSString * _Nullable text);

/// As above, additionally removing each exact secret value first
/// (values shorter than 4 characters are ignored). Secrets are used
/// for removal only and never appear in the result.
FOUNDATION_EXPORT NSString *LCUpdaterDiagnosticsScrubbedTextWithSecrets(
    NSString * _Nullable text,
    NSArray<NSString *> * _Nullable secrets);

/// Filter `values` to the whitelist (key -> expected class, the
/// config-backup whitelist shape) and sanitize recursively: strings
/// scrubbed, credential-looking keys dropped at any depth, non-JSON
/// values dropped. The result is always JSON-serializable.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *
LCUpdaterDiagnosticsSanitizedSettings(
    NSDictionary<NSString *, id> * _Nullable values,
    NSDictionary<NSString *, Class> * _Nullable whitelist);
/// As above, additionally removing exact secret values (and their
/// escaped spellings) from every string and dictionary key.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *
LCUpdaterDiagnosticsSanitizedSettingsWithSecrets(
    NSDictionary<NSString *, id> * _Nullable values,
    NSDictionary<NSString *, Class> * _Nullable whitelist,
    NSArray<NSString *> * _Nullable secrets);

/// Render the readable .txt bundle. Recognized `info` keys (all
/// optional): pluginVersion, exportedAt, iosVersion, deviceModel,
/// hostBundleIdentifier, hostVersion, hostBuild (NSString);
/// counts (NSDictionary<NSString *, NSNumber *> with sources /
/// jsonSources / gitHubSources / installedApps / tweaks / downloads
/// / archivedIPAs); sources (NSArray<NSString *>, raw URL strings or
/// plain "github.com/owner/repo" text); settings (NSDictionary,
/// already whitelist-filtered — values are sanitized again here);
/// log (NSString, truncated to the last
/// LCUpdaterDiagnosticsLogLineLimit lines); secrets
/// (NSArray<NSString *>, removal only, never rendered). The whole
/// rendered bundle is scrubbed once more before returning, so no
/// section can bypass redaction.
FOUNDATION_EXPORT NSString *LCUpdaterDiagnosticsBundleText(
    NSDictionary<NSString *, id> * _Nullable info);

/// Every spelling of an exact secret that could appear in
/// text: verbatim, JSON-escaped, slash-escaped, \u-escaped
/// (non-ASCII style and full, either hex case),
/// percent-encoded (alphanumeric-only and every-byte, either
/// hex case), base64 (standard/URL-safe, padded or not,
/// folded), and hex. Longest first. Removal-only; never
/// rendered. Shared with the translation provider-error
/// scrubber, which additionally removes the
/// unreserved-allowed percent spelling
/// (`includeUnreservedPercentSpelling`); the diagnostics
/// bundle keeps its historical spelling set.
FOUNDATION_EXPORT NSArray<NSString *> *LCUpdaterSecretSpellings(
    NSString *secret, BOOL includeUnreservedPercentSpelling);

NS_ASSUME_NONNULL_END
