// LCAppUpdater — Follow / priority-alert policy. See the header.

#import "LCUpdaterFollowPolicy.h"
#import "LCUpdaterVersionOrder.h"

NSString *LCUpdaterFollowBundleKey(id bundleIdentifier) {
    if (![bundleIdentifier isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [(NSString *)bundleIdentifier
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed.lowercaseString : nil;
}

static NSString *LCUpdaterFollowTrimmedName(id value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [(NSString *)value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

/// Store-field length caps, matching the shapes the writers
/// produce (source versions are capped at 128 upstream, names
/// and bundle IDs far below 256): a crafted backup/sync entry
/// with megabyte strings must not bloat defaults or every
/// followedApps parse. Oversized identity fields drop rather
/// than truncate — a truncated version/build/bundle key is a
/// different identity, not a shorter spelling of the same one.
static const NSUInteger kFollowMaxBundleKeyLength = 256;
static const NSUInteger kFollowMaxAppNameLength = 256;
static const NSUInteger kFollowMaxVersionLength = 128;
static const NSUInteger kFollowMaxSeedPendingKeys = 1000;

static NSString *LCUpdaterFollowTrimmedNameCapped(id value,
                                                  NSUInteger maxLength) {
    if (![value isKindOfClass:[NSString class]] ||
        [(NSString *)value length] > maxLength + 1024) {
        // The slack only absorbs whitespace padding; beyond it
        // the trimmed value cannot fit either, and trimming a
        // megabyte string just to reject it is wasted work.
        return nil;
    }
    NSString *trimmed = LCUpdaterFollowTrimmedName(value);
    return trimmed.length <= maxLength ? trimmed : nil;
}

static BOOL LCUpdaterFollowBundleKeyFitsStore(NSString *key) {
    return key.length && key.length <= kFollowMaxBundleKeyLength;
}

/// Keys of a raw store in a deterministic order (canonical key,
/// then original spelling) so case-variant dedupe never depends
/// on dictionary enumeration order.
static NSArray *LCUpdaterFollowSortedRawKeys(NSDictionary *raw) {
    return [raw.allKeys sortedArrayUsingComparator:
        ^NSComparisonResult(id a, id b) {
            NSString *keyA = LCUpdaterFollowBundleKey(a) ?: @"";
            NSString *keyB = LCUpdaterFollowBundleKey(b) ?: @"";
            NSComparisonResult order = [keyA compare:keyB];
            if (order != NSOrderedSame) {
                return order;
            }
            NSString *textA = [a isKindOfClass:[NSString class]]
                ? (NSString *)a : @"";
            NSString *textB = [b isKindOfClass:[NSString class]]
                ? (NSString *)b : @"";
            return [textA compare:textB];
        }];
}

/// Recorded GitHub repo identities on a follow entry: trimmed
/// owner/repo strings only (no whitespace, exactly the shape the
/// recorder writes), deduped case-insensitively, capped so a
/// malformed backup cannot bloat the store. Anything else drops.
static NSArray<NSString *> *LCUpdaterFollowSanitizedSourceRepos(
    id raw) {
    if (![raw isKindOfClass:[NSArray class]]) {
        return @[];
    }
    NSMutableArray<NSString *> *repos = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in (NSArray *)raw) {
        NSString *repo = LCUpdaterFollowTrimmedName(item);
        // Exactly "owner/repo": one slash, neither side empty.
        // "a/b/c", "/repo" and "owner/" never name a repo the
        // recorder wrote and must not match by accident.
        NSArray<NSString *> *repoParts =
            [repo componentsSeparatedByString:@"/"];
        if (!repo || repo.length > 200 ||
            repoParts.count != 2 ||
            ![repoParts[0] length] || ![repoParts[1] length] ||
            [repo rangeOfCharacterFromSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]]
                    .location != NSNotFound) {
            continue;
        }
        NSString *folded = repo.lowercaseString;
        if ([seen containsObject:folded]) {
            continue;
        }
        [seen addObject:folded];
        [repos addObject:repo];
        if (repos.count >= 16) {
            break;
        }
    }
    return repos;
}

NSDictionary<NSString *, NSDictionary *> *
LCUpdaterSanitizedFollowedApps(id raw) {
    if (![raw isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    NSDictionary *store = (NSDictionary *)raw;
    NSMutableDictionary<NSString *, NSDictionary *> *sanitized =
        [NSMutableDictionary dictionary];
    for (id rawKey in LCUpdaterFollowSortedRawKeys(store)) {
        NSString *key = LCUpdaterFollowBundleKey(rawKey);
        if (!LCUpdaterFollowBundleKeyFitsStore(key)) {
            continue;
        }
        id entry = store[rawKey];
        NSString *name = nil;
        NSArray<NSString *> *sourceRepos = @[];
        if ([entry isKindOfClass:[NSDictionary class]]) {
            name = LCUpdaterFollowTrimmedNameCapped(
                ((NSDictionary *)entry)[@"appName"],
                kFollowMaxAppNameLength);
            sourceRepos = LCUpdaterFollowSanitizedSourceRepos(
                ((NSDictionary *)entry)[@"sourceRepos"]);
        } else if ([entry isKindOfClass:[NSString class]]) {
            name = LCUpdaterFollowTrimmedNameCapped(
                entry, kFollowMaxAppNameLength);
        } else {
            // Malformed entry (number/array/null): dropped, never
            // resurrected as a nameless follow.
            continue;
        }
        NSDictionary *existing = sanitized[key];
        if (existing) {
            // Case-variant duplicate: the first entry wins for
            // the name, unless it has none and this one does;
            // repo identities merge either way, so collapsing
            // spellings never loses a recorded source.
            NSMutableDictionary *merged =
                [existing mutableCopy];
            if (!merged[@"appName"] && name) {
                merged[@"appName"] = name;
            }
            NSArray<NSString *> *unionRepos =
                LCUpdaterFollowSanitizedSourceRepos(
                    [(existing[@"sourceRepos"] ?: @[])
                        arrayByAddingObjectsFromArray:sourceRepos]);
            if (unionRepos.count) {
                merged[@"sourceRepos"] = unionRepos;
            } else {
                [merged removeObjectForKey:@"sourceRepos"];
            }
            sanitized[key] = [merged copy];
            continue;
        }
        if (sanitized.count >= 1000) {
            // Write cap: a restored/corrupted store cannot
            // grow defaults without bound. Keys are visited
            // in sorted order, so the kept set is
            // deterministic; case-variant merges above still
            // apply to kept entries.
            continue;
        }
        NSMutableDictionary *clean =
            [NSMutableDictionary dictionary];
        if (name) {
            clean[@"appName"] = name;
        }
        if (sourceRepos.count) {
            clean[@"sourceRepos"] = sourceRepos;
        }
        sanitized[key] = [clean copy];
    }
    return [sanitized copy];
}

BOOL LCUpdaterFollowVersionIsDownloadable(BOOL locked,
                                          BOOL downloadRejected,
                                          BOOL downloadURLAllowed) {
    // The lock flag is deliberately not consulted (see header):
    // post-unlock payloads keep lock:1 with real download URLs.
    (void)locked;
    return !downloadRejected && downloadURLAllowed;
}

BOOL LCUpdaterFollowBindingIdentityUsable(BOOL boundKeyInstalled,
                                          BOOL libraryListsBoundKey) {
    return !(boundKeyInstalled && libraryListsBoundKey);
}

BOOL LCUpdaterFollowSourceAppIncluded(
    NSString *sourceBundleKey,
    BOOL isGitHub,
    NSString *gitHubFullName,
    NSArray<NSString *> *wantedBundleKeys,
    NSArray<NSString *> *storedSourceRepos,
    BOOL boundToWantedKey) {
    NSString *key = LCUpdaterFollowBundleKey(sourceBundleKey);
    NSMutableSet<NSString *> *wanted = [NSMutableSet set];
    for (id item in wantedBundleKeys ?: @[]) {
        NSString *wantedKey = LCUpdaterFollowBundleKey(item);
        if (wantedKey) {
            [wanted addObject:wantedKey];
        }
    }
    if (key && [wanted containsObject:key]) {
        return YES;
    }
    if (boundToWantedKey) {
        return YES;
    }
    if (!isGitHub || key) {
        // A recorded repo listing another bundle was re-pointed
        // at that app; only a blank bundle (suggestion gone
        // after uninstall) still names the followed app.
        return NO;
    }
    NSString *repo = LCUpdaterFollowTrimmedName(gitHubFullName);
    if (!repo) {
        return NO;
    }
    for (NSString *stored in
         LCUpdaterFollowSanitizedSourceRepos(storedSourceRepos)) {
        if ([stored caseInsensitiveCompare:repo] ==
                NSOrderedSame) {
            return YES;
        }
    }
    return NO;
}

/// Defined below with the baseline-applying helpers.
static NSDictionary *LCUpdaterNewestBaselineEntry(
    NSArray<NSDictionary *> *entries);

NSDictionary<NSString *, NSDictionary *> *
LCUpdaterSanitizedFollowBaselines(id raw) {
    if (![raw isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    NSDictionary *store = (NSDictionary *)raw;
    // Group case-variant duplicates first, then keep the
    // newest baseline per canonical key: taking the spelling
    // that sorts first could keep an older floor (1.2 over
    // 9.9) and re-alert a version already current.
    NSMutableDictionary<NSString *,
                        NSMutableArray<NSDictionary *> *> *grouped =
        [NSMutableDictionary dictionary];
    for (id rawKey in LCUpdaterFollowSortedRawKeys(store)) {
        NSString *key = LCUpdaterFollowBundleKey(rawKey);
        id entry = store[rawKey];
        if (!LCUpdaterFollowBundleKeyFitsStore(key) ||
            ![entry isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *version = LCUpdaterFollowTrimmedNameCapped(
            ((NSDictionary *)entry)[@"version"],
            kFollowMaxVersionLength);
        if (!version) {
            continue;
        }
        id rawBuild = ((NSDictionary *)entry)[@"build"];
        NSString *build = LCUpdaterFollowTrimmedNameCapped(
            rawBuild, kFollowMaxVersionLength);
        if (!build && LCUpdaterFollowTrimmedName(rawBuild)) {
            // Present but oversized: dropping only the build
            // would widen the floor to the whole version.
            continue;
        }
        NSDictionary *baseline = build
            ? @{@"version": version, @"build": build}
            : @{@"version": version};
        NSMutableArray<NSDictionary *> *entries = grouped[key];
        if (!entries) {
            if (grouped.count >= 1000) {
                // Write cap, deterministic by the sorted
                // raw-key visit order (see followed apps).
                continue;
            }
            entries = [NSMutableArray array];
            grouped[key] = entries;
        }
        [entries addObject:baseline];
    }
    NSMutableDictionary<NSString *, NSDictionary *> *sanitized =
        [NSMutableDictionary dictionary];
    for (NSString *key in grouped) {
        NSDictionary *newest =
            LCUpdaterNewestBaselineEntry(grouped[key]);
        if (newest) {
            sanitized[key] = newest;
        }
    }
    return [sanitized copy];
}

BOOL LCUpdaterFollowedAppsContain(
    NSDictionary<NSString *, NSDictionary *> *followedApps,
    NSString *bundleIdentifier) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    return key.length && followedApps[key] != nil;
}

BOOL LCUpdaterFollowEntryVisible(NSString *bundleIdentifier,
                                 BOOL selfPlugin) {
    return !selfPlugin &&
        LCUpdaterFollowBundleKey(bundleIdentifier).length > 0;
}

NSArray<NSString *> *LCUpdaterFollowEquivalentBundleKeys(
    NSString *bundleIdentifier,
    NSArray<NSArray<NSString *> *> *bindingPairs) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (!key) {
        return @[];
    }
    // Adjacency + BFS: rescanning every pair until stable
    // was O(pairs^2) on a binding chain, and this runs per
    // candidate/pending key.
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *>
        *adjacent = [NSMutableDictionary dictionary];
    for (id pair in bindingPairs ?: @[]) {
        if (![pair isKindOfClass:[NSArray class]] ||
            [(NSArray *)pair count] != 2) {
            continue;
        }
        NSString *a = LCUpdaterFollowBundleKey(pair[0]);
        NSString *b = LCUpdaterFollowBundleKey(pair[1]);
        if (!a || !b || [a isEqualToString:b]) {
            continue;
        }
        if (!adjacent[a]) {
            adjacent[a] = [NSMutableSet set];
        }
        if (!adjacent[b]) {
            adjacent[b] = [NSMutableSet set];
        }
        [adjacent[a] addObject:b];
        [adjacent[b] addObject:a];
    }
    NSMutableSet<NSString *> *equivalents =
        [NSMutableSet setWithObject:key];
    NSMutableArray<NSString *> *queue =
        [NSMutableArray arrayWithObject:key];
    for (NSUInteger head = 0; head < queue.count; head++) {
        for (NSString *next in adjacent[queue[head]] ?: @[]) {
            if (![equivalents containsObject:next]) {
                [equivalents addObject:next];
                [queue addObject:next];
            }
        }
    }
    return [equivalents.allObjects
        sortedArrayUsingSelector:@selector(compare:)];
}

BOOL LCUpdaterNotificationSettingsPresentable(
    BOOL authorized, BOOL provisional, BOOL alertEnabled,
    BOOL notificationCenterEnabled, BOOL lockScreenEnabled) {
    return authorized && (provisional || alertEnabled ||
                          notificationCenterEnabled ||
                          lockScreenEnabled);
}


/// Canonical keys from a caller list (any spelling), deduped,
/// order preserved.
static NSArray<NSString *> *LCUpdaterCanonicalBundleKeys(
    NSArray<NSString *> *bundleKeys) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id entry in bundleKeys ?: @[]) {
        NSString *key = LCUpdaterFollowBundleKey(entry);
        if (LCUpdaterFollowBundleKeyFitsStore(key) &&
            ![seen containsObject:key]) {
            [seen addObject:key];
            [keys addObject:key];
        }
    }
    return keys;
}

NSArray<NSArray<NSString *> *> *LCUpdaterFollowBindingPairs(
    NSArray<NSArray<NSString *> *> * _Nullable resolvedPairs,
    NSArray<NSString *> * _Nullable installedBundleKeys,
    NSArray<NSString *> * _Nullable libraryBundleKeys) {
    NSSet<NSString *> *installed = [NSSet setWithArray:
        LCUpdaterCanonicalBundleKeys(installedBundleKeys)];
    NSSet<NSString *> *library = [NSSet setWithArray:
        LCUpdaterCanonicalBundleKeys(libraryBundleKeys)];
    NSMutableArray<NSArray<NSString *> *> *pairs =
        [NSMutableArray array];
    NSMutableSet<NSString *> *seenPairs = [NSMutableSet set];
    for (id entry in resolvedPairs ?: @[]) {
        if (![entry isKindOfClass:[NSArray class]] ||
            [(NSArray *)entry count] != 2) {
            continue;
        }
        NSString *installedKey =
            LCUpdaterFollowBundleKey(entry[0]);
        NSString *sourceKey =
            LCUpdaterFollowBundleKey(entry[1]);
        if (!installedKey || !sourceKey ||
            [installedKey isEqualToString:sourceKey]) {
            continue;
        }
        if ([installed containsObject:installedKey] &&
            [library containsObject:installedKey]) {
            // Installed and bundle-matched: the binding is
            // ignored for matching, so it must not merge the
            // identities for following either. (Uninstalled
            // keeps the pair — see the header — so the
            // equivalence stays symmetric from the source
            // identity after an uninstall.)
            continue;
        }
        NSString *pairKey = [NSString stringWithFormat:
            @"%lu:%@|%@", (unsigned long)installedKey.length,
            installedKey, sourceKey];
        if (![seenPairs containsObject:pairKey]) {
            [seenPairs addObject:pairKey];
            [pairs addObject:@[installedKey, sourceKey]];
        }
    }
    return [pairs copy];
}

NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowedAppsRemovingBundleKeys(
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSArray<NSString *> * _Nullable bundleKeys) {
    NSMutableDictionary *result =
        [LCUpdaterSanitizedFollowedApps(followedApps) mutableCopy];
    for (NSString *key in LCUpdaterCanonicalBundleKeys(bundleKeys)) {
        [result removeObjectForKey:key];
    }
    return [result copy];
}

NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselinesRemovingBundleKeys(
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSString *> * _Nullable bundleKeys) {
    NSMutableDictionary *result =
        [LCUpdaterSanitizedFollowBaselines(baselines) mutableCopy];
    for (NSString *key in LCUpdaterCanonicalBundleKeys(bundleKeys)) {
        [result removeObjectForKey:key];
    }
    return [result copy];
}

NSArray<NSString *> *
LCUpdaterFollowSeedPendingKeysRemovingBundleKeys(
    NSArray<NSString *> * _Nullable pendingKeys,
    NSArray<NSString *> * _Nullable bundleKeys) {
    NSSet<NSString *> *removing = [NSSet setWithArray:
        LCUpdaterCanonicalBundleKeys(bundleKeys)];
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (NSString *key in
         LCUpdaterCanonicalBundleKeys(pendingKeys)) {
        if (![removing containsObject:key] &&
            result.count < kFollowMaxSeedPendingKeys) {
            [result addObject:key];
        }
    }
    return [result copy];
}

NSArray<NSString *> *
LCUpdaterFollowSeedPendingKeysStillAwaitingSeed(
    NSArray<NSString *> * _Nullable pendingKeys,
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSArray<NSString *> *> * _Nullable bindingPairs) {
    NSDictionary *follows =
        LCUpdaterSanitizedFollowedApps(followedApps);
    NSDictionary *baselineStore =
        LCUpdaterSanitizedFollowBaselines(baselines);
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (NSString *key in
         LCUpdaterCanonicalBundleKeys(pendingKeys)) {
        NSArray<NSString *> *equivalents =
            LCUpdaterFollowEquivalentBundleKeys(key, bindingPairs);
        BOOL followed = NO;
        BOOL hasBaseline = NO;
        for (NSString *equivalent in equivalents) {
            if (follows[equivalent]) {
                followed = YES;
            }
            if (baselineStore[equivalent]) {
                hasBaseline = YES;
            }
        }
        if (followed && !hasBaseline &&
            result.count < kFollowMaxSeedPendingKeys) {
            [result addObject:key];
        }
    }
    return [result copy];
}

NSArray<NSArray<NSString *> *> *LCUpdaterRestoreBindingPairs(
    BOOL snapshotStale,
    NSArray<NSArray<NSString *> *> * _Nullable bindingPairs) {
    // A stale (pre-restore) snapshot's binding pairs must not
    // transfer baselines or keep seed-pending residue alive
    // through equivalences the restored configuration may
    // not have.
    return snapshotStale ? @[] : (bindingPairs ?: @[]);
}

BOOL LCUpdaterFollowManualFollowJoinsSeedPending(
    BOOL hasSnapshot,
    BOOL hasSeedableDownloadable,
    BOOL hasDownloadable,
    BOOL presentWithoutDownloadableInFetchedPayload) {
    if (!hasSnapshot) {
        // Nothing is known about the current version yet.
        return YES;
    }
    if (hasSeedableDownloadable) {
        return NO; // the caller seeds the baseline now
    }
    if (hasDownloadable) {
        // Known only from a cache/error payload: seeding it
        // could floor below the version current at follow
        // time and alert for that version on the first fetch.
        return YES;
    }
    // Nothing downloadable: present-but-locked in a fetched
    // payload is a fetched answer (never joins — the version
    // alerts once unlocking makes it downloadable); absent,
    // cache-only or error-only is still unknown, so the first
    // known version must seed instead of alerting.
    return !presentWithoutDownloadableInFetchedPayload;
}

NSArray<NSString *> *
LCUpdaterFollowSeedPendingKeysAfterManualFollow(
    NSArray<NSString *> * _Nullable pendingKeys,
    NSString * _Nullable bundleIdentifier,
    BOOL baselineUnknown) {
    NSMutableArray<NSString *> *result =
        [LCUpdaterCanonicalBundleKeys(pendingKeys) mutableCopy];
    if (result.count > kFollowMaxSeedPendingKeys) {
        [result removeObjectsInRange:
            NSMakeRange(0, result.count -
                            kFollowMaxSeedPendingKeys)];
    }
    if (!baselineUnknown) {
        return [result copy];
    }
    // The baseline cannot seed now (see the header): wait
    // for a snapshot that knows the current version, like a
    // restored follow.
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (LCUpdaterFollowBundleKeyFitsStore(key) &&
        ![result containsObject:key]) {
        if (result.count >= kFollowMaxSeedPendingKeys) {
            [result removeObjectAtIndex:0];
        }
        [result addObject:key];
    }
    return [result copy];
}

BOOL LCUpdaterFollowSeedPendingCoversBundleKeys(
    NSArray<NSString *> * _Nullable pendingKeys,
    NSArray<NSString *> * _Nullable bundleKeys) {
    NSSet<NSString *> *pending = [NSSet setWithArray:
        LCUpdaterCanonicalBundleKeys(pendingKeys)];
    for (NSString *key in
         LCUpdaterCanonicalBundleKeys(bundleKeys)) {
        if ([pending containsObject:key]) {
            return YES;
        }
    }
    return NO;
}

BOOL LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
    BOOL presentInFetchedPayload,
    BOOL downloadableInFetchedPayload,
    BOOL downloadableElsewhere,
    BOOL downloadableElsewhereKnown) {
    // Present-but-locked in a fetched payload, with nothing
    // downloadable anywhere, is the fetched answer that
    // clears seed-pending without a baseline (see the
    // header). Every other combination keeps pending: absent
    // (unknown), downloadable here (already unlocked — the
    // refresh seeds the floor), downloadable elsewhere
    // (that version may be current at follow/restore time),
    // or elsewhere UNKNOWN (no snapshot, or a pre-restore
    // snapshot whose negative answer describes the old
    // configuration, not the restored one).
    return presentInFetchedPayload &&
        !downloadableInFetchedPayload &&
        downloadableElsewhereKnown &&
        !downloadableElsewhere;
}

BOOL LCUpdaterSingleSourceMergeCanPublish(
    BOOL latestSnapshotIsBase,
    NSUInteger baseGeneration,
    NSUInteger generationAtCapture,
    NSUInteger currentGeneration) {
    // All three generations must agree: a base stamped older
    // than the capture generation was already stale when the
    // refresh started (a state change landed before capture
    // but had not published a newer snapshot yet), and
    // merging into it would resurrect that pre-change base
    // even though capture and current never moved apart.
    return latestSnapshotIsBase &&
        baseGeneration == generationAtCapture &&
        generationAtCapture == currentGeneration;
}

BOOL LCUpdaterFullRefreshCanPublish(
    BOOL latestSnapshotIsBase,
    NSUInteger basePublishSequence,
    NSUInteger currentPublishSequence,
    NSUInteger buildGeneration,
    NSUInteger currentGeneration) {
    return latestSnapshotIsBase &&
        basePublishSequence == currentPublishSequence &&
        buildGeneration == currentGeneration;
}

BOOL LCUpdaterSnapshotIsPublished(
    id snapshot,
    id latestSnapshot) {
    return snapshot != nil && snapshot == latestSnapshot;
}

BOOL LCUpdaterCacheWriteAllowed(
    NSDate *cacheModificationDate,
    NSDate *fetchStart,
    BOOL deadlinePassed) {
    if (deadlinePassed && !cacheModificationDate) {
        return NO;
    }
    if (cacheModificationDate && fetchStart &&
        [cacheModificationDate compare:fetchStart] !=
            NSOrderedAscending) {
        return NO;
    }
    return YES;
}

BOOL LCUpdaterStampWriteAllowed(
    NSTimeInterval storedStamp,
    NSDate *fetchStart) {
    return !fetchStart || storedStamp <= 0 ||
        storedStamp <= fetchStart.timeIntervalSince1970;
}

BOOL LCUpdaterDeletionTombstoneBlocks(
    NSDate *tombstone,
    NSDate *fetchStart) {
    if (!tombstone) {
        return NO;
    }
    return !fetchStart ||
        [fetchStart compare:tombstone] ==
            NSOrderedAscending;
}

BOOL LCUpdaterCachedStatusReusableForIfNeeded(
    BOOL hasError,
    BOOL usedCache,
    NSDate *lastFailureAt,
    NSDate *lastSuccessAt) {
    if (hasError || usedCache) {
        return NO;
    }
    if (lastFailureAt &&
        (!lastSuccessAt ||
         [lastFailureAt compare:lastSuccessAt] ==
             NSOrderedDescending)) {
        return NO;
    }
    return YES;
}

BOOL LCUpdaterCacheOnlyPrefersPrevious(
    NSDate *previousLastRefresh,
    NSDate *cacheLastRefresh) {
    if (!previousLastRefresh) {
        return NO;
    }
    return !cacheLastRefresh ||
        [previousLastRefresh compare:cacheLastRefresh] ==
            NSOrderedDescending;
}

NSDate *LCUpdaterRefreshedAtFromFetchFacts(
    NSArray<NSDictionary *> *facts) {
    NSDate *latest = nil;
    for (id item in facts ?: @[]) {
        NSDictionary *fact =
            [item isKindOfClass:[NSDictionary class]]
                ? item : nil;
        id fetched = fact[@"fetched"];
        if (![fetched isKindOfClass:[NSNumber class]] ||
            ![(NSNumber *)fetched boolValue]) {
            continue;
        }
        id success = fact[@"lastSuccessAt"];
        if (![success isKindOfClass:[NSDate class]]) {
            continue;
        }
        if (!latest ||
            [(NSDate *)success compare:latest] ==
                NSOrderedDescending) {
            latest = success;
        }
    }
    return latest;
}

NSUInteger LCUpdaterFetchDispatchCount(
    NSUInteger queuedCount,
    NSUInteger inFlightCount,
    NSUInteger cap) {
    if (inFlightCount >= cap) {
        return 0;
    }
    return MIN(queuedCount, cap - inFlightCount);
}

NSURLRequestCachePolicy LCUpdaterSourcePayloadCachePolicy(void) {
    // Bypass URLCache for source payloads: a URLCache-served
    // response must never pose as the successful network
    // fetch baseline seeding trusts (see the header).
    return NSURLRequestReloadIgnoringLocalCacheData;
}

/// Newest baseline entry among `entries` ({version, build?})
/// under the shared comparator; ties keep the first, so a
/// respelling never churns the stored spelling. Nil when no
/// entry carries a version.
static NSDictionary *LCUpdaterNewestBaselineEntry(
    NSArray<NSDictionary *> *entries) {
    NSDictionary *newest = nil;
    for (NSDictionary *entry in entries ?: @[]) {
        NSString *version = LCUpdaterFollowTrimmedNameCapped(
            entry[@"version"], kFollowMaxVersionLength);
        if (!version ||
            (!LCUpdaterFollowTrimmedNameCapped(
                 entry[@"build"], kFollowMaxVersionLength) &&
             LCUpdaterFollowTrimmedName(entry[@"build"]))) {
            continue;
        }
        if (!newest ||
            LCUpdaterVersionCompare(
                version,
                LCUpdaterFollowTrimmedName(entry[@"build"]),
                LCUpdaterFollowTrimmedName(newest[@"version"]),
                LCUpdaterFollowTrimmedName(newest[@"build"]))
                == NSOrderedDescending) {
            newest = entry;
        }
    }
    if (!newest) {
        return nil;
    }
    NSString *version = LCUpdaterFollowTrimmedNameCapped(
        newest[@"version"], kFollowMaxVersionLength);
    NSString *build = LCUpdaterFollowTrimmedNameCapped(
        newest[@"build"], kFollowMaxVersionLength);
    return build ? @{@"version": version, @"build": build}
                 : @{@"version": version};
}

NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselinesByApplyingBaseline(
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSString *> * _Nullable bundleKeys,
    NSString * _Nullable version,
    NSString * _Nullable buildVersion) {
    NSMutableDictionary *result =
        [LCUpdaterSanitizedFollowBaselines(baselines) mutableCopy];
    NSArray<NSString *> *keys =
        LCUpdaterCanonicalBundleKeys(bundleKeys);
    if (!keys.count) {
        return [result copy];
    }
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    for (NSString *key in keys) {
        if (result[key]) {
            [entries addObject:result[key]];
        }
    }
    NSString *proposedVersion =
        LCUpdaterFollowTrimmedNameCapped(
            version, kFollowMaxVersionLength);
    NSString *proposedBuild =
        LCUpdaterFollowTrimmedNameCapped(
            buildVersion, kFollowMaxVersionLength);
    if (proposedVersion &&
        (proposedBuild ||
         !LCUpdaterFollowTrimmedName(buildVersion))) {
        [entries addObject:proposedBuild
            ? @{@"version": proposedVersion,
                @"build": proposedBuild}
            : @{@"version": proposedVersion}];
    }
    NSDictionary *newest = LCUpdaterNewestBaselineEntry(entries);
    if (newest) {
        // Newest wins, written under every equivalent identity:
        // dual follows share one floor and can never diverge.
        for (NSString *key in keys) {
            result[key] = newest;
        }
    }
    return [result copy];
}

NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselinesReconciledAcrossGroups(
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSArray<NSString *> *> * _Nullable groups) {
    NSDictionary *result =
        LCUpdaterSanitizedFollowBaselines(baselines);
    for (NSArray<NSString *> *group in groups ?: @[]) {
        result = LCUpdaterFollowBaselinesByApplyingBaseline(
            result, group, nil, nil);
    }
    return result;
}

void LCUpdaterReconcileRestoredFollowState(
    NSDictionary<NSString *, NSDictionary *> * _Nullable restoredFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable restoredBaselines,
    NSDictionary<NSString *, NSDictionary *> * _Nullable existingFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable existingBaselines,
    NSDictionary<NSString *, NSDictionary *> * _Nullable currentVersions,
    NSArray<NSArray<NSString *> *> * _Nullable bindingPairs,
    NSDictionary<NSString *, NSDictionary *> * _Nullable * _Nullable outFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable * _Nullable outBaselines,
    NSArray<NSString *> * _Nullable * _Nullable outSeedPendingKeys) {
    NSDictionary *existingFollowStore =
        LCUpdaterSanitizedFollowedApps(existingFollows);
    NSDictionary *existingBaselineStore =
        LCUpdaterSanitizedFollowBaselines(existingBaselines);
    NSDictionary *follows = restoredFollows
        ? LCUpdaterSanitizedFollowedApps(restoredFollows)
        : existingFollowStore;
    if (!restoredFollows && !restoredBaselines) {
        if (outFollows) {
            *outFollows = follows;
        }
        if (outBaselines) {
            *outBaselines = existingBaselineStore;
        }
        if (outSeedPendingKeys) {
            *outSeedPendingKeys = @[];
        }
        return;
    }
    // Candidate baselines: the backup's when it carries the
    // key, else the existing ones — but an existing baseline
    // is only trusted for an app that was already followed
    // before the restore. For a follow the backup introduces,
    // a pre-existing baseline is an orphan from an earlier
    // follow/unfollow cycle and must not suppress its alerts.
    NSDictionary *candidateBaselines = restoredBaselines
        ? LCUpdaterSanitizedFollowBaselines(restoredBaselines)
        : existingBaselineStore;
    NSMutableDictionary *baselines = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *seedPending = [NSMutableArray array];
    // Deterministic order for seeding/pending reporting.
    NSArray<NSString *> *followKeys =
        [follows.allKeys sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *key in followKeys) {
        NSArray<NSString *> *equivalents =
            LCUpdaterFollowEquivalentBundleKeys(key, bindingPairs);
        // Newest baseline recorded under any equivalent
        // identity transfers to the followed identity.
        NSMutableArray<NSDictionary *> *entries =
            [NSMutableArray array];
        for (NSString *equivalent in equivalents) {
            if (candidateBaselines[equivalent]) {
                [entries addObject:candidateBaselines[equivalent]];
            }
        }
        BOOL wasFollowed = NO;
        for (NSString *equivalent in equivalents) {
            if (existingFollowStore[equivalent]) {
                wasFollowed = YES;
                break;
            }
        }
        if (!restoredBaselines && !wasFollowed) {
            // The backup introduces this follow and carries no
            // baselines key: any existing entry is an orphan
            // from an earlier follow/unfollow cycle.
            [entries removeAllObjects];
        }
        NSDictionary *baseline =
            LCUpdaterNewestBaselineEntry(entries);
        if (!baseline) {
            // Seed from the newest known current version across
            // equivalents, so restoring does not alert for the
            // version already current; unknown yet means seed
            // pending, never an inherited orphan floor.
            NSMutableArray<NSDictionary *> *current =
                [NSMutableArray array];
            for (NSString *equivalent in equivalents) {
                NSDictionary *entry = currentVersions[equivalent];
                if ([entry isKindOfClass:[NSDictionary class]]) {
                    [current addObject:entry];
                }
            }
            baseline = LCUpdaterNewestBaselineEntry(current);
            if (!baseline) {
                [seedPending addObject:key];
            }
        }
        if (baseline) {
            // Written under every followed equivalent, so dual
            // follows share the floor from the restore on.
            for (NSString *equivalent in equivalents) {
                if (follows[equivalent]) {
                    baselines[equivalent] = baseline;
                }
            }
            baselines[key] = baseline;
        }
    }
    // Baselines for non-followed apps are dropped by
    // construction: only followed keys (and their followed
    // equivalents) were written above.
    if (outFollows) {
        *outFollows = follows;
    }
    if (outBaselines) {
        *outBaselines = [baselines copy];
    }
    if (outSeedPendingKeys) {
        *outSeedPendingKeys = [seedPending copy];
    }
}

@implementation LCUpdaterFollowSourceVersion
@end

@implementation LCUpdaterFollowSourceSelection
@end

LCUpdaterFollowSourceSelection *LCUpdaterSelectFollowSourceVersions(
    NSArray<LCUpdaterFollowSourceVersion *> *versions) {
    LCUpdaterFollowSourceSelection *selection =
        [[LCUpdaterFollowSourceSelection alloc] init];
    BOOL presentInFetchedPayload = NO;
    for (id entry in versions ?: @[]) {
        if (![entry isKindOfClass:
                [LCUpdaterFollowSourceVersion class]]) {
            continue;
        }
        LCUpdaterFollowSourceVersion *candidate =
            (LCUpdaterFollowSourceVersion *)entry;
        if (!LCUpdaterFollowTrimmedName(candidate.version)) {
            continue;
        }
        if (candidate.successfullyFetched) {
            presentInFetchedPayload = YES;
        }
        // Strictly-descending replacement: ties keep the first
        // source's spelling, matching the previous selection —
        // except provenance: the same version/build listed by
        // both a cache/error payload and a successfully
        // fetched status is seedable, so the fetched entry
        // wins the tie instead of pinning the app in
        // seed-pending forever on enumeration order.
        if (!selection.newestOverall) {
            selection.newestOverall = candidate;
        } else {
            NSComparisonResult overallOrder =
                LCUpdaterVersionCompare(
                    candidate.version, candidate.buildVersion,
                    selection.newestOverall.version,
                    selection.newestOverall.buildVersion);
            if (overallOrder == NSOrderedDescending ||
                (overallOrder == NSOrderedSame &&
                 candidate.successfullyFetched &&
                 !selection.newestOverall.successfullyFetched)) {
                selection.newestOverall = candidate;
            }
        }
        if (candidate.downloadable) {
            if (!selection.newestDownloadable) {
                selection.newestDownloadable = candidate;
            } else {
                NSComparisonResult downloadableOrder =
                    LCUpdaterVersionCompare(
                        candidate.version, candidate.buildVersion,
                        selection.newestDownloadable.version,
                        selection.newestDownloadable.buildVersion);
                if (downloadableOrder == NSOrderedDescending ||
                    (downloadableOrder == NSOrderedSame &&
                     candidate.successfullyFetched &&
                     !selection.newestDownloadable
                          .successfullyFetched)) {
                    selection.newestDownloadable = candidate;
                }
            }
        }
    }
    // Seed-pending may seed only when the newest downloadable
    // version itself came from a successful fetch. A newer
    // downloadable version in a cache/error payload blocks
    // seeding (nil), rather than seeding an older fetched
    // floor and alerting for the cached current version.
    selection.newestSeedableDownloadable =
        selection.newestDownloadable.successfullyFetched
            ? selection.newestDownloadable : nil;
    // Present in a fetched payload with nothing downloadable
    // anywhere: the fetched answer is "locked right now", so
    // seed-pending clears with no baseline (see the header).
    // A downloadable version in any payload — cache included
    // — turns this off: that version may be the current one
    // the baseline must seed from once its fetch succeeds.
    selection.presentWithoutDownloadableInFetchedPayload =
        presentInFetchedPayload &&
        selection.newestDownloadable == nil;
    return selection;
}

@implementation LCUpdaterFollowCandidate
@end

/// Identity components are joined with '|' and the ordinary seen
/// set was stored newline-joined, so a crafted version/build/
/// bundle containing '|' or a newline could collide with another
/// update's identity or split into phantom seen marks that
/// suppress other updates (and re-fire its own every wave). When
/// any component carries '%', '|' or a newline, every component
/// is percent-escaped; ordinary components keep the exact
/// historical shape, so stored identities parse unchanged.
static BOOL LCUpdaterIdentityComponentNeedsEscape(NSString *component) {
    return [component rangeOfCharacterFromSet:
        [NSCharacterSet characterSetWithCharactersInString:@"%|\n\r"]]
        .location != NSNotFound;
}

static NSString *LCUpdaterEscapedIdentityComponent(NSString *component) {
    NSString *escaped = [component
        stringByReplacingOccurrencesOfString:@"%" withString:@"%25"];
    escaped = [escaped
        stringByReplacingOccurrencesOfString:@"|" withString:@"%7C"];
    escaped = [escaped
        stringByReplacingOccurrencesOfString:@"\n" withString:@"%0A"];
    escaped = [escaped
        stringByReplacingOccurrencesOfString:@"\r" withString:@"%0D"];
    return escaped;
}

/// Single-pass decode of exactly the escapes above: "%257C" is a
/// literal "%7C", never a '|' — sequential replacement would
/// double-decode it into a separator.
static NSString *LCUpdaterUnescapedIdentityComponent(NSString *component) {
    if (![component containsString:@"%"]) {
        return component;
    }
    NSMutableString *decoded = [NSMutableString string];
    NSUInteger i = 0;
    while (i < component.length) {
        if ([component characterAtIndex:i] == '%' &&
            i + 2 < component.length) {
            NSString *code = [[component substringWithRange:
                NSMakeRange(i + 1, 2)] uppercaseString];
            NSString *replacement = nil;
            if ([code isEqualToString:@"25"]) {
                replacement = @"%";
            } else if ([code isEqualToString:@"7C"]) {
                replacement = @"|";
            } else if ([code isEqualToString:@"0A"]) {
                replacement = @"\n";
            } else if ([code isEqualToString:@"0D"]) {
                replacement = @"\r";
            }
            if (replacement) {
                [decoded appendString:replacement];
                i += 3;
                continue;
            }
        }
        [decoded appendFormat:@"%C", [component characterAtIndex:i]];
        i++;
    }
    return decoded;
}

static NSString *LCUpdaterIdentityFromComponents(
    NSString *prefix, NSArray<NSString *> *components) {
    BOOL escape = NO;
    for (NSString *component in components) {
        if (LCUpdaterIdentityComponentNeedsEscape(component)) {
            escape = YES;
            break;
        }
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *component in components) {
        [parts addObject:escape
            ? LCUpdaterEscapedIdentityComponent(component)
            : component];
    }
    return [NSString stringWithFormat:@"%@:%@", prefix,
        [parts componentsJoinedByString:@"|"]];
}

/// Normalized version/build component for dedupe identity:
/// the shared canonical form, parsed exactly as the version
/// comparator parses it. Identity and ordering therefore
/// agree on every respelling — "2.0:beta" / "2.0-Beta",
/// "2.0-beta.1" / "2.0-beta1" / "2.0-Beta01", build "20a" /
/// "20b" (the comparator ignores a numeric build's suffix),
/// and non-numeric "Beta01" / "beta1" are each one update,
/// never a re-alert.
static NSString *LCUpdaterNormalizedVersionComponent(
    NSString *value, BOOL isBuild) {
    return LCUpdaterVersionCanonicalComponent(value, isBuild);
}

/// The pre-escaping identity spelling (raw version/build, padded
/// or crafted), still recognized as the same update so a stored
/// mark from before escaping dedupes instead of re-notifying.
static NSString *LCUpdaterLegacyFollowIdentity(
    NSString *prefix, NSString *bundleIdentifier,
    NSString *version, NSString *buildVersion) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (!key) {
        return nil;
    }
    return [NSString stringWithFormat:@"%@:%@|%@|%@",
        prefix, key, version ?: @"", buildVersion ?: @""];
}

static NSString *LCUpdaterFollowIdentity(NSString *prefix,
                                         NSString *bundleIdentifier,
                                         NSString *version,
                                         NSString *buildVersion) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (!key) {
        return nil;
    }
    return LCUpdaterIdentityFromComponents(prefix, @[
        key,
        LCUpdaterNormalizedVersionComponent(version, NO),
        LCUpdaterNormalizedVersionComponent(buildVersion, YES),
    ]);
}

NSString *LCUpdaterFollowNotificationIdentifier(
    NSString *bundleIdentifier, NSString *version,
    NSString *buildVersion) {
    return LCUpdaterFollowIdentity(@"follow", bundleIdentifier,
                                   version, buildVersion);
}

NSString *LCUpdaterOrdinaryAppIdentifier(
    NSString *bundleIdentifier, NSString *version,
    NSString *buildVersion) {
    return LCUpdaterFollowIdentity(@"app", bundleIdentifier,
                                   version, buildVersion);
}

NSString *LCUpdaterPluginUpdateIdentifier(NSString *version) {
    return LCUpdaterIdentityFromComponents(@"plugin", @[
        LCUpdaterNormalizedVersionComponent(version, NO),
    ]);
}

/// Legacy (unescaped) spelling of a canonical identity, derived
/// by decoding its components — the form a stored set from
/// before escaping would hold for the same update. Returns the
/// identifier itself when it carries no escapes or does not
/// parse into a known component count.
static NSString *LCUpdaterLegacySpellingOfIdentifier(
    NSString *identifier) {
    NSRange colon = [identifier rangeOfString:@":"];
    if (colon.location == NSNotFound) {
        return identifier;
    }
    NSString *prefix = [identifier substringToIndex:colon.location];
    NSArray<NSString *> *components = [[identifier
        substringFromIndex:colon.location + 1]
        componentsSeparatedByString:@"|"];
    BOOL known = ([prefix isEqualToString:@"plugin"] &&
                  components.count == 1) ||
        (([prefix isEqualToString:@"app"] ||
          [prefix isEqualToString:@"follow"] ||
          [prefix isEqualToString:@"tweak"]) &&
         components.count == 3);
    if (!known) {
        return identifier;
    }
    NSMutableArray<NSString *> *decoded = [NSMutableArray array];
    for (NSString *component in components) {
        [decoded addObject:
            LCUpdaterUnescapedIdentityComponent(component)];
    }
    return [NSString stringWithFormat:@"%@:%@", prefix,
        [decoded componentsJoinedByString:@"|"]];
}

NSString *LCUpdaterCanonicalizedNotificationIdentifier(
    NSString *identifier) {
    if (![identifier isKindOfClass:[NSString class]] ||
        !identifier.length) {
        return identifier ?: @"";
    }
    NSRange colon = [identifier rangeOfString:@":"];
    if (colon.location == NSNotFound) {
        return identifier;
    }
    NSString *prefix = [identifier substringToIndex:colon.location];
    NSArray<NSString *> *raw = [[identifier
        substringFromIndex:colon.location + 1]
        componentsSeparatedByString:@"|"];
    NSMutableArray<NSString *> *components = [NSMutableArray array];
    for (NSString *component in raw) {
        [components addObject:
            LCUpdaterUnescapedIdentityComponent(component)];
    }
    if ([prefix isEqualToString:@"plugin"] && components.count == 1) {
        return LCUpdaterPluginUpdateIdentifier(components[0]);
    }
    if (components.count != 3) {
        // Ambiguous legacy spelling (crafted '|' inside a
        // component): cannot split reliably, keep as stored.
        return identifier;
    }
    if ([prefix isEqualToString:@"app"] ||
        [prefix isEqualToString:@"follow"]) {
        NSString *canonical = LCUpdaterFollowIdentity(
            prefix, components[0], components[1], components[2]);
        return canonical ?: identifier;
    }
    if ([prefix isEqualToString:@"tweak"]) {
        return LCUpdaterIdentityFromComponents(@"tweak", @[
            components[0],
            LCUpdaterNormalizedVersionComponent(components[1], NO),
            (LCUpdaterFollowTrimmedName(components[2]) ?: @"")
                .lowercaseString,
        ]);
    }
    return identifier;
}

/// Canonical interpretation of an ambiguous legacy mark: more
/// components than the identity shape allows means a crafted
/// '|' sat inside a component before escaping existed. The
/// version is the component a source controls, so the middle
/// components rejoin as the version (bundle/path first, build/
/// name last) and rebuild canonically — "app:b|1|2|" is version
/// "1|2" of b. Without this the ordinary/prune index could
/// never match such a mark: the canonical query's legacy
/// spelling is derived after version normalization
/// ("app:b|1.0-|2|"), which no longer equals the raw stored
/// spelling, so the mark re-notified and prune dropped it.
/// Priority candidates never hit this (they also exact-check
/// the candidate's raw legacy identity). Returns nil when the
/// identifier is not an ambiguous legacy app/follow/tweak/
/// plugin mark.
static NSString *LCUpdaterLegacyAmbiguousCanonical(
    NSString *identifier) {
    NSRange colon = [identifier rangeOfString:@":"];
    if (colon.location == NSNotFound) {
        return nil;
    }
    NSString *prefix = [identifier substringToIndex:colon.location];
    NSArray<NSString *> *raw = [[identifier
        substringFromIndex:colon.location + 1]
        componentsSeparatedByString:@"|"];
    if ([prefix isEqualToString:@"plugin"]) {
        if (raw.count <= 1) {
            return nil;
        }
        return LCUpdaterPluginUpdateIdentifier(
            [raw componentsJoinedByString:@"|"]);
    }
    BOOL known = [prefix isEqualToString:@"app"] ||
        [prefix isEqualToString:@"follow"] ||
        [prefix isEqualToString:@"tweak"];
    if (!known || raw.count <= 3) {
        return nil;
    }
    NSString *version = [[raw subarrayWithRange:
        NSMakeRange(1, raw.count - 2)]
        componentsJoinedByString:@"|"];
    if ([prefix isEqualToString:@"tweak"]) {
        return LCUpdaterIdentityFromComponents(@"tweak", @[
            LCUpdaterUnescapedIdentityComponent(raw[0]),
            LCUpdaterNormalizedVersionComponent(version, NO),
            (LCUpdaterFollowTrimmedName(raw.lastObject) ?: @"")
                .lowercaseString,
        ]);
    }
    return LCUpdaterFollowIdentity(prefix, raw[0], version,
                                   raw.lastObject);
}

static NSSet<NSString *> *LCUpdaterFollowIdentifierSet(
    NSArray<NSString *> *identifiers) {
    NSMutableSet<NSString *> *set = [NSMutableSet set];
    for (id identifier in identifiers ?: @[]) {
        if ([identifier isKindOfClass:[NSString class]] &&
            [(NSString *)identifier length]) {
            [set addObject:identifier];
        }
    }
    return set;
}

/// Canonical spellings of a stored identifier list, for writing
/// a seen set back: legacy respellings ("v2.0", "2.0.0", padded)
/// are rewritten once instead of accumulating beside the
/// current spelling.
static NSMutableSet<NSString *> *LCUpdaterCanonicalIdentifierSet(
    NSArray<NSString *> *identifiers) {
    NSMutableSet<NSString *> *set = [NSMutableSet set];
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(identifiers)) {
        NSString *canonical =
            LCUpdaterCanonicalizedNotificationIdentifier(identifier);
        if (canonical.length) {
            [set addObject:canonical];
        }
    }
    return set;
}

/// Split an identifier into prefix + decoded components. NO for
/// an unknown prefix or an ambiguous component count (a legacy
/// crafted '|' inside a component), where only the legacy
/// spelling comparison below can match.
static BOOL LCUpdaterParseNotificationIdentifier(
    NSString *identifier, NSString **outPrefix,
    NSArray<NSString *> **outComponents) {
    NSRange colon = [identifier rangeOfString:@":"];
    if (colon.location == NSNotFound) {
        return NO;
    }
    NSString *prefix = [identifier substringToIndex:colon.location];
    NSArray<NSString *> *raw = [[identifier
        substringFromIndex:colon.location + 1]
        componentsSeparatedByString:@"|"];
    BOOL known = ([prefix isEqualToString:@"plugin"] &&
                  raw.count == 1) ||
        (([prefix isEqualToString:@"app"] ||
          [prefix isEqualToString:@"follow"] ||
          [prefix isEqualToString:@"tweak"]) && raw.count == 3);
    if (!known) {
        return NO;
    }
    NSMutableArray<NSString *> *components = [NSMutableArray array];
    for (NSString *component in raw) {
        [components addObject:
            LCUpdaterUnescapedIdentityComponent(component)];
    }
    if (outPrefix) {
        *outPrefix = prefix;
    }
    if (outComponents) {
        *outComponents = components;
    }
    return YES;
}

/// YES when two identifiers name the same update: same prefix
/// and bundle/path, normalized version equal, and build equal
/// or unknown on either side (build unknown -> known is the
/// same update learning its build, not a new one; two known
/// different builds are different updates). Legacy spellings
/// (unescaped, padded, "v2.0" / "2.0.0" respellings) match the
/// current identity, so a stored mark from before
/// normalization dedupes instead of re-notifying.
static BOOL LCUpdaterNotificationIdentifiersEquivalent(
    NSString *a, NSString *b) {
    if ([a isEqualToString:b]) {
        return YES;
    }
    NSString *prefixA = nil, *prefixB = nil;
    NSArray<NSString *> *componentsA = nil, *componentsB = nil;
    if (!LCUpdaterParseNotificationIdentifier(a, &prefixA,
                                              &componentsA) ||
        !LCUpdaterParseNotificationIdentifier(b, &prefixB,
                                              &componentsB)) {
        return [a isEqualToString:
                    LCUpdaterLegacySpellingOfIdentifier(b)] ||
            [b isEqualToString:
                    LCUpdaterLegacySpellingOfIdentifier(a)];
    }
    if (![prefixA isEqualToString:prefixB]) {
        return NO;
    }
    if ([prefixA isEqualToString:@"plugin"]) {
        return [LCUpdaterNormalizedVersionComponent(
                    componentsA[0], NO)
            isEqualToString:LCUpdaterNormalizedVersionComponent(
                                componentsB[0], NO)];
    }
    if ([prefixA isEqualToString:@"tweak"]) {
        return [componentsA[0] isEqualToString:componentsB[0]] &&
            [LCUpdaterNormalizedVersionComponent(componentsA[1], NO)
                isEqualToString:
                    LCUpdaterNormalizedVersionComponent(
                        componentsB[1], NO)] &&
            [(LCUpdaterFollowTrimmedName(componentsA[2]) ?: @"")
                    .lowercaseString
                isEqualToString:
                    (LCUpdaterFollowTrimmedName(componentsB[2]) ?: @"")
                        .lowercaseString];
    }
    NSString *buildA =
        LCUpdaterNormalizedVersionComponent(componentsA[2], YES);
    NSString *buildB =
        LCUpdaterNormalizedVersionComponent(componentsB[2], YES);
    return [LCUpdaterFollowBundleKey(componentsA[0])
               isEqualToString:
                   LCUpdaterFollowBundleKey(componentsB[0]) ?: @""] &&
        [LCUpdaterNormalizedVersionComponent(componentsA[1], NO)
            isEqualToString:LCUpdaterNormalizedVersionComponent(
                                componentsB[1], NO)] &&
        (!buildA.length || !buildB.length ||
         [buildA isEqualToString:buildB]);
}

/// Bucketed identifier index: equivalence only ever holds
/// within one (prefix, bundle/path) bucket, so queries
/// scan that bucket instead of the whole stored set.
/// The linear scan per candidate (with the set rebuilt
/// per candidate in the visible/pending builders) was
/// O(candidates^2) on a large source.
static NSString *LCUpdaterIdentifierBucketKey(
    NSString *identifier) {
    NSString *prefix = nil;
    NSArray<NSString *> *components = nil;
    if (!LCUpdaterParseNotificationIdentifier(identifier,
                                              &prefix,
                                              &components)) {
        return nil;
    }
    if ([prefix isEqualToString:@"plugin"]) {
        return @"plugin";
    }
    if ([prefix isEqualToString:@"tweak"]) {
        return [@"tweak|" stringByAppendingString:
            components[0] ?: @""];
    }
    return [NSString stringWithFormat:@"%@|%@",
        prefix,
        LCUpdaterFollowBundleKey(components[0]) ?:
            (components[0] ?: @"")];
}

static NSMutableDictionary *LCUpdaterIdentifierIndexMake(
    NSSet<NSString *> *stored) {
    NSMutableDictionary *index = [@{
        @"exact": [NSMutableSet set],
        @"legacy": [NSMutableSet set],
        @"buckets": [NSMutableDictionary dictionary],
    } mutableCopy];
    for (NSString *identifier in stored ?: @[]) {
        if (![identifier isKindOfClass:[NSString class]] ||
            !identifier.length) {
            continue;
        }
        [index[@"exact"] addObject:identifier];
        NSString *bucket =
            LCUpdaterIdentifierBucketKey(identifier);
        if (!bucket) {
            NSString *legacy =
                LCUpdaterLegacySpellingOfIdentifier(identifier);
            if (legacy.length) {
                [index[@"legacy"] addObject:legacy];
            }
            NSString *ambiguous =
                LCUpdaterLegacyAmbiguousCanonical(identifier);
            if (ambiguous.length) {
                [index[@"legacy"] addObject:ambiguous];
            }
            continue;
        }
        NSMutableArray *entries = index[@"buckets"][bucket];
        if (!entries) {
            entries = [NSMutableArray array];
            index[@"buckets"][bucket] = entries;
        }
        [entries addObject:identifier];
    }
    return index;
}

static void LCUpdaterIdentifierIndexAdd(
    NSMutableDictionary *index, NSString *identifier) {
    if (!identifier.length ||
        [index[@"exact"] containsObject:identifier]) {
        return;
    }
    [index[@"exact"] addObject:identifier];
    NSString *bucket = LCUpdaterIdentifierBucketKey(identifier);
    if (!bucket) {
        NSString *legacy =
            LCUpdaterLegacySpellingOfIdentifier(identifier);
        if (legacy.length) {
            [index[@"legacy"] addObject:legacy];
        }
        NSString *ambiguous =
            LCUpdaterLegacyAmbiguousCanonical(identifier);
        if (ambiguous.length) {
            [index[@"legacy"] addObject:ambiguous];
        }
        return;
    }
    NSMutableArray *entries = index[@"buckets"][bucket];
    if (!entries) {
        entries = [NSMutableArray array];
        index[@"buckets"][bucket] = entries;
    }
    [entries addObject:identifier];
}

/// YES when the index already marks this update, in
/// canonical, legacy or respelled form, with an unknown
/// build either side counting as the same update.
static BOOL LCUpdaterIdentifierIndexContainsUpdate(
    NSDictionary *index, NSString *identifier) {
    if (!identifier.length) {
        return NO;
    }
    if ([index[@"exact"] containsObject:identifier] ||
        [index[@"exact"] containsObject:
            LCUpdaterLegacySpellingOfIdentifier(identifier)] ||
        [index[@"legacy"] containsObject:identifier]) {
        return YES;
    }
    NSString *bucket = LCUpdaterIdentifierBucketKey(identifier);
    if (!bucket) {
        return NO;
    }
    for (NSString *mark in index[@"buckets"][bucket] ?: @[]) {
        if (LCUpdaterNotificationIdentifiersEquivalent(mark,
                                                       identifier)) {
            return YES;
        }
    }
    return NO;
}

/// Every bundle key naming a candidate's app: its own plus
/// binding aliases, canonicalized and deduped.
static NSArray<NSString *> *LCUpdaterCandidateBundleKeys(
    LCUpdaterFollowCandidate *candidate) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSString *key = LCUpdaterFollowBundleKey(
        candidate.bundleIdentifier);
    if (key) {
        [seen addObject:key];
        [keys addObject:key];
    }
    for (id alias in candidate.aliasBundleIdentifiers ?: @[]) {
        NSString *aliasKey = LCUpdaterFollowBundleKey(alias);
        if (aliasKey && ![seen containsObject:aliasKey]) {
            [seen addObject:aliasKey];
            [keys addObject:aliasKey];
        }
    }
    return keys;
}

