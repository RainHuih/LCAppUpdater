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

/// Append one line. Safe from any queue; never throws.
void LCUpdaterLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
/// The log file URL (Caches/LCAppUpdater.log), creating nothing.
NSURL *LCUpdaterLogFileURL(void);
/// Current log contents as text ("" when there is no log yet).
NSString *LCUpdaterLogContents(void);
/// Truncates the log to empty.
void LCUpdaterLogClear(void);
/// Async variants for main-thread callers (log page,
/// diagnostics): the synchronous reads wait behind queued
/// appends on the log queue. Completions run on the main
/// queue; contents include every line logged before the call.
void LCUpdaterLogContentsAsync(
    void (^completion)(NSString *contents));
void LCUpdaterLogClearAsync(void (^ _Nullable completion)(void));
/// Invalidate the cached exact-secret set used for write-time
/// redaction. Call after any stored-secret write (GitHub
/// token, translation key, UDID): without it a rotated
/// arbitrary-shape key (custom gateway, no known prefix)
/// was missing from write-time redaction for up to the
/// 30-second cache window. Cheap: one atomic increment.
void LCUpdaterLogInvalidateExactSecrets(void);

NS_ASSUME_NONNULL_END
