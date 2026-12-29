// LCAppUpdater — snapshot display signature (precomputed off-main).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Extracted verbatim from LCUpdaterUI.m (helpers + compute,
// hash unchanged) so Service can seal snapshots on its
// build queues. Imports Model only: no UI, no service.

#import "LCUpdaterSnapshotSignature.h"
#import <string.h>

/// Display signature for snapshot dedupe: everything the Installed/
/// Sources pages render or act on, excluding refreshedAt/lastRefresh
/// (badge polling broadcasts a fresh snapshot every 4s; unchanged
/// ticks must not rebuild pills or reloadData). Every field is
/// length-prefixed, so values containing separators/newlines cannot
/// alias a different field split, and each section (JSON vs GitHub
/// statuses, library, installed, updates, up-to-date, unmatched)
/// carries its own marker + count, so an entry moving between
/// updates and upToDate changes the signature even when the
/// concatenated match list is identical. URLs are hashed: a signed
/// download URL must not sit in a retained signature string, but a
/// changed URL still changes the signature. The installed icon
/// image itself is excluded (a rescan reloads it; identity would
/// churn every tick) — bundlePath/folder, which determine it, are in.
/// Incremental FNV-1a signature state. The old builder
/// appended every field of every app (statuses + library,
/// ~16000 records for an 8000-app source) into one giant
/// NSMutableString with a SHA256 per URL, on the main
/// thread, for every progressive publish — dedupe paid
/// more than the reload it saved. Hashing the same fields
/// in the same order keeps the dedupe semantics (64-bit
/// collision odds are negligible for a display-change
/// check) at a fraction of the cost and no big allocation.
typedef struct {
    uint64_t hash;
} LCUpdaterSigState;
static void LCUpdaterSigBytes(LCUpdaterSigState *sig,
                              const void *bytes, NSUInteger length) {
    const unsigned char *p = bytes;
    uint64_t h = sig->hash;
    for (NSUInteger i = 0; i < length; i++) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    sig->hash = h;
}
static void LCUpdaterSigRaw(LCUpdaterSigState *sig, NSString *value) {
    const char *utf8 = value.UTF8String;
    if (utf8) {
        LCUpdaterSigBytes(sig, utf8, strlen(utf8));
    }
}
static void LCUpdaterSigInteger(LCUpdaterSigState *sig,
                                NSInteger value) {
    uint64_t v = (uint64_t)value;
    LCUpdaterSigBytes(sig, &v, sizeof(v));
}
static void LCUpdaterSigField(LCUpdaterSigState *sig, NSString *value) {
    if (!value) {
        LCUpdaterSigRaw(sig, @"-1:;");
        return;
    }
    // Hash the full UTF-8 bytes with a byte-length prefix:
    // UTF8String+strlen truncated at an embedded NUL, so
    // "a\0b" and "a\0c" signed identically and a display
    // change past the NUL deduped away.
    NSData *utf8 = [value dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) {
        // No UTF-8 form (unpaired surrogate): signing the
        // empty byte string aliased it with @"" and with every
        // other unencodable value. Sign the UTF-16 units with
        // a distinct marker instead.
        NSData *utf16 =
            [value dataUsingEncoding:NSUTF16LittleEndianStringEncoding];
        LCUpdaterSigRaw(sig, @"u16:");
        LCUpdaterSigInteger(sig, (NSInteger)utf16.length);
        LCUpdaterSigBytes(sig, utf16.bytes, utf16.length);
        LCUpdaterSigRaw(sig, @";");
        return;
    }
    LCUpdaterSigInteger(sig, (NSInteger)utf8.length);
    LCUpdaterSigBytes(sig, utf8.bytes, utf8.length);
    LCUpdaterSigRaw(sig, @";");
}
static void LCUpdaterSigURL(LCUpdaterSigState *sig, NSURL *url) {
    LCUpdaterSigField(sig, url.absoluteString);
}
static void LCUpdaterSigNumber(LCUpdaterSigState *sig, NSNumber *value) {
    if (!value) {
        LCUpdaterSigField(sig, nil);
        return;
    }
    // Integer-typed numbers sign as int64: signing size via
    // double aliased adjacent integers past 2^53. Floats
    // normalize -0.0 to 0.0 (byte-different, value-equal —
    // the alias caused a spurious rebuild, never a missed
    // one). A type tag keeps 1 (int) and 1.0 (double) from
    // colliding across the two encodings.
    const char *type = value.objCType;
    if (type && (type[0] == 'f' || type[0] == 'd')) {
        double d = value.doubleValue;
        if (d == 0) {
            d = 0;
        }
        LCUpdaterSigRaw(sig, @"d:");
        LCUpdaterSigBytes(sig, &d, sizeof(d));
    } else {
        long long v = value.longLongValue;
        LCUpdaterSigRaw(sig, @"i:");
        LCUpdaterSigBytes(sig, &v, sizeof(v));
    }
}
static void LCUpdaterSigDate(LCUpdaterSigState *sig, NSDate *value) {
    if (!value) {
        LCUpdaterSigField(sig, nil);
        return;
    }
    double t = value.timeIntervalSince1970;
    if (t == 0) {
        t = 0;
    }
    LCUpdaterSigBytes(sig, &t, sizeof(t));
}
static void LCUpdaterSigBool(LCUpdaterSigState *sig, BOOL value) {
    unsigned char b = value ? 1 : 0;
    LCUpdaterSigBytes(sig, &b, 1);
}
static void LCUpdaterSigCount(LCUpdaterSigState *sig, NSString *section,
                              NSUInteger count) {
    LCUpdaterSigRaw(sig, section);
    LCUpdaterSigInteger(sig, (NSInteger)count);
}
static void LCUpdaterSigVersion(LCUpdaterSigState *sig,
                                LCSourceVersion *version) {
    if (!version) {
        LCUpdaterSigRaw(sig, @"<nil>;");
        return;
    }
    LCUpdaterSigField(sig, version.version);
    LCUpdaterSigField(sig, version.absoluteVersion);
    LCUpdaterSigField(sig, version.buildVersion);
    LCUpdaterSigDate(sig, version.releaseDate);
    LCUpdaterSigField(sig, version.localizedDescription);
    LCUpdaterSigURL(sig, version.downloadURL);
    LCUpdaterSigURL(sig, version.apiAssetURL);
    LCUpdaterSigBool(sig, version.downloadRejected);
    LCUpdaterSigNumber(sig, version.size);
    LCUpdaterSigNumber(sig, version.displaySize);
    LCUpdaterSigField(sig, version.assetSHA256);
    LCUpdaterSigField(sig, version.sourceName);
    LCUpdaterSigField(sig, version.sourceKey);
    LCUpdaterSigURL(sig, version.sourceURL);
    LCUpdaterSigField(sig, version.assetName);
    LCUpdaterSigBool(sig, version.prerelease);
    LCUpdaterSigBool(sig, version.isGitHub);
    LCUpdaterSigField(sig, version.displayVersion);
    LCUpdaterSigField(sig, version.declaredBundleIdentifier);
}