static BOOL LCUpdaterCandidateIsFollowed(
    LCUpdaterFollowCandidate *candidate,
    NSDictionary<NSString *, NSDictionary *> *followedApps) {
    for (NSString *key in LCUpdaterCandidateBundleKeys(candidate)) {
        if (LCUpdaterFollowedAppsContain(followedApps, key)) {
            return YES;
        }
    }
    return NO;
}

NSArray<LCUpdaterFollowCandidate *> *LCUpdaterPriorityFollowCandidates(
    NSArray<LCUpdaterFollowCandidate *> *candidates,
    NSDictionary<NSString *, NSDictionary *> *followedApps,
    NSDictionary<NSString *, NSDictionary *> *baselines,
    NSArray<NSString *> *notifiedIdentifiers) {
    NSDictionary *notified = LCUpdaterIdentifierIndexMake(
        [NSSet setWithArray:notifiedIdentifiers ?: @[]]);
    NSMutableArray<LCUpdaterFollowCandidate *> *priority =
        [NSMutableArray array];
    NSMutableSet<NSString *> *claimed = [NSMutableSet set];
    for (LCUpdaterFollowCandidate *candidate in candidates ?: @[]) {
        if (![candidate isKindOfClass:[LCUpdaterFollowCandidate class]] ||
            candidate.selfPlugin ||
            candidate.sourceDownloadUnavailable ||
            (!candidate.installed &&
             candidate.baselineSeedPending)) {
            // Unavailable source-only versions are skipped before
            // claiming/dedupe: nothing is burned, so the same
            // version alerts once it becomes downloadable.
            // Seed-pending source-only candidates are skipped
            // the same way: their baseline has not seeded from
            // a successful fetch yet, so the version current at
            // restore/follow time must not alert (and no dedupe
            // is burned for when it does seed). An installed
            // update still alerts — it is news regardless of
            // the source-only floor.
            continue;
        }
        NSString *key = LCUpdaterFollowBundleKey(
            candidate.bundleIdentifier);
        NSArray<NSString *> *bundleKeys =
            LCUpdaterCandidateBundleKeys(candidate);
        BOOL alreadyClaimed = NO;
        for (NSString *bundleKey in bundleKeys) {
            if ([claimed containsObject:bundleKey]) {
                alreadyClaimed = YES;
                break;
            }
        }
        if (!key || alreadyClaimed ||
            !LCUpdaterCandidateIsFollowed(candidate, followedApps)) {
            continue;
        }
        // One candidate per followed app per wave, claimed under
        // every identity (own + binding aliases) even when
        // deduped/baselined so a second identity of the same
        // app cannot slip a duplicate past the checks below.
        [claimed addObjectsFromArray:bundleKeys];
        NSString *identifier = LCUpdaterFollowNotificationIdentifier(
            candidate.bundleIdentifier, candidate.version,
            candidate.buildVersion);
        // Dedupe by equivalence, not exact string: a stored mark
        // spelled "v2.0" / "2.0.0", with the build unknown when
        // first announced, or recorded under a binding alias of
        // this app, is this same update.
        BOOL alreadyNotified = !identifier;
        for (NSString *bundleKey in bundleKeys) {
            NSString *aliasIdentifier =
                LCUpdaterFollowNotificationIdentifier(
                    bundleKey, candidate.version,
                    candidate.buildVersion);
            NSString *legacyIdentifier =
                LCUpdaterLegacyFollowIdentity(
                    @"follow", bundleKey, candidate.version,
                    candidate.buildVersion);
            if ((aliasIdentifier &&
                 LCUpdaterIdentifierIndexContainsUpdate(
                     notified, aliasIdentifier)) ||
                (legacyIdentifier &&
                 [notified[@"exact"]
                     containsObject:legacyIdentifier])) {
                alreadyNotified = YES;
                break;
            }
        }
        if (alreadyNotified) {
            continue;
        }
        if (!candidate.installed) {
            // Source-only follow: the version current at follow
            // time is the baseline, not news. Only a strictly
            // newer version/build alerts — exact-inequality also
            // fired on respellings ("v2.0" vs "2.0", a padded
            // build) and on downgrades past the baseline. (An
            // installed update is news even when it equals the
            // baseline: the user now has the app.)
            // Newest baseline across every equivalent
            // identity: dual follows may carry divergent
            // floors (recorded before reconciliation), and the
            // lower one must not re-alert what the higher
            // already covers.
            NSMutableArray<NSDictionary *> *baselineEntries =
                [NSMutableArray array];
            for (NSString *bundleKey in bundleKeys) {
                if (baselines[bundleKey]) {
                    [baselineEntries addObject:baselines[bundleKey]];
                }
            }
            NSDictionary *baseline =
                LCUpdaterNewestBaselineEntry(baselineEntries);
            NSString *baselineVersion =
                LCUpdaterFollowTrimmedName(baseline[@"version"]);
            if (baselineVersion.length &&
                LCUpdaterVersionCompare(
                    LCUpdaterFollowTrimmedName(candidate.version),
                    LCUpdaterFollowTrimmedName(candidate.buildVersion),
                    baselineVersion,
                    LCUpdaterFollowTrimmedName(baseline[@"build"]))
                    != NSOrderedDescending) {
                continue;
            }
        }
        // Ignored + followed still alerts: follow is the explicit
        // per-app opt-in and wins over ignore for notifications.
        [priority addObject:candidate];
    }
    return [priority copy];
}

