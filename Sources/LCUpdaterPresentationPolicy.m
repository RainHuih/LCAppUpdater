// LCAppUpdater — pure presentation identity, text bounds, and toolbar fit.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterPresentationPolicy.h"

@implementation LCUpdaterSourceIdentityInput
+ (instancetype)inputWithStableKey:(NSString *)stableKey
                         humanName:(NSString *)humanName
                         sourceURL:(NSURL *)sourceURL
                          isGitHub:(BOOL)isGitHub
                    gitHubFullName:(NSString *)gitHubFullName {
    LCUpdaterSourceIdentityInput *input = [[LCUpdaterSourceIdentityInput alloc] init];
    input.stableKey = stableKey ?: @"";
    input.humanName = humanName ?: @"";
    input.sourceURL = sourceURL;
    input.isGitHub = isGitHub;
    input.gitHubFullName = gitHubFullName;
    return input;
}
@end

@implementation LCUpdaterSourceDisplayIdentity
@end

static NSString *LCUpdaterPresentationCollapseWhitespace(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        return @"";
    }
    NSArray<NSString *> *parts =
        [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length) {
            [words addObject:part];
        }
    }
    return [words componentsJoinedByString:@" "];
}

static NSString *LCUpdaterPresentationFold(NSString *text) {
    NSString *collapsed = LCUpdaterPresentationCollapseWhitespace(text);
    NSString *folded = [collapsed stringByFoldingWithOptions:
        NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch
                                                       locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    return folded.lowercaseString ?: @"";
}

static NSArray<NSString *> *LCUpdaterPresentationGraphemes(NSString *text) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length)
                            options:NSStringEnumerationByComposedCharacterSequences
                         usingBlock:^(NSString *substring, NSRange range, NSRange enclosingRange, BOOL *stop) {
        (void)range;
        (void)enclosingRange;
        (void)stop;
        if (substring.length) {
            [out addObject:substring];
        }
    }];
    return out;
}

static NSString *LCUpdaterPresentationPrefix(NSString *text, NSUInteger count) {
    if (count == 0 || text.length == 0) {
        return @"";
    }
    __block NSUInteger remaining = count;
    NSMutableString *out = [NSMutableString string];
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length)
                            options:NSStringEnumerationByComposedCharacterSequences
                         usingBlock:^(NSString *substring, NSRange range, NSRange enclosingRange, BOOL *stop) {
        (void)range;
        (void)enclosingRange;
        if (remaining == 0) {
            *stop = YES;
            return;
        }
        [out appendString:substring];
        remaining--;
        if (remaining == 0) {
            *stop = YES;
        }
    }];
    return out;
}

static NSString *LCUpdaterPresentationGitHubFullName(LCUpdaterSourceIdentityInput *input) {
    NSString *full = LCUpdaterPresentationCollapseWhitespace(input.gitHubFullName ?: @"");
    full = [full stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    if (full.length) {
        return full;
    }
    NSString *path = input.sourceURL.path ?: @"";
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    NSMutableArray<NSString *> *nonempty = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length) {
            [nonempty addObject:part];
        }
    }
    if (nonempty.count >= 2) {
        return [NSString stringWithFormat:@"%@/%@", nonempty[nonempty.count - 2], nonempty.lastObject];
    }
    return full;
}

static NSString *LCUpdaterPresentationJSONOrigin(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return @"unknown source";
    }
    NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSString *host = components.host.lowercaseString ?: url.host.lowercaseString;
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    NSString *path = components.path ?: url.path ?: @"";
    path = [path stringByReplacingOccurrencesOfString:@"//" withString:@"/"];
    while (path.length > 1 && [path hasSuffix:@"/"]) {
        path = [path substringToIndex:path.length - 1];
    }
    if (host.length == 0) {
        return path.length ? path : @"unknown source";
    }
    return [host stringByAppendingString:path ?: @""];
}

static NSArray<NSString *> *LCUpdaterPresentationNonemptyPathComponents(NSString *path) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in [path componentsSeparatedByString:@"/"]) {
        if (part.length) {
            [parts addObject:part];
        }
    }
    return parts;
}

