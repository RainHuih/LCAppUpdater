// LCAppUpdater — locked (paid) JSON source unlock protocol.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUnlockPolicy.h"

#include <string.h>

static BOOL LCUpdaterLockValueIsTrue(id value) {
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value boolValue];
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *text = [(NSString *)value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
        return [text isEqualToString:@"1"] || [text isEqualToString:@"true"] ||
               [text isEqualToString:@"yes"];
    }
    return NO;
}

BOOL LCUpdaterUDIDIsValid(NSString *udid) {
    NSString *trimmed = [udid stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSUInteger length = trimmed.length;
    if (length != 40 && length != 25) {
        return NO;
    }
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [trimmed characterAtIndex:i];
        if (length == 25 && i == 8) {
            if (c != '-') {
                return NO;
            }
            continue;
        }
        BOOL hex = (c >= '0' && c <= '9') ||
                   (c >= 'a' && c <= 'f') ||
                   (c >= 'A' && c <= 'F');
        if (!hex) {
            return NO;
        }
    }
    return YES;
}

BOOL LCUpdaterSourceAppIsLocked(NSDictionary *appDictionary) {
    if (![appDictionary isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    for (NSString *key in @[@"lock", @"locked", @"islock", @"isLocked", @"is_locked"]) {
        if (appDictionary[key] != nil) {
            return LCUpdaterLockValueIsTrue(appDictionary[key]);
        }
    }
    return NO;
}

static NSString *LCUpdaterTrimmed(NSString *value) {
    return [value isKindOfClass:[NSString class]]
        ? [value stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
}

BOOL LCUpdaterURLIsHTTPS(NSURL *url) {
    return [url.scheme.lowercaseString isEqualToString:@"https"] &&
           url.host.length > 0;
}

BOOL LCUpdaterPayURLIsAllowed(NSURL *url) {
    return LCUpdaterURLIsHTTPS(url);
}

NSString *LCUpdaterUnlockAuthorizationKey(NSURL *url) {
    if (!LCUpdaterURLIsHTTPS(url)) {
        return nil;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components || components.percentEncodedUser.length ||
        components.percentEncodedPassword.length) {
        // Userinfo is never part of an authorization identity (and
        // must not be copied into the unlocked-sources list).
        return nil;
    }
    NSString *host = url.host.lowercaseString;
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    if (host.length == 0) {
        return nil;
    }
    NSMutableString *key =
        [NSMutableString stringWithFormat:@"unlock:v1:https://%@", host];
    NSInteger port = components.port.integerValue;
    if (port > 0 && port != 443) {
        [key appendFormat:@":%ld", (long)port];
    }
    NSString *path = components.percentEncodedPath ?: @"";
    [key appendString:path.length ? path : @"/"];
    NSString *query = components.percentEncodedQuery ?: @"";
    if (query.length) {
        [key appendFormat:@"?%@", query];
    }
    return key;
}

/// Strict query-value encoding: only RFC 3986 unreserved characters
/// stay literal. NSURLQueryItem leaves '+' literal, which PHP (the
/// usual unlock.php backend) decodes as a space, corrupting codes
/// and UDIDs that contain it; '&', '=', '#', '%' and friends must
/// not break out of the value either.
static NSString *LCUpdaterStrictQueryEncode(NSString *value) {
    NSData *bytes = [value dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *raw = bytes.bytes;
    NSMutableString *out = [NSMutableString stringWithCapacity:bytes.length];
    for (NSUInteger i = 0; i < bytes.length; i++) {
        unsigned char c = raw[i];
        BOOL unreserved = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                          (c >= '0' && c <= '9') || c == '-' || c == '.' ||
                          c == '_' || c == '~';
        if (unreserved) {
            [out appendFormat:@"%c", c];
        } else {
            [out appendFormat:@"%%%02X", c];
        }
    }
    return out;
}

/// Query items split on BOTH '&' and ';': PHP backends
/// (the usual unlock.php) accept ';' as an argument
/// separator, so "?a=1;udid=OLD" carries a udid item the
/// '&'-only split kept verbatim — the stale value then
/// shadowed the appended one, and the cleartext-UDID
/// guard never saw it at all.
static NSArray<NSString *> *LCUpdaterQueryItemsSplit(
    NSString *query) {
    return [query componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"&;"]];
}

/// Query string with the named items set to the given (raw) values:
/// existing items keep their order and encoding, a named item's
/// value is replaced (duplicates collapse to the first), missing
/// names append in the order given. Names match case-insensitively
/// after percent-decoding the stored name.
static NSString *LCUpdaterQueryBySettingItems(NSString *query,
                                              NSArray<NSString *> *names,
                                              NSDictionary<NSString *, NSString *> *values) {
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    NSMutableSet<NSString *> *written = [NSMutableSet set];
    for (NSString *item in LCUpdaterQueryItemsSplit(query)) {
        if (item.length == 0) {
            continue;
        }
        NSString *rawName = [item componentsSeparatedByString:@"="].firstObject ?: @"";
        NSString *name = [rawName stringByRemovingPercentEncoding] ?: rawName;
        NSString *match = nil;
        for (NSString *candidate in names) {
            if ([name caseInsensitiveCompare:candidate] == NSOrderedSame) {
                match = candidate;
                break;
            }
        }
        if (!match) {
            [items addObject:item];
        } else if (![written containsObject:match]) {
            [written addObject:match];
            [items addObject:[NSString stringWithFormat:@"%@=%@",
                match, LCUpdaterStrictQueryEncode(values[match] ?: @"")]];
        }
        // Later duplicates of a set item are dropped.
    }
    for (NSString *name in names) {
        if (![written containsObject:name]) {
            [items addObject:[NSString stringWithFormat:@"%@=%@",
                name, LCUpdaterStrictQueryEncode(values[name] ?: @"")]];
        }
    }
    return [items componentsJoinedByString:@"&"];
}

static NSURL *LCUpdaterURLBySettingQueryItems(NSURL *url,
                                              NSArray<NSString *> *names,
                                              NSDictionary<NSString *, NSString *> *values) {
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components) {
        return nil;
    }
    NSString *query = LCUpdaterQueryBySettingItems(
        components.percentEncodedQuery ?: @"", names, values);
    // Assemble the string directly instead of assigning
    // percentEncodedQuery: the strict %2B encoding must survive
    // verbatim, not be normalized back to a literal '+'.
    NSString *absolute = url.absoluteString ?: @"";
    NSString *fragment = @"";
    NSRange hash = [absolute rangeOfString:@"#"];
    if (hash.location != NSNotFound) {
        fragment = [absolute substringFromIndex:hash.location];
        absolute = [absolute substringToIndex:hash.location];
    }
    NSRange question = [absolute rangeOfString:@"?"];
    NSString *base = question.location == NSNotFound
        ? absolute : [absolute substringToIndex:question.location];
    return [NSURL URLWithString:
        [NSString stringWithFormat:@"%@?%@%@", base, query, fragment]];
}

NSURL *LCUpdaterURLByAppendingUDID(NSURL *url, NSString *udid) {
    NSString *trimmed = LCUpdaterTrimmed(udid);
    if (!url || trimmed.length == 0) {
        return url;
    }
    // Replace, never keep: an empty or stale udid already in the
    // configured URL must not shadow the stored device UDID.
    return LCUpdaterURLBySettingQueryItems(url, @[@"udid"],
                                           @{@"udid": trimmed}) ?: url;
}

NSURL *LCUpdaterUnlockHTTPSVariantURL(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    if (!url.host.length ||
        (![scheme isEqualToString:@"https"] &&
         ![scheme isEqualToString:@"http"])) {
        return nil;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components || components.percentEncodedUser.length ||
        components.percentEncodedPassword.length) {
        return nil;
    }
    if ([scheme isEqualToString:@"https"]) {
        return url;
    }
    components.scheme = @"https";
    if (components.port.integerValue == 80) {
        components.port = nil;
    }
    return components.URL;
}

NSString *LCUpdaterUnlockAuthorizationKeyForSourceURL(NSURL *url) {
    return LCUpdaterUnlockAuthorizationKey(
        LCUpdaterUnlockHTTPSVariantURL(url));
}

NSURL *LCUpdaterUnlockFetchURL(NSURL *url, NSString *udid) {
    NSURL *variant = LCUpdaterUnlockHTTPSVariantURL(url);
    if (!variant || LCUpdaterTrimmed(udid).length == 0) {
        return nil;
    }
    return LCUpdaterURLByAppendingUDID(variant, udid);
}


/// Names (lowercased, percent-decoded) of the query items a
/// URL carries.
static NSSet<NSString *> *LCUpdaterQueryItemNames(NSURL *url) {
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url
                 resolvingAgainstBaseURL:NO];
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    // Manual split: NSURLComponents.queryItems knows only
    // '&', missing ';'-separated udid/code items.
    for (NSString *item in LCUpdaterQueryItemsSplit(
             components.percentEncodedQuery ?: @"")) {
        if (!item.length) {
            continue;
        }
        NSString *rawName =
            [item componentsSeparatedByString:@"="].firstObject ?: @"";
        NSString *name =
            [rawName stringByRemovingPercentEncoding] ?: rawName;
        if (name.length) {
            [names addObject:name.lowercaseString];
        }
    }
    return names;
}

/// URL with the named query items removed, other items keeping
/// their order and encoding.
static NSURL *LCUpdaterURLByRemovingQueryItems(
    NSURL *url, NSSet<NSString *> *names) {
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url
                 resolvingAgainstBaseURL:NO];
    if (!components) {
        return url;
    }
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (NSString *item in LCUpdaterQueryItemsSplit(
             components.percentEncodedQuery ?: @"")) {
        if (!item.length) {
            continue;
        }
        NSString *rawName =
            [item componentsSeparatedByString:@"="].firstObject ?: @"";
        NSString *name =
            [rawName stringByRemovingPercentEncoding] ?: rawName;
        if (![names containsObject:name.lowercaseString]) {
            [kept addObject:item];
        }
    }
    NSString *absolute = url.absoluteString ?: @"";
    NSString *fragment = @"";
    NSRange hash = [absolute rangeOfString:@"#"];
    if (hash.location != NSNotFound) {
        fragment = [absolute substringFromIndex:hash.location];
        absolute = [absolute substringToIndex:hash.location];
    }
    NSRange question = [absolute rangeOfString:@"?"];
    NSString *base = question.location == NSNotFound
        ? absolute : [absolute substringToIndex:question.location];
    NSString *query = [kept componentsJoinedByString:@"&"];
    return [NSURL URLWithString:query.length
        ? [NSString stringWithFormat:@"%@?%@%@", base, query, fragment]
        : [NSString stringWithFormat:@"%@%@", base, fragment]] ?: url;
}