NSArray<NSString *> *LCUpdaterOrdinaryVisibleAppIdentifiers(
    NSArray<LCUpdaterFollowCandidate *> *candidates,
    NSDictionary<NSString *, NSDictionary *> *followedApps) {
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    NSMutableDictionary *index =
        LCUpdaterIdentifierIndexMake(nil);
    for (LCUpdaterFollowCandidate *candidate in candidates ?: @[]) {
        if (![candidate isKindOfClass:[LCUpdaterFollowCandidate class]] ||
            !candidate.installed || candidate.ignored ||
            candidate.selfPlugin ||
            LCUpdaterCandidateIsFollowed(candidate, followedApps)) {
            continue;
        }
        NSString *identifier = LCUpdaterOrdinaryAppIdentifier(
            candidate.bundleIdentifier, candidate.version,
            candidate.buildVersion);
        if (identifier &&
            !LCUpdaterIdentifierIndexContainsUpdate(index,
                                                    identifier)) {
            LCUpdaterIdentifierIndexAdd(index, identifier);
            [identifiers addObject:identifier];
        }
    }
    return [identifiers copy];
}

NSArray<NSString *> *LCUpdaterPendingAppIdentifiers(
    NSArray<LCUpdaterFollowCandidate *> *candidates) {
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    NSMutableDictionary *index =
        LCUpdaterIdentifierIndexMake(nil);
    for (LCUpdaterFollowCandidate *candidate in candidates ?: @[]) {
        // Source-only candidates are pending too, unavailable
        // (locked) ones included: their priority post marks the
        // ordinary seen set, and pruning must keep that mark
        // while the source version is current or merely locked
        // (else installing + unfollowing, or unlocking after an
        // unfollow, renotifies the same version ordinarily).
        // They are never ordinary-visible.
        if (![candidate isKindOfClass:[LCUpdaterFollowCandidate class]] ||
            candidate.selfPlugin) {
            continue;
        }
        // Pending under every identity (own + binding aliases),
        // so a seen mark recorded under either survives pruning.
        for (NSString *bundleKey in
             LCUpdaterCandidateBundleKeys(candidate)) {
            NSString *identifier = LCUpdaterOrdinaryAppIdentifier(
                bundleKey, candidate.version,
                candidate.buildVersion);
            if (identifier &&
                !LCUpdaterIdentifierIndexContainsUpdate(
                    index, identifier)) {
                LCUpdaterIdentifierIndexAdd(index, identifier);
                [identifiers addObject:identifier];
            }
        }
    }
    return [identifiers copy];
}

