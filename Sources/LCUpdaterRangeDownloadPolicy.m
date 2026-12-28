// LCAppUpdater — multi-threaded Range download policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterRangeDownloadPolicy.h"
#import "LCUpdaterPreferenceStorage.h"
#import <CoreFoundation/CoreFoundation.h>
#import <math.h>

NSString * const LCUpdaterMultiThreadDownloadDefaultsKey =
    @"LCAppUpdaterMultiThreadDownload";
const int64_t LCUpdaterRangeDownloadMinBytes = 16LL * 1024 * 1024;
const int64_t LCUpdaterRangeDownloadChunkBytes = 8LL * 1024 * 1024;
const NSUInteger LCUpdaterRangeDownloadMaxConnections = 4;
const NSUInteger LCUpdaterRangeDownloadMaxChunkRetries = 2;
/// Absolute ceiling for a range plan: a probed/persisted total
/// above this is treated as hostile/corrupt, never allocated.
/// 8 GB is far above any real IPA and bounds the chunk array
/// to 1024 entries.
const int64_t LCUpdaterRangeDownloadMaxBytes = 8LL * 1024 * 1024 * 1024;

BOOL LCUpdaterMultiThreadEnabledFromStoredValue(id stored) {
    if ([stored isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)stored boolValue];
    }
    return YES;
}

BOOL LCUpdaterMultiThreadDownloadEnabled(void) {
    return LCUpdaterMultiThreadEnabledFromStoredValue(
        LCUpdaterTypedNumber([[NSUserDefaults standardUserDefaults]
            objectForKey:LCUpdaterMultiThreadDownloadDefaultsKey]));
}

void LCUpdaterSetMultiThreadDownloadEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled
                                            forKey:LCUpdaterMultiThreadDownloadDefaultsKey];
}

@implementation LCUpdaterRangeChunk
+ (instancetype)chunkWithOffset:(int64_t)offset length:(int64_t)length {
    LCUpdaterRangeChunk *chunk = [[LCUpdaterRangeChunk alloc] init];
    chunk.offset = offset;
    chunk.length = length;
    return chunk;
}
- (NSString *)rangeHeaderValue {
    return [NSString stringWithFormat:@"bytes=%lld-%lld",
            self.offset, self.offset + self.length - 1];
}
@end

BOOL LCUpdaterRangeDownloadShouldProbe(BOOL featureEnabled,
                                       int64_t declaredBytes) {
    return featureEnabled &&
        declaredBytes >= LCUpdaterRangeDownloadMinBytes;
}

NSArray<LCUpdaterRangeChunk *> *LCUpdaterRangeDownloadPlan(int64_t totalBytes) {
    if (totalBytes < LCUpdaterRangeDownloadMinBytes ||
        totalBytes > LCUpdaterRangeDownloadMaxBytes) {
        return @[];
    }
    NSMutableArray<LCUpdaterRangeChunk *> *chunks = [NSMutableArray array];
    int64_t offset = 0;
    while (offset < totalBytes) {
        int64_t length = MIN(LCUpdaterRangeDownloadChunkBytes,
                             totalBytes - offset);
        [chunks addObject:[LCUpdaterRangeChunk chunkWithOffset:offset
                                                         length:length]];
        offset += length;
    }
    return chunks;
}

/// Strict unsigned decimal: digits only, no sign/space/overflow.
static BOOL LCUpdaterParseRangeNumber(NSString *text, int64_t *out) {
    if (!text.length || text.length > 19) {
        return NO;
    }
    int64_t value = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < '0' || c > '9') {
            return NO;
        }
        int digit = c - '0';
        if (value > (INT64_MAX - digit) / 10) {
            return NO;
        }
        value = value * 10 + digit;
    }
    if (out) { *out = value; }
    return YES;
}

NSString *LCUpdaterRangeHeaderValue(NSDictionary *headers,
                                    NSString *name) {
    if (![headers isKindOfClass:[NSDictionary class]] ||
        ![name isKindOfClass:[NSString class]] ||
        name.length == 0) {
        return nil;
    }
    id exact = headers[name];
    if ([exact isKindOfClass:[NSString class]]) {
        return exact;
    }
    // Sorted keys: allHeaderFields iteration order is
    // unspecified, and a response carrying two spellings
    // of one header must not flip validators between the
    // probe and chunk reads.
    NSMutableArray<NSString *> *stringKeys =
        [NSMutableArray array];
    for (id key in headers.allKeys) {
        if ([key isKindOfClass:[NSString class]]) {
            [stringKeys addObject:key];
        }
    }
    [stringKeys sortUsingSelector:@selector(compare:)];
    for (NSString *key in stringKeys) {
        if ([key caseInsensitiveCompare:name] !=
                NSOrderedSame) {
            continue;
        }
        id value = headers[key];
        if ([value isKindOfClass:[NSString class]]) {
            return value;
        }
    }
    return nil;
}

