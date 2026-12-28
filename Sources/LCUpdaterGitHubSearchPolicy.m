// LCAppUpdater — GitHub-wide candidate search policy (Foundation only).
// See the header for the contract. Own implementation.

#import "LCUpdaterGitHubSearchPolicy.h"
#import <math.h>

@implementation LCUpdaterGitHubCandidate
- (NSString *)fullName {
    return [NSString stringWithFormat:@"%@/%@", self.owner ?: @"", self.repo ?: @""];
}
@end

#pragma mark - Defensive parsing helpers (local; Model imports UIKit)

static NSString *LCGHSearchSafeString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static NSArray *LCGHSearchSafeArray(id value) {
    return [value isKindOfClass:[NSArray class]] ? value : nil;
}

static NSDictionary *LCGHSearchSafeDictionary(id value) {
    return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

/// A04: NSNumber/NSString only; other classes yield fallback.
static BOOL LCGHSearchSafeBool(id value, BOOL fallback) {
    if ([value isKindOfClass:[NSNumber class]] ||
        [value isKindOfClass:[NSString class]]) {
        return [value boolValue];
    }
    return fallback;
}

static NSDate *LCGHSearchSafeDate(id value) {
    NSString *text = LCGHSearchSafeString(value);
    if (!text.length) {
        return nil;
    }
    static NSISO8601DateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [[NSISO8601DateFormatter alloc] init];
        formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    });
    return [formatter dateFromString:text];
}

/// GitHub owner/repo charset (same rule LCGitHubRepo parseInput
/// enforces at bind time). Validating at parse time keeps a crafted
/// search item from smuggling path segments ("../", "a/b") into the
/// token-bearing releases URL, and keeps the repo shown in the
/// confirm dialog identical to the repo that gets bound.
static BOOL LCGHSearchValidRepoComponent(NSString *value,
                                         NSUInteger maxLength) {
    // GitHub caps owner at 39 and repo at 100 characters —
    // the same caps LCGitHubRepo parseInput/fromDictionary
    // enforce, so a candidate shown here can always be bound
    // and reloaded. A longer component is crafted metadata,
    // and letting it through builds an absurd releases URL.
    if (!value.length || value.length > maxLength ||
        [value isEqualToString:@"."] ||
        [value isEqualToString:@".."]) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"];
    return [value rangeOfCharacterFromSet:allowed.invertedSet].location ==
        NSNotFound;
}

static BOOL LCGHSearchIsASCIIAlphanumeric(unichar c) {
    return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') ||
        (c >= 'a' && c <= 'z');
}

static BOOL LCGHSearchIsIdentifierChar(unichar c) {
    return LCGHSearchIsASCIIAlphanumeric(c) || c == '-' || c == '_';
}

/// YES when `needle` (a bundle ID) occurs in `haystack` as a whole
/// identifier, not as a substring of a longer one: a description
/// naming com.example.application or com.example.app.beta must not
/// count as naming com.example.app — that is the strongest scoring
/// signal, so a substring false positive can rank the wrong repo
/// first. A trailing/leading dot only disqualifies when an
/// identifier character sits beyond it, so "Bundle ID:
/// com.example.app." (sentence punctuation) still counts.
static BOOL LCGHSearchContainsIdentifier(NSString *haystack,
                                         NSString *needle) {
    if (!haystack.length || !needle.length) {
        return NO;
    }
    NSRange search = NSMakeRange(0, haystack.length);
    while (search.length) {
        NSRange found = [haystack rangeOfString:needle
                                        options:NSCaseInsensitiveSearch
                                          range:search];
        if (found.location == NSNotFound) {
            return NO;
        }
        BOOL beforeOK = YES;
        BOOL afterOK = YES;
        if (found.location > 0) {
            unichar c = [haystack characterAtIndex:found.location - 1];
            if (LCGHSearchIsIdentifierChar(c) ||
                (c == '.' && found.location >= 2 &&
                 LCGHSearchIsIdentifierChar(
                     [haystack characterAtIndex:found.location - 2]))) {
                beforeOK = NO;
            }
        }
        NSUInteger end = NSMaxRange(found);
        if (end < haystack.length) {
            unichar c = [haystack characterAtIndex:end];
            if (LCGHSearchIsIdentifierChar(c) ||
                (c == '.' && end + 1 < haystack.length &&
                 LCGHSearchIsIdentifierChar(
                     [haystack characterAtIndex:end + 1]))) {
                afterOK = NO;
            }
        }
        if (beforeOK && afterOK) {
            return YES;
        }
        NSUInteger next = found.location + 1;
        if (next >= haystack.length) {
            return NO;
        }
        search = NSMakeRange(next, haystack.length - next);
    }
    return NO;
}

/// YES when the app name occurs in the description as a name, not
/// inside a longer ASCII word ("Go" in "going", "My App" in
/// "My Application"). The boundary check only applies where both
/// edge characters are ASCII alphanumeric, so CJK names still match
/// inside a longer CJK description, where containment is meaningful.
static BOOL LCGHSearchContainsName(NSString *haystack, NSString *needle) {
    if (!haystack.length || !needle.length) {
        return NO;
    }
    BOOL firstASCII = LCGHSearchIsASCIIAlphanumeric(
        [needle characterAtIndex:0]);
    BOOL lastASCII = LCGHSearchIsASCIIAlphanumeric(
        [needle characterAtIndex:needle.length - 1]);
    NSRange search = NSMakeRange(0, haystack.length);
    while (search.length) {
        NSRange found = [haystack rangeOfString:needle
                                        options:NSCaseInsensitiveSearch
                                          range:search];
        if (found.location == NSNotFound) {
            return NO;
        }
        BOOL beforeOK = !(firstASCII && found.location > 0 &&
            LCGHSearchIsASCIIAlphanumeric(
                [haystack characterAtIndex:found.location - 1]));
        NSUInteger end = NSMaxRange(found);
        BOOL afterOK = !(lastASCII && end < haystack.length &&
            LCGHSearchIsASCIIAlphanumeric(
                [haystack characterAtIndex:end]));
        if (beforeOK && afterOK) {
            return YES;
        }
        NSUInteger next = found.location + 1;
        if (next >= haystack.length) {
            return NO;
        }
        search = NSMakeRange(next, haystack.length - next);
    }
    return NO;
}

