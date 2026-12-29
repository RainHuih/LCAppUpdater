// LCAppUpdater — lightweight diagnostics log (1.5.16, Livebox idea).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Appends timestamped lines to Caches/LCAppUpdater.log. Exact stored
// secrets (GitHub token copies, translation keys, device/pending
// UDIDs) and generic credential shapes are redacted to "***" at
// write time and the home directory is shown as "~", so the raw log
// file itself — not just the diagnostics export — is safe to share.
// The file is capped (~256 KB, oldest half dropped) so it cannot
// grow without bound.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Log levels. Channel floors are compile-time (build.sh):
/// dev = DEBUG (all), beta = INFO, release = WARN.
/// Calls below the floor expand to a dead `if (0)` branch:
/// the optimizer drops the format strings and arguments from
/// the binary, but identifiers stay referenced so variables
/// used only by an eliminated log line do not trip
/// -Wunused-variable/-Wunused-parameter under -Werror
/// (beta/release channels). Arguments are not evaluated.
typedef NS_ENUM(NSInteger, LCUpdaterLogLevel) {
    LCUpdaterLogLevelDebug = 0,
    LCUpdaterLogLevelInfo = 1,
    LCUpdaterLogLevelWarn = 2,
    LCUpdaterLogLevelError = 3,
};
#ifndef LC_LOG_MIN_LEVEL
#define LC_LOG_MIN_LEVEL 0
#endif
/// Append one line at a level. Safe from any queue; never throws.
void LCUpdaterLogAtLevel(LCUpdaterLogLevel level, NSString *format, ...)
    NS_FORMAT_FUNCTION(2, 3);
/// Append one line (INFO). Safe from any queue; never throws.
void LCUpdaterLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
#if LC_LOG_MIN_LEVEL <= 0
#define LCLogDebug(...) LCUpdaterLogAtLevel(LCUpdaterLogLevelDebug, __VA_ARGS__)
#else
#define LCLogDebug(...) do { if (0) LCUpdaterLogAtLevel(LCUpdaterLogLevelDebug, __VA_ARGS__); } while (0)
#endif
#if LC_LOG_MIN_LEVEL <= 1
#define LCLogInfo(...) LCUpdaterLogAtLevel(LCUpdaterLogLevelInfo, __VA_ARGS__)
#else
#define LCLogInfo(...) do { if (0) LCUpdaterLogAtLevel(LCUpdaterLogLevelInfo, __VA_ARGS__); } while (0)
#endif
#if LC_LOG_MIN_LEVEL <= 2
#define LCLogWarn(...) LCUpdaterLogAtLevel(LCUpdaterLogLevelWarn, __VA_ARGS__)
#else
#define LCLogWarn(...) do { if (0) LCUpdaterLogAtLevel(LCUpdaterLogLevelWarn, __VA_ARGS__); } while (0)
#endif
#define LCLogError(...) LCUpdaterLogAtLevel(LCUpdaterLogLevelError, __VA_ARGS__)
/// The log file URL (Caches/LCAppUpdater.log), creating nothing.
NSURL *LCUpdaterLogFileURL(void);
/// Current log contents as text ("" when there is no log yet).
NSString *LCUpdaterLogContents(void);
/// Truncates the log to empty.
void LCUpdaterLogClear(void);
/// Invalidate the cached exact-secret set used for write-time
/// redaction. Call after any stored-secret write (GitHub
/// token, translation key, UDID): without it a rotated
/// arbitrary-shape key (custom gateway, no known prefix)
/// was missing from write-time redaction for up to the
/// 30-second cache window. Cheap: one atomic increment.
void LCUpdaterLogInvalidateExactSecrets(void);

NS_ASSUME_NONNULL_END
