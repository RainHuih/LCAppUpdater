// Host tests for UI-language error mapping.
#import <Foundation/Foundation.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#import "LCUpdaterLocalization.h"

static int failures = 0;

// Route-E r2 m7: the language override lives in the real
// standardUserDefaults (that is what the code under test
// reads), so restore it on every exit path we can reach —
// normal return, exit(), and TERM/INT from the test
// runner's timeout — not only at the end of main. A
// SIGKILL still leaves residue; nothing can prevent that.
static NSString *gSavedLanguage = nil;
static BOOL gHadSavedLanguage = NO;
static void RestoreLanguageOverride(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (gHadSavedLanguage) {
        [defaults setObject:gSavedLanguage
                     forKey:LCUpdaterLanguageDefaultsKey];
    } else {
        [defaults removeObjectForKey:LCUpdaterLanguageDefaultsKey];
    }
    [defaults synchronize];
}
static void RestoreAndReraise(int sig) {
    RestoreLanguageOverride();
    signal(sig, SIG_DFL);
    raise(sig);
}
#define CHECK(cond, name) do { if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } } while (0)

int main(void) {
    @autoreleasepool {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSString *saved = [defaults stringForKey:LCUpdaterLanguageDefaultsKey];
        gSavedLanguage = saved;
        gHadSavedLanguage = saved != nil;
        atexit(RestoreLanguageOverride);
        signal(SIGTERM, RestoreAndReraise);
        signal(SIGINT, RestoreAndReraise);

        [defaults setObject:@"en" forKey:LCUpdaterLanguageDefaultsKey];
        NSError *offline = [NSError errorWithDomain:NSURLErrorDomain
                                               code:NSURLErrorNotConnectedToInternet
                                           userInfo:nil];
        CHECK([LCUpdaterLocalizedErrorMessage(offline) isEqualToString:
               @"The Internet connection appears to be offline."],
              "offline English");
        NSError *timeout = [NSError errorWithDomain:NSURLErrorDomain
                                               code:NSURLErrorTimedOut
                                           userInfo:nil];
        CHECK([LCUpdaterLocalizedErrorMessage(timeout) isEqualToString:
               @"The request timed out."], "timeout English");
        CHECK(LCUpdaterLocalizedErrorMessage(nil) == nil, "nil preserved");
        // Prefix checks: macOS canonicalizes zh_CN to zh_Hans_CN.
        CHECK([[LCUpdaterUILocale() localeIdentifier] hasPrefix:@"en"],
              "English locale");

        // Structured own errors re-render after a language switch:
        // key + numeric argument, and a wrapped system error.
        NSError *http = LCUpdaterStructuredError(
            @"LCAppUpdater.AppDownloads", 1,
            @"Download failed (HTTP %ld).", @[@404]);
        CHECK([LCUpdaterLocalizedErrorMessage(http) isEqualToString:
               @"Download failed (HTTP 404)."],
              "structured HTTP English");
        NSError *wrapped = LCUpdaterStructuredError(
            @"LCAppUpdater", 3,
            @"Could not re-fetch this wrapped source without its signature. %@",
            @[offline]);
        CHECK([LCUpdaterLocalizedErrorMessage(wrapped) isEqualToString:
               @"Could not re-fetch this wrapped source without its signature. The Internet connection appears to be offline."],
              "structured wrapped English");
        CHECK([LCUpdaterRenderLocalizedMessageKey(
                   @"Using cache. %@", @[http]) isEqualToString:
               @"Using cache. Download failed (HTTP 404)."],
              "render Using cache English");

        [defaults setObject:@"zh-CN" forKey:LCUpdaterLanguageDefaultsKey];
        CHECK([LCUpdaterLocalizedErrorMessage(http) isEqualToString:
               @"下载失败（HTTP 404）。"],
              "structured HTTP re-renders Chinese");
        CHECK([LCUpdaterLocalizedErrorMessage(wrapped) isEqualToString:
               @"无法在去除签名后重新获取此包装源。似乎已断开与互联网的连接。"],
              "structured wrapped re-renders Chinese");
        CHECK([LCUpdaterRenderLocalizedMessageKey(
                   @"Using cache. %@", @[http]) isEqualToString:
               @"已使用缓存。下载失败（HTTP 404）。"],
              "render Using cache Chinese, detail kept");
        CHECK([LCUpdaterLocalizedErrorMessage(offline) isEqualToString:
               @"似乎已断开与互联网的连接。"], "offline Chinese");
        CHECK([[LCUpdaterUILocale() localeIdentifier] hasPrefix:@"zh"],
              "Chinese locale");
        CHECK([LCLocalized(@"Public tweak sources must use HTTPS. "
                             "Plain HTTP is only allowed for local "
                             "network addresses.")
                  hasPrefix:@"公网插件源必须使用 HTTPS"],
              "public-http refusal Chinese");
        // Sync purge/duplicate warnings render in Chinese, not
        // as untranslated English keys.
        CHECK([LCLocalized(@"The purged cloud copy is in use, but an older cloud copy could not be deleted and may still contain the translation API keys you removed. Delete the older LCAppUpdater sync Gist in GitHub; Cloud Sync will keep retrying the deletion.")
                  hasPrefix:@"已清除翻译设置"],
              "purge old-copy warning Chinese");
        CHECK([LCLocalized(@"Multiple cloud sync copies were found. This device keeps using its current copy and has not deleted the others, which may include a public copy. Enable Cloud Sync again with your sync password to merge them, delete the other LCAppUpdater sync Gists in GitHub, or change the sync password, reset, or delete the cloud copy to remove them.")
                  hasPrefix:@"发现多个云同步副本"],
              "duplicate kept-current warning Chinese");
        // Foreign English system text must not leak into Chinese UI.
        NSError *foreign = [NSError errorWithDomain:@"SomeHostDomain" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"Something broke badly"}];
        CHECK([LCUpdaterLocalizedErrorMessage(foreign) isEqualToString:
               @"无法完成此操作。"], "foreign text generic in Chinese UI");

        // Batch 6 sweep: keys added by batches 2/3/5 and the
        // route-E m1 gaps render Chinese (not English fallback),
        // placeholders intact.
        CHECK([LCLocalized(@"The tweak's backups could not be moved, so the change was cancelled.")
                  isEqualToString:@"插件备份无法移动，更改已取消。"],
              "batch6 move-backup failure Chinese");
        CHECK([LCLocalizedFormat(@"%@ (Tweaks: %lu)", @"Foo", (unsigned long)3)
                  isEqualToString:@"Foo（插件：3）"],
              "batch6 tweaks count Chinese");
        CHECK([LCLocalized(@"Delete Enabled Copy and Replace")
                  isEqualToString:@"删除已启用副本并替换"],
              "batch6 duplicate delete Chinese");
        CHECK([LCLocalizedFormat(@"Skipped over limit: %lu", (unsigned long)2)
                  isEqualToString:@"超出上限跳过：2"],
              "batch6 skipped-over-limit Chinese");
        CHECK([LCLocalized(@"Source payload is too complex to parse safely.")
                  isEqualToString:@"软件源内容过于复杂，无法安全解析。"],
              "batch6 payload-too-complex Chinese");
        CHECK([LCLocalized(@"Floating menu for LiveContainer")
                  isEqualToString:@"LiveContainer 悬浮菜单"],
              "batch6 recommended description Chinese");

        // Batch 7 direct IPA link entry keys render Chinese.
        CHECK([LCLocalized(@"Download IPA from URL")
                  isEqualToString:@"从链接下载 IPA"],
              "batch7 download IPA from URL Chinese");
        CHECK([LCLocalized(@"Paste a direct download link for an .ipa file.")
                  isEqualToString:@"粘贴 .ipa 文件的直链。"],
              "batch7 paste direct link Chinese");
        CHECK([LCLocalized(@"Paste a download link for a .dylib, .deb, or .ipa.")
                  isEqualToString:@"粘贴 .dylib、.deb 或 .ipa 的下载链接。"],
              "batch7 tweaks paste link Chinese");
        CHECK([LCLocalized(@"Download") isEqualToString:@"下载"] &&
              [LCLocalized(@"Direct Link") isEqualToString:@"直链"],
              "batch7 download/direct link Chinese");
        CHECK([LCLocalized(@"This link is not a supported IPA download link.")
                  isEqualToString:@"这个链接不是受支持的 IPA 下载链接。"],
              "batch7 unsupported link Chinese");
        CHECK([LCLocalized(@"The downloaded file is not a readable IPA. It was not handed to LiveContainer.")
                  isEqualToString:@"下载的文件不是可读的 IPA，未交给 LiveContainer。"],
              "batch7 unreadable IPA Chinese");
        CHECK([LCLocalized(@"The page closed before the download could start. Paste the link again.")
                  isEqualToString:@"页面已关闭，下载未能开始，请重新粘贴链接。"],
              "batch7 host-gone feedback Chinese");
        CHECK([LCLocalized(@"Import IPA from File")
                  isEqualToString:@"从文件导入 IPA"] &&
              [LCLocalized(@"Local File")
                  isEqualToString:@"本地文件"],
              "local import menu/origin Chinese");
        CHECK([LCLocalized(@"This file is not a supported IPA file.")
                  isEqualToString:@"这个文件不是受支持的 IPA 文件。"] &&
              [LCLocalized(@"The page closed before the import could start. Pick the file again.")
                  isEqualToString:@"页面已关闭，导入未能开始，请重新选择文件。"] &&
              [LCLocalized(@"Importing… %@")
                  isEqualToString:@"正在导入… %@"],
              "local import feedback Chinese");

        if (saved) {
            [defaults setObject:saved forKey:LCUpdaterLanguageDefaultsKey];
        } else {
            [defaults removeObjectForKey:LCUpdaterLanguageDefaultsKey];
        }
        if (failures) {
            NSLog(@"%d localization test(s) failed", failures);
            return 1;
        }
        NSLog(@"Localization tests passed");
    }
    return 0;
}
