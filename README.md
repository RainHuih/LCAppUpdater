<div align="center">
  <h1><b>LCAppUpdater</b></h1>
  <p><i>Source manager &amp; updater for LiveContainer</i></p>
</div>

<div align="center">

[![Release](https://img.shields.io/github/v/release/RainHuih/LCAppUpdater?style=for-the-badge&label=Release&color=2F7BFF)](https://github.com/RainHuih/LCAppUpdater/releases/latest)
[![Platform](https://img.shields.io/badge/Platform-iOS%2015%2B%20%7C%20LiveContainer-4F93FF?style=for-the-badge)](https://github.com/LiveContainer/LiveContainer)
[![License](https://img.shields.io/github/license/RainHuih/LCAppUpdater?style=for-the-badge&label=License&color=22C55E)](./LICENSE)

</div>

<p align="center"><b>English</b> · <a href="./README.zh-CN.md">简体中文</a> · <a href="./CHANGELOG.md">Changelog</a></p>

> Personal project, shared for backup and reference. No compatibility,
> stability, or long-term maintenance is promised. Use at your own risk,
> and back up your data first.

Inject `LCAppUpdater.dylib` into
[LiveContainer](https://github.com/LiveContainer/LiveContainer) **itself**.
On LiveContainer 3.8.17+ it loads from `Tweaks/UIAddOns` and gets its
own official **Update** tab; on older LiveContainer it overlays the
native Sources page instead. Either way it provides four tabs —
**Installed / Sources / Tweaks / Settings** — and hands installs off to
LiveContainer's native flow. Latest stable: **2.0.1** · iOS 15+, arm64 · MIT.

## Features

- **Updates** — filters, search, list/grid layouts; swipe or long-press
  to update, manage, or ignore; follow apps for priority alerts; link
  unmatched apps to a source or GitHub repo (batch auto-link by bundle ID).
- **Sources** — AltStore-style JSON sources (shared with LiveContainer's
  own Sources tab; encrypted/locked variants decoded automatically) and
  GitHub repository sources (`.ipa` release assets become versions). One
  import entry also detects tweak repos (`.dylib` / `.deb`) and imports
  them as tweaks.
- **Downloads** — resumable multi-thread downloads with integrity
  checks; installs use the native flow (choose "Replace" to keep data).
  A direct IPA link ("Download IPA from URL") or a local file
  ("Import IPA from File") can be added without a source; identity
  is by content hash, so re-importing a renamed file dedupes.
- **Tweaks** — enable/disable, rename, delete, import, per-tweak update
  sources, update checks, pre-update backups with rollback, re-signing;
  conflicts and dead update sources are flagged. Tweaks can live in
  the app folder, `global/`, or `UIAddOns/`; moving one between
  folders keeps its binding, and a file moved outside the app
  prompts to transfer its orphaned binding.
- **Cloud Sync** (Settings → Sync & Backup, optional) — syncs sources,
  bindings, followed/ignored apps and more between devices through a
  private GitHub Gist, end-to-end encrypted with your sync password
  (PBKDF2-HMAC-SHA256 + AES-256-CBC/HMAC-SHA256). Translation settings
  (including API keys) sync inside the encrypted payload unless turned
  off; the GitHub token is never synced, and backup files never contain
  the token or translation keys.
- **Translation** — off by default, bring your own API key (DeepSeek /
  OpenAI / Qwen / custom OpenAI-compatible); release notes and app
  descriptions translate automatically, with an Original toggle and a
  local cache.
- **Self-update** — checks this repo (fixed, not editable) and verifies
  the dylib (arm64, size, SHA-256) before replacing and re-signing;
  optional Beta channel for prereleases.
- **Diagnostics** — redacted log/diagnostic export; storage cleanup
  that always keeps protected files.
- **Localization** — English and Simplified Chinese
  (Settings → Interface → Language).

## Install

1. Download `LCAppUpdater.dylib` from
   [Releases](https://github.com/RainHuih/LCAppUpdater/releases).
2. **LiveContainer 3.8.17+ (recommended):** put it in
   `Documents/Tweaks/UIAddOns/` (open LiveContainer's plugin/add-on
   management once to create the folder, then move the dylib in via
   the Files app) and enable it there. It gets its own **Update**
   tab; no developer option needed. Upgrading from an older install?
   A copy in the legacy Tweaks root copies itself into `UIAddOns`
   automatically on first launch under the new LiveContainer.
   Exception: a copy already running from `global/` or an app
   subfolder is left alone (migrating it would load the plugin
   twice) — move that copy into `UIAddOns` manually once and
   delete the old one.
3. **Older LiveContainer:** import it into the **global** Tweaks root
   (not an app subfolder), tap **Sign**, then LiveContainer
   **Settings** → tap the version number **5 times** → Developer
   Settings → enable **Load Tweaks to LiveContainer Itself**.
4. Force-quit and reopen LiveContainer.

> On older LiveContainer with that option on, **every** eligible
> global tweak loads into LiveContainer's own UI. If an incompatible
> tweak blocks launch, delete or rename (`*.dylib.disabled`) it under
> `Documents/Tweaks/` in LiveContainer's container via the Files app.

Upgrade in-plugin (Settings → Update Checks → Check Updates) or by
replacing the dylib, re-signing, and restarting. Uninstall by deleting
the dylib and restarting.

## Usage notes

- **Add a source**: Settings → Sources → Manage → `+`, one JSON URL or
  `owner/repo` per line, several at once.
- **GitHub token** (optional, Settings → GitHub): avoids the
  anonymous API rate limit; stored in the Keychain, never backed up or
  synced. Cloud Sync additionally needs the Gist permission.
- **Sources format**: AltStore shape (`name`, `apps[]` with
  `bundleIdentifier` and `versions[]` carrying `version`, `date`,
  `downloadURL`, `size`). Apps without a bundle ID can be browsed and
  installed but not matched for updates. Tweak update sources accept a
  GitHub repo, a direct `.dylib` link, or a `.deb` link.

## Build

Requires macOS with Xcode (iPhoneOS SDK), or use the GitHub Actions
workflow and download the `LCAppUpdater-dylib` artifact.

```bash
git clone https://github.com/RainHuih/LCAppUpdater.git
cd LCAppUpdater
sh Build/build.sh        # output: dist/LCAppUpdater.dylib
sh Tests/run_tests.sh    # unit tests
```

The built dylib is unsigned; sign it with your LiveContainer
certificate after importing.

## Security notes

Self-update only installs a dylib whose SHA-256 matches the digest
GitHub reports for the release asset (missing digest = no install);
there is no separate publisher signature, so trust rests on TLS plus
this repository. Each release ships `LCAppUpdater.dylib.sha256` for
manual verification (`shasum -a 256 -c`). Sources are third-party JSON
fetched over HTTP(S) without content signatures — treat them as untrusted
input: structure, size, and download integrity are validated, but a
compromised source can still list wrong metadata. Plain HTTP is
restricted: public-host tweak sources over HTTP are refused outright
(HTTPS required; only provably local addresses — LAN, loopback,
`.local` — may use HTTP, after an explicit confirmation), and public
app-archive downloads over HTTP are upgraded to HTTPS. The bundled XOR
keystream for encrypted sources is obfuscation, not encryption.

## Acknowledgements

- [md4c](https://github.com/mity/md4c) — vendored Markdown parser
  (MIT, v0.6.0, `Sources/Vendor/md4c`) for release-notes rendering.
- [LiveContainer](https://github.com/LiveContainer/LiveContainer) — the
  host this plugin runs in: tweak loading, install flow, and the native
  Sources page it overlays.
- [Kan9e/LCGridLayout](https://github.com/Kan9e/LCGridLayout) — the
  Sources Overlay entry (covering LiveContainer's own Sources page
  instead of injecting a tab) was inspired by its overlay design.
  Ideas only; no code was copied.
- Issue reporters who tested builds and filed detailed reports,
  especially [@bbnotcode](https://github.com/bbnotcode) (cloud sync,
  self-source binding, and more) and
  [@junche94](https://github.com/junche94) (translation crash logs and
  video that pinned down the root cause).

## License

[MIT](LICENSE). Version history: [CHANGELOG.md](CHANGELOG.md).
