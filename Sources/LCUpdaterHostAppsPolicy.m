// LCAppUpdater — host app-list parsing policy. See header.

#import "LCUpdaterHostAppsPolicy.h"
#import <objc/message.h>
#import <objc/runtime.h>

@implementation LCUpdaterHostAppRecord
@end

static NSString *LCUpdaterHostString(id value) {
    if ([value isKindOfClass:[NSURL class]]) {
        value = [(NSURL *)value path];
    }
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *string = [(NSString *)value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (string.length == 0 || string.length > 1024) {
        return nil;
    }
    return string;
}

/// Read one aliased field from a dict or model object. Selector
/// probing only (no bare KVC, which raises on unknown keys for
/// plain objects); every call is @try-guarded so a hostile or
/// changed host model cannot crash the plugin.
static id LCUpdaterHostField(id element, NSArray<NSString *> *aliases,
                             NSString **hitAlias) {
    for (NSString *alias in aliases) {
        id value = nil;
        @try {
            if ([element isKindOfClass:[NSDictionary class]]) {
                value = [(NSDictionary *)element objectForKey:alias];
            } else {
                SEL sel = NSSelectorFromString(alias);
                if ([element respondsToSelector:sel]) {
                    value = ((id (*)(id, SEL))objc_msgSend)(element, sel);
                }
            }
        } @catch (__unused NSException *exception) {
            value = nil;
        }
        if (value != nil && value != [NSNull null]) {
            if (hitAlias) {
                *hitAlias = alias;
            }
            return value;
        }
    }
    return nil;
}

/// Read `isHidden`/`hidden` without assuming its return type.
/// Host models commonly expose a BOOL property; sending it through
/// an id-returning objc_msgSend cast reinterprets 0/1 as a pointer.
/// Dictionaries carry NSNumber, while model objects are dispatched
/// according to the method signature (BOOL/char vs object).
static BOOL LCUpdaterHostHiddenField(id element, BOOL *found) {
    *found = NO;
    for (NSString *alias in @[@"isHidden", @"hidden"]) {
        @try {
            if ([element isKindOfClass:[NSDictionary class]]) {
                id value = [(NSDictionary *)element objectForKey:alias];
                if ([value isKindOfClass:[NSNumber class]]) {
                    *found = YES;
                    return [value boolValue];
                }
                continue;
            }
            SEL sel = NSSelectorFromString(alias);
            if (![element respondsToSelector:sel]) {
                continue;
            }
            Method method = class_getInstanceMethod([element class], sel);
            const char *types = method ? method_getTypeEncoding(method) : NULL;
            if (!types) {
                continue;
            }
            if (types[0] == 'B' || types[0] == 'c') {
                *found = YES;
                return ((BOOL (*)(id, SEL))objc_msgSend)(element, sel);
            }
            if (types[0] == '@') {
                id value = ((id (*)(id, SEL))objc_msgSend)(element, sel);
                if ([value isKindOfClass:[NSNumber class]]) {
                    *found = YES;
                    return [value boolValue];
                }
            }
        } @catch (__unused NSException *exception) {
            *found = NO;
        }
    }
    return NO;
}

static void LCUpdaterHostBump(NSMutableDictionary *stats, NSString *key) {
    if (!stats) {
        return;
    }
    stats[key] = @([stats[key] integerValue] + 1);
}

NSArray<LCUpdaterHostAppRecord *> *
LCUpdaterHostAppRecordsFromValue(id value, BOOL defaultHidden,
                                NSMutableDictionary *stats) {
    NSMutableArray<LCUpdaterHostAppRecord *> *records =
        [NSMutableArray array];
    if (![value isKindOfClass:[NSArray class]]) {
        if (stats && value) {
            stats[@"valueClass"] = NSStringFromClass([value class]);
        }
        return records;
    }
    NSArray *elements = (NSArray *)value;
    if (stats) {
        stats[@"count"] = @(elements.count);
        if (elements.count) {
            stats[@"elementClass"] =
                NSStringFromClass([elements.firstObject class]);
        }
    }
    NSUInteger limit = MIN(elements.count, (NSUInteger)2000);
    for (NSUInteger i = 0; i < limit; i++) {
        id element = elements[i];
        if (![element isKindOfClass:[NSDictionary class]] &&
            ![element isKindOfClass:[NSObject class]]) {
            LCUpdaterHostBump(stats, @"skipped");
            continue;
        }
        // Strings/numbers/arrays as elements carry no identity.
        if ([element isKindOfClass:[NSString class]] ||
            [element isKindOfClass:[NSNumber class]] ||
            [element isKindOfClass:[NSArray class]] ||
            [element isKindOfClass:[NSData class]]) {
            LCUpdaterHostBump(stats, @"skipped");
            continue;
        }
        LCUpdaterHostAppRecord *record =
            [[LCUpdaterHostAppRecord alloc] init];
        record.bundleIdentifier = LCUpdaterHostString(LCUpdaterHostField(
            element,
            @[@"bundleIdentifier", @"bundleId", @"bundleID",
              @"CFBundleIdentifier", @"originalBundleIdentifier",
              @"LCOrignalBundleIdentifier"],
            nil));
        record.displayName = LCUpdaterHostString(LCUpdaterHostField(
            element,
            @[@"displayName", @"name", @"appName",
              @"CFBundleDisplayName", @"CFBundleName"],
            nil));
        record.containerFolder = LCUpdaterHostString(LCUpdaterHostField(
            element,
            @[@"containerFolder", @"containerFolderName",
              @"dataContainerFolder", @"LCDataUUID", @"dataUUID"],
            nil));
        record.bundlePath = LCUpdaterHostString(LCUpdaterHostField(
            element,
            @[@"bundlePath", @"appPath", @"path", @"fileURL", @"url",
              @"bundleURL"],
            nil));
        if (record.bundlePath &&
            ![record.bundlePath hasPrefix:@"/"]) {
            record.bundlePath = nil;
        }
        record.version = LCUpdaterHostString(LCUpdaterHostField(
            element,
            @[@"version", @"appVersion",
              @"CFBundleShortVersionString"],
            nil));
        BOOL hasHiddenValue = NO;
        BOOL hidden = LCUpdaterHostHiddenField(element, &hasHiddenValue);
        if (hasHiddenValue) {
            record.hidden = hidden;
            record.hasHiddenValue = YES;
        } else {
            record.hidden = defaultHidden;
        }
        if (!record.bundleIdentifier && !record.bundlePath &&
            !record.containerFolder) {
            LCUpdaterHostBump(stats, @"skipped");
            continue;
        }
        if (record.bundleIdentifier) {
            LCUpdaterHostBump(stats, @"hit.bundleIdentifier");
        }
        if (record.displayName) {
            LCUpdaterHostBump(stats, @"hit.displayName");
        }
        if (record.containerFolder) {
            LCUpdaterHostBump(stats, @"hit.containerFolder");
        }
        if (record.bundlePath) {
            LCUpdaterHostBump(stats, @"hit.bundlePath");
        }
        if (record.version) {
            LCUpdaterHostBump(stats, @"hit.version");
        }
        if (record.hasHiddenValue) {
            LCUpdaterHostBump(stats, @"hit.hidden");
        }
        [records addObject:record];
    }
    if (stats) {
        stats[@"parsed"] = @(records.count);
    }
    return records;
}

BOOL LCUpdaterHostRecordMatchesInstalled(
    LCUpdaterHostAppRecord *record, NSString *bundleIdentifier,
    NSString *folderName, NSString *bundlePath) {
    (void)bundleIdentifier;
    if (record.bundlePath.length && bundlePath.length) {
        NSString *a = record.bundlePath.stringByStandardizingPath;
        NSString *b = bundlePath.stringByStandardizingPath;
        if ([a isEqualToString:b]) {
            return YES;
        }
    }
    if (record.containerFolder.length && folderName.length) {
        NSString *folder = folderName;
        NSString *bare = folder.stringByDeletingPathExtension;
        NSString *container = record.containerFolder.lastPathComponent;
        if ([container isEqualToString:folder] ||
            [container isEqualToString:bare]) {
            return YES;
        }
    }
    return NO;
}
