// LCAppUpdater — pure log redaction policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Redact one log line: the exact token (when longer than 5
/// chars), generic credential shapes (Bearer, sk- keys,
/// udid=/code=, UUID and UDID shapes), and the home path.
NSString *LCUpdaterLogRedactedLine(NSString * _Nullable line,
                                   NSString * _Nullable token,
                                   NSString * _Nullable homePath);

/// As above, additionally removing every exact secret in
/// `secrets` (each longer than 5 chars) before the generic
/// shapes run: the write-time log table previously knew
/// only the GitHub token, so a translation key / UDID /
/// unlock code that reached a log line survived in the raw
/// file (and in copy-paste from the log page) even though
/// the diagnostics export scrubbed it.
NSString *LCUpdaterLogRedactedLineWithSecrets(
    NSString * _Nullable line,
    NSArray<NSString *> * _Nullable secrets,
    NSString * _Nullable homePath);

/// Existing log bytes to keep before appending a line of
/// `incomingBytes`: unchanged while the total fits `maxBytes`,
/// otherwise the oldest half is dropped at a line boundary
/// (empty when no newline exists past the midpoint).
NSData *LCUpdaterLogDataAfterTrimming(NSData * _Nullable existing,
                                      NSUInteger incomingBytes,
                                      NSUInteger maxBytes);

NS_ASSUME_NONNULL_END