NSURL * _Nullable LCUpdaterSafeFetchURLForConfiguredSourceURL(
    NSURL * _Nullable url) {
    if (!url) {
        return nil;
    }
    NSSet<NSString *> *names = LCUpdaterQueryItemNames(url);
    if (![names containsObject:@"udid"] &&
        ![names containsObject:@"code"]) {
        return url;
    }
    if (LCUpdaterURLIsHTTPS(url)) {
        return url;
    }
    // A configured URL embedding ?udid=/?code= fetched verbatim
    // over http sends the device UDID (or an unlock code) in
    // cleartext, authorization or not. Upgrade to https with
    // the query intact; when that is impossible, strip the
    // sensitive items rather than sending them in clear.
    NSURL *variant = LCUpdaterUnlockHTTPSVariantURL(url);
    if (variant) {
        return variant;
    }
    return LCUpdaterURLByRemovingQueryItems(
        url, [NSSet setWithObjects:@"udid", @"code", nil]);
}

BOOL LCUpdaterCachedStatusUsableForFetch(
    BOOL statusUnlockedFetch,
    NSString * _Nullable statusUnlockedUDIDHash,
    BOOL fetchUnlocked,
    NSString * _Nullable fetchUDIDHash) {
    if (statusUnlockedFetch != fetchUnlocked) {
        return NO;
    }
    if (!fetchUnlocked) {
        return YES;
    }
    return statusUnlockedUDIDHash.length > 0 &&
        fetchUDIDHash.length > 0 &&
        [statusUnlockedUDIDHash isEqualToString:fetchUDIDHash];
}

