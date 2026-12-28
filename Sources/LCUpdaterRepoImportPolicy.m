// LCAppUpdater — unified GitHub repo import policy (Foundation only).
// See the header for the contract. Own implementation.

#import "LCUpdaterRepoImportPolicy.h"

static NSString *LCRepoImportSafeString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static NSArray *LCRepoImportSafeArray(id value) {
    return [value isKindOfClass:[NSArray class]] ? value : nil;
}

static NSDictionary *LCRepoImportSafeDictionary(id value) {
    return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

/// Non-draft releases only: a draft's assets are not downloadable
/// by anyone but the repo owner, so they must not route an import.
static BOOL LCRepoImportIsRelease(NSDictionary *release) {
    id draft = release[@"draft"];
    // A04: NSNumber/NSString only; a present-but-malformed draft
    // value counts as draft, never as a downloadable release.
    if ([draft isKindOfClass:[NSNumber class]] ||
        [draft isKindOfClass:[NSString class]]) {
        return ![draft boolValue];
    }
    return draft == nil;
}

static BOOL LCRepoImportIsIPAName(NSString *lowercaseName) {
    return [lowercaseName hasSuffix:@".ipa"] ||
           [lowercaseName hasSuffix:@".tipa"];
}

static BOOL LCRepoImportIsTweakName(NSString *lowercaseName) {
    return [lowercaseName hasSuffix:@".dylib"] ||
           [lowercaseName hasSuffix:@".deb"];
}

/// Walks every asset name of every non-draft release once,
/// calling `visit` with the original and lowercase spellings.
static void LCRepoImportVisitAssetNames(
    NSArray *releases,
    void (^visit)(NSString *name, NSString *lowercaseName)) {
    for (id item in LCRepoImportSafeArray(releases) ?: @[]) {
        NSDictionary *release = LCRepoImportSafeDictionary(item);
        if (!release || !LCRepoImportIsRelease(release)) {
            continue;
        }
        for (id assetObj in LCRepoImportSafeArray(release[@"assets"]) ?: @[]) {
            NSDictionary *asset = LCRepoImportSafeDictionary(assetObj);
            NSString *name = LCRepoImportSafeString(asset[@"name"]);
            if (name.length) {
                visit(name, name.lowercaseString);
            }
        }
    }
}

LCUpdaterRepoAssetOptions LCUpdaterRepoAssetsInReleases(NSArray *releases) {
    __block LCUpdaterRepoAssetOptions assets = LCUpdaterRepoAssetNone;
    LCRepoImportVisitAssetNames(releases,
        ^(NSString *name, NSString *lowercaseName) {
            (void)name;
            if (LCRepoImportIsIPAName(lowercaseName)) {
                assets |= LCUpdaterRepoAssetIPA;
            } else if (LCRepoImportIsTweakName(lowercaseName)) {
                assets |= LCUpdaterRepoAssetTweak;
            }
        });
    return assets;
}

NSArray<NSString *> *LCUpdaterTweakAssetNamesInReleases(NSArray *releases) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    LCRepoImportVisitAssetNames(releases,
        ^(NSString *name, NSString *lowercaseName) {
            // Dedupe on canonical composition + case: NFC
            // and NFD spellings of one asset name are one
            // file on APFS, and listing both put twin rows
            // in the picker whose binding then matched only
            // one spelling exactly.
            NSString *key = [[name
                precomposedStringWithCanonicalMapping]
                lowercaseString] ?: lowercaseName;
            if (!LCRepoImportIsTweakName(lowercaseName) ||
                [seen containsObject:key]) {
                return;
            }
            [seen addObject:key];
            [names addObject:name];
        });
    return names;
}

LCUpdaterRepoImportRoute LCUpdaterRepoImportRouteForAssets(
    LCUpdaterRepoAssetOptions assets) {
    BOOL hasIPA = (assets & LCUpdaterRepoAssetIPA) != 0;
    BOOL hasTweak = (assets & LCUpdaterRepoAssetTweak) != 0;
    if (hasIPA && hasTweak) {
        return LCUpdaterRepoImportRouteChoice;
    }
    if (hasIPA) {
        return LCUpdaterRepoImportRouteAppSource;
    }
    if (hasTweak) {
        return LCUpdaterRepoImportRouteTweak;
    }
    return LCUpdaterRepoImportRouteGuidance;
}