BOOL LCUpdaterParseContentRange(NSString *header,
                                int64_t *outStart,
                                int64_t *outEnd,
                                int64_t *outTotal) {
    if (![header isKindOfClass:[NSString class]]) {
        return NO;
    }
    NSString *trimmed = [header stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    if (![trimmed.lowercaseString hasPrefix:@"bytes "]) {
        return NO;
    }
    NSString *rest = [[trimmed substringFromIndex:6]
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
    NSRange slash = [rest rangeOfString:@"/"];
    if (slash.location == NSNotFound) {
        return NO;
    }
    NSString *rangePart = [rest substringToIndex:slash.location];
    NSString *totalPart = [[rest substringFromIndex:slash.location + 1]
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
    NSRange dash = [rangePart rangeOfString:@"-"];
    if (dash.location == NSNotFound) {
        return NO;
    }
    int64_t start = 0, end = 0, total = -1;
    if (!LCUpdaterParseRangeNumber(
            [[rangePart substringToIndex:dash.location]
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]], &start) ||
        !LCUpdaterParseRangeNumber(
            [[rangePart substringFromIndex:dash.location + 1]
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]], &end)) {
        return NO;
    }
    if (![totalPart isEqualToString:@"*"] &&
        !LCUpdaterParseRangeNumber(totalPart, &total)) {
        return NO;
    }
    if (end < start || (total >= 0 && (total == 0 || end >= total))) {
        return NO;
    }
    if (outStart) { *outStart = start; }
    if (outEnd) { *outEnd = end; }
    if (outTotal) { *outTotal = total; }
    return YES;
}

LCUpdaterRangeProbeDecision LCUpdaterRangeProbeDecide(
    NSInteger statusCode,
    NSString *contentRangeHeader,
    int64_t *outTotalBytes) {
    if (outTotalBytes) { *outTotalBytes = 0; }
    if (statusCode != 206) {
        return LCUpdaterRangeProbeUseSingle;
    }
    int64_t start = -1, end = -1, total = -1;
    if (!LCUpdaterParseContentRange(contentRangeHeader,
                                    &start, &end, &total) ||
        start != 0 || end != 0 ||
        total < LCUpdaterRangeDownloadMinBytes ||
        total > LCUpdaterRangeDownloadMaxBytes) {
        // Above the plan ceiling the plan would be empty:
        // decide single here so decision and plan agree.
        return LCUpdaterRangeProbeUseSingle;
    }
    if (outTotalBytes) { *outTotalBytes = total; }
    return LCUpdaterRangeProbeUseRanges;
}

BOOL LCUpdaterRangeETagIsWeak(NSString *eTag) {
    if (![eTag isKindOfClass:[NSString class]]) {
        return NO;
    }
    NSString *trimmed = [eTag stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    // RFC 9110 weak form is `W/"..."` (case-sensitive), but a
    // lowercase `w/` can only be a weak tag too — a strong
    // opaque tag is quoted — so treat both as weak.
    return [trimmed hasPrefix:@"W/"] || [trimmed hasPrefix:@"w/"];
}

NSString *LCUpdaterRangeUsableETag(NSString *eTag) {
    if (![eTag isKindOfClass:[NSString class]] ||
        LCUpdaterRangeETagIsWeak(eTag)) {
        return nil;
    }
    // Trimmed form is what gets stored/sent/compared: a
    // padded probe tag must match the same tag unpadded on
    // a chunk, and If-Range must not carry the padding.
    NSString *trimmed = [eTag stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

BOOL LCUpdaterRangeValidatorsMatch(NSString *probeETag,
                                   NSString *probeLastModified,
                                   NSString *chunkETag,
                                   NSString *chunkLastModified) {
    // A strong ETag is the stronger validator: when the probe
    // captured one, the chunk must repeat it byte-for-byte. A
    // weak ETag (W/"...") does not guarantee byte identity —
    // the same weak tag may cover different bytes — so it is
    // treated as no ETag and Last-Modified is consulted
    // instead; weak-only means no match, ever.
    NSString *usableProbeETag = LCUpdaterRangeUsableETag(probeETag);
    if (usableProbeETag.length) {
        return [LCUpdaterRangeUsableETag(chunkETag)
            isEqualToString:usableProbeETag];
    }
    // Last-Modified alone never proves one version: it has
    // one-second granularity and many origins/CDNs do not
    // move it on replacement, so a same-size swap inside
    // the same second (or under a pinned mtime) spliced
    // two versions chunk by chunk. Ranges are only a
    // speed-up; without a strong ETag the caller must go
    // single-connection. (probeLastModified /
    // chunkLastModified stay in the signature for the
    // stored record, but no longer authorize splicing.)
    (void)probeLastModified;
    (void)chunkLastModified;
    return NO;
}

BOOL LCUpdaterRangeContentEncodingIsIdentity(
    NSString *contentEncodingHeader) {
    if (![contentEncodingHeader isKindOfClass:[NSString class]]) {
        return contentEncodingHeader == nil;
    }
    // Content-Encoding is a list of codings applied, in
    // order; every one must be identity. Parameters do not
    // occur in this header, so any ";" token fails closed.
    // An empty header is no coding; a separators-only
    // header (",") names no coding either but is malformed
    // — fail closed rather than read it as identity.
    BOOL sawCoding = NO;
    for (NSString *coding in
         [contentEncodingHeader componentsSeparatedByString:@","]) {
        NSString *trimmed = [coding
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
        if (!trimmed.length) {
            continue;
        }
        sawCoding = YES;
        if ([trimmed caseInsensitiveCompare:@"identity"] !=
            NSOrderedSame) {
            return NO;
        }
    }
    return sawCoding ||
        ![contentEncodingHeader
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]].length;
}

BOOL LCUpdaterRangeChunkResponseValid(NSInteger statusCode,
                                      NSString *contentRangeHeader,
                                      LCUpdaterRangeChunk *chunk,
                                      int64_t totalBytes) {
    if (statusCode != 206 || !chunk || chunk.length <= 0 ||
        chunk.offset < 0 || totalBytes <= 0 ||
        chunk.length > totalBytes ||
        chunk.offset > totalBytes - chunk.length) {
        // Also keeps offset+length-1 below from overflowing
        // on a crafted chunk.
        return NO;
    }
    int64_t start = -1, end = -1, total = -1;
    if (!LCUpdaterParseContentRange(contentRangeHeader,
                                    &start, &end, &total)) {
        return NO;
    }
    return start == chunk.offset &&
        end == chunk.offset + chunk.length - 1 &&
        total == totalBytes;
}

LCUpdaterRangeChunkFailureAction LCUpdaterRangeChunkFailureDecide(
    NSInteger statusCode,
    BOOL responseValid,
    NSUInteger attemptsSoFar) {
    // A response that is not the requested range means this server
    // (or this signed URL) will not serve ranges — retrying the
    // same request cannot fix that, but the single-connection
    // path very likely can. 5xx is the exception: transient.
    if (statusCode != 0 && !responseValid &&
        !(statusCode >= 500 && statusCode < 600)) {
        return LCUpdaterRangeChunkFallBackToSingle;
    }
    if (attemptsSoFar <= LCUpdaterRangeDownloadMaxChunkRetries) {
        return LCUpdaterRangeChunkRetry;
    }
    // Retries exhausted (network/5xx, partial progress made):
    // single connection is the last resort, not outright failure.
    // It surfaces the real error itself if it also fails.
    return LCUpdaterRangeChunkFallBackToSingle;
}

BOOL LCUpdaterRangeStrictInteger(id value, int64_t *outValue) {
    if (![value isKindOfClass:[NSNumber class]] ||
        CFGetTypeID((__bridge CFTypeRef)value) ==
            CFBooleanGetTypeID()) {
        return NO;
    }
    double number = [(NSNumber *)value doubleValue];
    if (!isfinite(number) || number != floor(number) ||
        number < (double)INT64_MIN ||
        number >= 9223372036854775808.0) { // 2^63, above INT64_MAX
        return NO;
    }
    if (outValue) {
        *outValue = (int64_t)number;
    }
    return YES;
}

NSSet<NSNumber *> *LCUpdaterRangeCompletedChunkIndices(
    id raw, NSUInteger planCount) {
    if (![raw isKindOfClass:[NSArray class]] ||
        planCount == 0 ||
        [(NSArray *)raw count] > planCount) {
        return nil;
    }
    NSMutableSet<NSNumber *> *indices = [NSMutableSet set];
    for (id entry in (NSArray *)raw) {
        int64_t index = 0;
        if (!LCUpdaterRangeStrictInteger(entry, &index) ||
            index < 0 || (uint64_t)index >= planCount ||
            [indices containsObject:@(index)]) {
            return nil;
        }
        [indices addObject:@(index)];
    }
    return [indices copy];
}
