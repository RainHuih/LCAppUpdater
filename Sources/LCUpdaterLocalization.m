// LCAppUpdater — runtime localization helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterLocalization.h"

static NSString * const LCUpdaterLanguageDefaultsKey = @"LCAppUpdaterLanguage";

BOOL LCUpdaterUsesEnglish(void) {
    static BOOL english = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *override = [[NSUserDefaults standardUserDefaults] stringForKey:LCUpdaterLanguageDefaultsKey];
        if (override.length) {
            english = [override.lowercaseString hasPrefix:@"en"];
            return;
        }
        NSString *preferred = [NSLocale preferredLanguages].firstObject ?: @"";
        if ([preferred.lowercaseString hasPrefix:@"en"]) {
            english = YES;
        } else if ([preferred.lowercaseString hasPrefix:@"zh"]) {
            english = NO;
        } else {
            NSString *code = [NSLocale currentLocale].languageCode.lowercaseString ?: @"";
            english = ![code hasPrefix:@"zh"];
        }
    });
    return english;
}

static NSDictionary<NSString *, NSString *> *LCUpdaterEnglishStrings(void) {
    static NSDictionary<NSString *, NSString *> *strings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        strings = @{
            @" · 异常": @" · Error",
            @" · 缓存": @" · Cached",
            @" · 预发布": @" · Pre-release",
            @"%@ · %@ · %lu 个应用%@": @"%@ · %@ · %lu apps%@",
            @"%@ · %lu 个应用": @"%@ · %lu apps",
            @"%@ · 尚未安装": @"%@ · Not installed",
            @"%@\nGitHub Token：%@": @"%@\nGitHub Token: %@",
            @"%lu 个 JSON 源 · %lu 个 GitHub 仓库": @"%lu JSON sources · %lu GitHub repos",
            @"%lu 个应用": @"%lu apps",
            @"%lu 个软件源异常/缓存，结果可能不是最新": @"%lu source(s) failed or cached; results may be stale",
            @"GitHub API 被拒绝，请检查 Token 权限。": @"GitHub API request was denied. Check the token permissions.",
            @"GitHub API 请求过于频繁，请稍后再试或填写 Token。": @"GitHub API rate limit reached. Try again later or add a token.",
            @"GitHub API 频率受限（未登录每小时 60 次）。建议在源管理中添加 Token。": @"GitHub API rate limit reached (60 requests/hour without a token). Add a token in Source Management.",
            @"GitHub Token 无效或权限不足。请在设置中更换一个具备 Contents: Read 权限的 Token。": @"The GitHub token is invalid or lacks permission. Use a token with Contents: Read access in Settings.",
            @"GitHub Token 无效，请在源管理中重新填写。": @"The GitHub token is invalid. Re-enter it in Source Management.",
            @"GitHub 仓库 · %lu": @"GitHub repositories · %lu",
            @"GitHub 授权": @"GitHub Access",
            @"JSON 源": @"JSON Source",
            @"JSON 源或 GitHub 仓库": @"JSON source or GitHub repository",
            @"JSON 源：%lu · GitHub 仓库：%lu": @"JSON: %lu · GitHub: %lu",
            @"JSON 软件源 · %lu": @"JSON sources · %lu",
            @"LC 签名接口执行异常。": @"LiveContainer's signing API raised an exception.",
            @"LCAppUpdater 以 MIT 许可发布，仅在 LiveContainer 宿主界面中运行。": @"LCAppUpdater is released under the MIT License and runs only in LiveContainer's host UI.",
            @"ghp_… 或 github_pat_…": @"ghp_… or github_pat_…",
            @"https://example.com/apps.json 或 owner/repo": @"https://example.com/apps.json or owner/repo",
            @"上次刷新：%@": @"Last refresh: %@",
            @"下载内容不是有效的 arm64 Mach-O 插件（可能是登录页或错误 JSON）。为避免损坏 LiveContainer，已取消替换。": @"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer.",
            @"下载大小与 GitHub Release 声明的不一致，已取消替换。": @"The download size does not match the GitHub Release metadata. Replacement was cancelled.",
            @"不是有效的 URL。": @"That is not a valid URL.",
            @"仅能在 LiveContainer 主界面重启。": @"The plugin can only restart from LiveContainer's host UI.",
            @"仓库 %@": @"Repository %@",
            @"仓库": @"Repository",
            @"仓库源不存在": @"Repository source not found",
            @"保存": @"Save",
            @"共享": @"Shared",
            @"关于": @"About",
            @"关闭": @"Close",
            @"删除 GitHub 仓库源？": @"Delete GitHub repository source?",
            @"删除 JSON 软件源？": @"Delete JSON source?",
            @"删除": @"Delete",
            @"删除仓库": @"Delete Repository",
            @"删除此源": @"Delete Source",
            @"刷新": @"Refresh",
            @"刷新于 %@": @"Refreshed %@",
            @"刷新检查": @"Check Again",
            @"加载失败": @"Failed to Load",
            @"历史版本 · %lu": @"Version History · %lu",
            @"历史版本": @"Version History",
            @"发现插件更新": @"Tweak Update Available",
            @"发现新版本 %@": @"Version %@ Available",
            @"发现新版本 %@。": @"Version %@ is available.",
            @"发现新版本": @"New Version Available",
            @"取消": @"Cancel",
            @"只会从本插件删除这个仓库；删除后不再参与更新检查。": @"This only removes the repository from this plugin. It will no longer be checked for updates.",
            @"可从下方列表选择版本安装": @"Choose a version below to install",
            @"可更新 · %lu": @"Updates · %lu",
            @"可更新到 %@": @"Update available: %@",
            @"地址": @"Address",
            @"、": @", ",
            @"好": @"OK",
            @"安装": @"Install",
            @"安装应用后会显示在这里。": @"Installed apps will appear here.",
            @"将添加为 GitHub 仓库源。": @"Will be added as a GitHub repository source.",
            @"将添加为 JSON 软件源。": @"Will be added as a JSON source.",
            @"尚未刷新": @"Not refreshed yet",
            @"尚未安装": @"Not installed",
            @"已使用缓存": @"Using Cache",
            @"已安装 %@": @"Installed %@",
            @"已安装": @"Installed",
            @"已安装的应用": @"Installed Apps",
            @"已是最新 · %lu": @"Up to Date · %lu",
            @"已是最新版本 %@": @"Up to date: %@",
            @"已是最新版本 %@。": @"Version %@ is up to date.",
            @"已是最新版本": @"Up to Date",
            @"已更新到 %@ 并完成签名。请重启 LiveContainer 后生效。": @"Updated to %@ and signed successfully. Restart LiveContainer to apply.",
            @"已绑定 %@": @"Bound to %@",
            @"已配置": @"Configured",
            @"已锁定": @"Locked",
            @"已隐藏": @"Hidden",
            @"应用 · %lu": @"Apps · %lu",
            @"应用": @"App",
            @"应用信息不可用": @"App information unavailable",
            @"当前 LiveContainer 不提供自动重启接口，请手动从多任务中划掉后再打开。": @"This LiveContainer version does not provide an automatic restart API. Remove it from the app switcher and open it again.",
            @"当前 LiveContainer 没有可用的签名证书或 ZSign 接口。请先在 LC 中配置证书，再到 Tweaks 页签名。旧插件未被替换。": @"LiveContainer has no usable signing certificate or ZSign API. Configure a certificate and sign the tweak in Tweaks first. The old plugin was not replaced.",
            @"当前": @"Current",
            @"当前未安装此应用": @"This app is not installed",
            @"当前版本 %@，新版本 %@。\n\n%@": @"Current version: %@\nNew version: %@\n\n%@",
            @"当前版本": @"Current Version",
            @"当前绑定": @"Current Binding",
            @"找不到这个仓库，或 Releases 未公开。": @"Repository not found, or its Releases are not public.",
            @"插件更新": @"Tweak Update",
            @"搜索应用、包名或来源": @"Search apps, bundle IDs, or sources",
            @"搜索应用、包名或源名称": @"Search apps, bundle IDs, or source names",
            @"支持 AltStore / SideStore 风格的 JSON 源地址，以及 GitHub 仓库链接（https://github.com/owner/repo 或 owner/repo）。系统会自动识别类型。": @"Supports AltStore/SideStore-style JSON source URLs and GitHub repository links (https://github.com/owner/repo or owner/repo). The type is detected automatically.",
            @"新版本": @"new version",
            @"无可用版本": @"No Version Available",
            @"无法下载软件源。": @"Unable to download the source.",
            @"无法写入临时文件。": @"Unable to write the temporary file.",
            @"无法备份当前插件，已取消更新。": @"Unable to back up the current tweak. Update cancelled.",
            @"无法添加": @"Unable to Add",
            @"无法获取 GitHub Releases。": @"Unable to fetch GitHub Releases.",
            @"无法解析 GitHub Releases。": @"Unable to parse GitHub Releases.",
            @"无法识别为 GitHub 仓库链接，请使用 https://github.com/owner/repo 或 owner/repo。": @"Could not recognize a GitHub repository. Use https://github.com/owner/repo or owner/repo.",
            @"显示悬浮按钮": @"Show Floating Button",
            @"展开": @"Expand",
            @"折叠": @"Collapse",
            @"暂无可用更新": @"No Updates Available",
            @"更新": @"Update",
            @"更新失败": @"Update Failed",
            @"更新完成": @"Update Complete",
            @"替换插件失败，旧插件未被覆盖。": @"Failed to replace the tweak. The old plugin was not overwritten.",
            @"最新 Release 中没有 LCAppUpdater.dylib。请确认 GitHub Actions 已把产物挂到 Release 上。": @"The latest Release does not contain LCAppUpdater.dylib. Make sure GitHub Actions attached the artifact to the Release.",
            @"有 %lu 个更新": @"%lu update(s) available",
            @"未匹配软件源 · %lu": @"No Matching Source · %lu",
            @"未匹配软件源": @"No Matching Source",
            @"未命名源": @"Unnamed Source",
            @"未在 Documents/Tweaks 中找到 LCAppUpdater.dylib。请先通过 Tweaks 页面导入一次。": @"LCAppUpdater.dylib was not found in Documents/Tweaks. Import it once from the Tweaks page first.",
            @"未找到插件更新（私有仓库未登录时会返回 404）。请到设置中填写 GitHub Token，或将仓库设为公开并发布 Release。": @"Tweak update not found (a private repository returns 404 when unauthenticated). Add a GitHub token in Settings, or make the repository public and publish a Release.",
            @"未知错误": @"Unknown error",
            @"未绑定": @"Not Bound",
            @"未绑定包名（仍可浏览并安装 Release）": @"No bundle ID bound (Releases can still be browsed and installed)",
            @"未能发起自动重启，请手动关闭并重新打开 LiveContainer。": @"Could not start an automatic restart. Close and reopen LiveContainer manually.",
            @"未能自动重启": @"Automatic Restart Failed",
            @"未配置 Token 时，GitHub API 限制为每小时 60 次请求。若更新仓库是私有的，检查插件更新也会返回 404，必须填写具备 Contents: Read 权限的 Token。建议使用权限尽量小的 fine-grained token。Token 保存在 LiveContainer 的 UserDefaults（LCAppUpdaterGitHubToken）中，不是钥匙串。": @"Without a token, GitHub API access is limited to 60 requests per hour. Private update repositories return 404, so a token with Contents: Read access is required. Use a fine-grained token with minimal permissions. The token is stored in LiveContainer's UserDefaults (LCAppUpdaterGitHubToken), not the Keychain.",
            @"未配置（每小时限 60 次）": @"Not configured (60 requests/hour)",
            @"本次启动期间不再显示悬浮按钮。重新打开 LiveContainer 后会再出现。": @"The floating button will stay hidden until LiveContainer is reopened.",
            @"来源中没有可安装的 IPA。": @"This source contains no installable IPA.",
            @"来源信息": @"Source Information",
            @"来源详情": @"Source Details",
            @"来源：%@": @"Sources: %@",
            @"查看源管理": @"Open Source Management",
            @"检查插件更新": @"Check for Tweak Update",
            @"检查更新失败": @"Update Check Failed",
            @"检查更新失败（HTTP %ld）。": @"Update check failed (HTTP %ld).",
            @"正在下载、校验并重新签名 LCAppUpdater.dylib…": @"Downloading, validating, and re-signing LCAppUpdater.dylib…",
            @"正在加载软件源": @"Loading Sources",
            @"正在扫描 LiveContainer 中已安装的应用…": @"Scanning apps installed in LiveContainer…",
            @"正在更新插件": @"Updating Tweak",
            @"正在检查…": @"Checking…",
            @"正在检查更新": @"Checking for Updates",
            @"正在检查更新…": @"Checking for updates…",
            @"正在读取已安装应用和软件源…": @"Reading installed apps and sources…",
            @"正在读取应用": @"Reading Installed Apps",
            @"正在读取所有 JSON 源和 GitHub Releases…": @"Reading all JSON sources and GitHub Releases…",
            @"正常": @"OK",
            @"此源加载失败": @"This Source Failed to Load",
            @"此源没有应用": @"This Source Has No Apps",
            @"没有匹配的应用": @"No Matching Apps",
            @"没有可安装的新版本。请先检查更新。": @"No installable update is available. Check for an update first.",
            @"没有可安装的版本": @"No Installable Version",
            @"没有可浏览的应用": @"No Apps to Browse",
            @"没有已安装的应用": @"No Installed Apps",
            @"没有应用需要更新，或还没有匹配到软件源。": @"No apps need updates, or no matching sources were found.",
            @"没有找到该仓库的 Release，或 Token 无权访问。请先推送 v* 标签以发布 LCAppUpdater.dylib，或检查仓库名。": @"No matching Release was found, or the token cannot access it. Push a v* tag to publish LCAppUpdater.dylib, or check the repository name.",
            @"没有找到这个包名对应的 JSON 源或已绑定 GitHub 仓库。": @"No JSON source or bound GitHub repository matches this bundle ID.",
            @"添加 JSON 源或 GitHub 仓库后即可检查更新。": @"Add a JSON source or GitHub repository to check for updates.",
            @"添加 JSON 源或 GitHub 仓库后，应用会按来源显示在这里。": @"Add a JSON source or GitHub repository; its apps will be grouped here by source.",
            @"添加": @"Add",
            @"添加后即可浏览应用、检查更新。": @"Add sources to browse apps and check for updates.",
            @"添加源": @"Add Source",
            @"添加软件源": @"Add Source",
            @"清空搜索或换一个关键词。": @"Clear the search or try another keyword.",
            @"清除 Token": @"Clear Token",
            @"轻触打开更新界面，拖动调整位置，长按隐藏": @"Tap to open updates. Drag to move. Long-press to hide.",
            @"源不是有效的 AltStore JSON。": @"The source is not valid AltStore JSON.",
            @"源管理": @"Source Management",
            @"源返回的内容中没有可安装的 IPA。": @"The source did not return any installable IPA.",
            @"点击清除绑定": @"Tap to clear the binding",
            @"状态": @"Status",
            @"界面与显示": @"Interface & Display",
            @"稍后": @"Later",
            @"立即更新": @"Update Now",
            @"立即重启": @"Restart Now",
            @"管理": @"Manage",
            @"管理软件源与更新": @"Manage sources and updates",
            @"绑定后，这个仓库会按应用的包名参与更新检查。": @"After binding, this repository participates in update checks using the app's bundle ID.",
            @"绑定后，这个仓库的 Releases 会按该包名参与更新检查。": @"After binding, this repository's Releases participate in update checks using that bundle ID.",
            @"绑定已安装应用": @"Bind Installed App",
            @"绑定应用": @"Bind App",
            @"绿点正常，橙点使用缓存，红点加载失败。点按来源进入详情，可查看应用、绑定仓库或删除来源。": @"Green: OK. Orange: cached. Red: failed. Tap a source to view apps, bind a repository, or delete it.",
            @"缓存": @"Cached",
            @"网络失败，已使用缓存。%@": @"Network request failed; using cache. %@",
            @"自动签名失败，且回滚未成功。备份仍在：%@": @"Automatic signing failed and rollback did not succeed. Backup remains at: %@",
            @"自动签名失败，已恢复旧插件。%@": @"Automatic signing failed. The old plugin was restored. %@",
            @"设置": @"Settings",
            @"试试其他关键词，或清空搜索。": @"Try another keyword or clear the search.",
            @"该仓库可能是私有的，请在设置中填写 GitHub Token。": @"The repository may be private. Add a GitHub token in Settings.",
            @"该版本没有提供更新说明。": @"This release did not include update notes.",
            @"请从多任务中划掉 LiveContainer 后再打开。": @"Remove LiveContainer from the app switcher, then open it again.",
            @"请在 LiveContainer 主界面中更新插件。": @"Update the tweak from LiveContainer's host UI.",
            @"请检查 LiveContainer 的签名证书。": @"Check LiveContainer's signing certificate.",
            @"请输入源地址。": @"Enter a source URL.",
            @"软件源 %lu 个应用 · %lu 个可更新": @"%lu source apps · %lu update(s)",
            @"软件源": @"Sources",
            @"软件源更新": @"Source Updates",
            @"软件源没有返回应用，请检查源状态。": @"The sources did not return any apps. Check their status.",
            @"软件源状态有异常": @"Source Status Warning",
            @"软件源还是空的": @"No Sources Yet",
            @"输入后将自动判断源类型。": @"The source type will be detected automatically.",
            @"还没有 GitHub 仓库": @"No GitHub Repositories",
            @"还没有 JSON 软件源": @"No JSON Sources",
            @"还没有软件源": @"No Sources Yet",
            @"这个 GitHub 仓库已不在源列表中，请返回后刷新。": @"This GitHub repository is no longer in the source list. Go back and refresh.",
            @"这个 GitHub 仓库已经添加过了。": @"This GitHub repository has already been added.",
            @"这个 JSON 源已经添加过了。": @"This JSON source has already been added.",
            @"这个仓库的 Releases 里没有 .ipa 文件。": @"This repository's Releases contain no .ipa files.",
            @"这个地址会同时从 LiveContainer 的源列表中移除。": @"This address will also be removed from LiveContainer's source list.",
            @"这个应用在当前软件源里还没有可下载的 IPA。": @"No downloadable IPA for this app exists in the current sources.",
            @"部分源无法读取或已回退缓存，更新结果可能不是最新。": @"Some sources failed or used cached data. Update results may be stale.",
            @"重装": @"Reinstall",
            @"隐藏": @"Hide",
            @"隐藏更新按钮": @"Hide Update Button",
            @"需要重启": @"Restart Required",
            @"默认从 RainHuih/LCAppUpdater 的 GitHub Releases 检查 LCAppUpdater.dylib。若你 fork 或迁移了仓库，可在此修改。更新会原子替换 Tweaks 目录中的插件并用 LiveContainer 证书重新签名，随后需重启才能生效。": @"By default, LCAppUpdater.dylib is checked against GitHub Releases in RainHuih/LCAppUpdater. Change the repository here if you use a fork or mirror. Updates atomically replace the tweak in Tweaks, re-sign it with LiveContainer's certificate, and require a restart.",
            @"默认关闭，入口是应用列表里的图标": @"Off by default; use the Apps-list icon to open the plugin",
            @"默认通过应用列表中的「软件源更新」图标打开本插件（默认进入「更新」页），而不会启动访客应用。也可长按底部标签栏打开。悬浮按钮默认关闭，可在此重新打开。": @"Open the plugin from the “Source Updates” icon in the Apps list (it opens on Updates) without launching a guest app. You can also long-press LiveContainer's tab bar. The floating button is off by default and can be re-enabled here.",
            @"管理 JSON 源、GitHub 仓库和源状态": @"Manage JSON sources, GitHub repositories, and source status",
            @"应用、包名、来源": @"apps, bundle IDs, or sources"
        };
    });
    return strings;
}

NSString *LCLocalized(NSString *key) {
    if (!key.length || !LCUpdaterUsesEnglish()) {
        return key;
    }
    return LCUpdaterEnglishStrings()[key] ?: key;
}

NSString *LCLocalizedFormat(NSString *format, ...) {
    NSString *localized = LCLocalized(format ?: @"");
    va_list args;
    va_start(args, format);
    NSString *result = [[NSString alloc] initWithFormat:localized arguments:args];
    va_end(args);
    return result;
}
