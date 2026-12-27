// LCAppUpdater — background download notification policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import "LCUpdaterBackgroundDownloadPolicy.h"
#import <CoreFoundation/CoreFoundation.h>
#import <math.h>

BOOL LCUpdaterShouldNotifyDownloadOutcome(BOOL backgrounded,
                                          LCUpdaterDownloadOutcome outcome) {
    if (!backgrounded) { return NO; }
    return outcome == LCUpdaterDownloadOutcomeSucceeded ||
           outcome == LCUpdaterDownloadOutcomeFailed;
}

const NSTimeInterval LCUpdaterPendingDownloadOutcomeLifetime = 24 * 60 * 60;
BOOL LCUpdaterDownloadNotificationTappable(BOOL authorized,
                                           BOOL provisional,
                                           BOOL alertEnabled) {
    return authorized && !provisional && alertEnabled;
}
BOOL LCUpdaterPendingDownloadOutcomeExpired(NSTimeInterval createdAt,
                                            NSTimeInterval now) {
    // Future createdAt (clock skew / restored backup) clamps
    // to now: age 0, not expired outright. But the clamp is
    // stateless — re-clamping on every check keeps a
    // far-future record at age 0 until the clock reaches it,
    // leaking backup protection and a stale confirm for
    // years. Futurity beyond the lifetime itself is a
    // corrupt record, not skew: it reads as expired (same
    // 24 h rule as handoff records). Non-finite timestamps
    // are corrupt too — NaN comparisons would otherwise
    // read as never expired.
    if (!isfinite(createdAt) || !isfinite(now) ||
        createdAt <= 0 ||
        createdAt - now > LCUpdaterPendingDownloadOutcomeLifetime) {
        return YES;
    }
    NSTimeInterval start = MIN(createdAt, now);
    return now - start > LCUpdaterPendingDownloadOutcomeLifetime;
}
NSString *LCUpdaterDownloadNotificationIdentifier(
    NSString *bundleIdentifier, NSString *appName, NSString *version) {
    // A whitespace-only bundle ID is no bundle ID: falling
    // through to the app name keeps distinct apps distinct
    // instead of collapsing them onto one identifier.
    NSString *trimmedBundle = [bundleIdentifier
        isKindOfClass:[NSString class]]
        ? [[bundleIdentifier stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceCharacterSet]] lowercaseString]
        : @"";
    NSString *safeAppName = [appName isKindOfClass:[NSString class]]
        ? appName : @"";
    NSString *safeVersion = [version isKindOfClass:[NSString class]]
        ? version : @"";
    NSString *raw = trimmedBundle.length
        ? trimmedBundle
        : (safeAppName.length ? safeAppName : @"app");
    NSMutableString *clean = [NSMutableString string];
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"];
    for (NSUInteger i = 0; i < raw.length && clean.length < 120; i++) {
        unichar c = [raw characterAtIndex:i];
        [clean appendString:[allowed characterIsMember:c]
            ? [NSString stringWithCharacters:&c length:1] : @"-"];
    }
    if (!clean.length) { clean = [@"app" mutableCopy]; }
    // Sanitizing alone collides: Chinese names all become dashes,
    // "a|b" vs "a-b" merge, long IDs truncate together. Append an
    // FNV-1a hash of the full raw identity (bundle + name, length-
    // prefixed so field boundaries cannot shift) so distinct apps
    // keep distinct identifiers while the same app stays stable.
    // Bundle present: name excluded (spelling must not split).
    NSString *primary = trimmedBundle.length
        ? trimmedBundle : safeAppName;
    NSString *identity = [NSString stringWithFormat:@"%lu:%@|%lu:%@",
        (unsigned long)primary.length, primary,
        (unsigned long)(safeVersion.length), safeVersion];
    NSData *bytes = [identity dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *rawBytes = bytes.bytes;
    uint64_t hash = 1469598103934665603ULL;
    for (NSUInteger i = 0; i < bytes.length; i++) {
        hash ^= rawBytes[i];
        hash *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"LCAppUpdater.download.%@.%016llx",
            clean, (unsigned long long)hash];
}