// Per-version subhash cached by object identity, like the
// per-app cache below: match allVersions re-signs versions
// already hashed via the library, and progressive publishes
// reuse the same version objects.
static uint64_t LCUpdaterSigVersionHash(LCSourceVersion *version) {
    static NSMapTable<LCSourceVersion *, NSNumber *> *cache;
    static NSObject *cacheLock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMapTable weakToStrongObjectsMapTable];
        cacheLock = [[NSObject alloc] init];
    });
    @synchronized (cacheLock) {
        NSNumber *hit = [cache objectForKey:version];
        if (hit) { return hit.unsignedLongLongValue; }
    }
    LCUpdaterSigState sub = {14695981039346656037ULL};
    LCUpdaterSigVersion(&sub, version);
    @synchronized (cacheLock) {
        [cache setObject:@(sub.hash) forKey:version];
    }
    return sub.hash;
}
static void LCUpdaterSigVersionCached(LCUpdaterSigState *sig,
                                      LCSourceVersion *version) {
    if (!version) { LCUpdaterSigRaw(sig, @"<nil>;"); return; }
    uint64_t h = LCUpdaterSigVersionHash(version);
    LCUpdaterSigBytes(sig, &h, sizeof(h));
}
static void LCUpdaterSigSourceApp(LCUpdaterSigState *sig, LCSourceApp *app) {
    if (!app) {
        LCUpdaterSigRaw(sig, @"<nil>;");
        return;
    }
    LCUpdaterSigField(sig, app.name);
    LCUpdaterSigField(sig, app.bundleIdentifier);
    LCUpdaterSigField(sig, app.developerName);
    LCUpdaterSigField(sig, app.subtitle);
    LCUpdaterSigField(sig, app.appDescription);
    LCUpdaterSigURL(sig, app.iconURL);
    LCUpdaterSigField(sig, app.sourceName);
    LCUpdaterSigURL(sig, app.sourceURL);
    LCUpdaterSigBool(sig, app.isGitHub);
    LCUpdaterSigBool(sig, app.locked);
    LCUpdaterSigURL(sig, app.unlockURL);
    LCUpdaterSigURL(sig, app.payURL);
    LCUpdaterSigField(sig, app.gitHubFullName);
    LCUpdaterSigCount(sig, @"versions", app.versions.count);
    for (LCSourceVersion *version in app.versions ?: @[]) {
        LCUpdaterSigVersionCached(sig, version);
    }
    // latestVersion is normally an element of versions
    // (firstObject, or the aggregate winner): hashing it
    // in full again paid a second ~17-field hash per app
    // for data already covered above. Its index pins
    // which version is latest; a latest outside versions
    // (or nil) still hashes in full.
    NSUInteger latestIndex = app.latestVersion && app.versions
        ? [app.versions indexOfObjectIdenticalTo:app.latestVersion]
        : NSNotFound;
    if (latestIndex != NSNotFound) {
        LCUpdaterSigRaw(sig, @"<latestIdx>");
        LCUpdaterSigInteger(sig, (NSInteger)latestIndex);
    } else {
        LCUpdaterSigRaw(sig, @"<latest>");
        LCUpdaterSigVersionCached(sig, app.latestVersion);
    }
}
static void LCUpdaterSigInstalled(LCUpdaterSigState *sig,
                                  LCInstalledApp *app) {
    if (!app) {
        LCUpdaterSigRaw(sig, @"<nil>;");
        return;
    }
    LCUpdaterSigField(sig, app.displayName);
    LCUpdaterSigField(sig, app.bundleIdentifier);
    LCUpdaterSigField(sig, app.version);
    LCUpdaterSigField(sig, app.buildVersion);
    LCUpdaterSigField(sig, app.folderName);
    LCUpdaterSigField(sig, app.bundlePath);
    LCUpdaterSigField(sig, app.remark);
    LCUpdaterSigBool(sig, app.isShared);
    LCUpdaterSigBool(sig, app.isHidden);
    LCUpdaterSigBool(sig, app.isLocked);
    LCUpdaterSigField(sig, app.secondaryLabel);
}
// Per-app subhash cached by object identity: progressive
// publishes reuse unchanged sources' app objects, so their
// ~47-field hash is paid once per object, not once per
// publish on the main thread. Weak keys: entries die with
// the app. Own lock, held only for map access.
static uint64_t LCUpdaterSigSourceAppHash(LCSourceApp *app) {
    static NSMapTable<LCSourceApp *, NSNumber *> *cache;
    static NSObject *cacheLock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMapTable weakToStrongObjectsMapTable];
        cacheLock = [[NSObject alloc] init];
    });
    @synchronized (cacheLock) {
        NSNumber *hit = [cache objectForKey:app];
        if (hit) { return hit.unsignedLongLongValue; }
    }
    LCUpdaterSigState sub = {14695981039346656037ULL};
    LCUpdaterSigSourceApp(&sub, app);
    @synchronized (cacheLock) {
        [cache setObject:@(sub.hash) forKey:app];
    }
    return sub.hash;
}
static void LCUpdaterSigSourceAppCached(LCUpdaterSigState *sig,
                                        LCSourceApp *app) {
    if (!app) { LCUpdaterSigRaw(sig, @"<nil>;"); return; }
    uint64_t h = LCUpdaterSigSourceAppHash(app);
    LCUpdaterSigBytes(sig, &h, sizeof(h));
}
static void LCUpdaterSigMatch(LCUpdaterSigState *sig, LCAppUpdateMatch *match) {
    LCUpdaterSigInstalled(sig, match.installed);
    LCUpdaterSigSourceAppCached(sig, match.sourceApp);
    // Every version, not just the count: a same-count swap
    // (a version's URL/date/declared bundle changed) is a
    // display change the count alone deduped away.
    LCUpdaterSigCount(sig, @"allVersions", match.allVersions.count);
    for (LCSourceVersion *version in match.allVersions ?: @[]) {
        LCUpdaterSigVersionCached(sig, version);
    }
    // Resolution state plus the coherent metadata copied into
    // it: the metadata fields are what Installed/Updates
    // render, and they can change while state/keys stay put.
    LCUpdaterTargetResolution *res = match.targetResolution;
    LCUpdaterSigInteger(sig, res.state);
    LCUpdaterSigBool(sig, res.hasAllowedDownload);
    LCUpdaterSigBool(sig, res.hasUpdate);
    LCUpdaterSigField(sig, res.targetSourceKey);
    LCUpdaterSigField(sig, res.metadataSourceKey);
    LCUpdaterSigField(sig, res.targetIdentity);
    LCUpdaterSigField(sig, res.metadataName);
    LCUpdaterSigField(sig, res.metadataBundleIdentifier);
    LCUpdaterSigField(sig, res.metadataDeveloperName);
    LCUpdaterSigURL(sig, res.metadataIconURL);
    LCUpdaterSigField(sig, res.metadataSubtitle);
    LCUpdaterSigField(sig, res.metadataAppDescription);
    LCUpdaterSigField(sig, res.metadataSourceName);
    LCUpdaterSigURL(sig, res.metadataSourceURL);
    LCUpdaterSigBool(sig, res.metadataIsGitHub);
    LCUpdaterSigField(sig, res.metadataGitHubFullName);
    LCUpdaterTargetCandidate *candidate = res.targetCandidate;
    LCUpdaterSigField(sig, candidate.version);
    LCUpdaterSigField(sig, candidate.buildVersion);
    LCUpdaterSigDate(sig, candidate.releaseDate);
    LCUpdaterSigURL(sig, candidate.downloadURL);
    LCUpdaterSigBool(sig, candidate.downloadRejected);
    LCUpdaterSigRaw(sig, @"<lockedSourceApp>");
    LCUpdaterSigSourceAppCached(sig, match.lockedSourceApp);
    LCUpdaterSigBool(sig, match.hasUpdate);
    LCUpdaterSigBool(sig, match.bound);
    LCUpdaterSigBool(sig, match.ignored);
}
static void LCUpdaterSigStatuses(LCUpdaterSigState *sig, NSString *section,
                                 NSArray<LCSourceStatus *> *statuses) {
    LCUpdaterSigCount(sig, section, statuses.count);
    for (LCSourceStatus *status in statuses ?: @[]) {
        LCUpdaterSigField(sig, status.name);
        LCUpdaterSigURL(sig, status.url);
        LCUpdaterSigInteger(sig, (NSInteger)status.appCount);
        LCUpdaterSigField(sig, status.errorMessage);
        LCUpdaterSigBool(sig, status.usedCache);
        LCUpdaterSigDate(sig, status.lastSuccessAt);
        LCUpdaterSigDate(sig, status.lastFailureAt);
        LCUpdaterSigBool(sig, status.isGitHub);
        LCUpdaterSigBool(sig, status.enabled);
        LCUpdaterSigURL(sig, status.unlockURL);
        LCUpdaterSigURL(sig, status.payURL);
        LCUpdaterSigBool(sig, status.unlockedFetch);
        LCUpdaterSigField(sig, status.gitHubFullName);
        LCUpdaterSigField(sig, status.boundBundleIdentifier);
        // Drives the Source Detail Manage row count
        // (Import-as-Tweak row): omitting it let a flip
        // dedupe away as "no display change", or reach the
        // visible-row reload with a shrunk row count.
        LCUpdaterSigBool(sig, status.hasTweakReleaseAssets);
        LCUpdaterSigURL(sig, status.iconURL);
        LCUpdaterSigField(sig, status.errorMessageKey);
        LCUpdaterSigCount(sig, @"errorArgs",
                          status.errorMessageArguments.count);
        for (id argument in status.errorMessageArguments ?: @[]) {
            LCUpdaterSigField(sig, [argument description]);
        }
        LCUpdaterSigBool(sig, status.payloadSuccessfullyFetched);
        LCUpdaterSigField(sig, status.unlockedUDIDHash);
        LCUpdaterSigField(sig, status.error.domain);
        LCUpdaterSigInteger(sig, status.error.code);
        // Apps themselves are hashed once via library;
        // hashing them again per status doubled the cost.
        LCUpdaterSigCount(sig, @"statusApps", status.apps.count);
    }
}
NSString *LCUpdaterComputeSnapshotDisplaySignature(LCUpdaterSnapshot *snapshot) {
    if (!snapshot) { return nil; }
    LCUpdaterSigState state = {14695981039346656037ULL};
    LCUpdaterSigState *sig = &state;
    LCUpdaterSigStatuses(sig, @"jsonStatuses", snapshot.jsonStatuses);
    LCUpdaterSigStatuses(sig, @"gitHubStatuses", snapshot.gitHubStatuses);
    LCUpdaterSigCount(sig, @"library", snapshot.library.count);
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        LCUpdaterSigSourceAppCached(sig, app);
    }
    LCUpdaterSigCount(sig, @"installedApps", snapshot.installedApps.count);
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        LCUpdaterSigInstalled(sig, app);
    }
    LCUpdaterSigCount(sig, @"updates", snapshot.updates.count);
    for (LCAppUpdateMatch *match in snapshot.updates ?: @[]) {
        LCUpdaterSigMatch(sig, match);
    }
    LCUpdaterSigCount(sig, @"upToDate", snapshot.upToDate.count);
    for (LCAppUpdateMatch *match in snapshot.upToDate ?: @[]) {
        LCUpdaterSigMatch(sig, match);
    }
    LCUpdaterSigCount(sig, @"unmatchedApps", snapshot.unmatchedApps.count);
    for (LCInstalledApp *app in snapshot.unmatchedApps ?: @[]) {
        LCUpdaterSigInstalled(sig, app);
    }
    LCUpdaterSigCount(sig, @"updateCount", snapshot.updateCount);
    return [NSString stringWithFormat:@"sig-%016llx",
        (unsigned long long)state.hash];
}

void LCUpdaterSealSnapshotDisplaySignature(
    LCUpdaterSnapshot *snapshot) {
    if (!snapshot || snapshot.displaySignature) {
        return;
    }
    snapshot.displaySignature =
        LCUpdaterComputeSnapshotDisplaySignature(snapshot);
}