/// Lowercase alphanumeric-only form, so "My App", "my-app" and
/// "MyApp" compare equal. Same rule the bind picker already uses.
static NSString *LCGHSearchNormalizedName(NSString *name) {
    NSString *text = LCGHSearchSafeString(name).lowercaseString;
    if (!text.length) {
        return @"";
    }
    NSCharacterSet *keep = [NSCharacterSet alphanumericCharacterSet];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([keep characterIsMember:c]) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

/// A keyword is searchable when it carries at least two
/// normalized characters, or a short symbolic name the
/// alphanumeric normalization would erase ("C++", "C#":
/// normalized "c", but a real search term). A lone letter
/// or pure punctuation is not.
static BOOL LCGHSearchKeywordIsMeaningful(NSString *text) {
    NSString *normalized = LCGHSearchNormalizedName(text);
    if (normalized.length >= 2) {
        return YES;
    }
    return normalized.length == 1 && text.length >= 2;
}

#pragma mark - Queries

/// Collapse every whitespace run (tabs/newlines included — a
/// literal-space check let "a\tfork:false" through) to one
/// space, and cap the length: GitHub rejects over-long queries
/// outright, so an absurd name must degrade, not fail the search.
static NSString *LCGHSearchCollapsedQueryText(NSString *text) {
    NSArray<NSString *> *words = [text
        componentsSeparatedByCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (NSString *word in words) {
        if (word.length) {
            [kept addObject:word];
        }
    }
    NSString *collapsed = [kept componentsJoinedByString:@" "];
    if (collapsed.length > 128) {
        NSUInteger cut = 128;
        unichar last = [collapsed characterAtIndex:cut - 1];
        if (last >= 0xD800 && last <= 0xDBFF) {
            cut--; // never split a surrogate pair
        }
        collapsed = [[collapsed substringToIndex:cut]
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
    }
    return collapsed;
}

NSString *LCUpdaterGitHubBundleIdentifierQuery(NSString *bundleIdentifier) {
    NSString *trimmed = [LCGHSearchSafeString(bundleIdentifier)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // A bundle ID without a dot is not worth a phrase search.
    // Whitelist the bundle-ID charset instead of blacklisting
    // breakouts: quotes, backslashes, whitespace and ':' (a
    // qualifier smuggled inside the phrase) all fail here.
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
            @"0123456789._-"];
    // GitHub rejects search queries over 256 characters;
    // the phrase + qualifiers overhead counts, so the
    // bundle ID itself must fit what remains (a 255-char
    // ID built a 297-char query that always failed).
    NSUInteger overhead = [@"\"\" in:name,description,readme fork:true"
        length];
    if (![trimmed containsString:@"."] ||
        trimmed.length > 256 - overhead ||
        [trimmed rangeOfCharacterFromSet:
            allowed.invertedSet].location != NSNotFound) {
        return nil;
    }
    return [NSString stringWithFormat:
        @"\"%@\" in:name,description,readme fork:true", trimmed];
}

NSString *LCUpdaterGitHubAppNameQuery(NSString *appName) {
    NSString *trimmed = LCGHSearchSafeString(appName) ?: @"";
    trimmed = [trimmed stringByReplacingOccurrencesOfString:@"\""
                                                 withString:@""];
    trimmed = [trimmed stringByReplacingOccurrencesOfString:@"\\"
                                                 withString:@""];
    trimmed = LCGHSearchCollapsedQueryText(trimmed);
    if (!LCGHSearchKeywordIsMeaningful(trimmed)) {
        return nil;
    }
    return [NSString stringWithFormat:
        @"\"%@\" in:name,description fork:true", trimmed];
}

NSURL *LCUpdaterGitHubSearchURL(NSString *query) {
    if (!query.length) {
        return nil;
    }
    NSURLComponents *components = [[NSURLComponents alloc] init];
    components.scheme = @"https";
    components.host = @"api.github.com";
    components.path = @"/search/repositories";
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"q" value:query],
        [NSURLQueryItem queryItemWithName:@"per_page" value:@"20"],
    ];
    // NSURLComponents leaves '+' literal in the query, where
    // the server decodes it as a space: a phrase like "C++"
    // would break apart (and a smuggled "+fork:true" would
    // become a qualifier). Percent-encode it explicitly.
    NSString *encoded = components.percentEncodedQuery;
    if ([encoded containsString:@"+"]) {
        components.percentEncodedQuery = [encoded
            stringByReplacingOccurrencesOfString:@"+"
                                      withString:@"%2B"];
    }
    return components.URL;
}

#pragma mark - Parsing / merging

LCUpdaterGitHubCandidate *LCUpdaterGitHubCandidateFromSearchItem(
    id item, LCUpdaterGitHubMatchVia matchedVia) {
    NSDictionary *dict = LCGHSearchSafeDictionary(item);
    if (!dict) {
        return nil;
    }
    NSString *fullName = LCGHSearchSafeString(dict[@"full_name"]);
    NSString *name = LCGHSearchSafeString(dict[@"name"]);
    NSDictionary *ownerDict = LCGHSearchSafeDictionary(dict[@"owner"]);
    NSString *owner = LCGHSearchSafeString(ownerDict[@"login"]);
    if (!owner.length || !name.length) {
        // Fall back to splitting full_name ("owner/repo").
        NSArray<NSString *> *parts = [fullName componentsSeparatedByString:@"/"];
        if (parts.count == 2 && parts[0].length && parts[1].length) {
            owner = parts[0];
            name = parts[1];
        } else {
            return nil;
        }
    }
    if (!LCGHSearchValidRepoComponent(owner, 39) ||
        !LCGHSearchValidRepoComponent(name, 100)) {
        return nil;
    }
    LCUpdaterGitHubCandidate *candidate = [[LCUpdaterGitHubCandidate alloc] init];
    candidate.owner = owner;
    candidate.repo = name;
    candidate.repoDescription = LCGHSearchSafeString(dict[@"description"]);
    NSMutableArray<NSString *> *topics = [NSMutableArray array];
    for (id topic in LCGHSearchSafeArray(dict[@"topics"]) ?: @[]) {
        NSString *text = LCGHSearchSafeString(topic);
        if (text.length) {
            [topics addObject:text];
        }
    }
    candidate.topics = topics;
    id stars = dict[@"stargazers_count"];
    // A04: integer whitelist — NSNumber only (a string/custom
    // integerValue responder is malformed metadata, not a count).
    candidate.stars = [stars isKindOfClass:[NSNumber class]]
        ? MAX(0, [(NSNumber *)stars integerValue]) : 0;
    candidate.pushedAt = LCGHSearchSafeDate(dict[@"pushed_at"])
        ?: LCGHSearchSafeDate(dict[@"updated_at"]);
    candidate.isFork = LCGHSearchSafeBool(dict[@"fork"], NO);
    candidate.isArchived = LCGHSearchSafeBool(dict[@"archived"], NO);
    candidate.matchedVia = matchedVia;
    return candidate;
}

NSArray<LCUpdaterGitHubCandidate *> *LCUpdaterMergeGitHubCandidates(
    NSArray<LCUpdaterGitHubCandidate *> *candidates) {
    NSMutableArray<LCUpdaterGitHubCandidate *> *merged = [NSMutableArray array];
    NSMutableDictionary<NSString *, LCUpdaterGitHubCandidate *> *byKey =
        [NSMutableDictionary dictionary];
    for (LCUpdaterGitHubCandidate *candidate in candidates ?: @[]) {
        if (![candidate isKindOfClass:[LCUpdaterGitHubCandidate class]] ||
            !candidate.owner.length || !candidate.repo.length) {
            continue;
        }
        NSString *key = candidate.fullName.lowercaseString;
        LCUpdaterGitHubCandidate *existing = byKey[key];
        if (!existing) {
            byKey[key] = candidate;
            [merged addObject:candidate];
            continue;
        }
        existing.matchedVia |= candidate.matchedVia;
        if (!existing.repoDescription.length) {
            existing.repoDescription = candidate.repoDescription;
        }
        if (existing.topics.count == 0) {
            existing.topics = candidate.topics;
        }
        existing.stars = MAX(existing.stars, candidate.stars);
        if (!existing.pushedAt ||
            [candidate.pushedAt compare:existing.pushedAt] == NSOrderedDescending) {
            existing.pushedAt = candidate.pushedAt ?: existing.pushedAt;
        }
        existing.isFork = existing.isFork || candidate.isFork;
        existing.isArchived = existing.isArchived || candidate.isArchived;
        existing.alreadyAdded = existing.alreadyAdded || candidate.alreadyAdded;
        // A release check done on either copy is knowledge
        // about the same repo; dropping it would re-present
        // a checked repo as unknown (or lose its IPA).
        if (candidate.releasesChecked) {
            if (!existing.releasesChecked) {
                existing.releasesChecked = YES;
                existing.hasIPAAsset = candidate.hasIPAAsset;
                existing.hasTweakAsset = candidate.hasTweakAsset;
                existing.latestIPATag = candidate.latestIPATag;
                existing.latestIPAReleaseDate =
                    candidate.latestIPAReleaseDate;
            } else {
                // Both checked: the newer IPA release wins.
                // Keeping the first copy's tag presented a
                // stale latest-IPA when the second check had
                // seen a newer release. A dateless tag only
                // replaces a missing one.
                BOOL candidateNewer =
                    candidate.hasIPAAsset &&
                    (!existing.hasIPAAsset ||
                     (candidate.latestIPAReleaseDate &&
                      (!existing.latestIPAReleaseDate ||
                       [candidate.latestIPAReleaseDate
                           compare:existing
                                       .latestIPAReleaseDate] ==
                           NSOrderedDescending)));
                if (candidateNewer &&
                    candidate.latestIPATag.length) {
                    existing.latestIPATag = candidate.latestIPATag;
                    existing.latestIPAReleaseDate =
                        candidate.latestIPAReleaseDate;
                } else if (!existing.latestIPATag.length &&
                           candidate.latestIPATag.length) {
                    // Fill a missing tag from the other copy
                    // even when its release is not newer: a
                    // checked copy whose tag/name were absent
                    // otherwise presents no latest IPA at all.
                    existing.latestIPATag = candidate.latestIPATag;
                    if (!existing.latestIPAReleaseDate) {
                        existing.latestIPAReleaseDate =
                            candidate.latestIPAReleaseDate;
                    }
                }
                existing.hasIPAAsset =
                    existing.hasIPAAsset || candidate.hasIPAAsset;
                existing.hasTweakAsset =
                    existing.hasTweakAsset || candidate.hasTweakAsset;
            }
        } else if (!existing.latestIPATag.length &&
                   candidate.latestIPATag.length) {
            existing.latestIPATag = candidate.latestIPATag;
            if (!existing.latestIPAReleaseDate) {
                existing.latestIPAReleaseDate =
                    candidate.latestIPAReleaseDate;
            }
            existing.hasIPAAsset =
                existing.hasIPAAsset || candidate.hasIPAAsset;
            existing.hasTweakAsset =
                existing.hasTweakAsset || candidate.hasTweakAsset;
        }
    }
    return merged;
}

#pragma mark - Release IPA scan

void LCUpdaterApplyGitHubReleasesToCandidate(
    LCUpdaterGitHubCandidate *candidate, NSArray *releases) {
    if (!candidate) {
        return;
    }
    // A failed/malformed fetch is not a check: nil, a
    // non-array payload, or an array with no release objects
    // leaves releasesChecked=NO (unknown), never "checked, no
    // IPA" (global review 2026-12-26). An empty array is a
    // genuine no-releases answer and does mark the check.
    NSArray *releaseList = LCGHSearchSafeArray(releases);
    if (!releaseList) {
        return;
    }
    if (releaseList.count > 0) {
        BOOL anyReleaseObject = NO;
        for (id item in releaseList) {
            NSDictionary *release = LCGHSearchSafeDictionary(item);
            // An empty/junk dictionary is not a release
            // object either: a real one carries at least one
            // of these keys with a well-typed value. Junk
            // values (tag_name:@42, assets:@"x") previously
            // marked the repo checked-with-no-IPA.
            if (LCGHSearchSafeString(release[@"tag_name"]).length ||
                LCGHSearchSafeString(release[@"name"]).length ||
                LCGHSearchSafeArray(release[@"assets"]) ||
                [release[@"draft"] isKindOfClass:[NSNumber class]] ||
                LCGHSearchSafeDate(release[@"published_at"])) {
                anyReleaseObject = YES;
                break;
            }
        }
        if (!anyReleaseObject) {
            return;
        }
    }
    candidate.releasesChecked = YES;
    candidate.hasIPAAsset = NO;
    candidate.hasTweakAsset = NO;
    candidate.latestIPATag = nil;
    candidate.latestIPAReleaseDate = nil;
    for (id item in LCGHSearchSafeArray(releases) ?: @[]) {
        NSDictionary *release = LCGHSearchSafeDictionary(item);
        if (!release) {
            continue;
        }
        // Malformed draft (present, non-bool type) counts as draft.
        if (LCGHSearchSafeBool(release[@"draft"],
                               release[@"draft"] != nil)) {
            continue;
        }
        // A malformed prerelease value counts as prerelease,
        // never stable (same rule as draft above).
        BOOL isPrerelease = LCGHSearchSafeBool(
            release[@"prerelease"], release[@"prerelease"] != nil);
        BOOL hasIPA = NO;
        for (id assetObj in LCGHSearchSafeArray(release[@"assets"]) ?: @[]) {
            NSDictionary *asset = LCGHSearchSafeDictionary(assetObj);
            NSString *assetName =
                LCGHSearchSafeString(asset[@"name"]).lowercaseString;
            if ([assetName hasSuffix:@".ipa"] ||
                [assetName hasSuffix:@".tipa"]) {
                hasIPA = YES;
            } else if ([assetName hasSuffix:@".dylib"] ||
                       [assetName hasSuffix:@".deb"]) {
                candidate.hasTweakAsset = YES;
            }
        }
        // latestIPATag names what binding would install, and
        // install selection is stable-only: a prerelease IPA
        // must not become the displayed "latest" while the
        // stable release below it is what actually installs.
        // Tweak assets still count from prereleases (the
        // tweak import picker lists them). Keep scanning so
        // a stable IPA under a prerelease is found.
        if (!hasIPA || isPrerelease || candidate.hasIPAAsset) {
            // Keep scanning past the first IPA release: a tweak
            // asset in an older release still makes this repo
            // importable as a tweak (Issue #30).
            continue;
        }
        // Releases arrive newest-first; the first IPA-bearing one is
        // the latest installable release.
        candidate.hasIPAAsset = YES;
        NSString *tag = LCGHSearchSafeString(release[@"tag_name"]);
        candidate.latestIPATag = tag.length
            ? tag : LCGHSearchSafeString(release[@"name"]);
        candidate.latestIPAReleaseDate =
            LCGHSearchSafeDate(release[@"published_at"]);
    }
}

#pragma mark - Scoring

void LCUpdaterScoreGitHubCandidate(LCUpdaterGitHubCandidate *candidate,
                                   NSString *appName,
                                   NSString *bundleIdentifier,
                                   NSDate *now) {
    if (!candidate) {
        return;
    }
    double score = 0;
    LCUpdaterGitHubCandidateReason reasons = LCUpdaterGitHubCandidateReasonNone;

    NSString *bundleID = [LCGHSearchSafeString(bundleIdentifier)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *description = candidate.repoDescription ?: @"";
    BOOL bundleInMetadata = NO;
    if (bundleID.length) {
        if (LCGHSearchContainsIdentifier(description, bundleID) ||
            LCGHSearchContainsIdentifier(candidate.repo, bundleID)) {
            bundleInMetadata = YES;
        } else {
            for (id topic in candidate.topics ?: @[]) {
                if ([topic isKindOfClass:[NSString class]] &&
                    [topic caseInsensitiveCompare:bundleID] == NSOrderedSame) {
                    bundleInMetadata = YES;
                    break;
                }
            }
        }
    }
    if (bundleInMetadata) {
        // The strongest signal there is: the repo names this exact app.
        score += 45;
        reasons |= LCUpdaterGitHubCandidateReasonBundleIdentifierInMetadata;
    } else if (candidate.matchedVia & LCUpdaterGitHubMatchViaBundleIdentifier) {
        // Matched the bundle-ID phrase somewhere GitHub searched but
        // did not return (the README) — real, but unverifiable here.
        score += 25;
        reasons |= LCUpdaterGitHubCandidateReasonBundleIdentifierInReadme;
    }

    NSString *wantedName = LCGHSearchNormalizedName(appName);
    NSString *repoName = LCGHSearchNormalizedName(candidate.repo);
    if (wantedName.length && repoName.length) {
        if ([repoName isEqualToString:wantedName]) {
            score += 35;
            reasons |= LCUpdaterGitHubCandidateReasonExactName;
        } else if (MIN(wantedName.length, repoName.length) >= 4 &&
                   ([repoName containsString:wantedName] ||
                    [wantedName containsString:repoName])) {
            // Containment with a very short contained side is noise,
            // not similarity: app "App" vs repo "Apple", repo "my"
            // inside app "MyApp Pro". Exact matches above are
            // unaffected, so short-named apps still rank.
            score += 20;
            reasons |= LCUpdaterGitHubCandidateReasonSimilarName;
        }
    }
    NSString *trimmedAppName = [LCGHSearchSafeString(appName)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!(reasons & LCUpdaterGitHubCandidateReasonExactName) &&
        trimmedAppName.length &&
        LCGHSearchContainsName(description, trimmedAppName)) {
        score += 10;
        reasons |= LCUpdaterGitHubCandidateReasonNameInDescription;
    }

    if (candidate.releasesChecked) {
        if (candidate.hasIPAAsset) {
            // Binding is only useful if there is something to install.
            score += 25;
            reasons |= LCUpdaterGitHubCandidateReasonHasIPA;
        } else {
            score -= 15;
            reasons |= LCUpdaterGitHubCandidateReasonNoIPA;
        }
        if (candidate.hasTweakAsset) {
            // No score change: a tweak asset does not make the
            // repo a better app binding, it only offers the
            // import-as-tweak route in the confirm dialog.
            reasons |= LCUpdaterGitHubCandidateReasonHasTweak;
        }
    }

    // Stars: log scale, capped — popularity breaks ties, it must not
    // outvote identity signals. 10★≈2.6, 100★≈5, 1k★≈7.5, 10k★=10.
    if (candidate.stars > 0) {
        score += MIN(10.0, log10((double)candidate.stars + 1.0) * 2.5);
    }

    NSDate *reference = now ?: [NSDate date];
    NSDate *activity = candidate.latestIPAReleaseDate ?: candidate.pushedAt;
    if (activity) {
        NSTimeInterval age = [reference timeIntervalSinceDate:activity];
        const NSTimeInterval day = 24 * 60 * 60;
        if (age <= 30 * day) {
            score += 8;
            reasons |= LCUpdaterGitHubCandidateReasonRecentlyUpdated;
        } else if (age <= 180 * day) {
            score += 5;
            reasons |= LCUpdaterGitHubCandidateReasonRecentlyUpdated;
        } else if (age <= 365 * day) {
            score += 3;
        } else if (age <= 2 * 365 * day) {
            score += 1;
        }
    }

    if (candidate.isFork) {
        score -= 8;
        reasons |= LCUpdaterGitHubCandidateReasonFork;
    }
    if (candidate.isArchived) {
        score -= 20;
        reasons |= LCUpdaterGitHubCandidateReasonArchived;
    }
    if (candidate.alreadyAdded) {
        reasons |= LCUpdaterGitHubCandidateReasonAlreadyAdded;
    }

    candidate.score = (NSInteger)lround(MIN(100.0, MAX(0.0, score)));
    candidate.reasons = reasons;
}

NSArray<LCUpdaterGitHubCandidate *> *LCUpdaterRankGitHubCandidates(
    NSArray<LCUpdaterGitHubCandidate *> *candidates,
    NSString *appName,
    NSString *bundleIdentifier,
    NSDate *now,
    NSInteger minimumScore,
    NSUInteger limit) {
    NSMutableArray<LCUpdaterGitHubCandidate *> *ranked = [NSMutableArray array];
    for (LCUpdaterGitHubCandidate *candidate in candidates ?: @[]) {
        if (![candidate isKindOfClass:[LCUpdaterGitHubCandidate class]]) {
            continue;
        }
        LCUpdaterScoreGitHubCandidate(candidate, appName, bundleIdentifier, now);
        if (candidate.score >= minimumScore) {
            [ranked addObject:candidate];
        }
    }
    [ranked sortUsingComparator:^NSComparisonResult(
        LCUpdaterGitHubCandidate *a, LCUpdaterGitHubCandidate *b) {
        if (a.score != b.score) {
            return a.score > b.score ? NSOrderedAscending : NSOrderedDescending;
        }
        if (a.stars != b.stars) {
            return a.stars > b.stars ? NSOrderedAscending : NSOrderedDescending;
        }
        NSDate *aDate = a.pushedAt ?: [NSDate distantPast];
        NSDate *bDate = b.pushedAt ?: [NSDate distantPast];
        return [bDate compare:aDate];
    }];
    if (limit > 0 && ranked.count > limit) {
        [ranked removeObjectsInRange:NSMakeRange(limit, ranked.count - limit)];
    }
    return ranked;
}

#pragma mark - Tweak search

NSString *LCUpdaterGitHubExactRepoFromInput(NSString *input) {
    NSString *text = [LCGHSearchSafeString(input)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) {
        return nil;
    }
    NSString *lower = text.lowercaseString;
    BOOL wasURL = NO;
    // SSH clone forms: git@github.com:owner/repo.git and
    // ssh://git@github.com/owner/repo.git (git:// likewise),
    // including explicit-port spellings
    // (ssh://git@github.com:22/owner/repo, and the
    // ssh.github.com:443 firewall bypass host).
    for (NSString *prefix in @[@"git@github.com:",
                               @"ssh://git@github.com/",
                               @"ssh://git@github.com:22/",
                               @"ssh://git@ssh.github.com/",
                               @"ssh://git@ssh.github.com:443/",
                               @"git://github.com/"]) {
        if ([lower hasPrefix:prefix]) {
            text = [text substringFromIndex:prefix.length];
            wasURL = YES;
            break;
        }
    }
    if (!wasURL) {
        // Any other explicit SSH port:
        // ssh://git@github.com:<digits>/owner/repo.
        for (NSString *hostPrefix in
             @[@"ssh://git@github.com:",
               @"ssh://git@ssh.github.com:"]) {
            if (![lower hasPrefix:hostPrefix]) {
                continue;
            }
            NSUInteger i = hostPrefix.length;
            while (i < text.length &&
                   [text characterAtIndex:i] >= '0' &&
                   [text characterAtIndex:i] <= '9') {
                i++;
            }
            if (i > hostPrefix.length && i < text.length &&
                [text characterAtIndex:i] == '/') {
                text = [text substringFromIndex:i + 1];
                wasURL = YES;
            }
            break;
        }
    }
    if (!wasURL) {
        // Strip a github.com URL down to owner/repo.
        for (NSString *prefix in @[@"https://www.github.com/",
                                   @"http://www.github.com/",
                                   @"https://github.com/",
                                   @"http://github.com/",
                                   @"www.github.com/",
                                   @"github.com/"]) {
            if ([lower hasPrefix:prefix]) {
                text = [text substringFromIndex:prefix.length];
                wasURL = YES;
                break;
            }
        }
    }
    // Copied URLs carry query/fragment ("?tab=readme",
    // "#readme"); neither is part of the repo path. A
    // bare "owner/repo?tab=readme" paste is the same
    // repo, so strip either way — what remains still
    // has to validate as exactly owner/repo below.
    NSRange query = [text rangeOfCharacterFromSet:
        [NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    if (query.location != NSNotFound) {
        text = [text substringToIndex:query.location];
    }
    // A trailing slash is how repo URLs are usually copied.
    while ([text hasSuffix:@"/"]) {
        text = [text substringToIndex:text.length - 1];
    }
    NSArray<NSString *> *parts =
        [text componentsSeparatedByString:@"/"];
    if (wasURL && parts.count > 2) {
        // Repo subpage URL (".../tree/main",
        // ".../releases/tag/v1"): the repo is the first two
        // components, but only when the third names a known
        // repo subpage — an unknown third component is not
        // a repo URL we recognise, and guessing would fetch
        // the wrong repo.
        static NSSet<NSString *> *subpages;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            subpages = [NSSet setWithArray:@[
                @"tree", @"blob", @"raw", @"blame", @"edit",
                @"releases", @"issues", @"pull", @"pulls",
                @"actions", @"wiki", @"commits", @"commit",
                @"branches", @"tags", @"compare", @"discussions",
                @"security", @"insights", @"pulse", @"graphs",
                @"network", @"stargazers", @"watchers", @"forks",
                @"labels", @"milestones", @"projects", @"packages",
                @"environments", @"deployments", @"settings",
                @"find", @"search", @"archive", @"new",
            ]];
        });
        if (![subpages containsObject:parts[2].lowercaseString]) {
            return nil;
        }
        parts = [parts subarrayWithRange:NSMakeRange(0, 2)];
        text = [parts componentsJoinedByString:@"/"];
    }
    // ".git" is the clone-URL suffix only in URL form; a
    // bare "owner/foo.git" may be a repo literally named
    // foo.git, and stripping it would fetch the wrong repo.
    if (wasURL && [text.lowercaseString hasSuffix:@".git"]) {
        text = [text substringToIndex:text.length - 4];
        while ([text hasSuffix:@"/"]) {
            text = [text substringToIndex:text.length - 1];
        }
        parts = [text componentsSeparatedByString:@"/"];
    }
    if (parts.count != 2 ||
        !LCGHSearchValidRepoComponent(parts[0], 39) ||
        !LCGHSearchValidRepoComponent(parts[1], 100)) {
        return nil;
    }
    return [NSString stringWithFormat:@"%@/%@", parts[0], parts[1]];
}

/// Keyword text safe to embed in a GitHub search query. The
/// first tweak query embeds it unquoted (AND of terms), so a
/// qualifier token in the keyword ("fork:true", "user:evil",
/// "-topic:livecontainer", "stars:>1000") would override the
/// query's own constraints, and OR/AND/NOT or parentheses
/// would regroup it. Drop qualifier/operator tokens, strip
/// grouping parentheses; plain terms pass through.
static BOOL LCGHSearchSegmentIsQualifier(NSString *segment) {
    // Qualifier shape: optional '-'/'+' operator, name, ':'
    // — the name starts with a letter and stays in GitHub's
    // qualifier charset (letters, digits, '-', '_'). A
    // pure-numeric name ("12:30", "3:16") is a plain term,
    // not a qualifier; dropping it lost the keyword word.
    NSString *body = segment;
    while ([body hasPrefix:@"-"] || [body hasPrefix:@"+"]) {
        body = [body substringFromIndex:1];
    }
    NSRange colon = [body rangeOfString:@":"];
    if (colon.location == NSNotFound || colon.location == 0) {
        return NO;
    }
    NSString *name = [body substringToIndex:colon.location];
    unichar first = [name characterAtIndex:0];
    if (!((first >= 'A' && first <= 'Z') ||
          (first >= 'a' && first <= 'z'))) {
        return NO;
    }
    NSCharacterSet *qualifierChars = [NSCharacterSet
        characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            @"abcdefghijklmnopqrstuvwxyz0123456789-_"];
    return [name rangeOfCharacterFromSet:
        qualifierChars.invertedSet].location == NSNotFound;
}

static NSString *LCGHSearchSanitizedKeyword(NSString *keyword) {
    NSString *text = LCGHSearchSafeString(keyword) ?: @"";
    text = [text stringByReplacingOccurrencesOfString:@"\""
                                           withString:@""];
    text = [text stringByReplacingOccurrencesOfString:@"\\"
                                           withString:@""];
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (NSString *token in [text
             componentsSeparatedByCharactersInSet:
                 [NSCharacterSet
                     whitespaceAndNewlineCharacterSet]]) {
        if (!token.length) {
            continue;
        }
        NSString *word = [[token
            stringByReplacingOccurrencesOfString:@"("
                                      withString:@""]
            stringByReplacingOccurrencesOfString:@")"
                                      withString:@""];
        if (!word.length) {
            continue;
        }
        // '+' can separate terms at the query-encoding layer
        // ("x+fork:true" would reach GitHub as the qualifier
        // "fork:true"), so qualifier/operator segments
        // behind a '+' drop. But '+' is also literal in
        // names ("C++"): splitting on every '+' degraded it
        // to "C" and lost the keyword. Drop only the
        // offending segments and reassemble the rest with
        // their pluses ("C++" stays "C++", "grid+fork:true"
        // becomes "grid").
        NSMutableArray<NSString *> *segments =
            [NSMutableArray array];
        for (NSString *segment in
             [word componentsSeparatedByString:@"+"]) {
            if ([segment caseInsensitiveCompare:@"OR"] ==
                    NSOrderedSame ||
                [segment caseInsensitiveCompare:@"AND"] ==
                    NSOrderedSame ||
                [segment caseInsensitiveCompare:@"NOT"] ==
                    NSOrderedSame ||
                LCGHSearchSegmentIsQualifier(segment)) {
                continue;
            }
            [segments addObject:segment];
        }
        word = [segments componentsJoinedByString:@"+"];
        // A leading '-'/'+' is a search operator, not part
        // of a term.
        while ([word hasPrefix:@"-"] || [word hasPrefix:@"+"]) {
            word = [word substringFromIndex:1];
        }
        if (word.length &&
            [word caseInsensitiveCompare:@"OR"] != NSOrderedSame &&
            [word caseInsensitiveCompare:@"AND"] != NSOrderedSame &&
            [word caseInsensitiveCompare:@"NOT"] != NSOrderedSame) {
            [kept addObject:word];
        }
    }
    return LCGHSearchCollapsedQueryText(
        [kept componentsJoinedByString:@" "]);
}

NSArray<NSString *> *LCUpdaterGitHubTweakQueries(NSString *keyword) {
    NSString *trimmed = LCGHSearchSanitizedKeyword(keyword);
    NSString *base = @"archived:false fork:false";
    if (!LCGHSearchKeywordIsMeaningful(trimmed)) {
        // Browse mode: no keyword, just LiveContainer tweaks.
        return @[
            [NSString stringWithFormat:
                @"topic:livecontainer %@", base],
            [NSString stringWithFormat:
                @"\"LiveContainer tweak\" in:name,description %@",
                base],
        ];
    }
    return @[
        [NSString stringWithFormat:
            @"topic:livecontainer %@ in:name,description %@",
            trimmed, base],
        [NSString stringWithFormat:
            @"\"%@\" livecontainer in:name,description %@",
            trimmed, base],
        [NSString stringWithFormat:
            @"\"%@\" tweak in:name,description stars:>=3 %@",
            trimmed, base],
    ];
}

static void LCGHScoreTweakCandidate(
    LCUpdaterGitHubCandidate *candidate, NSString *keyword,
    NSDate *now) {
    double score = 0;
    LCUpdaterGitHubCandidateReason reasons =
        LCUpdaterGitHubCandidateReasonNone;
    if (candidate.matchedVia & LCUpdaterGitHubMatchViaExactRepo) {
        score += 50;
        reasons |= LCUpdaterGitHubCandidateReasonExactRepo;
    }
    if (candidate.matchedVia & LCUpdaterGitHubMatchViaTopic) {
        score += 15;
        reasons |= LCUpdaterGitHubCandidateReasonLiveContainer;
    }
    NSString *description = candidate.repoDescription ?: @"";
    // Guard the repo name: messaging nil for an NSRange
    // returns location 0, which reads as "found".
    BOOL mentionsLC =
        (candidate.repo.length &&
         [candidate.repo rangeOfString:@"livecontainer"
                               options:NSCaseInsensitiveSearch].location !=
             NSNotFound) ||
        [description rangeOfString:@"livecontainer"
                           options:NSCaseInsensitiveSearch].location !=
            NSNotFound;
    if (!mentionsLC) {
        for (id topic in candidate.topics ?: @[]) {
            if ([topic isKindOfClass:[NSString class]] &&
                [topic caseInsensitiveCompare:@"livecontainer"] ==
                    NSOrderedSame) {
                mentionsLC = YES;
                break;
            }
        }
    }
    if (mentionsLC) {
        score += 20;
        reasons |= LCUpdaterGitHubCandidateReasonLiveContainer;
    }
    NSString *wanted = LCGHSearchNormalizedName(keyword);
    NSString *repoName = LCGHSearchNormalizedName(candidate.repo);
    if (wanted.length && repoName.length) {
        if ([repoName isEqualToString:wanted]) {
            score += 30;
            reasons |= LCUpdaterGitHubCandidateReasonExactName;
        } else if (MIN(wanted.length, repoName.length) >= 3 &&
                   ([repoName containsString:wanted] ||
                    [wanted containsString:repoName])) {
            score += 18;
            reasons |= LCUpdaterGitHubCandidateReasonSimilarName;
        } else if (LCGHSearchContainsName(description, keyword)) {
            score += 8;
            reasons |=
                LCUpdaterGitHubCandidateReasonNameInDescription;
        }
    }
    if (candidate.releasesChecked) {
        if (candidate.hasTweakAsset) {
            // Installable beats merely topical.
            score += 30;
            reasons |= LCUpdaterGitHubCandidateReasonHasTweak;
        } else if (!candidate.hasIPAAsset) {
            score -= 10;
            reasons |= LCUpdaterGitHubCandidateReasonNoIPA;
        }
    }
    if (candidate.stars > 0) {
        score += MIN(12.0, log10((double)candidate.stars + 1.0) * 3.0);
    }
    NSDate *reference = now ?: [NSDate date];
    if (candidate.pushedAt) {
        NSTimeInterval age =
            [reference timeIntervalSinceDate:candidate.pushedAt];
        const NSTimeInterval day = 24 * 60 * 60;
        if (age <= 90 * day) {
            score += 8;
            reasons |=
                LCUpdaterGitHubCandidateReasonRecentlyUpdated;
        } else if (age <= 365 * day) {
            score += 5;
            reasons |=
                LCUpdaterGitHubCandidateReasonRecentlyUpdated;
        } else if (age <= 2 * 365 * day) {
            score += 2;
        }
    }
    if (candidate.isFork) {
        reasons |= LCUpdaterGitHubCandidateReasonFork;
    }
    if (candidate.isArchived) {
        reasons |= LCUpdaterGitHubCandidateReasonArchived;
    }
    candidate.score = (NSInteger)lround(MIN(100.0, MAX(0.0, score)));
    candidate.reasons = reasons;
}

NSArray<LCUpdaterGitHubCandidate *> *
LCUpdaterRankGitHubTweakCandidates(
    NSArray<LCUpdaterGitHubCandidate *> *candidates,
    NSString *keyword, NSDate *now, NSUInteger limit) {
    NSDate *reference = now ?: [NSDate date];
    NSMutableArray<LCUpdaterGitHubCandidate *> *ranked =
        [NSMutableArray array];
    for (LCUpdaterGitHubCandidate *candidate in candidates ?: @[]) {
        if (![candidate isKindOfClass:
                [LCUpdaterGitHubCandidate class]]) {
            continue;
        }
        BOOL exact = (candidate.matchedVia &
                      LCUpdaterGitHubMatchViaExactRepo) != 0;
        if (!exact && (candidate.isArchived || candidate.isFork)) {
            continue;
        }
        if (!exact && candidate.stars < 3 && candidate.pushedAt &&
            [reference timeIntervalSinceDate:candidate.pushedAt] >
                2.0 * 365 * 24 * 60 * 60) {
            // Stale and unstarred: noise, not a tweak anyone
            // maintains. Unknown pushedAt is kept (unknown
            // is not stale).
            continue;
        }
        LCGHScoreTweakCandidate(candidate, keyword, reference);
        [ranked addObject:candidate];
    }
    [ranked sortUsingComparator:^NSComparisonResult(
        LCUpdaterGitHubCandidate *a, LCUpdaterGitHubCandidate *b) {
        BOOL aExact = (a.matchedVia &
                       LCUpdaterGitHubMatchViaExactRepo) != 0;
        BOOL bExact = (b.matchedVia &
                       LCUpdaterGitHubMatchViaExactRepo) != 0;
        if (aExact != bExact) {
            return aExact ? NSOrderedAscending : NSOrderedDescending;
        }
        if (a.score != b.score) {
            return a.score > b.score ? NSOrderedAscending
                                     : NSOrderedDescending;
        }
        if (a.stars != b.stars) {
            return a.stars > b.stars ? NSOrderedAscending
                                     : NSOrderedDescending;
        }
        NSDate *aDate = a.pushedAt ?: [NSDate distantPast];
        NSDate *bDate = b.pushedAt ?: [NSDate distantPast];
        return [bDate compare:aDate];
    }];
    if (limit > 0 && ranked.count > limit) {
        [ranked removeObjectsInRange:
            NSMakeRange(limit, ranked.count - limit)];
    }
    return ranked;
}
