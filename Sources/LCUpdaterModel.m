// LCAppUpdater — data models and defensive parsing helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterModel.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterVersionOrder.h"
#import <CommonCrypto/CommonDigest.h>

NSString * const LCUpdaterVersion = @"2.1-beta.10";
NSString * const LCUpdaterJSONSourceDefaultsKey = @"LCAltStoreSourceURLs";
NSString * const LCUpdaterGitHubReposDefaultsKey = @"LCAppUpdaterGitHubRepos";
NSString * const LCUpdaterAppBindingsDefaultsKey = @"LCAppUpdaterAppBindings";
NSString * const LCUpdaterIgnoredAppsDefaultsKey = @"LCAppUpdaterIgnoredApps";
NSString * const LCUpdaterFollowedAppsDefaultsKey = @"LCAppUpdaterFollowedApps";
NSString * const LCUpdaterFollowBaselinesDefaultsKey = @"LCAppUpdaterFollowedAppBaselines";
NSString * const LCUpdaterFollowBaselineSeedPendingDefaultsKey = @"LCAppUpdaterFollowBaselineSeedPending";
NSString * const LCUpdaterLegacyIgnoredVersionsDefaultsKey = @"LCAppUpdaterIgnoredVersions";
NSString * const LCUpdaterGitHubTokenDefaultsKey = @"LCAppUpdaterGitHubToken";
NSString * const LCUpdaterGitHubAccountDefaultsKey = @"LCAppUpdaterGitHubAccount";
NSString * const LCUpdaterInstallNotificationName = @"InstallAppNotification";
NSString * const LCUpdaterJSONCacheDirectoryName = @"AltStoreSourceCache";

