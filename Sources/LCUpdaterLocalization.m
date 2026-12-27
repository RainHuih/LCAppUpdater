// LCAppUpdater — runtime localization helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterLocalization.h"
#import <errno.h>

NSString * const LCUpdaterLanguageDefaultsKey = @"LCAppUpdaterLanguage";
NSString * const LCUpdaterErrorMessageKeyUserInfoKey =
    @"LCAppUpdaterErrorMessageKey";
NSString * const LCUpdaterErrorMessageArgumentsUserInfoKey =
    @"LCAppUpdaterErrorMessageArguments";

BOOL LCUpdaterUsesEnglish(void) {
    // The Settings language picker (System / English / 中文) writes
    // this override; read it every time so a change applies without
    // restarting LiveContainer. Only the system-language result is
    // cached.
    NSString *override = [[NSUserDefaults standardUserDefaults]
        stringForKey:LCUpdaterLanguageDefaultsKey];
    if (override.length) {
        // Only en/zh overrides are honoured; an unknown
        // value (synced/restored garbage like "fr") falls
        // through to the system language instead of being
        // read as Chinese.
        NSString *lower = override.lowercaseString;
        if ([lower hasPrefix:@"en"]) {
            return YES;
        }
        if ([lower hasPrefix:@"zh"]) {
            return NO;
        }
    }
    static BOOL systemEnglish = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *preferred = [NSLocale preferredLanguages].firstObject ?: @"";
        if ([preferred.lowercaseString hasPrefix:@"en"]) {
            systemEnglish = YES;
        } else if ([preferred.lowercaseString hasPrefix:@"zh"]) {
            systemEnglish = NO;
        } else {
            NSString *code = [NSLocale currentLocale].languageCode.lowercaseString ?: @"";
            systemEnglish = ![code hasPrefix:@"zh"];
        }
    });
    return systemEnglish;
}