BOOL LCUpdaterUnlockRecoveryShouldMark(
    BOOL targetAppPresent,
    BOOL targetAppDownloadable,
    BOOL anyLockedAppDownloadable) {
    if (targetAppDownloadable) {
        return YES;
    }
    return !targetAppPresent && anyLockedAppDownloadable;
}

BOOL LCUpdaterUnlockPreflightPayloadIsSource(
    NSUInteger appCount,
    BOOL targetAppPresent,
    BOOL anyLockedAppPresent) {
    // Non-empty alone is not this source (a wrong variant can
    // list unrelated free apps), and a target/locked flag
    // with zero parsed apps is an empty/error payload in
    // disguise. Both legs must hold.
    return appCount > 0 &&
        (targetAppPresent || anyLockedAppPresent);
}

LCUpdaterUnlockPreflightDecision LCUpdaterUnlockPreflightDecide(
    BOOL payloadFetchable,
    BOOL payloadIsSource,
    BOOL recoveryShouldMark) {
    if (!payloadFetchable) {
        return LCUpdaterUnlockPreflightRefuseCodeUntouched;
    }
    if (recoveryShouldMark) {
        // Already authorized: never spend a second code.
        // (A recovery verdict implies a parsed target/locked
        // downloadable app, so the payload is this source by
        // construction; the source gate below guards only
        // the proceed-to-redeem path.)
        return LCUpdaterUnlockPreflightRecoveredWithoutCode;
    }
    if (!payloadIsSource) {
        return LCUpdaterUnlockPreflightRefuseCodeUntouched;
    }
    return LCUpdaterUnlockPreflightProceedToRedeem;
}