NSArray<NSString *> *
LCUpdaterOrdinaryNewIdentifiersWithFollowNotified(
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers,
    NSArray<NSString *> *followNotifiedIdentifiers) {
    NSMutableSet<NSString *> *seen =
        [LCUpdaterFollowIdentifierSet(seenIdentifiers) mutableCopy];
    // A priority-announced version is never new ordinarily:
    // its follow-store mark counts as seen even when the
    // ordinary mark was pruned while the version had
    // disappeared/locked and the app was unfollowed meanwhile.
    // The follow store is never pruned, so this cannot go
    // stale the way the ordinary mark did.
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(followNotifiedIdentifiers)) {
        if ([identifier hasPrefix:@"follow:"]) {
            [seen addObject:[@"app:" stringByAppendingString:
                [identifier substringFromIndex:
                    @"follow:".length]]];
        }
    }
    NSMutableArray<NSString *> *fresh = [NSMutableArray array];
    NSDictionary *seenIndex =
        LCUpdaterIdentifierIndexMake(seen);
    NSMutableDictionary *freshIndex =
        LCUpdaterIdentifierIndexMake(nil);
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(visibleIdentifiers)) {
        if (!LCUpdaterIdentifierIndexContainsUpdate(seenIndex,
                                                    identifier) &&
            !LCUpdaterIdentifierIndexContainsUpdate(freshIndex,
                                                    identifier)) {
            NSString *canonical =
                LCUpdaterCanonicalizedNotificationIdentifier(
                    identifier);
            LCUpdaterIdentifierIndexAdd(freshIndex, canonical);
            [fresh addObject:canonical];
        }
    }
    return [fresh sortedArrayUsingSelector:@selector(compare:)];
}