static NSString *LCUpdaterPresentationJSONDistinguishingPath(NSString *path,
                                                             NSArray<NSString *> *peerPaths) {
    NSArray<NSString *> *mine = LCUpdaterPresentationNonemptyPathComponents(path);
    NSMutableSet<NSString *> *otherComponents = [NSMutableSet set];
    for (NSString *peer in peerPaths) {
        for (NSString *component in LCUpdaterPresentationNonemptyPathComponents(peer)) {
            [otherComponents addObject:component];
        }
    }
    for (NSString *component in mine) {
        if (![otherComponents containsObject:component]) {
            return component;
        }
    }
    NSString *best = nil;
    for (NSString *peer in peerPaths) {
        NSArray<NSString *> *theirs = LCUpdaterPresentationNonemptyPathComponents(peer);
        NSUInteger prefix = 0;
        while (prefix < mine.count && prefix < theirs.count &&
               [mine[prefix] isEqualToString:theirs[prefix]]) {
            prefix++;
        }
        NSUInteger suffix = 0;
        while (suffix + prefix < mine.count && suffix + prefix < theirs.count &&
               [mine[mine.count - 1 - suffix] isEqualToString:theirs[theirs.count - 1 - suffix]]) {
            suffix++;
        }
        NSRange differing = NSMakeRange(prefix, mine.count - prefix - suffix);
        if (differing.length) {
            NSString *candidate = [[mine subarrayWithRange:differing] componentsJoinedByString:@"/"];
            if (!best || candidate.length < best.length) {
                best = candidate;
            }
        }
    }
    return best ?: (mine.lastObject ?: @"source");
}

static NSString *LCUpdaterPresentationBaseMarker(LCUpdaterSourceIdentityInput *input,
                                                 NSArray<LCUpdaterSourceIdentityInput *> *group) {
    if (input.isGitHub) {
        NSString *full = LCUpdaterPresentationGitHubFullName(input);
        NSArray<NSString *> *parts = LCUpdaterPresentationNonemptyPathComponents(full);
        NSString *repo = parts.count >= 2 ? parts[1] : (parts.lastObject ?: @"GitHub");
        NSString *owner = parts.count >= 2 ? parts[0] : @"";
        NSUInteger repoCount = 0;
        for (LCUpdaterSourceIdentityInput *other in group) {
            NSString *otherFull = LCUpdaterPresentationGitHubFullName(other);
            NSArray<NSString *> *otherParts = LCUpdaterPresentationNonemptyPathComponents(otherFull);
            NSString *otherRepo = otherParts.count >= 2 ? otherParts[1] : (otherParts.lastObject ?: @"GitHub");
            if ([otherRepo isEqualToString:repo]) {
                repoCount++;
            }
        }
        if (repoCount > 1 && owner.length) {
            return [NSString stringWithFormat:@"%@ · %@", repo, owner];
        }
        return repo;
    }
    NSString *origin = LCUpdaterPresentationJSONOrigin(input.sourceURL);
    NSString *host = input.sourceURL.host.lowercaseString ?: origin;
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    NSString *path = input.sourceURL.path ?: @"";
    NSMutableArray<NSString *> *sameHostPaths = [NSMutableArray array];
    NSMutableSet<NSString *> *hosts = [NSMutableSet set];
    for (LCUpdaterSourceIdentityInput *other in group) {
        if (other.isGitHub) {
            continue;
        }
        NSString *otherHost = other.sourceURL.host.lowercaseString ?: LCUpdaterPresentationJSONOrigin(other.sourceURL);
        while ([otherHost hasSuffix:@"."]) {
            otherHost = [otherHost substringToIndex:otherHost.length - 1];
        }
        [hosts addObject:otherHost];
        if ([otherHost isEqualToString:host]) {
            [sameHostPaths addObject:other.sourceURL.path ?: @""];
        }
    }
    if (sameHostPaths.count > 1) {
        NSString *distinguishing = LCUpdaterPresentationJSONDistinguishingPath(path, sameHostPaths);
        return distinguishing.length
            ? [NSString stringWithFormat:@"%@ · %@", distinguishing, host]
            : host;
    }
    return host.length ? host : origin;
}