static NSDictionary<NSString *, NSString *> *LCUpdaterChineseStrings(void) {
    static NSDictionary<NSString *, NSString *> *strings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        strings = @{
        // Localization table, organized by page/area. Keys are the
        // English strings (English-primary); values are zh-CN.
        // Entries are alphabetical by key within each section.

        // ============================================================
        // MARK: - Common
        // Shared actions, format strings, badges and labels used on more
        // than one page.
        // ============================================================
            @" · Pre-release": @" · 预发布",
            @"%@ (%@)": @"%@（%@）",
            @"%@ %@": @"%@ %@",
            @"%@ · %@": @"%@ · %@",
            @"%@, %@": @"%@，%@",
            @"%@: %@": @"%@：%@",
            @"%lud ago": @"%lu天前",
            @"%luh %lum ago": @"%lu小时%lu分前",
            @"%lum %lus ago": @"%lu分%lu秒前",
            @"%lus ago": @"%lu秒前",
            @", ": @"，",
            @"App": @"应用",
            @"App updates: %lu": @"应用更新：%lu",
            @"Cancel": @"取消",
            @"Done": @"完成",
            @"Clear": @"清空",
            @"Close": @"关闭",
            @"Collapse": @"收起",
            @"Copied": @"已复制",
            @"Refreshed": @"已刷新",
            @"Refresh failed": @"刷新失败",
            @"Verifying download…": @"正在校验下载…",
            @"Restored": @"已恢复",
            @"Source deleted": @"软件源已删除",
            @"Source added": @"软件源已添加",
            @"Download paused": @"下载已暂停",
            @"Download resumed": @"下载已继续",
            @"Download cancelled": @"下载已取消",
            @"Download complete": @"下载完成",
            @"Install complete": @"安装完成",
            @"Deleted": @"已删除",
            @"Cleared": @"已清空",
            @"Following": @"已关注",
            @"Unfollowed": @"已取消关注",
            @"Source bound": @"已绑定软件源",
            @"Unbound": @"已解绑",
            @"All tweaks up to date": @"全部插件已是最新",
            @"%lu tweak updates available": @"%lu 个插件有更新",
            @"Credentials saved": @"凭据已保存",
            @"Credentials cleared": @"凭据已清除",
            @"The saved token could not be removed from the Keychain. It will not be used, and removal will be retried.": @"保存的 token 未能从钥匙串中删除。它不会被使用，删除会自动重试。",
            @"Danger Zone": @"危险操作",
            @"Delete": @"删除",
            @"Translation settings, including API keys, will be removed from the cloud copy on the next sync. This device keeps its local settings. A device that still includes translation sync will upload the keys again, so turn it off there too.": @"翻译设置（包括 API key）将在下次同步时从云端副本中删除。本机保留本地设置。仍开启翻译同步的设备会重新上传 key，请在那边也关闭。",
            @"Archived IPAs above the new limit will be deleted now.": @"超出新上限的已归档 IPA 将立即删除。",
            @"Archived IPAs above the new limit were deleted.": @"超出新上限的已归档 IPA 已删除。",
            @"Restoring this backup sets Keep IPAs to %lu (now %lu). Archived IPAs above the new limit will be deleted now. Cancel stops the restore.": @"恢复此备份会将保留 IPA 数设为 %lu（当前 %lu），超出新上限的已归档 IPA 将立即删除。取消将中止恢复。",
            @"Automatic signing failed and rollback did not succeed.": @"自动签名失败，回滚也未成功。",
            @"Keep": @"保留",
            @"Keep Fewer IPAs?": @"减少保留的 IPA？",
            @"LCAppUpdater cannot delete itself.": @"LCAppUpdater 不能删除自身。",
            @"LCAppUpdater cannot disable itself.": @"LCAppUpdater 不能禁用自身。",
            @"LCAppUpdater cannot rename itself.": @"LCAppUpdater 不能重命名自身。",
            @"That name is reserved by LiveContainer.": @"该名称为 LiveContainer 保留名称。",
            @"This .deb contains a file that cannot be installed as a tweak.": @"此 .deb 包含不能作为 tweak 安装的文件。",
            @"This IPA file no longer matches its download record, so it was not installed. Delete it, or keep it?": @"此 IPA 文件与下载记录不符，未安装。删除还是保留？",
            @"Copy owner/repo": @"复制 owner/repo",
            @"Copy URL": @"复制 URL",
            @"Share": @"分享",
            @"%lld sec left": @"剩余 %lld 秒",
            @"%lld min left": @"剩余 %lld 分钟",
            @"%lld hr %lld min left": @"剩余 %lld 小时 %lld 分钟",
            @"Bundle ID: %@": @"Bundle ID：%@",
            @"IPA: %@": @"IPA：%@",
            @"iOS %@+": @"iOS %@+",
            @"Warning: IPA bundle ID %@ differs from the source listing %@.": @"警告：IPA 的 Bundle ID %@ 与源中标注的 %@ 不一致。",
            @"Warning: IPA size %@ differs from the source listing %@.": @"警告：IPA 大小 %@ 与源中标注的 %@ 不一致。",
            @"Install is blocked because this IPA does not match the listing.": @"此 IPA 与标注不一致，安装已被阻止。",
            @"Warning: could not verify this IPA against the source listing.": @"警告：无法核对这个 IPA 与源中标注是否一致。",
            @"Warning: IPA version %@ differs from the source listing %@.": @"警告：IPA 版本 %@ 与源中标注的 %@ 不一致。",
            @"Downloading… %ld%%%@%@": @"正在下载… %ld%%%@%@",
            @"Downloading…": @"正在下载…",
            @"Error": @"错误",
            @"Expand": @"展开",
            @"GitHub": @"GitHub",
            @"Hidden": @"已隐藏",
            @"Ignore": @"忽略",
            @"Ignored": @"已忽略",
            @"Install": @"安装",
            @"LCAppUpdater update: %@": @"LCAppUpdater 更新：%@",
            @"Locked": @"已锁定",
            @"Unlock": @"解锁",
            @"Unlock Code": @"解锁码",
            @"Buy Unlock Code": @"购买解锁码",
            @"Unlocking": @"正在解锁",
            @"Checking unlock code…": @"正在验证解锁码…",
            @"Checking whether this UDID is already unlocked…": @"正在检查此 UDID 是否已解锁…",
            @"Unlock Failed": @"解锁失败",
            @"Unlocked": @"已解锁",
            @"Unlock %@": @"解锁 %@",
            @"Unlock failed. Check the code and try again.": @"解锁失败，请检查解锁码后重试。",
            @"Enter the UDID and unlock code.": @"请输入 UDID 和解锁码。",
            @"That UDID does not look valid. Check it and try again.": @"该 UDID 格式不正确，请检查后重试。",
            @"Unlocked. Refresh the source to download.": @"已解锁，刷新软件源后即可下载。",
            @"Unlock requires an HTTPS address.": @"解锁需要 HTTPS 地址。",
            @"Your UDID and unlock code will be sent to %@, and your UDID will be sent there again to refresh the source.": @"你的 UDID 和解锁码将发送到 %@，之后刷新软件源时还会再次把 UDID 发送到该地址。",
            @"Your UDID and unlock code will be sent to %@. Your UDID will also be sent to %@ to refresh the source.": @"你的 UDID 和解锁码将发送到 %@；刷新软件源时，你的 UDID 还会发送到 %@。",
            @"Your UDID will be sent to %@ to check whether it is already unlocked and to refresh the source. This source did not provide an HTTPS unlock address, so leave the code blank: a code cannot be redeemed here.": @"你的 UDID 将发送到 %@，用于检查是否已解锁并刷新软件源。该软件源没有提供 HTTPS 解锁地址，请将解锁码留空：此处无法兑换解锁码。",
            @"Could not confirm this UDID is unlocked for this source. Try again later.": @"未能确认此 UDID 已解锁该软件源，请稍后重试。",
            @"If this UDID was already unlocked, leave the code blank and tap Unlock to check without using a code.": @"如果此 UDID 已经解锁，请将解锁码留空，点「解锁」即可检查，不会消耗解锁码。",
            @"Unlock could not start. Try again.": @"解锁未能开始，请重试。",
            @"An unlock for this source is already in progress.": @"该软件源的解锁正在进行中。",
            @"This source could not be verified, so your unlock code was not used. Try again later.": @"无法验证该软件源，解锁码未被使用。请稍后重试。",
            @"The source was removed, so the unlock was not applied. Re-add the source and leave the code blank to check without using a code.": @"该软件源已被移除，解锁未生效。请重新添加该软件源，并将解锁码留空检查，无需再用解锁码。",
            @"Already unlocked for this UDID? Leave the code blank and tap Unlock to check without using a code.": @"此 UDID 已解锁？解锁码留空，点「解锁」即可检查，不会消耗解锁码。",
            @"Could not confirm this UDID is unlocked for this source. Enter an unlock code to continue, or try again.": @"未能确认此 UDID 已解锁该软件源。请输入解锁码继续，或稍后重试。",
            @"Source Disabled": @"软件源已停用",
            @"Set API Key": @"设置 API Key",
            @"Set an API key to load the model list, or enter a model name manually.": @"设置 API Key 后可加载模型列表，或手动输入模型名称。",
            @"Manage": @"管理",
            @"Open source linking, archives, and app options": @"打开源关联、归档和应用选项",
            @"More Actions": @"更多操作",
            @"More: %lu…": @"另有：%lu 个…",
            @"Never": @"从未",
            @"new version": @"新版本",
            @"None": @"无",
            @"OK": @"好",
            @"Restore": @"恢复",
            @"Retry": @"重试",
            @"Save": @"保存",
            @"Shared": @"共享",
            @"Size: %@": @"大小：%@",
            @"Source": @"软件源",
            @"This release did not include update notes.": @"该版本没有提供更新说明。",
            @"Tip: you can also long-press LiveContainer's bottom tab bar to open the plugin.": @"提示：也可以长按 LiveContainer 底部标签栏打开本插件。",
            @"Tweak updates: %lu": @"插件更新：%lu",
            @"Unknown": @"未知",
            @"Up to date: %@": @"已是最新版本 %@",
            @"Update": @"更新",
            @"Update available: %@": @"可更新到 %@",
            @"Update Complete": @"更新完成",
            @"Update Failed": @"更新失败",
            @"Update to %@": @"更新到 %@",
            @"Updates Available": @"有可用更新",

        // ============================================================
        // MARK: - Installed / Sources
        // Installed tab, Sources (browse) tab, source management and
        // source detail, add-source flow.
        // ============================================================
            @"%@ (%lu)": @"%@ (%lu)",
            @"%@ · using cache": @"%@ 加载失败 · 用缓存",
            @"%@ · load failed": @"%@ 加载失败",
            @"%lu sources failed · cache": @"%lu 个源失败 · 用缓存",
            @"%@ · Apps: %lu": @"%@ · 应用：%lu",
            @"%@, Apps: %lu": @"%@，应用：%lu",
            @"%@\nGitHub Token: %@": @"%@\nGitHub Token：%@",
            @"Grid": @"网格",
            @"Add": @"添加",
            @"Add %@": @"添加 %@",
            @"Add All": @"全部添加",
            @"Add as App Source": @"添加为软件源",
            @"Add as App Source Anyway": @"仍添加为软件源",
            @"Add all recommended sources": @"添加全部推荐软件源",
            @"Added": @"已添加",
            @"Added %lu, failed %lu:\n%@": @"已添加 %lu 个，失败 %lu 个：\n%@",
            @"Adds this source": @"添加此软件源",
            @"Manual": @"输入",
            @"One source per line: https://example.com/apps.json or owner/repo": @"每行一个软件源：https://example.com/apps.json 或 owner/repo",
            @"Pasteboard": @"剪贴板",
            @"Add Source": @"添加软件源",
            @"Add sources to browse apps and check for updates.": @"添加后即可浏览应用、检查更新。",
            @"Address": @"地址",
            // 1.5.20: browse-page layouts, source pills, sort, detail extras.
            @"All": @"全部",
            @"Already linked: %lu": @"已关联：%lu",
            @"Ambiguous (skipped): %lu": @"有歧义（已跳过）：%lu",
            @"Apps linked: %lu": @"已关联应用：%lu",
            @"Apps · %lu": @"应用 · %lu",
            @"Apps: %lu": @"应用：%lu",
            @"Auto-Link": @"自动关联",
            @"Sources not loaded: %lu": @"未加载的软件源：%lu",
            @"Auto-Link Unmatched Apps?": @"自动关联未匹配应用？",
            @"Batch Import / Export": @"批量导入 / 导出",
            @"Browse": @"浏览",
            @"Clear the search or try another keyword.": @"清空搜索或换一个关键词。",
            @"Clipboard is empty or has no text.": @"剪贴板为空或没有文本。",
            @"Configured": @"已配置",
            @"Could not recognize a GitHub repository. Use https://github.com/owner/repo or owner/repo.": @"无法识别为 GitHub 仓库链接，请使用 https://github.com/owner/repo 或 owner/repo。",
            @"Current: %@": @"当前：%@",
            @"Default Order": @"默认排序",
            @"Delete GitHub Repository?": @"删除此 GitHub 软件源？",
            @"Delete JSON source?": @"删除 JSON 软件源？",
            @"Delete Repository": @"删除仓库",
            @"Delete Source": @"删除此软件源",
            @"this repository": @"此仓库",
            @"this source": @"此软件源",
            @"Duplicate sources: %lu": @"重复软件源：%lu",
            @"Enter a source URL.": @"请输入软件源地址。",
            @"Failed to Load": @"加载失败",
            @"GitHub repositories · %lu": @"GitHub 仓库 · %lu",
            @"Ignore This App": @"忽略此应用",
                        @"Import Sources from Clipboard?": @"从剪贴板导入软件源？",
            @"Installed": @"已安装",
            @"Invalid entries: %lu": @"无效条目：%lu",
            @"JSON Source": @"JSON 软件源",
            @"JSON source or GitHub repository": @"JSON 软件源或 GitHub 仓库",
            @"GitHub repositories": @"GitHub 仓库",
            @"JSON sources": @"JSON 软件源",
            @"JSON sources · %lu": @"JSON 软件源 · %lu",
            @"JSON sources: %lu · GitHub repos: %lu": @"JSON 软件源：%lu · GitHub 仓库：%lu",
            @"Last Failure": @"上次失败",
            @"Last refresh": @"上次刷新",
            @"Last refresh: %@": @"上次刷新：%@",
            @"Last Success": @"上次成功",
            @"Last success: %@": @"上次成功：%@",
            @"Last success: never": @"上次成功：从未",
            @"Layout": @"布局",
            @"Link Installed App": @"关联已安装应用",
            @"Linked to %@": @"已关联 %@",
            @"List": @"列表",
            @"Load Saved Sources": @"加载已保存的软件源",
            @"Loading sources": @"正在加载软件源",
            @"Source refresh timed out": @"软件源刷新超时",
            @"Name A–Z": @"名称 A–Z",
            @"New sources: %lu": @"新增软件源：%lu",
            @"No apps in this source": @"此软件源没有应用",
            @"No apps to browse": @"没有可浏览的应用",
            @"No exact match: %lu": @"无精确匹配：%lu",
            @"No GitHub Repositories": @"还没有 GitHub 仓库",
            @"No Installed Apps": @"没有已安装的应用",
            @"No JSON Sources": @"还没有 JSON 软件源",
            @"No matching apps": @"没有匹配的应用",
            @"No sources to copy.": @"没有可复制的软件源。",
            @"No Version Available": @"无可用版本",
            @"Normal": @"正常",
            @"Not configured (60 requests/hour)": @"未配置（每小时限 60 次）",
            @"Not refreshed yet": @"尚未刷新",
            @"Only exact bundle ID matches are linked. Ambiguous apps are skipped.": @"仅关联 Bundle ID 精确匹配的应用；有歧义的应用会跳过。",
            @"Tap to dismiss": @"点按关闭",
            @"Switches between list and grid": @"切换列表与网格",
            @"Filter and Sort": @"筛选与排序",
            @"Opens filter and sort options": @"打开筛选与排序选项",
            @"Sources and Sort": @"源与排序",
            @"Opens source and sort options": @"打开源与排序选项",
            @"Opens filter options": @"打开筛选选项",
            @"Opens layout options": @"打开布局选项",
            @"Opens sort options": @"打开排序选项",
            @"Opens source filter options": @"打开软件源筛选选项",
            @"Reading Installed Apps": @"正在读取应用",
            @"Recently Updated": @"最近更新",
            @"Recommended Sources": @"推荐软件源",
            @"Refresh": @"刷新",
            @"Reloads only this source, not the others": @"只重新拉取这个软件源，不刷新其他软件源",
            @"Repository": @"仓库",
            @"Repository not found": @"仓库不存在",
            @"Repository not found, or its Releases are not public.": @"找不到这个仓库，或 Releases 未公开。",
            @"Stop Ignoring": @"取消忽略",
            @"Updates for this app are ignored.": @"此应用的更新已被忽略。",
            @"Ignore all updates for this app.": @"忽略此应用的全部更新。",
            @"Retry loading %@": @"重新加载 %@",
            @"Retry This Source": @"重试此软件源",
            @"Retrying…": @"正在重试…",
            @"Search apps, bundle IDs, or sources": @"搜索应用、包名或软件源",
            @"Search tweaks": @"搜索插件",
            @"No Results": @"无结果",
            @"Selected": @"已选择",
            @"Shows version history and app details": @"显示版本历史与应用详情",
            @"Sort": @"排序",
            @"Source apps": @"软件源应用",
            @"Source apps: %lu · Updates: %lu": @"软件源应用：%lu · 可更新：%lu",
            @"Source Details": @"软件源详情",
            @"Source Information": @"软件源信息",
            @"Source removed. Showing all sources.": @"软件源已移除，显示全部软件源。",
            @"Source URLs are copied as configured.": @"软件源地址按当前配置复制。",
            @"Sources": @"软件源",
            @"%lu sources": @"%lu 个源",
            @"%lu updates · %lu installed": @"%lu 个更新 · %lu 个已安装",
            @"%lu apps · %lu sources": @"%lu 个应用 · %lu 个软件源",
            @"Sources added: %lu": @"已添加软件源：%lu",
            @"Sources added: %lu, failed: %lu\n%@": @"已添加软件源：%lu，失败：%lu\n%@",
            @"Sources are empty": @"软件源还是空的",
            @"Sources copied: %lu": @"已复制软件源：%lu",

            @"Status": @"状态",
            @"Tap to open this source's details": @"点按打开该软件源的详情",
            @"The sources did not return any apps. Check their status.": @"软件源没有返回应用，请检查软件源状态。",
            @"This address will also be removed from LiveContainer's source list.": @"这个地址会同时从 LiveContainer 的软件源列表中移除。",
            @"This GitHub repository has already been added.": @"这个 GitHub 仓库已经添加过了。",
            @"This GitHub repository is no longer in the source list. Go back and refresh.": @"这个 GitHub 仓库已不在软件源列表中，请返回后刷新。",
            @"This JSON source has already been added.": @"这个 JSON 软件源已经添加过了。",
            @"This only removes the repository from this plugin. It will no longer be checked for updates.": @"只会从本插件删除这个仓库；删除后不再参与更新检查。",
            @"This repository's recent Releases contain no .ipa files.": @"这个仓库最近的 Releases 里没有 .ipa 文件。",
            @"This repository has tweak files but no .ipa in its recent releases. Import it as a tweak instead.": @"这个仓库有插件文件、最近的 Releases 里没有 .ipa。改为导入为插件。",
            @"This source failed to load": @"此软件源加载失败",
            @"Try another keyword or clear the search.": @"试试其他关键词，或清空搜索。",
            @"Unable to Add": @"无法添加",
            @"Unnamed Source": @"未命名软件源",
            @"Up to date": @"已是最新",
            // Toast-short forms (presentation compression).
            @"Busy, try later": @"忙碌，稍后再试",
            @"Invalid API URL": @"API 地址无效",
            @"Notifications off": @"通知未开启",
            @"Repo removed · refresh": @"仓库已移除 · 请刷新",
            @"Invalid UDID": @"UDID 无效",
            @"No log yet": @"暂无日志",
            @"Source changed · recheck": @"源已更改 · 请重查",
            @"Invalid repo name": @"仓库名无效",
            @"Token needed first": @"请先配置 Token",
            @"Account info incomplete": @"账号信息不完整",
            @"Token account mismatch": @"Token 账号不一致",
            @"Next launch": @"下次启动生效",
            @"Language: next open": @"语言下次打开生效",
            @"Token needed for sync": @"同步需要 Token",
            @"Token rejected": @"Token 被拒绝",
            @"Token lacks Gist access": @"Token 无 Gist 权限",
            @"Rate limited · retry later": @"已限流 · 稍后重试",
            @"Sync: no connection": @"同步无连接",
            @"Wrong sync password": @"同步密码错误",
            @"Password too weak": @"密码太弱",
            @"No merge pending": @"无待确认合并",
            @"Cloud copy invalid": @"云端副本无效",
            @"Sync data too large": @"同步数据过大",
            @"Clock skew limited": @"时钟偏差已限制",
            @"Sync key unavailable": @"同步密钥不可用",
            @"Some settings not applied": @"部分设置未应用",
            @"Off · cloud copy kept": @"已关 · 云端副本保留",
            @"Sync failed": @"同步失败",
            @"Public Gist copy found": @"发现公开 Gist 副本",
            @"Multiple sync copies": @"多个同步副本",
            @"Multiple sync copies · kept current": @"多个同步副本 · 保留当前",
            @"Key in memory only": @"密钥仅存内存",
            @"Off · key kept": @"已关 · 密钥保留",
            @"Cloud copy not found": @"云端副本未找到",
            @"Changes push next sync": @"改动下次同步推送",
            @"Newer changes won": @"较新改动已覆盖",
            @"Sync verify pending": @"同步待验证",
            @"Old cloud copy remains": @"旧云端副本仍在",
            @"Too many sync entries": @"同步条目过多",
            @"No match: %@": @"无匹配：%@",
            @"Connected: %@": @"已连接：%@",
            @"Unreadable sync entries": @"同步条目不可读",
            @"Sync entry conflict": @"同步条目冲突",
            @"Entry left out of sync": @"条目未参与同步",
            @"Linked %lu · skipped %lu": @"已关联 %lu · 跳过 %lu",
            @"Updates": @"可更新",
            @"Using Cache": @"已使用缓存",
            @"Will link: %lu": @"将关联：%lu",

        // ============================================================
        // MARK: - App Detail / Linking / Install Confirmation
        // App manage/detail page, version history, update-source
        // linking, and the download-then-confirm install sheet.
        // ============================================================
            @"%@ · Not installed": @"%@ · 尚未安装",
            @"%@, %@ from %@": @"%@，%@，来源 %@",
            @"Also delete app data?": @"同时删除应用数据？",
            @"App and data uninstalled. Keychain leftovers cannot be removed from the plugin; LiveContainer's app list refreshes on next open.": @"应用及数据已卸载。钥匙串里的残留项无法从插件中清除；LiveContainer 的应用列表在下次打开时刷新。",
            @"App Info": @"应用信息",
            @"App information unavailable": @"应用信息不可用",
            @"App uninstalled, but these data folders could not be deleted: %@. Keychain leftovers cannot be removed from the plugin.": @"应用已卸载，但以下数据目录删除失败：%@。钥匙串里的残留项无法从插件中清除。",
            @"App uninstalled, data kept. LiveContainer's app list refreshes on next open.": @"应用已卸载，数据已保留。LiveContainer 的应用列表在下次打开时刷新。",
            @"A previous signing attempt for this tweak has not finished. Restart LiveContainer or try again later.": @"该插件上一次签名尝试尚未结束。请重启 LiveContainer 或稍后再试。",
            @"App uninstalled, but app data was kept because it could not be verified as belonging to this copy alone. Keychain leftovers cannot be removed from the plugin; LiveContainer's app list refreshes on next open.": @"应用已卸载，但因无法确认数据仅属于此副本，应用数据已保留。钥匙串残留无法从插件中清除；LiveContainer 应用列表将在下次打开时刷新。",
            @"Automatic signing failed. The old plugin was restored but could not be synced to disk; it may not survive a power loss.": @"自动签名失败。旧插件已恢复，但未能同步到磁盘；断电后可能无法保留。",
            @"Failed to replace the tweak and rollback did not succeed. Backup remains at: %@": @"插件替换失败，回滚也未成功。备份保留在：%@",
            @"Failed to replace the tweak. The old plugin was restored but could not be synced to disk; it may not survive a power loss.": @"插件替换失败。旧插件已恢复，但未能同步到磁盘；断电后可能无法保留。",
            @"Already added": @"已添加",
            @"Archived": @"已归档",
            @"Auto-matched": @"自动匹配",
            @"Bundle ID found on GitHub": @"在 GitHub 上找到包名",
            @"Bundle ID in repo info": @"包名在仓库信息中",
            @"Bundle ID & Links": @"包名与链接",
            @"Change Link": @"更换关联",
            @"Choose a source or enter a repository/URL manually.": @"从软件源选择，或手动输入仓库/地址。",
            @"Copy bundle ID": @"复制包名",
            @"Copy IPA Link": @"复制 IPA 直链",
            @"Copy Latest IPA Link": @"复制最新版 IPA 直链",
            @"Copy latest version %@ from %@": @"复制最新版本 %@，来源 %@",
            @"Could not delete the app files.": @"无法删除应用文件。",
            @"Current": @"当前",
            @"Current Link": @"当前关联",
            @"Current Update Source": @"当前更新源",
            @"Data folders found: %lu (saves, settings, etc.). Deleted data cannot be recovered; keychain leftovers cannot be removed from the plugin.": @"数据目录：%lu 个（存档、设置等）。删除后无法恢复；钥匙串里的残留项无法从插件中清除。",
            @"Delete Data": @"删除数据",
            @"Description": @"简介",
            @"Download complete. Confirm to hand off to LiveContainer; the result is up to LiveContainer. Cancel to keep it in Settings > Download Manager.": @"下载完成。确认后交给 LiveContainer 安装，结果以其为准；取消则保留在「设置 > 下载管理」。",
            @"Downloads first, then confirms before handing off to LiveContainer": @"会先下载，下载完成后确认再交给 LiveContainer 安装",
            @"Enter a GitHub repository (owner/repo) or a JSON source URL. It will be added as a source first, then linked to this app.": @"输入 GitHub 仓库（owner/repo）或 JSON 软件源地址。会先添加为软件源，再关联到这个应用。",
            @"Enter manually…": @"手动输入…",
            @"Fork": @"复刻仓库",
            @"GitHub search failed. Check the network and try again.": @"GitHub 搜索失败，请检查网络后重试。",
            @"GitHub search rate limit reached. Try again later, or add a token in Settings > GitHub Access to raise the limit.": @"已达到 GitHub 搜索频率限制。请稍后再试，或在「设置 > GitHub 访问」中添加令牌以提高上限。",
            @"GitHub Search Failed": @"GitHub 搜索失败",
            @"Install %@ %@ from %@": @"安装 %@ %@，来源 %@",
            @"Install App": @"安装应用",
            @"Install source: %@": @"安装来源：%@",
            @"Installed %@": @"已安装 %@",
            @"Installed Apps": @"已安装的应用",
            @"Keep Data": @"保留数据",
            @"Latest": @"最新",
            @"Latest %@": @"最新 %@",
            @"IPA %@ in Releases": @"Releases 中有 IPA %@",
            @"IPA in Releases": @"Releases 中有 IPA",
            @"Link": @"关联",
            @"Link App": @"关联应用",
            @"Link this update source?": @"关联更新源？",
            @"Link unavailable": @"关联失效",
            @"Link Update Source": @"关联更新源",
            @"Linked": @"已关联",
            @"Linked to %@ · no IPA available yet.": @"已关联 %@ · 暂无可用 IPA。",
            @"Linked source has no IPA available yet.": @"已关联的软件源暂无可用 IPA。",
            @"Linking Failed": @"关联失败",
            @"Metadata source: %@": @"元数据来源：%@",
            @"Name in description": @"名称在简介中",
            @"Name matches": @"名称匹配",
            @"No download link": @"无下载链接",
            @"No downloadable IPA for this app exists in the current sources.": @"这个应用在当前软件源里还没有可下载的 IPA。",
            @"No GitHub Candidates": @"未找到 GitHub 候选仓库",
            @"No installable version": @"没有可安装的版本",
            @"No IPA in Releases": @"Releases 中没有 IPA",
            @"Tweak in Releases": @"Releases 中有插件",
            @"No JSON source or linked GitHub repository matches this bundle ID.": @"没有找到这个包名对应的 JSON 软件源或已关联 GitHub 仓库。",
            @"No matching source": @"未匹配软件源",
            @"No repository matching %@ or %@ was found on GitHub.": @"在 GitHub 上未找到与 %@ 或 %@ 匹配的仓库。",
            @"Not Linked": @"未关联",
            @"owner/repo or https://example.com/apps.json": @"owner/repo 或 https://example.com/apps.json",
            @"Reinstall": @"重装",
            @"Reinstall %@ %@ from %@": @"重装 %@ %@，来源 %@",
            @"Reinstall source: %@": @"重装来源：%@",
            @"Recently updated": @"近期有更新",
            @"Release Notes": @"更新说明",
            @"Search all of GitHub by bundle ID and app name.": @"按包名和应用名在整个 GitHub 上搜索。",
            @"Search": @"搜索",
            @"Search GitHub": @"搜索 GitHub",
            @"Search with a different keyword…": @"换个关键词搜索…",
            @"Search / Import from GitHub": @"搜索 / 从 GitHub 导入",
            @"Search by keyword, or import owner/repo directly": @"按关键词搜索，或直接输入 owner/repo 导入",
            @"Keyword to search, or owner/repo / GitHub link to import directly. Leave empty to browse.": @"输入关键词搜索，或输入 owner/repo / GitHub 链接直接导入。留空浏览。",
            @"Searching GitHub…": @"正在搜索 GitHub…",
            @"Keyword, owner/repo, or leave empty to browse": @"关键词、owner/repo，留空浏览推荐",
            @"No tweak found. Paste owner/repo or check Recommended.": @"未找到插件。粘贴 owner/repo 或看推荐列表。",
            @"Updated %@": @"更新于 %@",
            @"Similar name": @"名称相近",
            @"Source: %@": @"来源：%@",
            @"Tap to unlink": @"点按解除关联",
            @"Target": @"目标",
            @"Target Version": @"目标版本",
            @"The downloaded content does not match its source. It was not handed to LiveContainer.": @"下载内容与记录的来源不一致，未交给 LiveContainer。",
            @"This app is not installed": @"当前未安装此应用",
            @"This deletes the app itself. LiveContainer's app list refreshes on next open.": @"这会删除应用本身。LiveContainer 的应用列表在下次打开时刷新。",
            @"The repository will be added as a GitHub source, then linked to this app.": @"该仓库会先添加为 GitHub 软件源，再关联到这个应用。",
            @"This repository has no .ipa in its recent releases, so linking it won't provide updates yet.": @"这个仓库最近的 Releases 里没有 .ipa，关联后暂时没有更新。",
            @"This repository has no .ipa in its recent releases, so linking it won't provide updates yet. It has tweak files — import it as a tweak instead?": @"这个仓库最近的 Releases 里没有 .ipa，关联后暂时没有更新。它有插件文件，改为导入为插件？",
            @"Uninstall": @"卸载",
            @"Uninstall %@?": @"卸载 %@？",
            @"Uninstall Failed": @"卸载失败",
            @"Uninstalled": @"已卸载",
            @"Unlink": @"解除关联",
            @"Update %@ to %@ from %@": @"更新 %@ 到 %@，来源 %@",
            @"Update & Install": @"更新与安装",
            @"Update Source": @"更新源",
            @"Update source: %@": @"更新来源：%@",
            @"Version %@ available": @"可安装 %@",
            @"Show All %lu Versions": @"显示全部 %lu 个版本",
            @"Version History": @"历史版本",
            @"Version History · %lu": @"历史版本 · %lu",

        // ============================================================
        // MARK: - Tweaks
        // Tweaks tab, tweak/folder manage pages, tweak update-source
        // editor, import, signing and rollback.
        // ============================================================
            // 1.4.0 Tweaks
            @"%@ has both .ipa and tweak (.dylib/.deb) files in its releases. Add it as an app source, or import the tweak?": @"%@ 的 Releases 中同时有 .ipa 和插件（.dylib/.deb）文件。添加为软件源，还是导入插件？",
            @"%@ has both .ipa and tweak (.dylib/.deb) files in its releases. Import the tweak, or add it as an app source?": @"%@ 的 Releases 中同时有 .ipa 和插件（.dylib/.deb）文件。导入插件，还是添加为软件源？",
            @"%@ has tweak (.dylib/.deb) files but no .ipa in its recent releases. Import it as a tweak?": @"%@ 最近的 Releases 中有插件（.dylib/.deb）文件、没有 .ipa。导入为插件？",
            @"%@ has no .ipa, .dylib, or .deb files in its recent releases, so there is nothing to import yet.": @"%@ 最近的 Releases 中没有 .ipa、.dylib 或 .deb 文件，暂时没有可导入的内容。",
            @"%@ has .ipa files but no tweak (.dylib/.deb) files in its recent releases. Add it as an app source?": @"%@ 最近的 Releases 中有 .ipa 文件、没有插件（.dylib/.deb）文件。添加为软件源？",
            @"A file or folder with that name already exists: %@.": @"已存在同名文件或文件夹：%@。",
            @"A file with the same name already exists.": @"已存在同名文件。",
            @"After renaming a folder, apps using it need to pick the folder again.": @"重命名文件夹后，使用它的应用需要重新选择文件夹。",
            @"After saving, the .deb will be downloaded and the hash of its .dylib compared to check for updates.": @"保存后会下载 .deb 并对比其中 .dylib 的哈希来判断是否有更新。",
            @"After saving, the file will be downloaded and its hash compared to check for updates.": @"保存后会下载链接并对比文件哈希来判断是否有更新。",
            @"Asset name (optional)": @"资源名（可选）",
            @"Backed up on %@": @"备份于 %@",
            @"Built into LiveContainer": @"LiveContainer 自带",
            @"Check for Updates": @"检查更新",
            @"Check Updates": @"检查更新",
            @"Checking for Updates": @"正在检查更新",
            @"Checking repository…": @"正在检查仓库…",
            @"Choose Asset": @"选择资源",
            @"Could not extract the .deb file.": @"无法解包 .deb 文件。",
            @"Could not read this file.": @"无法读取这个文件。",
            @"Create": @"创建",
            @"Current Version": @"当前版本",
            @"Current version is unknown; the latest version will be installed.": @"当前版本未知，将直接安装最新版。",
            @"Current version unknown": @"当前版本未知",
            @"Delete %@?": @"删除 %@？",
            @"Direct URL": @"直链",
            @"Disabled": @"已停用",
            @"Disabled %@.": @"已停用 %@。",
            @"Disabled tweaks: %lu": @"已停用插件：%lu",
            @"Download URL": @"下载链接",
            @"Downloading and verifying…": @"正在下载并校验…",
            @"Downloading, verifying and re-signing…": @"正在下载、校验并重新签名…",
            @"Edit Update Source": @"编辑更新源",
            @"%@: same name as enabled %@ (%@)": @"%@：与已启用的 %@（%@）同名",
            @"%@: same update source as enabled %@ (%@)": @"%@：与已启用的 %@（%@）更新源相同",
            @"Enable Anyway": @"仍要启用",
            @"Enabled": @"已启用",
            @"Enabling may conflict with already-enabled tweaks:": @"启用后可能与已启用的插件冲突：",
            @"Enabling may conflict:": @"启用后可能产生冲突：",
            @"The downloaded file is no longer available. It may have been cleaned up in Settings > Download Manager.": @"下载文件已不存在，可能已在设置 > 下载管理中被清理。",
            @"%@: same name as %@ (%@), also being enabled": @"%@：与同时启用的 %@（%@）同名",
            @"%@: same update source as %@ (%@), also being enabled": @"%@：与同时启用的 %@（%@）更新源相同",
            @"Enabled %@.": @"已启用 %@。",
            @"Enabled tweaks: %lu": @"已启用插件：%lu",
            @"Enabled State": @"启用状态",
            @"Enter a valid folder name (cannot be empty, cannot contain /, cannot start with .).": @"请输入有效的文件夹名称（不能为空，不能包含 /，不能以 . 开头）。",
            @"Enter a valid new name (no / allowed).": @"请输入有效的新名称（不能包含 /）。",
            @"Failed to create the folder.": @"创建文件夹失败。",
            @"Fetching releases…": @"正在获取 Releases…",
            @"File Name": @"文件名称",
            @"File Path": @"文件路径",
            @"File Size": @"文件大小",
            @"File Size: %@": @"文件大小：%@",
            @"Folder": @"文件夹",
            @"Folder Info": @"文件夹信息",
            @"Folder Name": @"文件夹名称",
            @"Folder names cannot contain / and cannot start with .": @"文件夹名称不能包含 /，也不能以 . 开头。",
            @"Folder Tweak": @"文件夹插件",
            @"Framework": @"Framework",
            @"Frameworks do not support update checks yet.": @"Framework 暂不支持更新检查。",
            @"GitHub Repository": @"GitHub 仓库",
            @"Global Tweak": @"全局插件",
            @"Global Tweaks": @"全局插件",
            @"Move to Folder": @"移动到文件夹",
            @"Move": @"移动",
            @"Moved to %@. Restart to apply.": @"已移动到 %@，重启后生效。",
            @"New Folder…": @"新建文件夹…",
            @"After restarting LiveContainer, this will load as a host plugin.": @"重启 LiveContainer 后，它将作为宿主插件加载。",
            @"After restarting LiveContainer, this will no longer load as a host plugin and its entry will disappear.": @"重启 LiveContainer 后，它将不再作为宿主插件加载，入口会消失。",
            @"This is LCAppUpdater itself. Moving it may make its Update tab disappear after restarting LiveContainer.": @"这是 LCAppUpdater 本身。移动它可能使 Update 标签在重启 LiveContainer 后消失。",
            @"TweakLoader.dylib is LiveContainer's built-in loader and cannot be moved.": @"TweakLoader.dylib 是 LiveContainer 内置加载器，不能移动。",
            @"A file with the same name already exists in that folder.": @"该文件夹中已有同名文件。",
            @"Grouped by App": @"按应用分组",
            @"Import": @"导入",
            @"Import as Tweak": @"导入为插件",
            @"Import from Files": @"从文件导入",
            @"Import from GitHub Repo": @"从 GitHub 仓库导入",
            @"Import from URL": @"从链接导入",
            @"Imported": @"已导入",
            @"Imported %@ and signed it.": @"已导入 %@ 并完成签名。",
            @"Imported, but signing failed: %@": @"已导入，但签名失败：%@",
            @"Importing": @"正在导入",
            @"Install to Folder": @"安装到文件夹",
            @"Invalid executable name in this .framework.": @"这个 .framework 的可执行文件名无效。",
            @"Invalid repository name. Enter owner/repo or a GitHub repository URL.": @"仓库名无效，请输入 owner/repo 或 GitHub 仓库链接。",
            @"LiveContainer has no signing certificate available. Configure a certificate in LiveContainer first.": @"当前 LiveContainer 没有可用的签名证书。请先在 LiveContainer 中配置证书。",
            @"Matching SHA…": @"正在匹配 SHA…",
            @"Modified": @"修改时间",
            @"New Folder": @"新建文件夹",
            @"Next": @"下一步",
            @"Language": @"语言",
            @"System": @"跟随系统",
            @"Translate": @"翻译",
            @"Original": @"原文",
            @"Translating…": @"翻译中…",
            @"Translation": @"翻译",
            @"Enable Translation": @"启用翻译",
            @"Translation is off": @"翻译已关闭",
            @"Off": @"关闭",
            @"Translation Failed": @"翻译失败",
            @"Provider": @"服务商",
            @"Qwen": @"通义千问",
            @"Custom": @"自定义",
            @"Custom…": @"自定义…",
            @"Model": @"模型",
            @"API Base URL": @"API 地址",
            @"Clear Translation Cache": @"清除翻译缓存",
            @"Loading Models…": @"加载模型列表…",
            @"Could Not Load Models": @"无法加载模型列表",
            @"Enter Manually": @"手动输入",
            @"Get Started": @"开始使用",
            @"In Sources, add a JSON source or GitHub repository, or pick a recommended source.": @"在「软件源」添加 JSON 源或 GitHub 仓库，或选择推荐源。",
            @"Apps that don't match automatically can be linked in Installed, or with Auto-Link.": @"未自动匹配的应用，可在「已安装」里手动关联，或用自动关联。",
            @"Link Your Apps": @"关联应用",
            @"Skip": @"跳过",
            @"Step %lu of %lu": @"第 %lu 步，共 %lu 步",
            @"Tap Update to download first, then confirm before installing.": @"点「更新」先下载，确认后再安装。",
            @"Update in One Tap": @"一键更新",
            @"No backup available to roll back to.": @"没有可回退的备份。",
            @"No Tweaks Yet": @"还没有插件",
            @"Recommended Tweaks": @"推荐插件",
            @"Grid layout for LiveContainer": @"LiveContainer 网格布局",
            @"App switcher for LiveContainer": @"LiveContainer 应用切换器",
            @"Anime theme for LiveContainer": @"LiveContainer 动漫主题",
            @"FLEX loader": @"FLEX 加载器",
            @"Update checker for LiveContainer": @"LiveContainer 更新检查器",
            @"Install Tweak?": @"安装插件？",
            @"Tweaks can conflict with each other and may cause crashes. Install one at a time and test.": @"插件之间可能冲突并导致崩溃。一次只装一个并测试。",
            @"LCUpdateChecker and LCAppUpdater both check for updates and may conflict.": @"LCUpdateChecker 与 LCAppUpdater 都会检查更新，可能冲突。",
            @"UI tweaks such as LCGridLayout, LCSwitcher and LCFloatingMenu may conflict with each other.": @"LCGridLayout、LCSwitcher、LCFloatingMenu 等界面插件可能互相冲突。",
            @"No repository matching %@ was found on GitHub.": @"未在 GitHub 找到匹配 %@ 的仓库。",
            @"No update source": @"未设置更新源",
            @"Transfer Update Source?": @"转移更新源？",
            @"Transfer": @"转移",
            @"%@ has no update source. The binding for %@ (file no longer there) can move to it.": @"%@ 没有更新源。%@ 的绑定（原文件已不在）可以转到它上面。",
            @"Official Source": @"官方源",
            @"No update source is set for this tweak.": @"未给这个插件设置更新源。",
            @"No usable .dylib Release was found.": @"没有找到可用的 .dylib Release。",
            @"No usable tweak Release was found.": @"没有找到可用的插件 Release。",
            @"Not a direct or .deb update source.": @"不是直链或 .deb 更新源。",
            @"Not a valid .framework folder.": @"不是有效的 .framework 文件夹。",
            @"Not a valid local file.": @"不是有效的本地文件。",
            @"Not checked yet": @"尚未检查",
            @"Not Now": @"不用",
            @"Only .dylib and .deb links are supported.": @"只支持 .dylib 和 .deb 链接。",
            @"Only .dylib, .deb and .framework files are supported.": @"只支持 .dylib、.deb 和 .framework 文件。",
            @"Operation Failed": @"操作失败",
            @"Another operation is in progress. Please try again later.": @"另一个操作正在进行，请稍后再试。",
            @"Paste a download link for a .dylib or .deb.": @"粘贴 .dylib 或 .deb 的下载链接。",
            @"Path": @"路径",
            @"Please import the tweak from the LiveContainer main screen.": @"请在 LiveContainer 主界面中导入插件。",
            @"Preview": @"预览",
            @"Reading Release history…": @"正在读取 Release 历史…",
            @"Recent Releases checked: %lu. Asset %@ not found. Check the asset name or repository.": @"已检查的最近 Release：%lu 个，未找到资源 %@。请检查资源名或仓库。",
            @"Rename": @"重命名",
            @"Restart LiveContainer to take effect.": @"请重启 LiveContainer 后生效。",
            @"Disable LCAppUpdater?": @"禁用 LCAppUpdater？",
            @"Delete LCAppUpdater?": @"删除 LCAppUpdater？",
            @"This is LCAppUpdater itself. After restarting LiveContainer its Update tab will disappear. Re-enable it in LiveContainer's plugin manager to get it back.": @"这是 LCAppUpdater 本身。重启 LiveContainer 后 Update 标签会消失，需在 LiveContainer 插件管理中重新启用才能恢复。",
            @"This is LCAppUpdater itself. After restarting LiveContainer its Update tab will disappear. You will need to import it again to get it back.": @"这是 LCAppUpdater 本身。重启 LiveContainer 后 Update 标签会消失，需重新导入才能恢复。",
            @"The UIAddOns folder is LiveContainer's plugin storage and cannot be renamed or deleted.": @"UIAddOns 是 LiveContainer 的插件目录，不能重命名或删除。",
            @"The global folder is LiveContainer's global tweak storage and cannot be renamed or deleted.": @"global 是 LiveContainer 的全局插件目录，不能重命名或删除。",
            @"Restoring the backup and re-signing…": @"正在恢复备份并重新签名…",
            @"Roll Back": @"回退",
            // 1.5.16 (item 5): backup before update + rollback.
            @"Roll Back to Previous Version": @"回退到上一版本",
            @"Install %@?": @"安装 %@？",
            @"Reinstall %@": @"重装 %@",
            @"Download and install again from the update source": @"从更新源重新下载并安装",
            @"The current version will be downloaded and installed again.": @"将重新下载并安装当前版本。",
            @"Restore Updates": @"恢复更新提醒",
            @"Ignore Updates": @"忽略更新",
            @"Always alert me about updates for this tweak": @"此插件有更新时始终提醒",
            @"Hide updates for this tweak from badges and alerts": @"此插件的更新不计入角标与提醒",
            @"Find a repository and bind it as the update source": @"查找仓库并绑定为更新源",
            @"Remove the update source binding": @"移除更新源绑定",
            @"Remove the update source binding for %@? The tweak file stays.": @"移除 %@ 的更新源绑定？插件文件保留。",
            @"Unlinked": @"已解除关联",
            @"More": @"更多",
            @"Copy File Path": @"复制文件路径",
            @"View Logs": @"查看日志",
            @"Enable %@": @"启用 %@",
            @"No description available.": @"暂无描述。",
            @"Roll Back Tweak": @"回退插件",
            @"Rollback Complete": @"回退完成",
            @"Rollback Failed": @"回退失败",
            @"Rolled back to the backup from %@. It will take effect the next time the app starts.": @"已回退到 %@ 的备份。下次启动对应应用时生效。",
            @"Rolled back to the backup from %@. Restart LiveContainer for it to take effect.": @"已回退到 %@ 的备份。请重启 LiveContainer 后生效。",
            @"Rolling Back Tweak": @"正在回退插件",
            @"Save an update source for %@? You can then check for updates directly.": @"是否为 %@ 保存更新源？以后可以直接检查更新。",
            @"Save an update source for %lu tweaks? You can then check for updates directly.": @"是否为 %lu 个插件保存更新源？以后可以直接检查更新。",
            @"Save Update Source": @"保存更新源",
            @"Already Imported": @"已导入",
            @"Already Added": @"已添加",
            @"%@ is already imported. Check for updates instead of importing it again?": @"%@ 已经导入过了。改为检查更新，而不是重复导入？",
            @"%@ is already imported, but has no update source. Save one, or replace the file?": @"%@ 已经导入过了，但没有更新源。保存更新源，还是替换文件？",
            @"%@ is already imported but disabled. Enable it, or replace it with the new file?": @"%@ 已经导入过了，但处于禁用状态。启用它，还是用新文件替换？",
            @"Delete Disabled Copy": @"删除禁用副本",
            @"Delete Disabled Copy and Replace": @"删除禁用副本并替换",
            @"Replace": @"替换",
            @"Replace Enabled Copy": @"替换启用副本",
            @"%@ is already imported. Replace it with the new file?": @"%@ 已经导入过了。用新文件替换它吗？",
            @"%@ is already imported, with both enabled and disabled copies. Replace the enabled copy?": @"%@ 已经导入过了，且同时有启用和禁用两份。替换启用副本吗？",
            @"%lu tweaks are already imported. Replace them with the new file?": @"%lu 个插件已经导入过了。用新文件替换它们吗？",
            @"%lu tweaks are already imported, including enabled and disabled copies. Replace the enabled copies?": @"%lu 个插件已经导入过了，其中包括启用和禁用两份。替换启用副本吗？",
            @"HTTP %ld": @"HTTP %ld",
            @"This .deb contains multiple tweaks, and the imported copy could not be matched to one of them. Rename it back to the .deb's file name, then try again.": @"此 .deb 包含多个插件，无法确定已导入副本对应哪一个。请将它改回 .deb 内的文件名后重试。",
            @"GitHub HTTP %ld": @"GitHub HTTP %ld",
            @"%@ has already been added as an app source. Import it as a tweak instead?": @"%@ 已经添加为软件源了。改为导入为插件？",
            @"%@ has already been added as an app source.": @"%@ 已经添加为软件源了。",
            @"Save Failed": @"保存失败",
            @"Insecure HTTP Source": @"不安全的 HTTP 源",
            @"This source uses plain HTTP, so the download can be modified in transit. Save it anyway?": @"该源使用明文 HTTP，下载内容可能在传输中被篡改。仍要保存吗？",
            @"Public tweak sources must use HTTPS. Plain HTTP is only allowed for local network addresses.": @"公网插件源必须使用 HTTPS。明文 HTTP 仅允许用于局域网地址。",
            @"Save Anyway": @"仍要保存",
            @"Save Update Source?": @"保存更新源？",
            @"Saving…": @"保存中…",
            @"Saving will match the asset across Release history.": @"点「保存」后会在 Release 历史中匹配资源。",
            @"Set an update source first.": @"请先设置更新源。",
            @"Set Update Source": @"设置更新源",
            @"SHA Match Failed": @"匹配 SHA 失败",
            @"Sign Current Folder": @"为当前文件夹签名",
            @"Signing": @"正在签名",
            @"Signing Complete": @"签名完成",
            @"Signing Failed": @"签名失败",
            @"Signing did not finish in time.": @"签名未在时限内完成。",
            @"Signing failed.": @"签名失败。",
            @"Signing tweaks in this folder…": @"正在为当前文件夹的插件签名…",
            @"Takes effect the next time the app launches.": @"下次启动对应应用时生效。",
            @"Tap + at the top right to import a .dylib, .deb or .framework from files, a URL, or a GitHub repo.": @"点右上角 + 号，从文件、链接或 GitHub 仓库导入 .dylib、.deb 或 .framework。",
            @"Tap to download first, then confirm before updating this tweak": @"点按后会先下载，下载完成后确认再更新这个插件",
            @"The .dylib in this .deb is not a valid arm64 Mach-O tweak.": @"这个 .deb 里的 .dylib 不是有效的 arm64 Mach-O 插件。",
            @"The backup file is damaged and cannot be restored.": @"备份文件已损坏，无法回退。",
            @"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer.": @"下载内容不是有效的 arm64 Mach-O 插件（可能是登录页或错误 JSON）。为避免损坏 LiveContainer，已取消替换。",
            @"The download size does not match the GitHub Release metadata. Replacement was cancelled.": @"下载大小与 GitHub Release 声明的不一致，已取消替换。",
            @"The download size does not match the source metadata.": @"下载大小与软件源声明的不一致。",
            @"The downloaded file does not match the SHA-256 declared by the GitHub Release. Replacement was cancelled.": @"下载内容与 GitHub Release 声明的 SHA-256 不一致，已取消替换。",
            @"The executable in this .framework points outside the bundle. Import cancelled.": @"这个 .framework 的可执行文件指向了包外位置，已取消导入。",
            @"The link must end with .%@.": @"链接必须以 .%@ 结尾。",
            @"The new name must end with %@.": @"新名称必须以 %@ 结尾。",
            @"The Release history contains multiple .dylib files and none named “%@”. Specify the asset name in the update source.": @"Release 历史里有多个 .dylib，且没有找到与“%@”同名的资源；请在更新源中指定资源名。",
            @"The Release history contains multiple .dylib files. Specify the asset name in the update source.": @"Release 历史里有多个 .dylib，请在更新源中指定资源名。",
            @"No .dylib file was found in its recent releases.": @"其最近的 Releases 中没有 .dylib 文件。",
            @"No .dylib or .deb file was found in its recent releases.": @"其最近的 Releases 中没有 .dylib 或 .deb 文件。",
            @"There are no tweaks in this folder that need signing.": @"当前文件夹里没有需要签名的插件。",
            @"This .deb contains no .dylib with the same name as the installed file.": @"这个 .deb 里没有与已安装文件同名的 .dylib。",
            @"This .framework does not contain a valid arm64 Mach-O executable.": @"这个 .framework 里没有有效的 arm64 Mach-O 可执行文件。",
            // 1.5.11: multi-tweak repos and auto-match SHA for direct/.deb.
            // 1.5.12: the plugin's asset can live in an older Release than
            // the repository's newest Release.
            @"This repository has no .dylib or .deb file in its recent releases. For an .ipa repo, add it as an app source instead.": @"这个仓库最近的 Releases 中没有 .dylib 或 .deb 文件。如果是 .ipa 仓库，请改为添加为软件源。",
            @"Could not list release assets. Enter an asset name or try again.": @"无法列出 Release 资源。请输入资源名称或重试。",
            @"The source changed while loading. Save again to use the new values.": @"加载期间来源已更改。请再次保存以使用新值。",
            @"This repository has no .ipa, .dylib, or .deb file in its recent releases, so there is nothing to import yet.": @"这个仓库最近的 Releases 中没有 .ipa、.dylib 或 .deb 文件，暂时没有可导入的内容。",
            @"This tweak cannot be rolled back.": @"这个插件不能回退。",
            @"This tweak's update source changed. Please check for updates again.": @"这个插件的更新源已更改，请重新检查更新。",
            @"This will delete the tweak from the Tweaks folder.": @"会从 Tweaks 文件夹删除这个插件。",
            @"This will delete the whole folder and the tweaks inside it.": @"会删除整个文件夹及里面的插件。",
            @"This will restore the backup from %@. The current version will be backed up first, so you can roll back again afterwards.": @"将恢复到 %@ 的备份，当前版本会先备份起来，之后还可以再回退回来。",
            @"Tweak Conflict": @"插件冲突",
            @"Tweak Info": @"插件信息",
            @"TweakLoader.dylib is LiveContainer's built-in loader and cannot be deleted.": @"TweakLoader.dylib 是 LiveContainer 自带的加载器，不能删除。",
            @"TweakLoader.dylib is LiveContainer's built-in loader and cannot be disabled.": @"TweakLoader.dylib 是 LiveContainer 自带的加载器，不能停用。",
            @"TweakLoader.dylib is LiveContainer's built-in loader and cannot be installed from a .deb.": @"TweakLoader.dylib 是 LiveContainer 自带的加载器，不能通过 .deb 安装。",
            @"TweakLoader.dylib is LiveContainer's built-in loader and cannot be renamed.": @"TweakLoader.dylib 是 LiveContainer 自带的加载器，不能重命名。",
            @"TweakLoader.dylib is LiveContainer's built-in loader and is not checked for updates.": @"TweakLoader.dylib 是 LiveContainer 自带的加载器，不参与更新检查。",
            @"Tweaks": @"插件",
            @"Tweaks folder not found.": @"找不到 Tweaks 文件夹。",
            @"Tweaks imported and signed: %lu": @"已导入并签名的插件：%lu",
            @"Tweaks Inside": @"包含插件",
            @"This file is too large to import.": @"文件太大，无法导入。",
            @"Tweaks signed: %lu": @"已签名的插件：%lu",
            @"Tweaks signed: %lu · skipped: %lu": @"已签名的插件：%lu · 已跳过：%lu",
            @"Tweaks updated and signed: %lu.": @"已更新并签名的插件：%lu。",
            @"Tweaks: %lu": @"插件：%lu",
            @"Type": @"类型",
            @"Unknown update source type.": @"未知的更新源类型。",
            @"Unknown Version": @"未知版本",
            @"Stars: %@": @"星标：%@",
            @"No README available.": @"暂无 README。",
            @"Could not load details. Check your connection and try again.": @"无法加载详情，请检查网络后重试。",
            @"Up to Date": @"已是最新版本",
            @"Update available": @"有更新",
            @"Update Source Type": @"更新源类型",
            @"Update Status": @"更新状态",
            @"Updated to %@ and signed.": @"已更新到 %@ 并完成签名。",
            @"Updated to %@ and signed. Takes effect the next time the app launches.": @"已更新到 %@ 并完成签名。下次启动对应应用时生效。",
            @"Version: %@": @"版本：%@",

        // ============================================================
        // MARK: - Settings / GitHub / Self-Update
        // Settings page, GitHub access/token, config backup/restore,
        // diagnostics log, and LCAppUpdater self-update.
        // ============================================================
            @"1 hour": @"1 小时",
            @"12 hours": @"12 小时",
            @"15 minutes": @"15 分钟",
            @"30 minutes": @"30 分钟",
            @"24 hours": @"24 小时",
            @"3 hours": @"3 小时",
            @"6 hours": @"6 小时",
            @"8 hours": @"8 小时",
            @"A new LCAppUpdater version is available": @"LCAppUpdater 有新版本",
            @"About Tokens": @"Token 说明",
            @"Account": @"账号",
            @"Account Optional": @"账号可选",
            @"Only checks that the token belongs to the expected user.": @"仅核对 Token 所属用户。",
            @"Rate Limit": @"速率限制",
            @"Without a token, the GitHub API is limited to 60 requests/hour.": @"无 Token 时 GitHub API 每小时限 60 次。",
            @"Private Repos": @"私有仓库",
            @"Private repos return 404 without a token with Contents: Read. Use a fine-grained token with minimal permissions.": @"无 Contents: Read 权限的 Token 时私有仓库返回 404。请使用权限最小的 fine-grained token。",
            @"Stored in Keychain": @"存于钥匙串",
            @"The token is stored in the Keychain.": @"Token 存于钥匙串。",
            @"Plaintext Fallback": @"明文兜底",
            @"If the Keychain is unavailable, saving to LiveContainer UserDefaults in plaintext happens only after you confirm it.": @"钥匙串不可用时，只有你确认后才会明文存入 LiveContainer 的 UserDefaults。",
            @"Allow notifications for LiveContainer in system Settings to receive update alerts.": @"请在系统设置中允许 LiveContainer 发送通知，才能接收更新提醒。",
            @"Always refresh": @"每次都刷新",
            @"Are you sure you want to clear the log? This cannot be undone.": @"确定要清空日志吗？此操作无法撤销。",
            @"Automatic Restart Failed": @"未能自动重启",
            @"Automatic signing failed and rollback did not succeed. Backup remains at: %@": @"自动签名失败，且回退未成功。备份仍在：%@",
            @"Automatic signing failed. The old plugin was restored. %@": @"自动签名失败，已恢复旧插件。%@",
            @"Backup Failed": @"备份失败",
            @"Beta %@ available": @"发现测试版 %@",
            @"Beta %@ available.": @"发现测试版 %@。",
            @"Check LiveContainer's signing certificate.": @"请检查 LiveContainer 的签名证书。",
            @"Checking for Updates…": @"正在检查更新…",
            @"Checking…": @"正在检查…",
            @"Choose File": @"选择文件",
            @"Clear GitHub Credentials?": @"清除 GitHub 凭据？",
            @"Clear Log": @"清空日志",
            @"Config Exported": @"已导出配置",
            @"Config Restored": @"已恢复配置",
            @"Configure a token first, then verify the connection.": @"请先配置 Token，再验证连接。",
            @"Connected, current account: %@": @"连接成功，当前账号：%@",
            @"Could not create the backup file.": @"无法生成备份文件。",
            @"Could not read the backup file.": @"无法读取备份文件。",
            @"Could not start an automatic restart. Close and reopen LiveContainer manually.": @"未能发起自动重启，请手动关闭并重新打开 LiveContainer。",
            // 1.5.16 (item 10): diagnostics log.
            @"Export": @"导出",
            @"Export Diagnostics": @"导出诊断包",
            // Storage cleanup page (Settings > Data > Storage).
            @"Storage": @"存储空间",
            @"Total": @"总计",
            @"Downloaded IPAs": @"已下载 IPA",
            @"Duplicate IPAs": @"重复 IPA",
            @"Tweak Backups": @"插件备份",
            @"Source Cache": @"软件源缓存",
            @"Icon Cache": @"图标缓存",
            @"Translation Cache": @"翻译缓存",
            @"Other Caches": @"其他缓存",
            @"Caches": @"缓存",
            @"Backups & Other": @"备份与其他",
            @"By group · select categories to clean": @"按分组 · 勾选要清理的类别",
            @"Minimum total · scan limit reached": @"总量为下限 · 已达扫描上限",
            @"Clean Selected": @"清理所选",
            @"Clean Selected (%@)": @"清理所选（%@）",
            @"Clean Selected?": @"清理所选？",
            @"Protected": @"受保护",
            @"Empty": @"为空",
            @"%lu items": @"%lu 项",
            @"Collapsed": @"已折叠",
            @"Expanded": @"已展开",
            @"Clean": @"清理",
            @"Clean %@?": @"清理%@？",
            @"Delete %lu items (%@)?": @"删除 %lu 项（%@）？",
            @"%lu items · %@": @"%lu 项 · %@",
            @"Protected: %lu · %@": @"受保护：%lu · %@",
            @"%lu protected items (%@) will be kept.": @"%lu 项受保护（%@），将保留。",
            @"%lu kept": @"保留 %lu",
            @"%lu not deleted": @"%lu 未删除",
            @"Filter": @"筛选",
            @"Freed %@": @"已释放 %@",
            @"Export Failed": @"导出失败",
            @"Could not create the diagnostics file.": @"无法生成诊断文件。",
            @"Includes:\n• Plugin, iOS and LiveContainer versions\n• Settings (whitelisted)\n• Sources (hosts only; GitHub owner/repo)\n• Counts of sources, apps, tweaks and downloads\n• Recent log (last 300 lines)\n\nNever includes tokens, API keys, UDID or unlock codes.": @"包含：\n• 插件、iOS 与 LiveContainer 版本\n• 设置（白名单）\n• 软件源（仅主机名；GitHub 为 owner/repo）\n• 软件源、应用、插件与下载的数量\n• 最近日志（最后 300 行）\n\n绝不包含 Token、API Key、UDID 或解锁码。",
            @"Exports sources, tweak update sources, links, ignored apps and followed apps to a JSON file. The token is never included in backups.": @"导出软件源、插件更新源、关联、已忽略应用与已关注应用到 JSON 文件。Token 不会包含在备份中。",
            @"Failed to replace the tweak. The old plugin was not overwritten.": @"替换插件失败，旧插件未被覆盖。",
            @"GitHub Access": @"GitHub 授权",
            // 1.5.9: GitHub Access redesign (dompling-style status + edit /
            // verify / clear). The account is only used to check the token's
            // owner; the token is never shown in the table any more.
            @"GitHub Access Settings": @"GitHub 访问配置",
            @"GitHub account (optional)": @"GitHub 账号（可选）",
            @"GitHub API quota remaining: %ld / %ld, resets %@": @"GitHub API 剩余额度：%ld / %ld，重置于 %@",
            @"GitHub returned incomplete account information. Please try again later.": @"GitHub 返回的账号信息不完整，请稍后重试。",
            @"Ignored Apps": @"已忽略应用",
            @"Ignored apps: %lu": @"已忽略应用：%lu",
            // 1.5.24-beta.4: Follow / priority alerts.
            @"Follow": @"关注",
            @"Unfollow": @"取消关注",
            @"Followed Apps": @"已关注应用",
            @"Followed & Ignored": @"关注与忽略",
            @"Token saved": @"Token 已保存",
            @"Followed apps: %lu": @"已关注应用：%lu",
            @"No Followed Apps": @"没有已关注应用",
            @"Unfollow All": @"全部取消关注",
            @"Unfollow All Apps?": @"取消关注全部应用？",
            @"Get a priority alert when this app updates.": @"此应用更新时优先提醒。",
            @"Priority update alerts are on for this app.": @"已开启此应用的优先更新提醒。",
            @"%@ Update Available": @"%@ 有新版本",
            @"%@ %@ is available.": @"%@ %@ 已发布。",
            @"A new version of %@ is available.": @"%@ 有新版本发布。",
            @"Following %@. Allow notifications for LiveContainer in system Settings to receive its update alerts.": @"已关注 %@。请在系统设置中允许 LiveContainer 发送通知，才能接收它的更新提醒。",
            @"Open Settings": @"打开设置",
            @"Items restored: %lu.": @"已恢复配置项：%lu。",
            @"JSON: %lu · GitHub: %lu": @"JSON 软件源：%lu · GitHub 仓库：%lu",
            @"Language applies the next time the plugin is opened.": @"语言在下次打开插件时生效。",
            @"Later": @"稍后",
            @"LCAppUpdater Update Available": @"发现 LCAppUpdater 更新",
            @"LCAppUpdater.dylib was not found in Documents/Tweaks. Import it once from the Tweaks page first.": @"未在 Documents/Tweaks 中找到 LCAppUpdater.dylib。请先通过「插件」页导入一次。",
            @"LiveContainer has no usable signing certificate. Configure a certificate and sign the tweak in Tweaks first. The old plugin was not replaced.": @"当前 LiveContainer 没有可用的签名证书。请先在 LiveContainer 中配置证书，再到「插件」页签名。旧插件未被替换。",
            @"Log": @"日志",
            @"Log Empty": @"日志为空",
            @"Manual only": @"仅手动",
            @"No Ignored Apps": @"没有已忽略应用",
            @"No LCAppUpdater update was found. The repository may be private, or the token may not have access. Check the token in Settings > GitHub Access.": @"未找到 LCAppUpdater 的更新。仓库可能为私有，或 Token 无权访问，请在「设置 > GitHub 授权」检查 Token。",
            @"Not a valid LCAppUpdater backup file": @"不是有效的 LCAppUpdater 备份文件",
            @"Not configured": @"未配置",
            @"Notes truncated; see Settings for the full text.": @"说明已截断，完整版见设置页。",
            @"Notifications Are Off": @"通知未开启",
            @"Release Notes · %@": @"更新说明 · %@",
            @"Remove": @"清除",
            @"Remove LiveContainer from the app switcher, then open it again.": @"请从多任务中划掉 LiveContainer 后再打开。",
            @"Restart Now": @"立即重启",
            @"Couldn't switch tabs. Tap the Apps tab to continue.": @"无法切换标签页，请点 Apps 继续。",
            @"Tweak changes are only available in the main LiveContainer. Open the main LiveContainer and try again.": @"插件更改只能在主 LiveContainer 中进行，请打开主 LiveContainer 后重试。",
            @"Warning: the other plugin copy could not be synced and may be stale after a LiveContainer upgrade or downgrade.": @"警告：另一份插件副本同步失败，LiveContainer 升级或降级后可能不是最新版。",
            @"Restart Required": @"需要重启",
            @"Restore All": @"全部恢复",
            @"Stop Ignoring All Apps?": @"取消忽略全部应用？",
            @"Restore Failed": @"恢复失败",
            @"Restores sources, tweak update sources, links, ignored apps and followed apps from a backup JSON file. Backups never include the token, so your token stays unchanged.": @"从备份 JSON 文件恢复软件源、插件更新源、关联、已忽略应用与已关注应用。备份中不含 Token，恢复后 Token 不变。",
            @"Saved": @"已保存",
            @"Saved (not in Keychain)": @"已保存（未存入钥匙串）",
            @"Saved for a different API address": @"已保存（对应其他 API 地址）",
            @"Saved for a different API address (not in Keychain)": @"已保存（对应其他 API 地址，未存入钥匙串）",
            @"A saved API key belongs to a different API address and cannot be used here. Enter a new key for the current address, or clear the saved key.": @"已保存的 API Key 对应其他 API 地址，无法在此使用。为当前地址输入新 Key，或清除已保存的 Key。",
            @"Enter New Key": @"输入新 Key",
            @"Clear Saved Key": @"清除已保存的 Key",
            @"Enter an https API base URL without credentials, query, or fragment. The previous setting was kept.": @"请输入不含凭据、查询参数或片段的 https API 地址。已保留之前的设置。",
            @"Keychain Unavailable": @"钥匙串不可用",
            @"The token could not be saved to the Keychain. Save it in LiveContainer's UserDefaults in plaintext instead? Anyone with access to the app data could read it.": @"Token 无法存入钥匙串。改为明文存入 LiveContainer 的 UserDefaults 吗？能访问应用数据的人都能读到它。",
            @"Don't Save": @"不保存",
            @"Save in Plaintext": @"明文保存",
            @"Keychain unavailable — token not saved yet.": @"钥匙串不可用——Token 尚未保存。",
            @"Keychain unavailable — account and token not saved yet.": @"钥匙串不可用——账号和 Token 尚未保存。",
            @"Account and token were not saved (Keychain unavailable).": @"账号和 Token 未保存（钥匙串不可用）。",
            @"Token was not saved (Keychain unavailable).": @"Token 未保存（钥匙串不可用）。",
            @"The API key could not be saved to the Keychain. Save it in LiveContainer's UserDefaults in plaintext instead? Anyone with access to the app data could read it.": @"API Key 无法存入钥匙串。改为明文存入 LiveContainer 的 UserDefaults 吗？能访问应用数据的人都能读到它。",
            @"API key was not saved (Keychain unavailable).": @"API Key 未保存（钥匙串不可用）。",
            @"The GitHub Release does not provide a SHA-256 digest for this update, so it cannot be verified. Replacement was cancelled.": @"GitHub Release 未提供此更新的 SHA-256 摘要，无法校验，已取消替换。",
            @"Source response is not valid JSON.": @"软件源响应不是有效的 JSON。",
            @"Settings": @"设置",
            @"%lu detected · %lu new · %lu duplicate · %lu invalid": @"检测 %lu · 新增 %lu · 重复 %lu · 无效 %lu",
            @"Keep IPAs": @"保留 IPA",
            @"Multi-Thread Download": @"多线程下载",
            @"Tap to open or close LCAppUpdater above the tab bar.": @"轻触在标签栏上方打开或关闭 LCAppUpdater",
            @"Entry Mode": @"入口方式",
            @"Sources Overlay": @"覆盖软件源页",
            @"Sources Overlay + Hide Tweaks": @"覆盖软件源页+隐藏模块",
            @"Refresh Interval": @"刷新间隔",
            @"Edit": @"编辑",
            @"Copy Sources": @"复制源列表",
            @"Import Sources": @"导入源",
            @"Beta": @"测试版",
            @"Dev": @"Dev",
            @"Fallback": @"备用入口",
            @"Fallback Source": @"备用源自动切换",
            @"Fallback sources were also tried.": @"已尝试备用源。",
            @"Update Alerts": @"更新提醒",
            @"Verify": @"验证",
            @"Back Up": @"备份",
            @"Check Interval": @"检查间隔",
            @"1 IPA": @"1 个 IPA",
            @"%lu IPAs": @"%lu 个 IPA",
            @"None deletes every downloaded IPA after install, installed or not.": @"选「无」时，下载的 IPA 无论安装与否都会在安装后删除。",
            @"%lu apps": @"%lu 个应用",
            @"%lum ago": @"%lu分钟前",
            @"%luh ago": @"%lu小时前",
            @"Delete All": @"全部删除",
            @"Download complete. Confirm to hand off to LiveContainer; the result is up to LiveContainer. Keep IPAs is 0, so this archive is deleted whether or not you install it.": @"下载完成。确认后交给 LiveContainer 安装，结果以其为准。保留 IPA 为 0，这份归档无论安装与否都会被删除。",
            @"Update Checks": @"更新检查",
            @"Downloads": @"下载",
            @"Interface": @"界面",
            @"Data": @"数据",
            @"Sync & Backup": @"同步与备份",
            @"Diagnostics": @"诊断",
            // 1.5.16 (item 9): configurable refresh interval.
            @"The account can be left empty. Leaving the token empty keeps the saved token.": @"账号可以留空。Token 留空会保留已保存的 Token。",
            @"The backup file has been saved.": @"备份文件已保存。",
            @"The latest version is missing LCAppUpdater.dylib, so it can't be installed right now. Please try again later.": @"最新版本缺少 LCAppUpdater.dylib，暂时无法更新，请稍后再试。",
            @"The log is empty.": @"日志为空。",
            @"The plugin can only restart from LiveContainer's host UI.": @"仅能在 LiveContainer 主界面重启。",
            @"The token belongs to a different account than the configured one. Check the account or token.": @"Token 对应的账号与已配置账号不一致，请检查账号或 Token。",
            @"The tweak file to replace was not found.": @"找不到要替换的插件文件。",
            @"There is no log to export yet.": @"还没有任何日志可以导出。",
            @"This LiveContainer version does not provide an automatic restart API. Remove it from the app switcher and open it again.": @"当前 LiveContainer 不提供自动重启接口，请手动从多任务中划掉后再打开。",
            @"This removes the saved account and token. Update checks will then use anonymous access.": @"将删除已保存的账号与 Token，之后检查更新会使用匿名访问。",
            @"Token": @"Token",
            @"Token (leave empty to keep the saved one)": @"Token（留空保留原值）",
            @"Token is invalid": @"Token 无效",
            @"Unable to back up the current tweak. Update cancelled.": @"无法备份当前插件，已取消更新。",
            @"Update Check Failed": @"检查更新失败",
            @"Update check failed (HTTP %ld).": @"检查更新失败（HTTP %ld）。",
            @"Update check failed for %lu tweak(s).": @"%lu 个插件检查更新失败。",
            @"Update Now": @"立即更新",
            @"Update the tweak from LiveContainer's host UI.": @"请在 LiveContainer 主界面中更新插件。",
            @"Updated to %@ and signed successfully. Restart LiveContainer to apply.": @"已更新到 %@ 并完成签名。请重启 LiveContainer 后生效。",
            @"Verifying and signing…": @"正在校验并签名…",
            @"Verifying connection…": @"正在验证连接…",
            @"Version %@ Available": @"发现新版本 %@",
            @"Version %@ is available.": @"发现新版本 %@。",
            @"Version %@ is up to date.": @"已是最新版本 %@。",
            @"View Log": @"查看日志",
            // Cloud Sync (#35): Settings > Data > Cloud Sync.
            @"Cloud Sync": @"云同步",
            @"On": @"开启",
            @"Failed": @"失败",
            @"GitHub Token": @"GitHub Token",
            @"Configure a GitHub token first (Settings > GitHub > Edit), then enable Cloud Sync.": @"请先在「设置 > GitHub > 编辑」配置 GitHub Token，再启用云同步。",
            @"Sources, tweak links, ignored and followed apps sync through an encrypted private Gist. Source URLs may contain credentials. Translation settings, including the API key, are included by default and protected only by this sync password. If you forget the password, the cloud copy cannot be recovered.": @"软件源、插件关联、已忽略与已关注应用将通过加密的私有 Gist 同步。软件源 URL 可能包含凭据。翻译设置（含 API Key）默认包含在内，仅受此同步密码保护。忘记密码后，云端副本将无法恢复。",
            @"Sync Password": @"同步密码",
            @"Confirm Password": @"确认密码",
            @"Password Strength": @"密码强度",
            @"Password Strength: %@": @"密码强度：%@",
            @"Weak": @"弱",
            @"Fair": @"一般",
            @"Good": @"良好",
            @"Strong": @"强",
            @"Use at least 12 characters.": @"至少使用 12 个字符。",
            @"Mix at least 3 of: lowercase, uppercase, digits, symbols (or use 16+ characters).": @"混合小写字母、大写字母、数字、符号中至少 3 类（或使用 16 个以上字符）。",
            @"Digits only are not allowed.": @"不能只有数字。",
            @"Avoid sequences like abc or 1234.": @"避免 abc、1234 这类连续序列。",
            @"Avoid repeated characters or patterns.": @"避免重复字符或重复片段。",
            @"This password is too common.": @"这个密码太常见。",
            @"Password is too long.": @"密码太长。",
            @"Passwords do not match.": @"两次输入的密码不一致。",
            @"Enable Cloud Sync": @"启用云同步",
            @"Enabling…": @"正在启用…",
            @"Merge Cloud Data?": @"合并云端数据？",
            @"This device: %lu items\nCloud: %lu items\nAfter merging: %lu items": @"本机：%lu 项\n云端：%lu 项\n合并后：%lu 项",
            @"Cloud data was found. Merge it with this device's data?": @"发现云端数据，要与本机数据合并吗？",
            @"Merge": @"合并",
            @"A GitHub token is required for Cloud Sync.": @"云同步需要 GitHub Token。",
            @"Another device's clock is far ahead. Its timestamps were limited during sync.": @"另一台设备时钟严重超前，同步时已限制其时间戳。",
            @"Cloud Sync could not reach GitHub. Check the connection and try again.": @"云同步无法连接 GitHub，请检查网络后重试。",
            @"Cloud Sync is off, but the cloud copy could not be deleted.": @"云同步已停用，但云端副本删除失败。",
            @"GitHub rate limit reached. Cloud Sync will retry later.": @"已达 GitHub 限流，云同步稍后重试。",
            @"Some synced settings could not be applied on this device.": @"部分同步设置无法应用到本机。",
            @"The GitHub token cannot access Gists. Give the token the Gist permission and try again.": @"GitHub Token 无 Gist 权限，请给 Token 添加 Gist 权限后重试。",
            @"The GitHub token was rejected. Check the token in Settings.": @"GitHub Token 被拒绝，请在设置中检查 Token。",
            @"The cloud copy is not valid sync data.": @"云端副本不是有效的同步数据。",
            @"The sync data is too large.": @"同步数据过大。",
            @"The sync key is unavailable on this device. Enable Cloud Sync again with your password.": @"本机同步密钥不可用，请用同步密码重新启用云同步。",
            @"The sync password is too weak.": @"同步密码强度不足。",
            @"The sync password is wrong, or the cloud copy was changed on another device.": @"同步密码错误，或云端副本已在另一台设备更改。",
            @"There is no cloud merge waiting for confirmation. Enable Cloud Sync again.": @"没有待确认的云端合并，请重新启用云同步。",
            @"Cloud Sync is on.": @"云同步已开启。",
            @"Cloud Sync is off.": @"云同步已停用。",
            @"Cloud Sync failed. Please try again.": @"云同步失败，请重试。",
            @"Last Sync": @"上次同步",
            @"Sync Now": @"立即同步",
            @"Syncing…": @"正在同步…",
            @"Sync complete.": @"同步完成。",
            @"Include Translation Settings": @"包含翻译设置",
            @"Include UI Preferences": @"包含界面偏好",
            @"Change Password": @"修改密码",
            @"Current Password": @"当前密码",
            @"New Password": @"新密码",
            @"Confirm New Password": @"确认新密码",
            @"Password changed.": @"密码已修改。",
            @"Changing the password writes the cloud copy to a new private Gist under the new password and deletes the old cloud copy. Other devices will stop syncing until you enter the new password on each of them.": @"修改密码会将云端副本在新密码下写入新的私有 Gist 并删除旧云端副本。其他设备将停止同步，需在每台设备上输入新密码后才能继续。",
            @"Forgot Password": @"忘记密码",
            @"Reset Password": @"重置密码",
            @"Resetting replaces the cloud copy with this device's data under the new password. The old cloud copy can no longer be recovered.": @"重置会用本机数据在新密码下覆盖云端副本，旧云端副本将无法恢复。",
            @"Password reset.": @"密码已重置。",
            @"Working…": @"处理中…",
            @"Disable Cloud Sync": @"停用云同步",
            @"Disable Cloud Sync?": @"停用云同步？",
            @"Cloud Sync will stop on this device. You can keep the encrypted cloud copy for later, or delete it from your private Gist.": @"本机将停止云同步。可以保留加密的云端副本以后再用，也可以从私有 Gist 中删除它。",
            @"Keep Cloud Copy": @"保留云端副本",
            @"Delete Cloud Copy": @"删除云端副本",
            @"Re-enter Password": @"重新输入密码",
            @"Include": @"包含",
            @"Include Translation Settings?": @"包含翻译设置？",
            @"Translation settings, including per-provider API keys, will be included in the encrypted cloud copy and protected only by the sync password.": @"翻译设置（含各服务商 API Key）将包含在加密的云端副本中，仅受同步密码保护。",
            @"Resetting writes this device's data under the new password to a new private Gist and deletes the old cloud copy. The old cloud copy can no longer be recovered, and other devices must enable again with the new password.": @"重置会用本机数据在新密码下写入新的私有 Gist 并删除旧云端副本。旧云端副本将无法恢复，其他设备需用新密码重新启用。",
            @"Translation settings are excluded on this device, so the cloud translation settings (including API keys) will be deleted unless the saved sync key can still open the old copy.": @"本机已排除翻译设置，因此云端翻译设置（含 API Key）将被删除，除非已保存的同步密钥仍能打开旧副本以保留它们。",
            @"UI preferences are excluded on this device, so the cloud UI preferences will be deleted unless the saved sync key can still open the old copy.": @"本机已排除界面偏好，因此云端界面偏好将被删除，除非已保存的同步密钥仍能打开旧副本以保留它们。",
            @"If the GitHub token now belongs to a different account, a new private Gist is created in that account instead.": @"如果 GitHub Token 现在属于另一个账号，则改为在该账号中新建私有 Gist。",
            @"No cloud copy was found in this GitHub account, although this device synced before. The token may belong to a different account. Creating a new copy here will not delete the old account's copy.": @"此 GitHub 账号中未找到云端副本，但本机此前同步过。Token 可能属于另一个账号。在此新建副本不会删除旧账号的副本。",
            @"This cloud copy is in a different Gist than the one this device used before. The GitHub account may have changed.": @"此云端副本所在的 Gist 与本机此前使用的不同，GitHub 账号可能已变更。",
            @"Multiple cloud sync copies were found. The most recently updated private copy is used.": @"发现多个云同步副本，现使用最近更新的私有副本。",
            @"The cloud copy is in a public Gist. Cloud Sync only uses a private Gist; delete the public copy or reset Cloud Sync.": @"云端副本位于公开 Gist 中。云同步只使用私有 Gist，请删除公开副本或重置云同步。",
            @"The sync key could not be saved in the Keychain. It is kept in memory only, so you will need your password after restarting the app.": @"同步密钥无法保存到钥匙串，仅保存在内存中，重启应用后需重新输入密码。",
            @"Cloud Sync is off, but the saved sync key could not be removed from the Keychain.": @"云同步已停用，但已保存的同步密钥无法从钥匙串中删除。",
            @"The cloud copy was not found for this GitHub account. Check the token account, then enable Cloud Sync again to create a new copy.": @"此 GitHub 账号下未找到云端副本。请检查 Token 所属账号，再重新启用云同步以新建副本。",
            @"Settings changed during sync and will be pushed on the next sync.": @"同步期间设置发生了变化，将在下次同步时推送。",
            @"Some changes on this device were overwritten by newer changes from another device during sync.": @"同步时，本机的部分更改被另一台设备的较新更改覆盖。",
            @"The cloud copy could not be verified after pushing. Cloud Sync will check again on the next sync.": @"推送后无法验证云端副本，云同步将在下次同步时重新检查。",
            @"The new cloud copy is in use, but an older cloud copy could not be deleted and may still open with the old password. Delete the older LCAppUpdater sync Gist in GitHub, or change the password again.": @"新的云端副本已启用，但旧云端副本删除失败，可能仍可用旧密码打开。请在 GitHub 删除旧的 LCAppUpdater 同步 Gist，或再次修改密码。",
            @"The purged cloud copy is in use, but an older cloud copy could not be deleted and may still contain the translation API keys you removed. Delete the older LCAppUpdater sync Gist in GitHub; Cloud Sync will keep retrying the deletion.": @"已清除翻译设置的云端副本已启用，但旧云端副本删除失败，其中可能仍包含你移除的翻译 API Key。请在 GitHub 删除旧的 LCAppUpdater 同步 Gist；云同步会持续重试删除。",
            @"Multiple cloud sync copies were found. This device keeps using its current copy and has not deleted the others, which may include a public copy. Enable Cloud Sync again with your sync password to merge them, delete the other LCAppUpdater sync Gists in GitHub, or change the sync password, reset, or delete the cloud copy to remove them.": @"发现多个云同步副本。本机继续使用当前副本，未删除其他副本（其中可能包含公开副本）。请用同步密码重新启用云同步以合并它们，在 GitHub 删除其他 LCAppUpdater 同步 Gist，或修改同步密码、重置或删除云端副本以移除它们。",
            @"The cloud copy contains sync entries this version cannot read (%@). Cloud Sync stopped so they are not deleted.": @"云端副本包含此版本无法读取的同步条目（%@）。云同步已停止，以免删除这些条目。",
            @"A local sync entry cannot be synced (%@) and also exists in the cloud copy. Cloud Sync stopped so neither copy is overwritten.": @"本机同步条目无法同步（%@），且云端副本中也存在该条目。云同步已停止，以免覆盖任一副本。",
            @"A local sync entry cannot be synced and was left out (%@). It stays on this device only.": @"本机同步条目无法同步，已跳过（%@）。该条目仅保留在本机。",
            @"The sync data has too many entries. Cloud Sync stopped so entries are not deleted.": @"同步条目过多。云同步已停止，以免删除条目。",
            @"The sync data is too large. Largest: %@. Remove some synced items and try again.": @"同步数据过大。占用最大：%@。请删除部分同步项目后重试。",
            @"Turn Off Translation Sync?": @"关闭翻译同步？",
            @"Turn Off": @"关闭",
            @"Translation settings already in the cloud copy, including API keys, will stay there. Turning this off only stops this device sending and applying them. To remove them from the cloud, delete the cloud copy (Disable Cloud Sync > Delete Cloud Copy), then enable Cloud Sync again with this off on every device; a device that still includes translation will upload the keys again.": @"已在云端副本中的翻译设置（含 API Key）仍会保留。关闭此选项仅停止本机发送和应用这些设置。如需从云端删除，请删除云端副本（停用云同步 > 删除云端副本），然后在所有设备上关闭此选项后重新启用云同步；仍包含翻译设置的设备会再次上传 Key。",

        // ============================================================
        // MARK: - Download Manager
        // Download Manager page (Settings > Download Manager) and IPA
        // management, including keep-copies settings.
        // ============================================================
            @"%@ is still protected while LiveContainer may be using it. Try again after installation finishes; protection is automatically released no later than %@.": @"%@ 仍处于安装保护期，LiveContainer 可能还在使用它。请在安装完成后重试；保护最晚于 %@ 自动解除。",
            @"%@ is kept as the pre-update backup for %@. Delete it individually if you no longer need rollback.": @"%@ 是更新到 %@ 前的备份，已保留。如不再需要回退，可单独删除它。",
            @"%@ is kept because its install confirmation is still on screen. Answer or dismiss it, then try again.": @"%@ 的安装确认卡还在显示，已保留。处理或关闭确认卡后重试。",
            @"%@ is kept because a download completion notification for it has not been opened yet. Open the notification or wait for it to expire, then try again.": @"%@ 的下载完成通知还没打开，已保留。打开通知或等它过期后重试。",
            @"%@ was just downloaded and is kept until its install confirmation appears. Try again in a moment.": @"%@ 刚下载完成，在安装确认出现前已保留。稍后重试。",
            @"%@ is kept while its install is still being matched to its source. Try again after installation finishes.": @"%@ 的安装还在与来源匹配，已保留。安装完成后重试。",
            @"Archive source information is missing.": @"缺少归档来源信息。",
            @"Backup: %@ in Downloads, not protected from cleanup": @"备份：%@ 在下载管理中，未受清理保护",
            @"Backup: %@ kept for rollback": @"备份：%@ 已保留，可回退",
            @"Backup: current version will be backed up before updating": @"备份：更新前会备份当前版本",
            @"Cancel Download": @"取消下载",
            @"Cancelled": @"已取消",
            @"Clear All Downloads": @"清空全部下载",
            @"Clear All Downloads?": @"清空全部下载？",
            @"Could not create the download directory.": @"无法创建下载目录。",
            @"Could not delete the IPA: %@. Please try again later.": @"删除 IPA 失败：%@。请稍后重试。",
            @"Could not save the downloaded IPA file.": @"无法保存下载的 IPA 文件。",
            @"Deletes all deletable downloaded IPAs. Install- and backup-protected files are kept, with an explanation.": @"删除所有可删的已下载 IPA；安装保护和备份保护中的保留并说明。",
            @"Download App": @"下载应用",
            @"Download in Background": @"后台下载",
            @"Background": @"后台",
            @"%@ Downloaded": @"%@ 下载完成",
            @"%@ Download Failed": @"%@ 下载失败",
            @"Version %@ is ready to install.": @"版本 %@ 已可安装。",
            @"Ready to install.": @"已可安装。",
            @"Download Failed": @"下载失败",
            @"Download failed (HTTP %ld).": @"下载失败（HTTP %ld）。",
            @"Download failed: %@": @"下载失败：%@",
            // 1.5.17: IPA download management (Livebox idea).
            @"Download Manager": @"下载管理",
            @"Download unavailable": @"下载不可用",
            @"Not enough free space to download this app.": @"剩余空间不足，无法下载此应用。",
            @"Not enough free space to install this update.": @"剩余空间不足，无法安装此更新。",
            @"Downloaded": @"已下载",
            @"Downloaded File Damaged": @"下载文件已损坏",
            @"Downloading: %lu": @"下载中：%lu",
            @"Downloading… %@": @"正在下载… %@",
            @"Files deleted: %lu. Not deleted:\n%@": @"已删除文件：%lu。未删除：\n%@",
            @"In Progress": @"进行中",
            @"Install %@ %@": @"安装 %@ %@",
            @"No backup of %@ in Downloads; the installed app cannot be extracted.": @"下载管理中没有 %@ 的备份；已安装应用无法提取。",
            @"No Downloaded IPAs": @"暂无已下载的 IPA",
            @"No Downloads": @"暂无下载",
            @"No downloads in progress": @"暂无进行中的下载",
            @"Not deleted:\n%@": @"未删除：\n%@",
            @"Cancel download of %@": @"取消下载 %@",
            @"Pause": @"暂停",
            @"Pause %@": @"暂停 %@",
            @"Paused": @"已暂停",
            @"Paused · %@": @"已暂停 · %@",
            @"Paused · %@ / %@": @"已暂停 · %@ / %@",
            @"Paused: %lu": @"已暂停：%lu",
            @"Pre-update backup": @"更新前备份",
            @"Roll back %@ to %@": @"将 %@ 回退到 %@",
            @"Roll back %@ to %@ from %@": @"将 %@ 回退到 %@，来源 %@",
            @"Resume": @"继续",
            @"Resume %@": @"继续 %@",
            @"Retry %@": @"重试 %@",
            @"Some Files Were Not Deleted": @"部分文件未删除",
            @"The download does not match the source's declared SHA-256. Not saved.": @"下载内容与软件源声明的 SHA-256 不一致，已取消保存。",
            @"The download finished but no file was received.": @"下载完成但没有收到文件。",
            @"The download is not a valid IPA file (it may be a login or error page). Not saved.": @"下载内容不是有效的 IPA 文件（可能是登录页或错误页），已取消保存。",
            @"The download link is no longer usable. Start the download again from its source.": @"下载链接已失效，请从软件源重新开始下载。",
            @"This download link is not supported, so the download did not start. Check the source and try again.": @"该下载链接不受支持，下载未开始。请检查软件源后重试。",
            @"This IPA file is currently in use. Wait for the operation using it to finish, then try again.": @"该 IPA 文件正在被占用。请等待占用它的操作结束后重试。",
            @"This IPA file no longer exists. The list has been refreshed.": @"该 IPA 文件已不存在，列表已刷新。",
            @"This IPA file no longer matches its download record. It has been deleted; please download it again.": @"该 IPA 文件与下载记录不一致，已删除，请重新下载。",
            @"This IPA is still install-protected, so the new download did not overwrite it. Try again after installation finishes.": @"该 IPA 仍处于安装保护期，新的下载未覆盖它。请等安装完成后重试。",
            @"This IPA is still protected while LiveContainer may be using it. Wait for the installation to finish, then try again; protection is automatically released no later than %@.": @"该 IPA 仍处于安装保护期，LiveContainer 可能还在使用它。请等安装完成后重试；保护最晚于 %@ 自动解除。",
            @"This IPA no longer matches its download record, and it could not be deleted: %@": @"该 IPA 文件与下载记录不一致，且未能删除：%@",
            // 1.5.18: install-completion handoff, deletion feedback, keep=0
            // and entry mode.
            @"Unable to Delete IPA": @"无法删除 IPA",
            @"You do not have permission to delete this IPA file. Check its permissions and try again.": @"没有权限删除该 IPA 文件。请检查文件权限后重试。",

        // ============================================================
        // MARK: - Errors
        // Cross-cutting service-layer messages surfaced from more than
        // one page (GitHub API/token, source fetch/parse, signing API).
        // Errors tied to a single page stay in that page's section.
        // ============================================================
            @"GitHub API rate limit reached (60 requests/hour without a token). Add a token in Settings > GitHub Access.": @"GitHub API 频率受限（未登录每小时 60 次）。请在「设置 > GitHub 授权」中添加 Token。",
            @"GitHub API rate limit reached. Try again later or add a token.": @"GitHub API 请求过于频繁，请稍后再试或填写 Token。",
            // 1.5.16 (item 7): GitHub rate-limit backoff.
            @"GitHub API rate-limited. Minutes until retry: %ld.": @"GitHub API 限流中。距可重试（分钟）：%ld。",
            @"GitHub API request was denied. Check the token permissions.": @"GitHub API 被拒绝，请检查 Token 权限。",
            @"LiveContainer's signing API raised an exception.": @"LiveContainer 签名接口执行异常。",
            @"LiveContainer's signing API is unavailable.": @"LiveContainer 签名接口不可用。",
            @"No installable update is available. Check for an update first.": @"没有可安装的新版本。请先检查更新。",
            @"That is not a valid URL.": @"不是有效的 URL。",
            @"The GitHub token is invalid or lacks permission. Use a token with Contents: Read access in Settings.": @"GitHub Token 无效或权限不足。请在设置中更换一个具备 Contents: Read 权限的 Token。",
            @"The GitHub token is invalid. Re-enter it in Settings.": @"GitHub Token 无效，请在设置中重新填写。",
            @"The repository may be private. Add a GitHub token in Settings.": @"该仓库可能是私有的，请在设置中填写 GitHub Token。",
            @"The source is not valid AltStore JSON.": @"软件源不是有效的 AltStore JSON。",
            @"This source returned no apps.": @"这个软件源没有返回任何应用。",
            @"This LiveContainer version does not expose a signing API the plugin can use. Please update LiveContainer and try again.": @"当前 LiveContainer 版本没有提供可用的签名接口，无法签名。请更新 LiveContainer 后重试。",
            @"Unable to download the source.": @"无法下载软件源。",
            @"Unable to fetch GitHub Releases.": @"无法获取 GitHub Releases。",
            @"Unable to parse GitHub Releases.": @"无法解析 GitHub Releases。",
            @"Unable to write the temporary file.": @"无法写入临时文件。",
            @"Unknown Error": @"未知错误",
            @"Back Up All Tweaks": @"备份全部插件",
            @"Backed up %lu": @"已备份 %lu",
            @"Backup Complete": @"备份完成",
            @"Disable": @"禁用",
            @"Enable": @"启用",
            @"Encrypted source data is missing or is not valid base64.": @"加密源数据缺失或不是有效的 base64。",
            @"Encrypted source could not be decoded with the built-in keystream.": @"内置 keystream 无法解码此加密源。",
            @"This encrypted source is too large for the built-in keystream.": @"此加密源过大，超出内置 keystream 范围。",
            @"Decryption failed. The built-in keystream may not match this source.": @"解密失败，内置 keystream 可能与此源不匹配。",
            @"No bundle ID · browse/install only, update matching unavailable": @"无 Bundle ID · 仅浏览/安装，无法匹配更新",
            @"No tweak backups yet.": @"暂无插件备份。",
            @"Restore from Backup": @"从备份恢复",
            @"Restore from Backup…": @"从备份恢复…",
            @"Select to Enable/Disable…": @"选择以启用/禁用…",
            @"Select tweaks": @"选择插件",
            @"%lu selected": @"已选 %lu 个",
            @"This encrypted source rejected the request. It may require a different client or a signed link.": @"此加密源拒绝了请求，可能需要其他客户端或签名链接。",
            @"This wrapped source could not be re-fetched without its signature.": @"此包装源无法在去除签名后重新获取。",
            @"Unable to decode this source.": @"无法解码此源。",
            @"Backed up %lu · failed %lu": @"已备份 %lu · 失败 %lu",
            @"Failed to update %lu tweak(s). %lu succeeded.": @"%lu 个插件更新失败，%lu 个成功。",
            @"Using cache.": @"已使用缓存。",
            @"Using cache. %@": @"已使用缓存。%@",
            @"Could not re-fetch this wrapped source without its signature. %@": @"无法在去除签名后重新获取此包装源。%@",
            @"Empty response.": @"响应为空。",
            @"This source is still wrapped after re-fetching without its signature.": @"去除签名重新获取后，此源仍是包装格式。",
            @"Not a valid .deb file.": @"不是有效的 .deb 文件。",
            @"Corrupt .deb file.": @".deb 文件已损坏。",
            @"This .deb uses an unsupported data compression (only data.tar.gz and data.tar are supported).": @"此 .deb 使用了不支持的数据压缩格式（仅支持 data.tar.gz 和 data.tar）。",
            @"The .deb file is missing its data archive.": @".deb 文件缺少数据包。",
            @"Could not decompress the .deb data.": @"无法解压 .deb 数据。",
            @"Could not extract a .dylib from the .deb file.": @"无法从 .deb 文件中解出 .dylib。",
            @"Could not create a temporary extraction folder.": @"无法创建临时解包文件夹。",
            @"The .deb file contains no .dylib to install.": @".deb 文件中没有可安装的 .dylib。",
            @"⚠ Same-name conflict": @"⚠ 同名冲突",
            @"⚠ Update source unavailable": @"⚠ 更新源不可用",
            @"Total: %@ · 2 GB cap": @"共 %@ · 上限 2 GB",
            @"The Internet connection appears to be offline.": @"似乎已断开与互联网的连接。",
            @"The request timed out.": @"请求超时。",
            @"The network connection was lost.": @"网络连接已中断。",
            @"The server could not be found.": @"找不到服务器。",
            @"Could not connect to the server.": @"无法连接到服务器。",
            @"The URL is invalid.": @"URL 无效。",
            @"This URL is not supported.": @"不支持此 URL。",
            @"The server returned an invalid response.": @"服务器返回了无效响应。",
            @"The response could not be read.": @"无法读取响应。",
            @"Authentication is required.": @"需要身份验证。",
            @"Authentication was cancelled.": @"身份验证已取消。",
            @"The secure connection failed.": @"安全连接失败。",
            @"The server certificate is not trusted.": @"服务器证书不受信任。",
            @"A secure connection is required.": @"需要安全连接。",
            @"Mobile data is not allowed for this request.": @"此请求不允许使用移动数据。",
            @"The request was cancelled.": @"请求已取消。",
            @"The network request failed (%ld).": @"网络请求失败（%ld）。",
            @"The file could not be found.": @"找不到文件。",
            @"Permission was denied.": @"权限不足。",
            @"There is not enough storage space.": @"存储空间不足。",
            @"The file already exists.": @"文件已存在。",
            @"The data could not be read.": @"无法读取数据。",
            @"The operation could not be completed.": @"无法完成此操作。",
            @"API error": @"API 错误",
            @"Invalid response": @"响应无效",
            @"Empty translation": @"翻译结果为空",
            @"Translation queue is full, try again later": @"翻译队列已满，请稍后重试",
            @"Text is too long to translate (%lu character limit)": @"文本过长，无法翻译（上限 %lu 个字符）",
            @"Text is too long to translate (too many sections)": @"文本过长，无法翻译（分段过多）",
            @"Translation truncated (output limit reached)": @"翻译被截断（已达到输出上限）",
            @"No models returned": @"未返回模型",
            @"No API base URL configured": @"未配置 API 地址",
            @"No API key configured": @"未配置 API Key",
            @"Invalid API base URL": @"API 地址无效",
            @"Translation configuration changed": @"翻译配置已变更",
            @"Translation endpoint redirected (HTTP %ld); check the API base URL": @"翻译接口返回重定向（HTTP %ld），请检查 API 地址",
            @"Nothing to translate": @"没有可翻译的内容",
            @"No model configured": @"未配置模型",
            @"Total: %@ · Keep %lu per app · 2 GB cap": @"共 %@ · 每应用保留 %lu 个 · 上限 2 GB",
        };
    });
    return strings;
}

