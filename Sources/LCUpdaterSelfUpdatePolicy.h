// LCAppUpdater — pure self-update decision helpers
// (Foundation only, host-testable). Extracted verbatim from
// LCUpdaterSelfUpdate.m; the download/install machinery stays
// there.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Newer-than-installed for the plugin itself, with an explicit
/// same-version guard: equality (any spelling: v-prefix,
/// beta8 vs beta.8) is never newer, whatever path produced
/// the candidate version. An empty installed version means
/// "unknown": any candidate counts as available. An empty
/// candidate is never newer.
BOOL LCUpdaterSelfUpdateVersionIsNewer(NSString * _Nullable installedVersion,
                                       NSString * _Nullable candidateVersion);

/// Release tag to version: one leading v/V dropped, nil and
/// non-string input become @"".
NSString *LCUpdaterSelfUpdateVersionFromTag(id _Nullable tag);

/// YES for exactly 64 hex characters (a GitHub asset digest).
BOOL LCUpdaterIsSHA256HexString(NSString * _Nullable value);

/// Asset SHA-256 from a GitHub release asset `digest` value
/// ("sha256:<hex>"): the hex part, or nil when the digest is
/// absent, non-string, or not sha256-prefixed. Well-formedness
/// of the hex itself is LCUpdaterIsSHA256HexString's job,
/// checked at install time.
NSString * _Nullable LCUpdaterAssetSHA256FromDigest(id _Nullable digest);

/// Redirect origin confinement for self-update/tweak
/// downloads, judged against the ORIGINAL request (not
/// just the previous hop, so a chain cannot leave and
/// sneak back):
/// - an http original (a configured local source) may
///   only redirect within its own host (same port for
///   http, 443/same port for an https upgrade): the
///   cleartext response is unauthenticated, so a
///   cross-host hop — even to https — lets a LAN
///   attacker swap the payload for one from a host the
///   user never configured;
/// - an https://api.github.com original may only land
///   on https GitHub asset hosts (github.com,
///   api.github.com, codeload.github.com,
///   *.githubusercontent.com) on port 443;
/// - an https original never downgrades to http;
/// - userinfo in the target is always refused.
/// Other https cross-host hops (CDNs) stay allowed; the
/// caller still applies the shared redirect policy and
/// the public-DNS check. Residual: NSURLSession
/// re-resolves at connect time, so a TTL-0 DNS rebind
/// between that check and the connect cannot be pinned
/// with the public session API — for https the TLS
/// certificate still binds the hostname, which is what
/// confines the payload; the http case is confined by
/// the same-host rule above.
BOOL LCUpdaterSelfRedirectOriginAllowed(
    NSURL * _Nullable originalURL,
    NSURL * _Nullable targetURL);

/// YES only for the plugin's own file name, allowing the
/// importer's duplicate suffix: "LCAppUpdater.dylib" or
/// "LCAppUpdater (<digits>).dylib" (any letter case).
/// A mere LCAppUpdater prefix (LCAppUpdaterEvil.dylib, a
/// guest app's copy) is not the self-update target.
BOOL LCUpdaterSelfUpdateDylibNameAllowed(
    NSString * _Nullable fileName);

/// YES when `path` sits strictly under `root` (component
/// boundary, standardized, case-insensitive for APFS).
/// A path merely containing a "Tweaks" component
/// somewhere (a guest container) is not under the host
/// Tweaks root.
BOOL LCUpdaterSelfUpdatePathIsUnderRoot(
    NSString * _Nullable path,
    NSString * _Nullable root);

/// Post-signing acceptance for the replaced plugin. The
/// host signer (SecuritySigner) writes a temp file and
/// renames it over the destination, so the signed file is
/// a NEW inode under the same name: inode identity with
/// the published staged file must NOT be required (that
/// rejected every successful signing on device
/// 2026-12-27, inodeBound 0 macho 0). What binds the
/// result instead: the entry still resolves inside the
/// parent directory captured before signing (pathBound,
/// via parent fd + fstatat/openat O_NOFOLLOW), it is a
/// regular file with exactly one link (no symlink, no
/// hardlink alias), and its content is a well-formed
/// Mach-O dylib whose code signature page hashes match
/// the bytes on disk.
BOOL LCUpdaterSignedFileAcceptable(BOOL pathBound,
                                   BOOL regularFile,
                                   long long linkCount,
                                   BOOL machoOK,
                                   BOOL signatureOK);

NS_ASSUME_NONNULL_END