BOOL LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
    NSArray<NSDictionary *> *appFacts,
    NSString *bundleIdentifier,
    NSString *targetName,
    BOOL targetWasLockedUndownloadable,
    BOOL *outTargetPresent,
    BOOL *outAnyLockedPresent) {
    NSString *bundle = LCUpdaterTrimmed(bundleIdentifier);
    NSString *target = LCUpdaterTrimmed(targetName);
    BOOL exactPresent = NO;
    BOOL exactDownloadable = NO;
    BOOL nameOnlyPresent = NO;
    BOOL nameOnlyLockedDownloadable = NO;
    BOOL nameOnlyFreeDownloadable = NO;
    BOOL nameOnlyLockedUndownloadable = NO;
    BOOL anyLockedPresent = NO;
    BOOL anyLockedDownloadable = NO;
    for (id rawFact in appFacts ?: @[]) {
        if (![rawFact isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *fact = rawFact;
        BOOL locked = [fact[@"locked"]
            isKindOfClass:[NSNumber class]] &&
            [fact[@"locked"] boolValue];
        BOOL downloadable = [fact[@"downloadable"]
            isKindOfClass:[NSNumber class]] &&
            [fact[@"downloadable"] boolValue];
        if (locked) {
            anyLockedPresent = YES;
            if (downloadable) {
                anyLockedDownloadable = YES;
            }
        }
        NSString *appBundle =
            LCUpdaterTrimmed(fact[@"bundleIdentifier"]);
        if (appBundle.length && bundle.length &&
            [appBundle caseInsensitiveCompare:bundle] ==
                NSOrderedSame) {
            exactPresent = YES;
            if (downloadable) {
                exactDownloadable = YES;
            }
            continue;
        }
        // Name-only candidate: same name, but no bundle ID of
        // its own. A different non-blank bundle is a
        // different app that merely shares the name, and
        // even a blank-bundle name match is only consulted
        // below when no exact-bundle app is present — the
        // exact listing, still locked, outranks a same-named
        // downloadable neighbour. Among blank-bundle name
        // twins the same ambiguity applies one level down:
        // a locked, still-undownloadable listing beside a
        // free downloadable same-name listing is exactly
        // the still-locked target beside its free twin, so
        // the free listing alone never proves recovery
        // while that twin is present. A LOCKED downloadable
        // listing always proves it (lock flag kept,
        // downloadURL filled). A free downloadable listing
        // (server dropped the lock flag on unlock) proves
        // it only given the known pre-state — the target
        // the user tapped was locked and undownloadable,
        // the only state Unlock is offered in — and with
        // no locked undownloadable twin beside it: then
        // the listing the UDID fetch shows downloadable is
        // that target unlocked, and refusing to mark it
        // left the authorization unpersisted and the source
        // re-locking on every refresh.
        NSString *name = LCUpdaterTrimmed(fact[@"name"]);
        if (!appBundle.length && name.length &&
            target.length &&
            [name caseInsensitiveCompare:target] ==
                NSOrderedSame) {
            nameOnlyPresent = YES;
            if (locked && downloadable) {
                nameOnlyLockedDownloadable = YES;
            } else if (locked) {
                nameOnlyLockedUndownloadable = YES;
            } else if (downloadable) {
                nameOnlyFreeDownloadable = YES;
            }
        }
    }
    BOOL nameOnlyDownloadable = nameOnlyLockedDownloadable ||
        (targetWasLockedUndownloadable &&
         nameOnlyFreeDownloadable &&
         !nameOnlyLockedUndownloadable);
    BOOL targetPresent = exactPresent || nameOnlyPresent;
    BOOL targetDownloadable = exactPresent
        ? exactDownloadable : nameOnlyDownloadable;
    if (outTargetPresent) {
        *outTargetPresent = targetPresent;
    }
    if (outAnyLockedPresent) {
        *outAnyLockedPresent = anyLockedPresent;
    }
    return LCUpdaterUnlockRecoveryShouldMark(
        targetPresent, targetDownloadable,
        anyLockedDownloadable);
}

NSInteger LCUpdaterUnlockRebindCandidateIndex(
    NSArray<NSDictionary *> *candidateFacts,
    BOOL nameOnlyMatch) {
    NSMutableArray<NSNumber *> *usable = [NSMutableArray array];
    NSMutableArray<NSNumber *> *lockedUsable =
        [NSMutableArray array];
    BOOL anyLocked = NO;
    for (NSUInteger i = 0; i < candidateFacts.count; i++) {
        NSDictionary *fact = candidateFacts[i];
        if (![fact isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        BOOL locked = [fact[@"locked"]
            isKindOfClass:[NSNumber class]] &&
            [fact[@"locked"] boolValue];
        if (locked) {
            anyLocked = YES;
        }
        BOOL isUsable = [fact[@"usable"]
            isKindOfClass:[NSNumber class]] &&
            [fact[@"usable"] boolValue];
        if (!isUsable) {
            continue;
        }
        [usable addObject:@(i)];
        if (locked) {
            [lockedUsable addObject:@(i)];
        }
    }
    if (!usable.count) {
        return -1;
    }
    // Exact-source subset of a pool, for preference /
    // disambiguation.
    NSArray<NSNumber *> * (^exactSubset)(
        NSArray<NSNumber *> *) =
        ^NSArray<NSNumber *> *(NSArray<NSNumber *> *pool) {
        NSMutableArray<NSNumber *> *exact =
            [NSMutableArray array];
        for (NSNumber *index in pool) {
            NSDictionary *fact =
                candidateFacts[index.unsignedIntegerValue];
            BOOL exactSource = [fact[@"exactSource"]
                isKindOfClass:[NSNumber class]] &&
                [fact[@"exactSource"] boolValue];
            if (exactSource) {
                [exact addObject:index];
            }
        }
        return exact;
    };
    if (!nameOnlyMatch) {
        NSArray<NSNumber *> *exact = exactSubset(usable);
        return (exact.firstObject ?: usable.firstObject)
            .integerValue;
    }
    // Name-only: the locked-flagged pool outranks free
    // twins entirely. A locked candidate that is not
    // usable (still undownloadable, or the tapped version
    // absent) with only free usable twins beside it is
    // the still-locked target beside its twin: install
    // nothing rather than the twin. Only when no locked
    // candidate exists at all (lock flag dropped on
    // unlock) may free usable candidates be the target.
    // A pool of one is the target; a larger pool is
    // ambiguous unless exactly one member came from the
    // exact configured source spelling.
    if (!lockedUsable.count && anyLocked) {
        return -1;
    }
    NSArray<NSNumber *> *pool =
        lockedUsable.count ? lockedUsable : usable;
    if (pool.count == 1) {
        return pool.firstObject.integerValue;
    }
    NSArray<NSNumber *> *exact = exactSubset(pool);
    return exact.count == 1
        ? exact.firstObject.integerValue : -1;
}

NSURL *LCUpdaterUnlockRedeemURL(NSURL *unlockURL, NSString *udid, NSString *code) {
    NSString *trimmedUDID = LCUpdaterTrimmed(udid);
    NSString *trimmedCode = LCUpdaterTrimmed(code);
    if (!LCUpdaterURLIsHTTPS(unlockURL) || trimmedUDID.length == 0 ||
        trimmedCode.length == 0) {
        // HTTPS only: the UDID and unlock code never travel in clear.
        return nil;
    }
    // Manifest shape "unlock.php?udid=": the empty value is filled;
    // a pre-filled udid/code is replaced by the entered one.
    return LCUpdaterURLBySettingQueryItems(unlockURL, @[@"udid", @"code"],
        @{@"udid": trimmedUDID, @"code": trimmedCode});
}

BOOL LCUpdaterUnlockRedirectIsAllowed(NSURL *originalURL, NSURL *redirectURL) {
    if (!originalURL || !redirectURL) {
        return NO;
    }
    NSSet<NSString *> *names = LCUpdaterQueryItemNames(originalURL);
    BOOL hasUDID = [names containsObject:@"udid"];
    BOOL hasCode = [names containsObject:@"code"];
    if (!hasUDID && !hasCode) {
        return YES;
    }
    if (!LCUpdaterURLIsHTTPS(redirectURL)) {
        return NO;
    }
    // UDID and code alike: neither may follow a cross-host
    // redirect to a host the user never configured.
    if ((hasCode || hasUDID) &&
        [redirectURL.host.lowercaseString
            compare:originalURL.host.lowercaseString ?: @"" ] != NSOrderedSame) {
        return NO;
    }
    return YES;
}

/// Strict numeric-1 check for the redeem `code` field. JSON
/// true arrives as a BOOL-typed NSNumber whose integerValue
/// is 1, and 1.9 truncates to 1 — neither is the protocol's
/// success code, so both must fail: a server using `code`
/// for anything but this protocol (bool flag, error number)
/// must not read as unlocked. Exact 1 / 1.0 pass; the
/// double comparison is exact at this magnitude, and NaN /
/// infinity never equal 1.
static BOOL LCUpdaterUnlockCodeIsStrictOne(NSNumber *code) {
    const char *type = [code objCType];
    if (strcmp(type, @encode(BOOL)) == 0 ||
        strcmp(type, "c") == 0) {
        return NO;
    }
    return [code doubleValue] == 1.0;
}

static BOOL LCUpdaterUnlockMessageIsNegated(NSString *message) {
    NSString *lower = message.lowercaseString ?: @"";
    for (NSString *negation in @[@"不成功", @"未成功", @"没有成功",
                                 @"解锁失败", @"兑换失败", @"激活失败",
                                 @"unsuccessful", @"not successful",
                                 @"failed", @"failure"]) {
        if ([lower containsString:negation]) {
            return YES;
        }
    }
    return NO;
}

/// Anchored exact success messages for msg-only servers: the whole
/// message (trimmed, trailing punctuation stripped) must be one of
/// these, so "不成功" / "unsuccessful" / "解锁码不存在，兑换成功后…"
/// can never slip through as a substring match.
static BOOL LCUpdaterUnlockMessageIsExactSuccess(NSString *message) {
    NSString *text = LCUpdaterTrimmed(message) ?: @"";
    NSCharacterSet *punctuation =
        [NSCharacterSet characterSetWithCharactersInString:@"。.!！~～ "];
    while (text.length &&
           [punctuation characterIsMember:[text characterAtIndex:text.length - 1]]) {
        text = [text substringToIndex:text.length - 1];
    }
    text = text.lowercaseString;
    return [@[
        @"成功", @"解锁成功", @"兑换成功", @"激活成功", @"操作成功",
        @"已解锁", @"解锁完成", @"兑换完成",
        @"success", @"succeeded", @"successful", @"unlock success",
        @"unlock successful", @"unlocked", @"ok",
    ] containsObject:text];
}

BOOL LCUpdaterParseUnlockResponseWithStatus(NSData *data,
                                            NSInteger statusCode,
                                            NSString **message) {
    id json = data.length
        ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
        : nil;
    NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    NSString *msg = [dict[@"msg"] isKindOfClass:[NSString class]] ? dict[@"msg"] : nil;
    if (msg.length == 0) {
        msg = [dict[@"message"] isKindOfClass:[NSString class]] ? dict[@"message"] : nil;
    }
    BOOL success = NO;
    if (statusCode >= 200 && statusCode < 300 && dict) {
        id code = dict[@"code"];
        if (code != nil && ![code isKindOfClass:[NSNull class]]) {
            // An explicit code decides: only strict numeric
            // 1 / "1" succeeds (true and 1.9 do not), and a
            // negated message overrides even that contradiction.
            BOOL codeSuccess = NO;
            if ([code isKindOfClass:[NSNumber class]]) {
                codeSuccess = LCUpdaterUnlockCodeIsStrictOne(code);
            } else if ([code isKindOfClass:[NSString class]]) {
                codeSuccess = [LCUpdaterTrimmed(code) isEqualToString:@"1"];
            }
            success = codeSuccess && !LCUpdaterUnlockMessageIsNegated(msg);
        } else {
            success = LCUpdaterUnlockMessageIsExactSuccess(msg);
        }
    }
    if (message) {
        *message = msg.length ? msg : nil;
    }
    return success;
}

BOOL LCUpdaterParseUnlockResponse(NSData *data, NSString **message) {
    return LCUpdaterParseUnlockResponseWithStatus(data, 200, message);
}