BOOL LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
    BOOL enabled,
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers,
    NSArray<NSString *> *followNotifiedIdentifiers) {
    return enabled &&
        LCUpdaterOrdinaryNewIdentifiersWithFollowNotified(
            visibleIdentifiers, seenIdentifiers,
            followNotifiedIdentifiers).count > 0;
}

BOOL LCUpdaterShouldNotifyOrdinarySet(
    BOOL enabled,
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers) {
    return LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
        enabled, visibleIdentifiers, seenIdentifiers, nil);
}

/// Previously seen marks that are still pending, kept in
/// canonical (pending) spelling even when the stored mark used
/// the legacy spelling.
static NSMutableSet<NSString *> *LCUpdaterRetainedSeenIdentifiers(
    NSArray<NSString *> *previousSeenIdentifiers,
    NSArray<NSString *> *pendingIdentifiers) {
    NSDictionary *previous = LCUpdaterIdentifierIndexMake(
        LCUpdaterFollowIdentifierSet(previousSeenIdentifiers));
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *identifier in
         LCUpdaterFollowIdentifierSet(pendingIdentifiers)) {
        if (LCUpdaterIdentifierIndexContainsUpdate(previous,
                                                   identifier)) {
            [seen addObject:
                LCUpdaterCanonicalizedNotificationIdentifier(
                    identifier)];
        }
    }
    return seen;
}

NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiersAfterNotify(
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *previousSeenIdentifiers,
    NSArray<NSString *> *pendingIdentifiers) {
    NSMutableSet<NSString *> *seen = LCUpdaterRetainedSeenIdentifiers(
        previousSeenIdentifiers, pendingIdentifiers);
    [seen unionSet:
        LCUpdaterCanonicalIdentifierSet(visibleIdentifiers)];
    return [seen.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

NSArray<NSString *> *
LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *previousSeenIdentifiers,
    NSArray<NSString *> *pendingIdentifiers,
    BOOL markVisibleSeen) {
    NSMutableSet<NSString *> *seen = LCUpdaterRetainedSeenIdentifiers(
        previousSeenIdentifiers, pendingIdentifiers);
    if (markVisibleSeen) {
        [seen unionSet:
            LCUpdaterCanonicalIdentifierSet(visibleIdentifiers)];
    }
    return [seen.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiersAfterPriorityNotify(
    NSArray<NSString *> *previousSeenIdentifiers,
    NSArray<NSString *> *priorityOrdinaryIdentifiers) {
    NSMutableSet<NSString *> *seen =
        LCUpdaterCanonicalIdentifierSet(previousSeenIdentifiers);
    [seen unionSet:
        LCUpdaterCanonicalIdentifierSet(
            priorityOrdinaryIdentifiers)];
    return [seen.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

NSArray<NSString *> *LCUpdaterIdentifiersCappedToLimit(
    NSArray<NSString *> *identifiers, NSUInteger limit) {
    if (!identifiers.count || limit == 0) {
        return @[];
    }
    if (identifiers.count <= limit) {
        return identifiers;
    }
    return [identifiers subarrayWithRange:
        NSMakeRange(identifiers.count - limit, limit)];
}