NSString *LCLocalized(NSString *key) {
    // Keys are the English strings; English returns the key itself and
    // Chinese looks it up, falling back to the key when untranslated.
    if (!key.length || LCUpdaterUsesEnglish()) {
        return key;
    }
    NSString *value = LCUpdaterChineseStrings()[key];
    if (!value) {
        static NSMutableSet<NSString *> *logged;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ logged = [NSMutableSet set]; });
        @synchronized (logged) {
            if (![logged containsObject:key]) { [logged addObject:key]; NSLog(@"LCAppUpdater missing localization: %@", key); }
        }
        return key;
    }
    return value;
}

NSLocale *LCUpdaterUILocale(void) {
    return [NSLocale localeWithLocaleIdentifier:
        LCUpdaterUsesEnglish() ? @"en_US" : @"zh_CN"];
}

static BOOL LCTextContainsCJK(NSString *text) {
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ((c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF)) {
            return YES;
        }
    }
    return NO;
}

static NSString *LCUpdaterRenderStructuredArgument(id argument) {
    if ([argument isKindOfClass:[NSError class]]) {
        return LCUpdaterLocalizedErrorMessage((NSError *)argument) ?:
            LCLocalized(@"Unknown Error");
    }
    if ([argument isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)argument stringValue];
    }
    if ([argument isKindOfClass:[NSString class]]) {
        return (NSString *)argument;
    }
    return argument ? [argument description] : @"";
}