NSString *LCSHA256HexOfData(NSData *data) {
    if (!data) {
        data = [NSData data];
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

NSString *LCSHA256Hex(NSString *string) {
    if (!string) {
        string = @"";
    }
    return LCSHA256HexOfData([string dataUsingEncoding:NSUTF8StringEncoding]);
}


NSComparisonResult LCCompareVersions(NSString *a, NSString *aBuild, NSString *b, NSString *bBuild) {
    return LCUpdaterVersionCompare(a, aBuild, b, bBuild);
}

BOOL LCVersionsAreComparable(NSString *a, NSString *b) {
    return LCUpdaterVersionsAreComparable(a, b);
}


@implementation LCInstalledApp
- (void)setBundleIdentifier:(NSString *)bundleIdentifier {
    _bundleIdentifier = [LCTrimmedBundleIdentifier(bundleIdentifier) copy];
}
- (NSString *)secondaryLabel {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (self.bundleIdentifier.length) {
        [parts addObject:self.bundleIdentifier];
    }
    // Folder is usually "<bundle>.app" — repeating it next to the bundle
    // ID reads as a duplicated line in headers.
    BOOL folderRepeatsBundle = self.bundleIdentifier.length &&
        ([self.folderName isEqualToString:self.bundleIdentifier] ||
         [self.folderName isEqualToString:
             [self.bundleIdentifier stringByAppendingString:@".app"]]);
    if (self.folderName.length && !folderRepeatsBundle) {
        [parts addObject:self.folderName];
    }
    if (self.remark.length) {
        [parts addObject:self.remark];
    }
    if (self.isShared) {
        [parts addObject:LCLocalized(@"Shared")];
    }
    if (self.isHidden) {
        [parts addObject:LCLocalized(@"Hidden")];
    }
    if (self.isLocked) {
        [parts addObject:LCLocalized(@"Locked")];
    }
    return [parts componentsJoinedByString:@" · "];
}
@end

@implementation LCSourceVersion
- (NSString *)displayVersion {
    NSString *base = self.absoluteVersion.length ? self.absoluteVersion
        : (self.version.length ? self.version : @"?");
    NSMutableString *text = [NSMutableString stringWithString:base];
    // Absolute versions often already encode the build
    // ("0.8.11.2" for 0.8.11 build 2, or build == version), so
    // appending it again would read "0.8.11.2 (2)".
    BOOL buildAlreadyShown = self.buildVersion.length &&
        ([base isEqualToString:self.buildVersion] ||
         (self.absoluteVersion.length &&
          ![self.absoluteVersion isEqualToString:self.version] &&
          ([base hasSuffix:[@"." stringByAppendingString:self.buildVersion]] ||
           [base hasSuffix:[@"-" stringByAppendingString:self.buildVersion]] ||
           [base hasSuffix:[@"_" stringByAppendingString:self.buildVersion]])));
    if (self.buildVersion.length && !buildAlreadyShown) {
        [text appendFormat:@" (%@)", self.buildVersion];
    }
    if (self.assetName.length) {
        [text appendFormat:@" · %@", self.assetName];
    }
    if (self.prerelease) {
        [text appendString:LCLocalized(@" · Pre-release")];
    }
    return text;
}
- (BOOL)matchesInstalled:(LCInstalledApp *)app {
    if (!app) {
        return NO;
    }
    return LCUpdaterVersionMatchesInstalled(self.version, self.buildVersion,
                                             app.version, app.buildVersion);
}
@end

@implementation LCSourceApp
- (void)setBundleIdentifier:(NSString *)bundleIdentifier {
    _bundleIdentifier = [LCTrimmedBundleIdentifier(bundleIdentifier) copy];
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _versions = @[];
    }
    return self;
}
@end

@implementation LCAppUpdateMatch
@end

@implementation LCSourceStatus
- (void)setBoundBundleIdentifier:(NSString *)boundBundleIdentifier {
    _boundBundleIdentifier =
        [LCTrimmedBundleIdentifier(boundBundleIdentifier) copy];
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _apps = @[];
        _enabled = YES;
    }
    return self;
}
- (instancetype)shallowCopy {
    LCSourceStatus *copy = [[LCSourceStatus alloc] init];
    copy.url = self.url;
    copy.name = self.name;
    copy.iconURL = self.iconURL;
    copy.appCount = self.appCount;
    copy.apps = self.apps;
    copy.errorMessage = self.errorMessage;
    copy.error = self.error;
    copy.errorMessageKey = self.errorMessageKey;
    copy.errorMessageArguments = self.errorMessageArguments;
    copy.usedCache = self.usedCache;
    copy.payloadSuccessfullyFetched = self.payloadSuccessfullyFetched;
    copy.lastRefresh = self.lastRefresh;
    copy.lastSuccessAt = self.lastSuccessAt;
    copy.lastFailureAt = self.lastFailureAt;
    copy.isGitHub = self.isGitHub;
    copy.gitHubFullName = self.gitHubFullName;
    copy.boundBundleIdentifier = self.boundBundleIdentifier;
    copy.enabled = self.enabled;
    copy.unlockURL = self.unlockURL;
    copy.payURL = self.payURL;
    copy.unlockedFetch = self.unlockedFetch;
    copy.unlockedUDIDHash = self.unlockedUDIDHash;
    copy.hasTweakReleaseAssets = self.hasTweakReleaseAssets;
    return copy;
}
@end

@implementation LCGitHubRepo
- (void)setBundleIdentifier:(NSString *)bundleIdentifier {
    _bundleIdentifier = [LCTrimmedBundleIdentifier(bundleIdentifier) copy];
}
- (NSString *)fullName {
    return [NSString stringWithFormat:@"%@/%@", self.owner ?: @"", self.repo ?: @""];
}
/// One path component, percent-encoded. URLPathAllowed
/// alone leaves "/" intact, so a crafted owner "x/y" would
/// splice an extra segment into the URL; an all-dots
/// component ("." / "..") would be normalized away by URL
/// resolution, so its dots are encoded too.
static NSString *LCEncodedRepoPathComponent(NSString *value) {
    NSString *text = value ?: @"";
    if ([text isEqualToString:@"."] ||
        [text isEqualToString:@".."]) {
        return [text stringByReplacingOccurrencesOfString:@"."
                                               withString:@"%2E"];
    }
    NSMutableCharacterSet *allowed =
        [[NSCharacterSet URLPathAllowedCharacterSet] mutableCopy];
    [allowed removeCharactersInString:@"/"];
    return [text stringByAddingPercentEncodingWithAllowedCharacters:allowed];
}

