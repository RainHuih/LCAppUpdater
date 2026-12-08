// LCAppUpdater — lightweight diagnostics log (1.5.16, Livebox idea).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterLog.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterService.h"

static const NSUInteger LCUpdaterLogMaxBytes = 256 * 1024;

NSURL *LCUpdaterLogFileURL(void) {
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *dir = caches.firstObject;
    if (!dir.length) {
        return nil;
    }
    return [[NSURL fileURLWithPath:dir] URLByAppendingPathComponent:@"LCAppUpdater.log"];
}

/// Redacts secrets before a line is written: the saved GitHub token (if
/// any) becomes "***", and the home directory becomes "~", so an exported
/// log can be shared without leaking credentials or paths.
static NSString *LCUpdaterLogRedacted(NSString *line) {
    NSString *redacted = line ?: @"";
    NSString *token = [[LCUpdaterService sharedService] gitHubToken];
    if (token.length > 5) {
        redacted = [redacted stringByReplacingOccurrencesOfString:token withString:@"***"];
    }
    NSString *home = LCUpdaterHomePath();
    if (home.length) {
        redacted = [redacted stringByReplacingOccurrencesOfString:home withString:@"~"];
    }
    return redacted;
}

void LCUpdaterLog(NSString *format, ...) {
    if (!format.length) {
        return;
    }
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    // Serialized: two threads appending at once must not interleave lines,
    // and the timestamp formatting happens here too — NSDateFormatter is
    // not thread-safe, so it must not be shared across callers.
    static dispatch_queue_t queue;
    static dispatch_once_t queueOnce;
    dispatch_once(&queueOnce, ^{
        queue = dispatch_queue_create("com.lcappupdater.log", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(queue, ^{
        static NSDateFormatter *formatter;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            formatter = [[NSDateFormatter alloc] init];
            formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        });
        NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [formatter stringFromDate:[NSDate date]], LCUpdaterLogRedacted(message)];
        NSURL *url = LCUpdaterLogFileURL();
        if (!url) {
            return;
        }
        NSFileManager *fm = [NSFileManager defaultManager];
        NSData *existing = [NSData dataWithContentsOfURL:url];
        if (existing.length + [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > LCUpdaterLogMaxBytes) {
            // Drop the oldest half (cut at a line boundary) instead of
            // deleting the whole log.
            NSString *text = [[NSString alloc] initWithData:existing encoding:NSUTF8StringEncoding] ?: @"";
            NSUInteger half = text.length / 2;
            NSRange newline = [text rangeOfString:@"\n" options:0 range:NSMakeRange(half, text.length - half)];
            NSString *kept = newline.location != NSNotFound ? [text substringFromIndex:newline.location + 1] : @"";
            existing = [kept dataUsingEncoding:NSUTF8StringEncoding];
        }
        NSMutableData *combined = [NSMutableData dataWithData:existing ?: [NSData data]];
        [combined appendData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [combined writeToURL:url atomically:YES];
    });
}

NSString *LCUpdaterLogContents(void) {
    NSURL *url = LCUpdaterLogFileURL();
    if (!url) {
        return @"";
    }
    NSData *data = [NSData dataWithContentsOfURL:url];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

void LCUpdaterLogClear(void) {
    NSURL *url = LCUpdaterLogFileURL();
    if (url) {
        [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
    }
}
