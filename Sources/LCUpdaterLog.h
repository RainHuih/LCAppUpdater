// LCAppUpdater — lightweight diagnostics log (1.5.16, Livebox idea).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Appends timestamped lines to Caches/LCAppUpdater.log. The GitHub token
// (when set) is redacted to "***" and the home directory is shown as "~",
// so the log is safe to export. The file is capped (~256 KB, oldest half
// dropped) so it cannot grow without bound.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Append one line. Safe from any queue; never throws.
void LCUpdaterLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
/// The log file URL (Caches/LCAppUpdater.log), creating nothing.
NSURL *LCUpdaterLogFileURL(void);
/// Current log contents as text ("" when there is no log yet).
NSString *LCUpdaterLogContents(void);
/// Truncates the log to empty.
void LCUpdaterLogClear(void);

NS_ASSUME_NONNULL_END