/// Truncate without splitting a composed character
/// sequence (a lone surrogate half breaks plist/defaults
/// serialization and renders as replacement glyphs).
static NSString *LCTruncatedString(NSString *value,
                                   NSUInteger maxLength) {
    if (value.length <= maxLength) {
        return value;
    }
    NSRange range = [value
        rangeOfComposedCharacterSequencesForRange:
            NSMakeRange(0, maxLength)];
    return [value substringWithRange:range];
}

- (NSURL *)pageURL {
    return [NSURL URLWithString:[NSString stringWithFormat:
        @"https://github.com/%@/%@",
        LCEncodedRepoPathComponent(self.owner),
        LCEncodedRepoPathComponent(self.repo)]];
}
- (NSDictionary *)dictionaryValue {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    if (self.owner.length) {
        dict[@"owner"] = self.owner;
    }
    if (self.repo.length) {
        dict[@"repo"] = self.repo;
    }
    if (self.bundleIdentifier.length) {
        dict[@"bundleIdentifier"] = self.bundleIdentifier;
    }
    if (self.displayName.length) {
        dict[@"displayName"] = self.displayName;
    }
    return dict;
}
+ (instancetype)fromDictionary:(id)dict {
    NSDictionary *d = LCSafeDictionary(dict);
    if (!d) {
        return nil;
    }
    NSString *owner = LCSafeString(d[@"owner"]);
    NSString *repo = LCSafeString(d[@"repo"]);
    // Stored/synced dictionaries are untrusted input: a
    // crafted owner like "x/../../user" must not splice a
    // different api.github.com endpoint into token-bearing
    // requests (global review 2026-12-26). Validate the
    // components directly, NOT via a parseInput round-trip:
    // parseInput is user-input parsing (it strips a ".git"
    // clone suffix and rejects ".json" names), so the
    // round-trip silently dropped legitimately stored
    // repos literally named "foo.git" / "foo.json" (added
    // via search/API) on every reload. GitHub caps owner
    // at 39 and repo at 100 characters.
    NSCharacterSet *invalid = [[NSCharacterSet
        characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            @"abcdefghijklmnopqrstuvwxyz0123456789.-_"]
        invertedSet];
    if (owner.length == 0 || owner.length > 39 ||
        repo.length == 0 || repo.length > 100 ||
        [owner isEqualToString:@"."] ||
        [owner isEqualToString:@".."] ||
        [repo isEqualToString:@"."] ||
        [repo isEqualToString:@".."] ||
        [owner rangeOfCharacterFromSet:invalid].location !=
            NSNotFound ||
        [repo rangeOfCharacterFromSet:invalid].location !=
            NSNotFound) {
        return nil;
    }
    LCGitHubRepo *item = [[LCGitHubRepo alloc] init];
    item.owner = owner;
    item.repo = repo;
    item.bundleIdentifier =
        LCTruncatedString(LCSafeString(d[@"bundleIdentifier"]), 256);
    item.displayName =
        LCTruncatedString(LCSafeString(d[@"displayName"]), 256);
    return item;
}
+ (BOOL)parseInput:(NSString *)input owner:(NSString **)owner repo:(NSString **)repo {
    if (owner) {
        *owner = nil;
    }
    if (repo) {
        *repo = nil;
    }
    NSString *text = [LCSafeString(input) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return NO;
    }
    // Strip trailing slashes before ".git" (and again after):
    // "owner/repo.git/" otherwise kept the suffix as part of
    // the repo name.
    while ([text hasSuffix:@"/"]) {
        text = [text substringToIndex:text.length - 1];
    }
    if ([text hasSuffix:@".git"]) {
        text = [text substringToIndex:text.length - 4];
    }
    while ([text hasSuffix:@"/"]) {
        text = [text substringToIndex:text.length - 1];
    }
    NSString *ownerValue = nil;
    NSString *repoValue = nil;
    NSURL *url = [NSURL URLWithString:text];
    NSString *host = url.host.lowercaseString;
    if (host.length && ([host isEqualToString:@"github.com"] || [host isEqualToString:@"www.github.com"])) {
        NSArray<NSString *> *parts = [url.path componentsSeparatedByString:@"/"];
        NSMutableArray<NSString *> *clean = [NSMutableArray array];
        for (NSString *part in parts) {
            if (part.length) {
                [clean addObject:part];
            }
        }
        if (clean.count >= 2) {
            NSString *last = clean.lastObject.lowercaseString;
            if ([last hasSuffix:@".json"] || [last hasSuffix:@".ipa"] || [last hasSuffix:@".tipa"]) {
                return NO;
            }
            ownerValue = clean[0];
            repoValue = clean[1];
            // A clone URL with a query/fragment reaches here
            // with the suffix still on the path component.
            if ([repoValue hasSuffix:@".git"]) {
                repoValue = [repoValue
                    substringToIndex:repoValue.length - 4];
            }
        }
    } else if (!url.scheme.length) {
        NSString *path = text;
        if ([path hasPrefix:@"github.com/"]) {
            path = [path substringFromIndex:11];
        } else if ([path hasPrefix:@"www.github.com/"]) {
            path = [path substringFromIndex:15];
        }
        NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
        NSMutableArray<NSString *> *clean = [NSMutableArray array];
        for (NSString *part in parts) {
            if (part.length) {
                [clean addObject:part];
            }
        }
        if (clean.count >= 2 && [clean[0].lowercaseString isEqualToString:@"github.com"]) {
            [clean removeObjectAtIndex:0];
        }
        if (clean.count == 2 || (clean.count > 2 && (![clean[0] containsString:@"."]))) {
            // owner/repo or owner/repo/releases
            ownerValue = clean[0];
            repoValue = clean[1];
        }
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
                               @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-_"];
    NSCharacterSet *invalid = [allowed invertedSet];
    // Same length caps fromDictionary enforces on stored
    // repos (GitHub caps owner at 39, repo at 100): without
    // them parseInput accepted a repo that dictionaryValue
    // then persisted and fromDictionary silently dropped on
    // reload.
    if (ownerValue.length == 0 || ownerValue.length > 39 ||
        repoValue.length == 0 || repoValue.length > 100 ||
        [ownerValue isEqualToString:@"."] ||
        [ownerValue isEqualToString:@".."] ||
        [repoValue isEqualToString:@"."] ||
        [repoValue isEqualToString:@".."]) {
        return NO;
    }
    if ([ownerValue rangeOfCharacterFromSet:invalid].location != NSNotFound ||
        [repoValue rangeOfCharacterFromSet:invalid].location != NSNotFound) {
        return NO;
    }
    if ([repoValue.lowercaseString hasSuffix:@".json"]) {
        return NO;
    }
    if (owner) {
        *owner = ownerValue;
    }
    if (repo) {
        *repo = repoValue;
    }
    return YES;
}
@end

@implementation LCUpdaterSnapshot
- (instancetype)init {
    self = [super init];
    if (self) {
        _installedApps = @[];
        _unmatchedApps = @[];
        _updates = @[];
        _upToDate = @[];
        _library = @[];
        _jsonStatuses = @[];
        _gitHubStatuses = @[];
    }
    return self;
}
@end
