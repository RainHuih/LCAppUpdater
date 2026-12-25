<div align="center">
  <h1><b>LCAppUpdater</b></h1>
  <p><i>LiveContainer host-side source manager &amp; updater · browse sources, check updates, manage tweaks &amp; downloads</i></p>
</div>

<div align="center">

[![Release](https://img.shields.io/github/v/release/RainHuih/LCAppUpdater?style=for-the-badge&label=Release&color=2F7BFF)](https://github.com/RainHuih/LCAppUpdater/releases/latest)
[![Platform](https://img.shields.io/badge/Platform-iOS%2015%2B%20%7C%20LiveContainer-4F93FF?style=for-the-badge)](https://github.com/LiveContainer/LiveContainer)
[![License](https://img.shields.io/github/license/RainHuih/LCAppUpdater?style=for-the-badge&label=License&color=22C55E)](./LICENSE)

</div>

<p align="center"><b>English</b> · <a href="./README.zh-CN.md">简体中文</a> · <a href="./CHANGELOG.md">Changelog</a></p>

> A personal research / self-use "vibe coding" project. It is not a formal
> release, and no compatibility, stability, or long-term maintenance is promised.

## Overview

LCAppUpdater is a host-side source manager and updater plugin for
[LiveContainer](https://github.com/LiveContainer/LiveContainer). Inject
`LCAppUpdater.dylib` into LiveContainer **itself** to check installed apps for
updates, browse app sources, manage JSON sources and GitHub repository
sources, manage tweaks, and hand installs off to LiveContainer's native
install flow.

- Latest stable: **2.0.1**
- Requires: iOS 15+, arm64 · License: MIT
- Four tabs: **Installed / Sources / Tweaks / Settings**. There is no separate
  Update tab and no "Update All" — updatable apps are filtered and updated one
  by one from the Installed tab. First launch shows a short onboarding
  (add a source → link apps → update); existing users are not interrupted.

## Features

### Installed & updates

- All installed apps, with pill filters
  (All / Updates / Up to date / No matching source), search, sorting
  (Default Order / Name A–Z), and list / 3-column / 4-column grid layouts.
  The pill row collapses with an animation when you scroll up and returns
  when you scroll down; search stays pinned.
- Tap an app for details and version history. In the list, swipe right and
  tap **Update**, or swipe left for **Manage** / **Ignore**; in the grid,
  long-press for **Manage** (update, reinstall, update-source linking,
  uninstall) and **Ignore This App**.
- Ignoring is per-app, not per-version: all updates for the app leave the
  badge and the Updates filter (still shown in All with an Ignored badge)
  until you stop ignoring it.
- **Follow** an app (detail page ⋯ menu, or its Manage page) for a
  priority update alert naming the app and version — independent of the
  Update Alerts toggle, and it wins over Ignore for notifications (the
  badge is unchanged). Unmatched installed apps can be followed by
  bundle ID and alert when a source later matches them; a source app
  followed before install alerts on new source versions. Manage the
  list in Settings → Followed Apps. Source apps without a bundle ID
  cannot be followed (no stable identity to match).
- Unmatched apps can be linked to a source app or GitHub repository,
  batch-linked by exact bundle ID (**Auto-Link**), or matched via
  **Search GitHub** by bundle ID / name (candidates confirmed first).

### Sources

- Browse apps from all JSON and GitHub repository sources; source pills
  switch between all sources and a single source, with the same layouts,
  sorting (Default Order / Recently Updated / Name A–Z), and collapsing
  pill header as Installed.
- Source Management shows each source's health status, app count, and last
  successful refresh; the detail page shows full last-success / last-failure
  times and the error, and has an **Enabled** toggle (disabled sources are
  not refreshed, browsed, or counted in the badge).
- The source list can be copied to / imported from the clipboard in batch
  (JSON array/objects or plain lines, validated and deduped with a preview).
- Duplicate sources (spelling variants of the same URL) merge into one, and
  the same app from several sources shows once in **All** — its detail page
  lets you pick which source to install/update from.
- Five recommended sources are offered on the empty Sources tab and in
  Add Source.
- Encrypted sources (appstore XOR / ysign-wrapped) decode automatically;
  locked (paid) apps show **Unlock** instead of Install — enter your UDID
  and unlock code to redeem, then the source refreshes and the download
  starts. Already unlocked for this UDID (for example a code redeemed
  earlier)? Leave the code blank and tap **Unlock** to check without
  consuming a code; the UDID and code only ever travel over HTTPS
  (an http-configured source is fetched via its https variant).

### Downloads & installs

- **Download-then-confirm** — updating or installing first downloads the IPA
  locally (progress with speed/ETA, pause/resume/cancel; size and, for
  GitHub sources, SHA-256 verified), then shows a confirmation sheet (icon,
  old → new version, size/date, release notes, and the IPA's actual
  Bundle ID / version / minimum iOS, with a warning if they differ from the
  source listing) before handing the local file to LiveContainer.
- Cancelling keeps the download in the archive, so reinstalling or rolling
  back to a downloaded version needs no re-download.
- **Fallback Source** (Settings → Sources, on by default) — if a download
  fails, the same bundle ID and version is retried from up to two other
  configured sources (never a disabled source, a locked entry, or an
  ignored app; pause/cancel does not trigger it), ending at the same
  confirmation sheet.
- **Pre-update backup & rollback** — before an update, the archived copy of
  the installed version (when Downloads has one) is protected from cleanup
  until the install is confirmed; the confirmation sheet says whether a
  backup is kept. Archived older versions install as **Roll Back** from
  Download Manager, and an app's Manage page offers **Roll Back to Previous
  Version** when a previous version is archived.
- **Download Manager** (Settings) shows archived IPAs (per-app retention
  0/1/2/3, default 2; 2 GB total cap), with install, share, and
  swipe-to-delete. Retention 0 retains none: archives are pruned
  automatically (launch / foreground / Download Manager), except
  protected in-progress items (pre-update backup, install handoff,
  pending confirm).

### Tweaks

- Manage global and per-app tweaks: enable/disable (including multi-select
  batch enable/disable), rename, delete, import (`.dylib` / `.deb` /
  `.framework`, direct link, or GitHub repository), per-tweak update
  sources, update checks, pre-update backups with rollback, and re-signing.
- Same-name conflicts and dead update sources are flagged in red; back up
  all tweaks / restore from backup is in the Tweaks menu.
- Long-press a tweak (or its Manage page's Current Update Source row) to
  copy its update source address — `owner/repo` for GitHub sources, the
  URL for direct/.deb sources. Saving a direct/.deb source over plain
  HTTP warns about tampering in transit (Save Anyway / Cancel); it is
  never blocked, so LAN / self-hosted sources stay usable.

### Settings, translation & more

- Settings are grouped as Update Checks (auto-check interval
  1/3/6/12/24 h or manual; Update Alerts notifications, off by default,
  permission requested only when enabled or when following an app, the
  same update set is not renotified; Followed Apps and Ignored Apps
  lists), Sources, Downloads, Interface (language, translation,
  entry mode), Sync & Backup (**Cloud Sync** and config
  backup/restore — sources, tweak update sources, links, ignored
  apps, followed apps, and settings; the GitHub token and
  translation keys are never included in a backup file), GitHub
  Access, and Diagnostics (diagnostic logs, **Export
  Diagnostics**, and **Storage**).
- **Cloud Sync** (Settings → Sync & Backup; optional, off until you enable it) —
  syncs the core configuration (sources, repositories, tweak update
  sources, bindings, followed/ignored apps, disabled sources) between
  devices through a private GitHub Gist, end-to-end encrypted with your
  sync password (PBKDF2-HMAC-SHA256 + AES-256-CBC/HMAC-SHA256; the
  password must be at least 12 characters with 3 of
  lower/upper/digit/symbol, or at least 16 characters). The saved
  GitHub token needs the Gist permission to read/write that Gist, and
  the token itself is never synced. Translation settings, including
  API keys, sync inside the encrypted payload while that option is
  on (on by default; it can be turned off); interface preferences
  are a separate
  opt-in, off by default. Turning translation sync off only
  stops that device sending and applying it — translation
  settings and API keys already in the cloud copy stay there.
  To remove them from the cloud, delete the cloud copy
  (Disable Cloud Sync → Delete Cloud Copy), then enable Cloud
  Sync again with translation off on every device; a device
  that still includes translation will upload the keys again.
  Set the password when enabling on the
  first device (the confirm field must match), then enable on
  each other device and enter the
  same password to join the existing cloud copy; use a unique
  password (not a common password and not your GitHub password) —
  it cannot be recovered, and forgetting it means resetting the
  cloud copy and joining again with a new password. Changing or
  resetting the password writes a new private Gist, verifies it,
  and deletes the old Gist and any duplicate sync copies, so the
  old encrypted copy does not survive in Gist revision history;
  if that deletion fails, the app warns that the old copy may
  still open with the old password. The encrypted copy has a
  size limit (the Gist API truncates files over 1 MB); if sync
  data grows past it, sync stops and names the largest entry
  kinds instead of writing a copy it could not read back. This is not
  the config backup file: backups
  never contain the token or translation keys, synced translation
  keys travel only inside the encrypted Gist.
- **Export Diagnostics** (Settings → Diagnostics) shows a preview of what is
  included, then shares a redacted `.txt` bundle (versions, counts, source
  hosts only, whitelisted settings, recent log) for issue reports; tokens,
  API keys, UDID, and unlock codes are never included. Sharing from
  **View Log** likewise exports a redacted copy, never the raw log file
  (viewing the log on device stays raw). **Storage** (Settings → Diagnostics)
  shows usage by category (downloaded IPAs, duplicate IPAs — same bundle,
  version and size, with a matching recorded actual SHA-256 on both
  copies — tweak backups,
  and source/icon/translation/other caches) with one-tap cleaning that
  always keeps protected files (pending installs, pre-update backups,
  in-use resume data, and tweak backups of a tweak being updated or
  rolled back).
- Release-note keywords (**breaking change**, **security**, **fix**,
  重要 / 警告 / 修复 …) are highlighted in version rows, the confirmation
  sheet, and full release notes, original and translated alike.
- **Sources Overlay entry** — the plugin page covers
  LiveContainer's own Sources page; no tab is injected and
  LiveContainer keeps owning tab selection (Settings →
  Interface → Entry Mode: Sources Overlay, the default, or
  Sources Overlay + Hide Tweaks, which also hides
  LiveContainer's Tweaks tab and restores it on switch
  back). With no Sources page (secondary LiveContainer), a
  docked fallback button above the tab bar (and
  long-pressing the tab bar) still opens it.
- **Self-update** — checks `RainHuih/LCAppUpdater` (fixed, not editable),
  verifies the downloaded dylib (arm64 Mach-O, size, SHA-256), replaces and
  re-signs it, then prompts to restart LiveContainer.
- **Translation** — off by default behind the **Enable Translation**
  switch (Settings → Interface → Translation); while off there is no
  auto-translation and no Translate entry anywhere. Bring your own API
  key (DeepSeek / OpenAI / Qwen / custom OpenAI-compatible providers,
  model list fetched after entering the key, key kept in the Keychain
  per provider; a plaintext fallback needs your explicit consent).
  With the switch on, release notes and app descriptions/subtitles
  translate automatically when their language differs from the UI,
  with an Original toggle; translations are cached locally (2 MiB
  total, oldest entries evicted first — an evicted entry is translated
  and billed again on next open). Long notes are translated in chunks
  up to 64,000 characters per call; longer text is refused with an
  error instead of being partially translated.
- **Localization** — Simplified Chinese and English; Settings → Interface →
  Language picks System / English / 中文 (takes effect immediately),
  other system languages fall back to English.

## Dependencies

| Project | Notes |
| --- | --- |
| [LiveContainer](https://github.com/LiveContainer/LiveContainer) | **Required.** LCAppUpdater is injected into LiveContainer itself as a tweak (`dylib`) and relies on its tweak loading, install flow, and app list; it does not run standalone. |

## Install

1. Download `LCAppUpdater.dylib` from
   [Releases](https://github.com/RainHuih/LCAppUpdater/releases)
   (or build it yourself, see below).
2. In LiveContainer, open **Tweaks**, and import the dylib into the **global**
   Tweaks root (not an app subfolder).
3. Tap **Sign** on the Tweaks page to sign it with your LiveContainer
   certificate.
4. Open LiveContainer **Settings**, tap the version number at the bottom
   **5 times** to enter Developer Settings, and enable
   **Load Tweaks to LiveContainer Itself** (`LCLoadTweaksToSelf`).
5. Force-quit LiveContainer and reopen it, then tap the Sources tab —
   the plugin interface overlays the native Sources page.

> With "Load Tweaks to LiveContainer Itself" on, **every** eligible global
> tweak loads into LiveContainer's own UI. An incompatible tweak can prevent
> LiveContainer from launching; if that happens, use the Files app to delete
> or rename (`*.dylib.disabled`) the offending file under `Documents/Tweaks/`
> in LiveContainer's container.

## Upgrade & uninstall

- **In-plugin upgrade** — Settings → Update Checks → **Check Updates**;
  restart LiveContainer after installing. Enable **Beta** there to also
  receive prerelease builds (see [Beta channel](#beta-channel)).
- **Manual upgrade** — download the new `LCAppUpdater.dylib`, replace the
  old one in the global Tweaks root, sign it again, and restart
  LiveContainer.
- **Uninstall** — delete `LCAppUpdater.dylib` from the global Tweaks root
  and restart LiveContainer.

## Usage

### 1. Open the plugin

Tap LiveContainer's Sources tab: the plugin page covers it (Sources Overlay, the default entry). Settings → Interface → Entry Mode can switch to Sources Overlay + Hide Tweaks, which also hides LiveContainer's Tweaks tab; switching back restores it. With no Sources page, the dock fallback button (or long-pressing the tab bar) opens it. It opens on Installed,
switching to the Updates filter when updates are available.

### 2. Update an app

In Installed → Updates, swipe right on the app's row and tap **Update**
(list layout), or open the app and use the update button on its version
row, or swipe left / long-press → **Manage** → **Update to …**. The IPA
downloads first; confirm on the sheet that follows, and LiveContainer
performs the install (choose "Replace" to keep the app's data container).
The badge refreshes automatically afterwards.

### 3. Add a source

Settings → Source Management → `+` (or from an empty Sources tab). The Add
Source sheet has **Manual** / **Pasteboard** segments and a multiline
field: one JSON source URL or GitHub repository per line, multiple at once
(encrypted-source URLs work too). Detected sources are previewed as a count
and list (duplicates and invalid lines counted separately), and **Add** is
enabled when at least one new valid source is detected. Recommended
sources can be added individually or all at once from the same sheet.

GitHub repositories use one unified import entry: add a single
`owner/repo` here (or use **Tweaks → + → Import from GitHub Repo**) and
the Release assets decide where it goes — `.ipa` releases become an app
source, `.dylib` / `.deb` releases are imported as a tweak, a repo with
both asks which you want, and a repo with neither can still be added
for later.

### 4. Link an update source

If an installed app has no matching source, link it to a source app or a
GitHub repository from its Manage page for accurate update checks. The
No matching source filter also has **Auto-Link**: it first refreshes every
configured source, then links exact bundle-ID matches in batch, skipping
ambiguous apps and reporting sources that could not be loaded. Unmatched
apps can also **Search GitHub** from Manage to find and link a repository
by bundle ID / name (candidates are confirmed before linking).

### 5. Ignore an app

Long-press an app (or use its detail / Manage page) to ignore all its
updates, whatever version appears. Stop ignoring it from the Manage page
or Settings → Ignored Apps. Ignores saved by older versions (per-version)
migrate to per-app automatically.

### 6. GitHub token (optional)

Settings → GitHub Access. A fine-grained token (Contents: Read for private
repos) avoids the anonymous API rate limit. It is stored in the Keychain
(a token saved by an older version in LiveContainer's `UserDefaults`
migrates on first read; if the Keychain is unavailable, a plaintext
`UserDefaults` fallback is saved only after your explicit consent in
Settings, otherwise nothing is saved), and never included in config
backups or in Cloud Sync (sync only uses it, with the Gist
permission, to reach your private Gist).

## Sources format

Two kinds of app sources are supported:

- **JSON sources** — AltStore-style source JSON, shared with LiveContainer's
  own Sources tab (stored in `LCAltStoreSourceURLs`). Minimal shape:

  ```json
  {
    "name": "My Source",
    "apps": [
      {
        "name": "Example",
        "bundleIdentifier": "com.example.app",
        "versions": [
          {
            "version": "1.0.0",
            "date": "2026-01-01",
            "downloadURL": "https://example.com/Example-1.0.0.ipa",
            "size": 12345678,
            "localizedDescription": "What changed."
          }
        ]
      }
    ]
  }
  ```

  Optional fields such as `subtitle`, `iconURL`, and `developerName` are used
  when present. Download URLs must be http/https (local files only for local
  JSON sources). Encrypted variants (`{"appstore": "<base64 XOR>"}` and
  ysign-wrapped sources) are decoded automatically, and locked apps
  (`lock` with empty `downloadURL`, plus top-level `unlockURL` / `payURL`)
  use the unlock flow described above. Apps without a `bundleIdentifier`
  can be browsed and installed but cannot be matched for update checks.

- **GitHub repository sources** — add `owner/repo`,
  `https://github.com/owner/repo`, or its `/releases` URL. Releases with
  `.ipa` / `.tipa` assets become installable versions; a release with several
  IPAs lists each one separately. Managed by this plugin only. The same
  entry auto-detects tweak repositories: a repo whose Releases carry only
  `.dylib` / `.deb` assets is offered as a tweak import instead of failing
  as an app source, and one carrying both asks which you want.

Tweak update sources (per tweak, in the Tweaks tab) accept a GitHub
repository (optional `.dylib` / `.deb` asset name), a direct `.dylib`
link, or a `.deb` link.

## Beta channel

Settings → Update Checks → **Beta** (off by default). When enabled,
self-update also offers GitHub prerelease builds (e.g. `2.1-beta.N`);
when disabled, only stable releases are offered. Beta builds are for
testing and may be less stable.

## Build

Requires macOS with Xcode (iPhoneOS SDK); the dylib cannot be cross-compiled
on Linux. Alternatively, use GitHub Actions: push to a GitHub repository and
download the `LCAppUpdater-dylib` artifact from the **Build LCAppUpdater
dylib** workflow (pushing a `v*` tag also attaches it to the matching
Release).

```bash
git clone https://github.com/RainHuih/LCAppUpdater.git
cd LCAppUpdater
sh Build/build.sh        # output: dist/LCAppUpdater.dylib
sh Tests/run_tests.sh    # unit tests
```

`make build` and `make test` are equivalent shortcuts for the two commands above.

The built dylib is unsigned; sign it with your LiveContainer certificate
after importing (see Install).

## Changelog

Version history and release notes: [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE). This is a personal project shared for backup and reference;
use at your own risk, and back up your data first.


> Note: the bundled XOR keystream for encrypted sources is obfuscation, not encryption. Default sources are trusted upstream JSON without content signatures. Self-update trust boundary: the plugin only installs a dylib whose SHA-256 matches the digest GitHub reports for the release asset (missing digest = no install); there is no separate publisher signature, so trust rests on TLS plus the integrity of the RainHuih/LCAppUpdater GitHub account and repository. Manual installs can verify the same way: each release ships `LCAppUpdater.dylib.sha256` next to the dylib — run `shasum -a 256 -c LCAppUpdater.dylib.sha256` before injecting. Built-in default sources are third-party JSON fetched over HTTPS from their configured hosts; their content is not signed or hash-pinned (pinning would break legitimate source updates), so treat source contents as untrusted input — the plugin validates structure, size and download integrity, but a compromised source can still list wrong metadata. Prerelease (beta) builds are tagged separately from stable releases.