const NSUInteger LCUpdaterRepoImportWindowReleases = 100;

BOOL LCUpdaterRepoImportScanShouldStop(
    LCUpdaterRepoAssetOptions assets,
    NSUInteger scannedReleases,
    NSUInteger lastPageCount,
    NSUInteger pageSize) {
    BOOL both = (assets & LCUpdaterRepoAssetIPA) != 0 &&
                (assets & LCUpdaterRepoAssetTweak) != 0;
    if (both) {
        return YES;
    }
    if (scannedReleases >= LCUpdaterRepoImportWindowReleases) {
        return YES;
    }
    // A short page means the Release history is exhausted;
    // pageSize 0 is malformed input, treated as exhausted so a
    // caller can never page forever on it.
    return pageSize == 0 || lastPageCount < pageSize;
}

LCUpdaterExistingCopyTarget LCUpdaterExistingCopyTargetForState(
    BOOL enabledCopyExists,
    BOOL disabledCopyExists) {
    if (enabledCopyExists && disabledCopyExists) {
        return LCUpdaterExistingCopyTargetConflictEnabled;
    }
    if (enabledCopyExists) {
        return LCUpdaterExistingCopyTargetEnabled;
    }
    if (disabledCopyExists) {
        return LCUpdaterExistingCopyTargetDisabled;
    }
    return LCUpdaterExistingCopyTargetNone;
}

NSInteger LCUpdaterDebBoundTargetIndex(
    NSArray<NSString *> *extractedNames,
    NSString *boundDisplayName,
    NSArray<NSNumber *> *nameMatchExists) {
    if (!boundDisplayName.length || extractedNames.count == 0) {
        return -1;
    }
    if (extractedNames.count == 1) {
        return 0;
    }
    NSInteger unmatchedIndex = -1;
    NSUInteger unmatchedCount = 0;
    for (NSUInteger i = 0; i < extractedNames.count; i++) {
        NSString *name = LCRepoImportSafeString(extractedNames[i]);
        // Compose canonically before comparing: an NFD
        // extracted name and its NFC bound spelling are one
        // file, and missing the match fell through to the
        // ambiguous (-2) refusal.
        if (name.length &&
            [[name precomposedStringWithCanonicalMapping]
                caseInsensitiveCompare:
                    [boundDisplayName
                        precomposedStringWithCanonicalMapping]
                        ?: boundDisplayName] == NSOrderedSame) {
            return (NSInteger)i;
        }
        // Internal NSNumber array; still whitelist the class.
        BOOL matched = i < nameMatchExists.count &&
            [nameMatchExists[i] isKindOfClass:[NSNumber class]] &&
            nameMatchExists[i].boolValue;
        if (!matched) {
            unmatchedIndex = (NSInteger)i;
            unmatchedCount++;
        }
    }
    // The bound tweak was renamed: its dylib is the one extracted
    // name nobody in the folder carries — but only when exactly
    // one such name exists. Otherwise guessing could replace the
    // wrong tweak or twin the bound one.
    return unmatchedCount == 1 ? unmatchedIndex : -2;
}

LCUpdaterDuplicateImportAction LCUpdaterDuplicateImportActionForState(
    BOOL enabledCopyExists,
    BOOL disabledCopyExists,
    BOOL boundToUpdateSource) {
    if (enabledCopyExists && disabledCopyExists) {
        return LCUpdaterDuplicateImportConflictPair;
    }
    if (enabledCopyExists) {
        return boundToUpdateSource
            ? LCUpdaterDuplicateImportCheckUpdate
            : LCUpdaterDuplicateImportBindSource;
    }
    if (disabledCopyExists) {
        return LCUpdaterDuplicateImportEnableExisting;
    }
    return LCUpdaterDuplicateImportProceed;
}