NSString *LCUpdaterRenderLocalizedMessageKey(NSString *key,
                                             NSArray *arguments) {
    if (!key.length) {
        return @"";
    }
    NSString *format = LCLocalized(key);
    NSMutableString *out = [NSMutableString string];
    NSUInteger nextArgument = 0;
    NSUInteger i = 0;
    while (i < format.length) {
        unichar c = [format characterAtIndex:i];
        if (c != '%') {
            [out appendFormat:@"%C", c];
            i++;
            continue;
        }
        // Parse one conversion: %% / %@ / %d / %ld / %lu / %lld /
        // %llu (the conversions our keys use), with an optional
        // positional index (%1$@). Anything else is copied verbatim
        // so a stray % in a translation cannot crash rendering.
        NSUInteger j = i + 1;
        NSUInteger positional = 0;
        while (j < format.length) {
            unichar d = [format characterAtIndex:j];
            if (d < '0' || d > '9') { break; }
            positional = positional * 10 + (NSUInteger)(d - '0');
            j++;
        }
        if (positional > 0 && j < format.length &&
            [format characterAtIndex:j] == '$') {
            j++;
        } else {
            positional = 0;
            j = i + 1;
        }
        while (j < format.length &&
               ([format characterAtIndex:j] == 'l' ||
                [format characterAtIndex:j] == 'h' ||
                [format characterAtIndex:j] == 'q')) {
            j++;
        }
        if (j >= format.length) {
            [out appendString:@"%"];
            break;
        }
        unichar conversion = [format characterAtIndex:j];
        if (conversion == '%') {
            [out appendString:@"%"];
            i = j + 1;
            continue;
        }
        if (conversion != '@' && conversion != 'd' &&
            conversion != 'i' && conversion != 'u') {
            [out appendString:[format substringWithRange:
                NSMakeRange(i, j - i + 1)]];
            i = j + 1;
            continue;
        }
        NSUInteger index = positional > 0 ? positional - 1
                                          : nextArgument++;
        id argument = index < arguments.count ? arguments[index] : nil;
        [out appendString:LCUpdaterRenderStructuredArgument(argument)];
        i = j + 1;
    }
    return out;
}