/// Genuine persisted Boolean true only (@YES). NSNumber
/// 1/@2/@0.5 and strings are malformed for flags only ever
/// written as @YES and must not pass through -boolValue.
static BOOL LCUpdaterPendingOutcomeBoolIsTrue(id value) {
    return [value isKindOfClass:[NSNumber class]] &&
        CFGetTypeID((CFTypeRef)value) == CFBooleanGetTypeID() &&
        [(NSNumber *)value boolValue];
}

static NSString *LCUpdaterPendingOutcomeStringField(
    NSDictionary *record, NSString *key) {
    if (![record isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    id value = record[key];
    // sourceKey/assetKey align with the archive index cap
    // (16384): the old flat 2048 cap silently dropped a
    // long canonical source/asset key the index kept, so
    // alias recording after relaunch lost its identity.
    NSUInteger cap =
        [key isEqualToString:@"sourceKey"] ||
        [key isEqualToString:@"assetKey"] ? 16384 : 2048;
    if (![value isKindOfClass:[NSString class]] ||
        [(NSString *)value length] == 0 ||
        [(NSString *)value length] > cap) {
        return nil;
    }
    return value;
}

NSDictionary *LCUpdaterPendingDownloadOutcomeRecord(
    NSDictionary *facts,
    NSString *appName,
    NSString *displayVersion,
    NSString *bundleIdentifier,
    BOOL success,
    NSString *message,
    NSTimeInterval createdAt,
    NSString *token) {
    NSMutableDictionary *record =
        [NSMutableDictionary dictionary];
    for (NSString *key in @[@"archivePath", @"backupPath",
                            @"backupDesignation",
                            @"declaredVersion", @"declaredBuild",
                            @"actualVersion", @"actualBuild",
                            @"sourceKey", @"assetKey",
                            @"fromVersion", @"fromBuild"]) {
        NSString *value =
            LCUpdaterPendingOutcomeStringField(facts, key);
        if (value.length) {
            record[key] = value;
        }
    }
    // Strict identity only ever persists as a genuine @YES;
    // anything else drops (the backup-path fallback in the
    // getter still covers backup-guarded legacy records).
    id strict = [facts isKindOfClass:[NSDictionary class]]
        ? facts[@"strictIdentity"] : nil;
    if (LCUpdaterPendingOutcomeBoolIsTrue(strict)) {
        record[@"strictIdentity"] = @YES;
    }
    // Direct fields get the same type discipline as facts:
    // a non-string or non-finite value persisted verbatim
    // would break plist storage or every later reader, and
    // the same 2048 length cap (truncated, never splitting
    // a surrogate pair) bounds the persisted record.
    NSString *(^capped)(NSString *) = ^NSString *(NSString *value) {
        if (![value isKindOfClass:[NSString class]]) {
            return @"";
        }
        if (value.length <= 2048) {
            return value;
        }
        NSUInteger cut = 2048;
        unichar last = [value characterAtIndex:cut - 1];
        if (last >= 0xD800 && last <= 0xDBFF) {
            cut--;
        }
        return [value substringToIndex:cut];
    };
    record[@"appName"] = capped(appName);
    record[@"version"] = capped(displayVersion);
    record[@"bundleIdentifier"] = capped(bundleIdentifier);
    record[@"success"] = @(success);
    record[@"message"] = capped(message);
    record[@"createdAt"] = @(isfinite(createdAt) ? createdAt : 0);
    record[@"token"] = capped(token);
    return [record copy];
}

NSString *LCUpdaterPendingOutcomeDeclaredVersion(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(
        record, @"declaredVersion");
}
NSString *LCUpdaterPendingOutcomeDeclaredBuild(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(
        record, @"declaredBuild");
}
NSString *LCUpdaterPendingOutcomeSourceKey(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(record, @"sourceKey");
}
NSString *LCUpdaterPendingOutcomeAssetKey(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(record, @"assetKey");
}
NSString *LCUpdaterPendingOutcomeFromVersion(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(record, @"fromVersion");
}
NSString *LCUpdaterPendingOutcomeFromBuild(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(record, @"fromBuild");
}
BOOL LCUpdaterPendingOutcomeStrictIdentity(
    NSDictionary *record) {
    if (![record isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    if (LCUpdaterPendingOutcomeBoolIsTrue(
            record[@"strictIdentity"])) {
        return YES;
    }
    // Legacy record: a persisted backup path means the flow
    // was backup-guarded, hence strict.
    return LCUpdaterPendingOutcomeStringField(
        record, @"backupPath").length > 0;
}
NSString *LCUpdaterPendingOutcomeActualVersion(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(
        record, @"actualVersion");
}
NSString *LCUpdaterPendingOutcomeActualBuild(
    NSDictionary *record) {
    return LCUpdaterPendingOutcomeStringField(
        record, @"actualBuild");
}

static NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomePathDatesForFields(
    NSDictionary *records, NSTimeInterval now,
    NSArray<NSString *> *fields) {
    NSMutableDictionary<NSString *, NSNumber *> *dates =
        [NSMutableDictionary dictionary];
    if (![records isKindOfClass:[NSDictionary class]]) {
        return [dates copy];
    }
    for (id key in records) {
        NSDictionary *record = records[key];
        id success = [record isKindOfClass:[NSDictionary class]]
            ? record[@"success"] : nil;
        id createdAt = [record isKindOfClass:[NSDictionary class]]
            ? record[@"createdAt"] : nil;
        if (!LCUpdaterPendingOutcomeBoolIsTrue(success) ||
            ![createdAt isKindOfClass:[NSNumber class]] ||
            CFGetTypeID((CFTypeRef)createdAt) ==
                CFBooleanGetTypeID() ||
            LCUpdaterPendingDownloadOutcomeExpired(
                [createdAt doubleValue], now)) {
            continue;
        }
        // Future createdAt clamps to now (see
        // LCUpdaterPendingDownloadOutcomeExpired): reported
        // unclamped, no install marker could ever postdate
        // the pending outcome, so the stale-pending exception
        // stayed blocked until the clock caught up.
        NSTimeInterval created =
            MIN([createdAt doubleValue], now);
        for (NSString *field in fields) {
            NSString *rawPath =
                LCUpdaterPendingOutcomeStringField(record, field);
            if (!rawPath.length) continue;
            // Normalize spelling (//, ./, ../, trailing
            // slash, ~) so the same archive referenced by a
            // variant spelling is still protected and two
            // spellings merge onto one entry. Case is kept:
            // consumers key by standardized path.
            NSString *path = rawPath.stringByStandardizingPath;
            if (!path.length) continue;
            NSNumber *existing = dates[path];
            // Latest creation wins: a newer pending outcome
            // referencing the same archive re-arms its
            // protection, so an install marker between the
            // two creations must not stale the newer confirm.
            if (!existing || created > existing.doubleValue) {
                dates[path] = @(created);
            }
        }
    }
    return [dates copy];
}
NSSet<NSString *> *LCUpdaterPendingOutcomeProtectedPaths(
    NSDictionary *records, NSTimeInterval now) {
    return [NSSet setWithArray:
        LCUpdaterPendingOutcomeProtectedPathDates(records, now)
            .allKeys];
}

NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomeProtectedPathDates(
    NSDictionary *records, NSTimeInterval now) {
    return LCUpdaterPendingOutcomePathDatesForFields(
        records, now, @[@"archivePath", @"backupPath"]);
}
NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomeArchivePathDates(
    NSDictionary *records, NSTimeInterval now) {
    return LCUpdaterPendingOutcomePathDatesForFields(
        records, now, @[@"archivePath"]);
}
NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomeBackupPathDates(
    NSDictionary *records, NSTimeInterval now) {
    return LCUpdaterPendingOutcomePathDatesForFields(
        records, now, @[@"backupPath"]);
}
