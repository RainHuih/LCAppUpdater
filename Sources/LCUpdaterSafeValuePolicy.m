// LCAppUpdater — defensive parsing of untrusted JSON values.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterSafeValuePolicy.h"
#import <math.h>

NSString *LCSafeString(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return (NSString *)value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value stringValue];
    }
    return nil;
}

NSArray *LCSafeArray(id value) {
    return [value isKindOfClass:[NSArray class]] ? (NSArray *)value : nil;
}

NSDictionary *LCSafeDictionary(id value) {
    return [value isKindOfClass:[NSDictionary class]] ? (NSDictionary *)value : nil;
}

NSNumber *LCSafeNumber(id value) {
    // Non-finite values never pass: a JSON 1e999 or an
    // "inf"/"nan" string otherwise reached size/date/rate
    // consumers as inf/NaN (route-A r2 m1). One gate here
    // covers every caller.
    if ([value isKindOfClass:[NSNumber class]]) {
        return isfinite([(NSNumber *)value doubleValue])
            ? (NSNumber *)value : nil;
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSScanner *scanner = [NSScanner scannerWithString:(NSString *)value];
        double d = 0;
        if ([scanner scanDouble:&d] && scanner.atEnd &&
            isfinite(d)) {
            return @(d);
        }
    }
    return nil;
}

BOOL LCSafeBool(id value, BOOL fallback) {
    if ([value isKindOfClass:[NSNumber class]] ||
        [value isKindOfClass:[NSString class]]) {
        return [value boolValue];
    }
    return fallback;
}

NSDate *LCSafeDate(id value) {
    if ([value isKindOfClass:[NSDate class]]) {
        return (NSDate *)value;
    }
    NSString *text = LCSafeString(value);
    if (text.length == 0) {
        return nil;
    }
    static NSISO8601DateFormatter *iso;
    static NSDateFormatter *shortFmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        iso = [[NSISO8601DateFormatter alloc] init];
        iso.formatOptions = NSISO8601DateFormatWithInternetDateTime;
        shortFmt = [[NSDateFormatter alloc] init];
        shortFmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        shortFmt.dateFormat = @"yyyy-MM-dd";
    });
    NSDate *date = [iso dateFromString:text];
    if (date) {
        return date;
    }
    // GitHub uses fractional seconds sometimes; try with fractional seconds.
    static NSISO8601DateFormatter *isoFrac;
    static dispatch_once_t onceFrac;
    dispatch_once(&onceFrac, ^{
        isoFrac = [[NSISO8601DateFormatter alloc] init];
        isoFrac.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    });
    date = [isoFrac dateFromString:text];
    if (date) {
        return date;
    }
    return [shortFmt dateFromString:text];
}

NSURL *LCSafeURL(id value, NSURL *baseURL) {
    NSString *text = LCSafeString(value);
    if (text.length == 0) {
        return nil;
    }
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    // Sources sometimes emit unencoded spaces (e.g. icon URLs);
    // NSURL URLWithString: rejects them outright, so percent-encode
    // literal spaces first (existing %20 sequences are untouched).
    text = [text stringByReplacingOccurrencesOfString:@" " withString:@"%20"];
    NSURL *url = [NSURL URLWithString:text];
    if (url.scheme.length > 0) {
        return url;
    }
    if (baseURL) {
        return [NSURL URLWithString:text relativeToURL:baseURL].absoluteURL;
    }
    return nil;
}

NSString *LCTrimmedBundleIdentifier(NSString *bundleIdentifier) {
    if (![bundleIdentifier isKindOfClass:[NSString class]]) {
        return nil;
    }
    return [bundleIdentifier stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

