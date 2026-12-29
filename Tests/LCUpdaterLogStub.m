// LCAppUpdater — host-test stub for LCUpdaterLog.
//
// Sources/LCUpdaterLog.m cannot link into Foundation-only host tests:
// it imports LCUpdaterCore.h (UIKit) and LCUpdaterService.h for token
// redaction. Translation.m logs Keychain failures via LCUpdaterLog, so
// its host test links this no-op instead of the real logger.
#import "LCUpdaterLog.h"

void LCUpdaterLog(NSString *format, ...) {
    (void)format;
}

void LCUpdaterLogAtLevel(LCUpdaterLogLevel level, NSString *format, ...) {
    (void)level;
    (void)format;
}

void LCUpdaterLogInvalidateExactSecrets(void) {
}