static NSString *LCUpdaterPresentationCanonicalKey(LCUpdaterSourceIdentityInput *input) {
    if (input.isGitHub) {
        NSString *full = LCUpdaterPresentationGitHubFullName(input);
        return full.length ? [@"gh:" stringByAppendingString:full.lowercaseString]
                           : (input.stableKey ?: @"");
    }
    if ([input.sourceURL isKindOfClass:[NSURL class]]) {
        NSURLComponents *components =
            [NSURLComponents componentsWithURL:input.sourceURL resolvingAgainstBaseURL:NO];
        if (components) {
            components.user = nil;
            components.password = nil;
            components.query = nil;
            components.fragment = nil;
            NSString *scheme = components.scheme.lowercaseString;
            NSString *host = components.host.lowercaseString;
            if (scheme.length) {
                components.scheme = scheme;
            }
            if (host.length) {
                components.host = host;
            }
            if (([scheme isEqualToString:@"http"] && components.port.integerValue == 80) ||
                ([scheme isEqualToString:@"https"] && components.port.integerValue == 443)) {
                components.port = nil;
            }
            if (components.string.length) {
                return components.string;
            }
        }
    }
    return input.stableKey ?: @"";
}

static NSArray<LCUpdaterSourceDisplayIdentity *> *
LCUpdaterResolveSourceDisplayIdentitiesInternal(
    NSArray<LCUpdaterSourceIdentityInput *> *inputs,
    NSArray<NSDictionary<NSString *, NSString *> *> *measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> *gridMarkerBudgets,
    NSString *fallbackName,
    NSString *ordinalPrefix) {
    NSArray<LCUpdaterSourceIdentityInput *> *safeInputs = inputs ?: @[];
    NSArray<NSDictionary<NSString *, NSString *> *> *surfaces =
        measuredHeadsBySurface ?: @[];
    NSDictionary<NSString *, NSNumber *> *gridBudgets = gridMarkerBudgets ?: @{};
    NSString *fallback = fallbackName.length ? fallbackName : @"Unnamed source";
    NSString *prefix = ordinalPrefix.length ? ordinalPrefix : @"Source";
    NSMutableArray<LCUpdaterSourceDisplayIdentity *> *results =
        [NSMutableArray arrayWithCapacity:safeInputs.count];
    NSMutableDictionary<NSString *, LCUpdaterSourceIdentityInput *> *inputsByKey =
        [NSMutableDictionary dictionaryWithCapacity:safeInputs.count];
    NSMutableDictionary<NSString *, NSString *> *origins = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *normalized = [NSMutableDictionary dictionary];
    for (LCUpdaterSourceIdentityInput *input in safeInputs) {
        inputsByKey[input.stableKey ?: @""] = input;
        LCUpdaterSourceDisplayIdentity *identity = [[LCUpdaterSourceDisplayIdentity alloc] init];
        identity.stableKey = input.stableKey ?: @"";
        identity.humanName = LCUpdaterPresentationCollapseWhitespace(input.humanName);
        if (identity.humanName.length == 0) {
            identity.humanName = fallback;
        }
        if (input.isGitHub) {
            NSString *full = LCUpdaterPresentationGitHubFullName(input);
            identity.spokenOrigin = full.length ? [@"github.com/" stringByAppendingString:full] : @"github.com";
        } else {
            identity.spokenOrigin = LCUpdaterPresentationJSONOrigin(input.sourceURL);
        }
        identity.accessibleLabel = [NSString stringWithFormat:@"%@, %@",
                                    identity.humanName, identity.spokenOrigin];
        origins[identity.stableKey] = identity.spokenOrigin;
        normalized[identity.stableKey] = LCUpdaterPresentationFold(identity.humanName);
        [results addObject:identity];
    }

    // B06 indexed grouping: every collision rule is equality on a
    // derived key (normalized name, its 8-grapheme prefix, or the
    // folded measured head per surface), so union-find over a
    // key -> first-index map replaces the O(n^2) pairwise scan
    // (and the O(n) group search inside it). Semantics unchanged:
    // empty normalized names still collide, empty prefixes do
    // not, and a nonempty measured head keys on its folded form
    // even when that folds to empty.
    NSUInteger resultCount = results.count;
    NSMutableArray<NSNumber *> *parent =
        [NSMutableArray arrayWithCapacity:resultCount];
    for (NSUInteger i = 0; i < resultCount; i++) {
        [parent addObject:@(i)];
    }
    NSUInteger (^findRoot)(NSUInteger) = ^NSUInteger(NSUInteger x) {
        NSUInteger root = x;
        while (parent[root].unsignedIntegerValue != root) {
            root = parent[root].unsignedIntegerValue;
        }
        while (parent[x].unsignedIntegerValue != root) {
            NSUInteger next = parent[x].unsignedIntegerValue;
            parent[x] = @(root);
            x = next;
        }
        return root;
    };
    NSMutableDictionary<NSString *, NSNumber *> *firstByKey =
        [NSMutableDictionary dictionary];
    void (^unionWithKey)(NSString *, NSUInteger) =
        ^(NSString *key, NSUInteger index) {
        NSNumber *first = firstByKey[key];
        if (!first) {
            firstByKey[key] = @(index);
            return;
        }
        NSUInteger rootA = findRoot(first.unsignedIntegerValue);
        NSUInteger rootB = findRoot(index);
        if (rootA != rootB) {
            parent[MAX(rootA, rootB)] = @(MIN(rootA, rootB));
        }
    };
    for (NSUInteger i = 0; i < resultCount; i++) {
        NSString *stableKey = results[i].stableKey;
        NSString *name = normalized[stableKey] ?: @"";
        unionWithKey([@"name\n" stringByAppendingString:name], i);
        NSString *namePrefix = LCUpdaterPresentationPrefix(name, 8);
        if (namePrefix.length) {
            unionWithKey([@"prefix\n" stringByAppendingString:namePrefix], i);
        }
        for (NSUInteger surface = 0; surface < surfaces.count; surface++) {
            NSString *head = surfaces[surface][stableKey];
            if ([head isKindOfClass:[NSString class]] && head.length) {
                unionWithKey([NSString stringWithFormat:@"head%lu\n%@",
                              (unsigned long)surface,
                              LCUpdaterPresentationFold(head)], i);
            }
        }
    }
    NSMutableArray<NSMutableArray<NSNumber *> *> *groups =
        [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSMutableArray<NSNumber *> *> *groupByRoot =
        [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < resultCount; i++) {
        NSNumber *root = @(findRoot(i));
        NSMutableArray<NSNumber *> *group = groupByRoot[root];
        if (!group) {
            group = [NSMutableArray array];
            groupByRoot[root] = group;
            [groups addObject:group];
        }
        [group addObject:@(i)];
    }

    for (NSArray<NSNumber *> *groupIndexes in groups) {
        if (groupIndexes.count <= 1) {
            continue;
        }
        NSMutableArray<LCUpdaterSourceDisplayIdentity *> *group =
            [NSMutableArray arrayWithCapacity:groupIndexes.count];
        NSMutableArray<LCUpdaterSourceIdentityInput *> *groupInputs =
            [NSMutableArray arrayWithCapacity:groupIndexes.count];
        NSMutableDictionary<NSString *, LCUpdaterSourceIdentityInput *> *inputByKey = [NSMutableDictionary dictionary];
        for (NSNumber *index in groupIndexes) {
            NSUInteger i = index.unsignedIntegerValue;
            [group addObject:results[i]];
            [groupInputs addObject:safeInputs[i]];
            inputByKey[safeInputs[i].stableKey] = safeInputs[i];
        }
        NSMutableDictionary<NSString *, NSString *> *rawMarkers = [NSMutableDictionary dictionary];
        NSMutableSet<NSString *> *markerCounts = [NSMutableSet set];
        NSMutableSet<NSString *> *duplicateMarkers = [NSMutableSet set];
        for (LCUpdaterSourceDisplayIdentity *identity in group) {
            LCUpdaterSourceIdentityInput *input = inputByKey[identity.stableKey];
            NSString *marker = input ? LCUpdaterPresentationBaseMarker(input, groupInputs) : identity.spokenOrigin;
            if ([markerCounts containsObject:marker]) {
                [duplicateMarkers addObject:marker];
            } else {
                [markerCounts addObject:marker];
            }
            rawMarkers[identity.stableKey] = marker;
        }
        for (NSString *duplicate in duplicateMarkers) {
            for (LCUpdaterSourceDisplayIdentity *identity in group) {
                if ([rawMarkers[identity.stableKey] isEqualToString:duplicate]) {
                    rawMarkers[identity.stableKey] = identity.spokenOrigin;
                }
            }
        }
        NSMutableSet<NSString *> *richCounts = [NSMutableSet set];
        NSMutableSet<NSString *> *duplicateRich = [NSMutableSet set];
        for (LCUpdaterSourceDisplayIdentity *identity in group) {
            NSString *marker = rawMarkers[identity.stableKey];
            if ([richCounts containsObject:marker]) {
                [duplicateRich addObject:marker];
            } else {
                [richCounts addObject:marker];
            }
        }
        NSArray<LCUpdaterSourceDisplayIdentity *> *ordered =
            [group sortedArrayUsingComparator:^NSComparisonResult(LCUpdaterSourceDisplayIdentity *a,
                                                                   LCUpdaterSourceDisplayIdentity *b) {
            LCUpdaterSourceIdentityInput *ai = inputByKey[a.stableKey];
            LCUpdaterSourceIdentityInput *bi = inputByKey[b.stableKey];
            NSString *ak = LCUpdaterPresentationCanonicalKey(ai);
            NSString *bk = LCUpdaterPresentationCanonicalKey(bi);
            NSComparisonResult result = [ak compare:bk];
            return result != NSOrderedSame ? result : [a.stableKey compare:b.stableKey];
        }];
        BOOL needsOrdinal = duplicateRich.count > 0;
        for (LCUpdaterSourceDisplayIdentity *identity in ordered) {
            NSString *marker = rawMarkers[identity.stableKey];
            if (LCUpdaterPresentationGraphemes(marker).count > 32) {
                needsOrdinal = YES;
            }
        }
        NSUInteger ordinal = 0;
        for (LCUpdaterSourceDisplayIdentity *identity in ordered) {
            ordinal++;
            NSString *marker = needsOrdinal
                ? [NSString stringWithFormat:@"%@ %lu", prefix, (unsigned long)ordinal]
                : rawMarkers[identity.stableKey];
            if (!needsOrdinal && LCUpdaterPresentationGraphemes(marker).count > 32) {
                marker = [NSString stringWithFormat:@"%@ %lu", prefix, (unsigned long)ordinal];
            }
            identity.marker = marker;
            identity.collisionMarked = YES;
            identity.accessibleLabel = [NSString stringWithFormat:@"%@, %@, %@",
                                        identity.humanName, marker, identity.spokenOrigin];
            identity.wideDisplayName = marker.length
                ? [NSString stringWithFormat:@"%@ · %@", marker, identity.humanName]
                : identity.humanName;
            NSNumber *budgetNumber = gridBudgets[identity.stableKey];
            NSUInteger budget = [budgetNumber isKindOfClass:[NSNumber class]]
                ? budgetNumber.unsignedIntegerValue
                : 0;
            NSString *gridMarker = marker;
            if (budget > 0 && LCUpdaterPresentationGraphemes(marker).count > budget) {
                gridMarker = [NSString stringWithFormat:@"%@ %lu", prefix, (unsigned long)ordinal];
            }
            identity.gridDisplayName = gridMarker.length ? gridMarker : identity.humanName;
        }
    }
    for (LCUpdaterSourceDisplayIdentity *identity in results) {
        if (!identity.collisionMarked) {
            identity.wideDisplayName = identity.humanName;
            identity.gridDisplayName = identity.humanName;
        }
    }
    NSArray<LCUpdaterSourceDisplayIdentity *> *finalGridOrder =
        [results sortedArrayUsingComparator:^NSComparisonResult(LCUpdaterSourceDisplayIdentity *a,
                                                                 LCUpdaterSourceDisplayIdentity *b) {
        LCUpdaterSourceIdentityInput *ai = inputsByKey[a.stableKey];
        LCUpdaterSourceIdentityInput *bi = inputsByKey[b.stableKey];
        NSString *ak = ai ? LCUpdaterPresentationCanonicalKey(ai) : a.stableKey;
        NSString *bk = bi ? LCUpdaterPresentationCanonicalKey(bi) : b.stableKey;
        NSComparisonResult result = [ak compare:bk];
        return result != NSOrderedSame ? result : [a.stableKey compare:b.stableKey];
    }];
    NSMutableSet<NSString *> *usedGridNames = [NSMutableSet set];
    NSUInteger gridOrdinal = 0;
    for (LCUpdaterSourceDisplayIdentity *identity in finalGridOrder) {
        NSString *candidate = identity.gridDisplayName.length
            ? identity.gridDisplayName
            : identity.humanName;
        if ([usedGridNames containsObject:candidate]) {
            do {
                gridOrdinal++;
                candidate = [NSString stringWithFormat:@"%@ %lu", prefix,
                             (unsigned long)gridOrdinal];
            } while ([usedGridNames containsObject:candidate]);
        }
        [usedGridNames addObject:candidate];
        identity.gridDisplayName = candidate;
    }
    return results;
}

NSArray<LCUpdaterSourceDisplayIdentity *> *
LCUpdaterResolveSourceDisplayIdentities(
    NSArray<LCUpdaterSourceIdentityInput *> *inputs,
    NSDictionary<NSString *, NSString *> *measuredHeads,
    NSString *fallbackName,
    NSString *ordinalPrefix) {
    return LCUpdaterResolveSourceDisplayIdentitiesInternal(
        inputs, measuredHeads ? @[measuredHeads] : @[], nil, fallbackName, ordinalPrefix);
}

NSArray<LCUpdaterSourceDisplayIdentity *> *
LCUpdaterResolveSourceDisplayIdentitiesForSurfaces(
    NSArray<LCUpdaterSourceIdentityInput *> *inputs,
    NSArray<NSDictionary<NSString *, NSString *> *> *measuredHeadsBySurface,
    NSString *fallbackName,
    NSString *ordinalPrefix) {
    return LCUpdaterResolveSourceDisplayIdentitiesInternal(
        inputs, measuredHeadsBySurface, nil, fallbackName, ordinalPrefix);
}

NSArray<LCUpdaterSourceDisplayIdentity *> *
LCUpdaterResolveSourceDisplayIdentitiesForSurfacesWithGridMarkerBudgets(
    NSArray<LCUpdaterSourceIdentityInput *> *inputs,
    NSArray<NSDictionary<NSString *, NSString *> *> *measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> *gridMarkerBudgets,
    NSString *fallbackName,
    NSString *ordinalPrefix) {
    return LCUpdaterResolveSourceDisplayIdentitiesInternal(
        inputs, measuredHeadsBySurface, gridMarkerBudgets, fallbackName, ordinalPrefix);
}

static NSUInteger LCUpdaterPresentationGraphemeCount(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        return 0;
    }
    __block NSUInteger count = 0;
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length)
                            options:NSStringEnumerationByComposedCharacterSequences
                         usingBlock:^(NSString *substring, NSRange range, NSRange enclosingRange, BOOL *stop) {
        (void)substring;
        (void)range;
        (void)enclosingRange;
        (void)stop;
        count++;
    }];
    return count;
}