NSError *LCUpdaterStructuredError(NSString *domain, NSInteger code,
                                  NSString *messageKey,
                                  NSArray *arguments) {
    NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
    userInfo[NSLocalizedDescriptionKey] =
        LCUpdaterRenderLocalizedMessageKey(messageKey, arguments);
    if (messageKey.length) {
        userInfo[LCUpdaterErrorMessageKeyUserInfoKey] = messageKey;
    }
    if (arguments.count) {
        userInfo[LCUpdaterErrorMessageArgumentsUserInfoKey] = arguments;
        // Keep a wrapped error reachable as the underlying error too,
        // for diagnostics that walk the chain.
        for (id argument in arguments) {
            if ([argument isKindOfClass:[NSError class]]) {
                userInfo[NSUnderlyingErrorKey] = argument;
                break;
            }
        }
    }
    return [NSError errorWithDomain:domain.length ? domain
                                                   : @"LCAppUpdater"
                               code:code userInfo:userInfo];
}

NSString *LCUpdaterLocalizedErrorMessage(NSError *error) {
    if (!error) {
        return nil; // preserve callers' ?: fallback semantics
    }
    // Structured own errors re-render in the current language;
    // their stored description is frozen at creation time.
    NSString *structuredKey =
        error.userInfo[LCUpdaterErrorMessageKeyUserInfoKey];
    if ([structuredKey isKindOfClass:[NSString class]] &&
        structuredKey.length) {
        id arguments =
            error.userInfo[LCUpdaterErrorMessageArgumentsUserInfoKey];
        return LCUpdaterRenderLocalizedMessageKey(
            structuredKey,
            [arguments isKindOfClass:[NSArray class]] ? arguments : nil);
    }
    NSString *domain = error.domain ?: @"";
    if ([domain isEqualToString:NSURLErrorDomain]) {
        switch (error.code) {
            case NSURLErrorCancelled:
                return LCLocalized(@"The request was cancelled.");
            case NSURLErrorBadURL:
            case NSURLErrorRedirectToNonExistentLocation:
                return LCLocalized(@"The URL is invalid.");
            case NSURLErrorTimedOut:
                return LCLocalized(@"The request timed out.");
            case NSURLErrorUnsupportedURL:
                return LCLocalized(@"This URL is not supported.");
            case NSURLErrorCannotFindHost:
            case NSURLErrorDNSLookupFailed:
                return LCLocalized(@"The server could not be found.");
            case NSURLErrorCannotConnectToHost:
            case NSURLErrorCannotLoadFromNetwork:
                return LCLocalized(@"Could not connect to the server.");
            case NSURLErrorNetworkConnectionLost:
                return LCLocalized(@"The network connection was lost.");
            case NSURLErrorNotConnectedToInternet:
            case NSURLErrorInternationalRoamingOff:
                return LCLocalized(@"The Internet connection appears to be offline.");
            case NSURLErrorBadServerResponse:
            case NSURLErrorHTTPTooManyRedirects:
            case NSURLErrorResourceUnavailable:
            case NSURLErrorZeroByteResource:
                return LCLocalized(@"The server returned an invalid response.");
            case NSURLErrorCannotDecodeRawData:
            case NSURLErrorCannotDecodeContentData:
            case NSURLErrorCannotParseResponse:
            case NSURLErrorDownloadDecodingFailedMidStream:
            case NSURLErrorDownloadDecodingFailedToComplete:
                return LCLocalized(@"The response could not be read.");
            case NSURLErrorUserCancelledAuthentication:
                return LCLocalized(@"Authentication was cancelled.");
            case NSURLErrorUserAuthenticationRequired:
            case NSURLErrorClientCertificateRequired:
            case NSURLErrorClientCertificateRejected:
                return LCLocalized(@"Authentication is required.");
            case NSURLErrorSecureConnectionFailed:
                return LCLocalized(@"The secure connection failed.");
            case NSURLErrorServerCertificateHasBadDate:
            case NSURLErrorServerCertificateUntrusted:
            case NSURLErrorServerCertificateHasUnknownRoot:
            case NSURLErrorServerCertificateNotYetValid:
                return LCLocalized(@"The server certificate is not trusted.");
            case NSURLErrorAppTransportSecurityRequiresSecureConnection:
                return LCLocalized(@"A secure connection is required.");
            case NSURLErrorDataNotAllowed:
            case NSURLErrorCallIsActive:
                return LCLocalized(@"Mobile data is not allowed for this request.");
            case NSURLErrorFileDoesNotExist:
                return LCLocalized(@"The file could not be found.");
            case NSURLErrorNoPermissionsToReadFile:
                return LCLocalized(@"Permission was denied.");
            default:
                return LCLocalizedFormat(@"The network request failed (%ld).",
                                          (long)error.code);
        }
    }
    if ([domain isEqualToString:NSPOSIXErrorDomain]) {
        switch (error.code) {
            case ENOENT: return LCLocalized(@"The file could not be found.");
            case EACCES:
            case EPERM: return LCLocalized(@"Permission was denied.");
            case ENOSPC: return LCLocalized(@"There is not enough storage space.");
            case EEXIST: return LCLocalized(@"The file already exists.");
            default: break;
        }
    }
    if ([domain isEqualToString:NSCocoaErrorDomain]) {
        switch (error.code) {
            case NSFileNoSuchFileError:
            case NSFileReadNoSuchFileError:
                return LCLocalized(@"The file could not be found.");
            case NSFileReadNoPermissionError:
            case NSFileWriteNoPermissionError:
                return LCLocalized(@"Permission was denied.");
            case NSFileWriteOutOfSpaceError:
                return LCLocalized(@"There is not enough storage space.");
            case NSFileWriteFileExistsError:
                return LCLocalized(@"The file already exists.");
            case NSPropertyListReadCorruptError:
            case NSPropertyListWriteInvalidError:
                return LCLocalized(@"The data could not be read.");
            default: break;
        }
    }
    NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
    if ([underlying isKindOfClass:[NSError class]] &&
        ![domain hasPrefix:@"LCAppUpdater"]) {
        return LCUpdaterLocalizedErrorMessage(underlying);
    }
    NSString *description = error.localizedDescription;
    if (!description.length) {
        return LCLocalized(@"Unknown Error");
    }
    // Our own errors are already localized at creation. Foreign
    // (system/host) text is kept only when its script matches the UI
    // language; otherwise it would mix languages in one sentence.
    if (![domain hasPrefix:@"LCAppUpdater"]) {
        BOOL cjk = LCTextContainsCJK(description);
        if (LCUpdaterUsesEnglish() == cjk) {
            return LCLocalized(@"The operation could not be completed.");
        }
    }
    return description;
}

NSString *LCLocalizedFormat(NSString *format, ...) {
    NSString *localized = LCLocalized(format ?: @"");
    va_list args;
    va_start(args, format);
    NSString *result = [[NSString alloc] initWithFormat:localized arguments:args];
    va_end(args);
    return result;
}