NSString *LCUpdaterBoundedTextPrefix(NSString *text,
                                     NSUInteger rawUTF16Ceiling,
                                     NSUInteger graphemeCeiling,
                                     NSString *ellipsis,
                                     BOOL *outTruncated) {
    if (outTruncated) {
        *outTruncated = NO;
    }
    if (![text isKindOfClass:[NSString class]] || text.length == 0 ||
        rawUTF16Ceiling == 0 || graphemeCeiling == 0) {
        if (outTruncated) {
            // Only a real string can have been truncated; a
            // non-NSString input has no length to ask (sending
            // it `length` crashed on NSNumber/NSArray/...).
            *outTruncated = [text isKindOfClass:[NSString class]] &&
                text.length > 0;
        }
        return @"";
    }
    if (![ellipsis isKindOfClass:[NSString class]]) {
        ellipsis = nil;
    }
    // Fast path: UTF-16 length within BOTH ceilings means the
    // grapheme count (never above the UTF-16 length) also fits,
    // so nothing truncates and no ellipsis is added. Return the
    // original string untouched instead of enumerating every
    // composed sequence and rebuilding it cluster by cluster —
    // the common case (descriptions/notes under their caps)
    // paid that on every header sync and cell configuration.
    if (text.length <= rawUTF16Ceiling &&
        text.length <= graphemeCeiling) {
        return text;
    }
    NSUInteger rawLimit = MIN(text.length, rawUTF16Ceiling);
    NSMutableArray<NSString *> *clusters = [NSMutableArray array];
    __block BOOL truncated = rawLimit < text.length;
    [text enumerateSubstringsInRange:NSMakeRange(0, rawLimit)
                            options:NSStringEnumerationByComposedCharacterSequences
                         usingBlock:^(NSString *substring, NSRange range, NSRange enclosingRange, BOOL *stop) {
        (void)enclosingRange;
        // The bounded enumerator can end on a partial cluster. Dropping the
        // boundary cluster guarantees no unbounded range expansion and no
        // split composed sequence.
        if (rawLimit < text.length && NSMaxRange(range) == rawLimit) {
            truncated = YES;
            *stop = YES;
            return;
        }
        if (clusters.count >= graphemeCeiling) {
            truncated = YES;
            *stop = YES;
            return;
        }
        if (substring.length) {
            [clusters addObject:substring];
        }
    }];

    NSUInteger units = 0;
    NSUInteger clusterCount = 0;
    for (NSString *cluster in clusters) {
        if (units + cluster.length > rawUTF16Ceiling) {
            truncated = YES;
            break;
        }
        units += cluster.length;
        clusterCount++;
    }
    if (clusterCount < clusters.count) {
        clusters = [[clusters subarrayWithRange:NSMakeRange(0, clusterCount)] mutableCopy];
    }
    BOOL usedEllipsis = NO;
    if (truncated && ellipsis.length) {
        NSUInteger ellipsisGraphemes = LCUpdaterPresentationGraphemeCount(ellipsis);
        if (ellipsisGraphemes > 0 && ellipsisGraphemes <= graphemeCeiling &&
            ellipsis.length <= rawUTF16Ceiling) {
            NSUInteger unitBudget = rawUTF16Ceiling - ellipsis.length;
            NSUInteger graphemeBudget = graphemeCeiling - ellipsisGraphemes;
            NSMutableArray<NSString *> *fit = [NSMutableArray array];
            NSUInteger usedUnits = 0;
            for (NSString *cluster in clusters) {
                if (fit.count >= graphemeBudget || usedUnits + cluster.length > unitBudget) {
                    break;
                }
                [fit addObject:cluster];
                usedUnits += cluster.length;
            }
            clusters = fit;
            usedEllipsis = YES;
        }
    }
    if (outTruncated) {
        *outTruncated = truncated;
    }
    NSMutableString *out = [NSMutableString string];
    for (NSString *cluster in clusters) {
        [out appendString:cluster];
    }
    if (usedEllipsis) {
        [out appendString:ellipsis];
    }
    return out;
}

LCUpdaterToolbarArrangement LCUpdaterToolbarFit(CGFloat availableWidth,
                                                CGFloat sortWidth,
                                                CGFloat layoutWidth,
                                                CGFloat countWidth,
                                                CGFloat minimumGap,
                                                BOOL hasCount) {
    CGFloat controls = sortWidth + layoutWidth + minimumGap;
    if (hasCount) {
        CGFloat single = controls + countWidth + minimumGap;
        if (single <= availableWidth) {
            return LCUpdaterToolbarArrangementSingleRow;
        }
    } else if (controls <= availableWidth) {
        return LCUpdaterToolbarArrangementSingleRow;
    }
    if (controls <= availableWidth) {
        return LCUpdaterToolbarArrangementSplitCount;
    }
    return LCUpdaterToolbarArrangementStacked;
}

CGFloat LCUpdaterPillScrollOffset(CGFloat pillX,
                                  CGFloat pillWidth,
                                  CGFloat viewportWidth,
                                  CGFloat contentWidth,
                                  CGFloat margin) {
    if (viewportWidth <= 0 || contentWidth <= viewportWidth) {
        return 0;
    }
    CGFloat target;
    if (pillWidth + margin * 2.0 <= viewportWidth) {
        target = pillX + pillWidth / 2.0 - viewportWidth / 2.0;
    } else {
        target = pillX - margin;
    }
    CGFloat maxOffset = contentWidth - viewportWidth;
    return MIN(MAX(target, 0.0), maxOffset);
}

#pragma mark - Operation guards / onboarding heuristic

static NSString *LCUpdaterNormalizedGuardPath(NSString *path) {
    if (![path isKindOfClass:[NSString class]]) {
        return @"";
    }
    NSString *normalized = [path stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    while ([normalized hasPrefix:@"/"]) {
        normalized = [normalized substringFromIndex:1];
    }
    while ([normalized hasSuffix:@"/"]) {
        normalized = [normalized substringToIndex:normalized.length - 1];
    }
    return normalized;
}

NSString *LCUpdaterFileGuardKey(NSString *relativePath) {
    return [@"file:" stringByAppendingString:
        LCUpdaterNormalizedGuardPath(relativePath)];
}

NSString *LCUpdaterFolderGuardKey(NSString *folder) {
    return [@"folder:" stringByAppendingString:
        LCUpdaterNormalizedGuardPath(folder)];
}

static BOOL LCUpdaterGuardPathContains(NSString *folder, NSString *path) {
    if (folder.length == 0) {
        return YES; // root folder contains every destination
    }
    return [path isEqualToString:folder] ||
        [path hasPrefix:[folder stringByAppendingString:@"/"]];
}

BOOL LCUpdaterGuardKeysConflict(NSString *a, NSString *b) {
    if (!a.length || !b.length) {
        return NO;
    }
    BOOL aFile = [a hasPrefix:@"file:"];
    BOOL bFile = [b hasPrefix:@"file:"];
    BOOL aFolder = [a hasPrefix:@"folder:"];
    BOOL bFolder = [b hasPrefix:@"folder:"];
    if ((!aFile && !aFolder) || (!bFile && !bFolder)) {
        return [a isEqualToString:b];
    }
    NSString *aPath = [a substringFromIndex:(aFile ? 5 : 7)];
    NSString *bPath = [b substringFromIndex:(bFile ? 5 : 7)];
    if (aFile && bFile) {
        return [aPath isEqualToString:bPath];
    }
    if (aFolder && bFolder) {
        return LCUpdaterGuardPathContains(aPath, bPath) ||
            LCUpdaterGuardPathContains(bPath, aPath);
    }
    // One folder, one file.
    return aFolder ? LCUpdaterGuardPathContains(aPath, bPath)
                   : LCUpdaterGuardPathContains(bPath, aPath);
}

BOOL LCUpdaterGuardEntryExpired(NSString *key, NSDate *started, NSDate *now) {
    if ([key hasPrefix:@"file:"] || [key hasPrefix:@"folder:"]) {
        return NO; // file-replace guards serialize; never expire
    }
    if (!started || !now) {
        return YES;
    }
    return [now timeIntervalSinceDate:started] > 180;
}

BOOL LCUpdaterDefaultsIndicateExistingUser(
    NSDictionary<NSString *, id> *defaults) {
    if (![defaults isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    // Written automatically (launch auto-check, first header build,
    // refresh bookkeeping) even for a brand-new user, so they prove
    // nothing about prior use.
    static NSSet<NSString *> *automaticKeys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        automaticKeys = [NSSet setWithArray:@[
            @"LCAppUpdaterOnboardingSeen",
            @"LCAppUpdaterLastAutoCheckApps",
            @"LCAppUpdaterLastAutoCheckSelfUpdate",
            @"LCAppUpdaterLastAutoCheckTweaks",
            @"LCAppUpdaterLastAutoCheckAppsAttempt",
            @"LCAppUpdaterLastAutoCheckSelfUpdateAttempt",
            @"LCAppUpdaterLastAutoCheckTweaksAttempt",
            @"LCAppUpdaterGitHubRateLimitedUntil",
            @"LCAppUpdaterSourceHealth",
            @"LCAppUpdaterLastNotifiedUpdateSet",
            @"LCAppUpdaterReopenHintShown",
            @"LCAppUpdaterNativeTabWasSelectedAtBackground",
            @"LCAppUpdaterNativeTabWasSelectedAt",
            @"LCAppUpdaterLastPluginCheckResult",
            @"LCAppUpdaterLastTweakCheckResult",
        ]];
    });
    for (NSString *key in defaults) {
        if (![key isKindOfClass:[NSString class]]) {
            continue;
        }
        BOOL ours = [key hasPrefix:@"LCAppUpdater"] ||
            [key isEqualToString:@"LCAltStoreSourceURLs"];
        if (!ours || [automaticKeys containsObject:key]) {
            continue;
        }
        id value = defaults[key];
        // Entry-mode migration writes the default
        // ("sourcesOverlay") automatically on first launch;
        // only an explicitly chosen non-default value
        // (legacy Replace Sources, or Overlay + Hide
        // Tweaks) proves prior use.
        if ([key isEqualToString:@"LCAppUpdaterEntryMode"]) {
            if (![value isKindOfClass:[NSString class]] ||
                (![value isEqualToString:@"replaceSources"] &&
                 ![value isEqualToString:
                     @"sourcesOverlayHideTweaks"])) {
                continue;
            }
        }
        if ([key isEqualToString:@"LCAppUpdaterNativeTab"] ||
            [key isEqualToString:@"LCAppUpdaterReplaceSourcesTab"]) {
            BOOL replace = [key isEqualToString:
                @"LCAppUpdaterReplaceSourcesTab"] &&
                [value isKindOfClass:[NSNumber class]] &&
                [(NSNumber *)value boolValue];
            if (!replace) {
                continue;
            }
        }
        if (([value isKindOfClass:[NSArray class]] ||
             [value isKindOfClass:[NSDictionary class]]) &&
            [value count] == 0) {
            continue; // emptied collection left behind by a removal
        }
        return YES;
    }
    return NO;
}
