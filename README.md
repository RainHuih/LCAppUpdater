# LCAppUpdater

> 个人研究、自用的 Vibe Coding 作品，不是正式发行版，也不承诺兼容性、稳定性或长期维护。

这是我自己通过 Vibe Coding 折腾 LiveContainer 时写的宿主侧源管理与更新插件，主要用于学习和验证 LiveContainer 的插件机制。把 `LCAppUpdater.dylib` 注入 LiveContainer **自身** 后，可以检查已安装应用的更新、浏览软件源、管理 JSON 源和 GitHub 仓库源，并交给 LiveContainer 原生安装流程。

版本：1.2.4　许可：MIT　最低系统：iOS 15+　架构：arm64

## 项目说明

- 本项目仅用于个人研究、学习和自用测试，不是面向普通用户的产品。
- 本项目是一个 Vibe Coding 作品，主要通过 AI 协作完成代码编写、审查和迭代，功能以个人实际使用为准。
- 仓库公开主要用于备份、记录和方便自己换设备后继续折腾，不代表推荐他人安装或使用。
- 不保证适配所有 LiveContainer 版本、iOS 版本或第三方插件组合，也不提供技术支持。
- 使用前请自行备份数据并评估风险；因使用本项目造成的任何问题由使用者自行承担。

## 功能

- 四个标签页：**更新 / 已安装 / 软件源 / 设置**。
- **多语言**：界面跟随系统语言，目前支持简体中文和英语；其他语言回退到英语。
- **更新**：只列出有更新的应用，显示「当前版本 → 最新版本」，一键更新；点进应用可查看全部历史版本，安装任意版本（含降级 / 重装）。
- **已安装**：列出全部已安装应用，分为「可更新 / 已是最新 / 未匹配软件源」三组，支持搜索。点进应用可查看包名、文件夹、备注、共享/隐藏/锁定状态、匹配来源和全部可用版本。多个同包名副本会分别列出。
- **软件源**：按 JSON 源和 GitHub 仓库分组浏览所有源内应用，支持搜索、远程应用图标和“安装 / 更新 / 重装”状态；源加载失败或使用缓存时会标出状态。点按分组标题可折叠/展开，搜索时会自动展开匹配分组。
- **设置**：集中放置源管理、插件更新、GitHub 授权、界面显示和关于信息。
- **源管理**（设置 → 源管理，类似 LCsign 的源管理）：
  - **JSON 源**：读写 LiveContainer 自己的 `LCAltStoreSourceURLs`（`NSUserDefaults.standardUserDefaults`），与 LC「源」标签页共用同一份列表。
  - **GitHub 仓库源**：可直接添加 `https://github.com/owner/repo`、`https://github.com/owner/repo/releases` 或 `owner/repo`，保存在 `LCAppUpdaterGitHubRepos`。插件会请求 `https://api.github.com/repos/{owner}/{repo}/releases?per_page=20`，解析带 `.ipa` / `.tipa` 资源的 Release。
  - 添加时自动识别类型。若一个 Release 含多个 IPA，会分别列出供选择。
  - 可将 GitHub 仓库绑定到已安装应用的 `bundleIdentifier`；未绑定时会按名称做模糊匹配，以参与更新检查。
  - 可选配置 GitHub Personal Access Token，避免未登录时每小时 60 次的 API 限制。
  - 点按来源进入独立详情页，可查看源内应用、绑定/解绑 GitHub 仓库或删除来源；删除前会确认。
- **应用列表入口**：在 LiveContainer 的「应用」列表（以及使用同一应用列表的网格布局插件，如 LCGridLayout）中显示一个名为「软件源更新」的原生 App 图标。点「运行」会打开本插件界面，而**不会**启动访客应用。有可用更新时，图标下方备注会显示「有 N 个更新」。
- 悬浮「更新」按钮默认关闭。如需使用，可在本插件「设置 → 界面与显示」中打开；采用紧凑的纯图标按钮，不显示文字，默认停在右侧偏上以避开 LCGridLayout 的右下角按钮，可拖动并吸附左右边缘，有更新时用角标显示数量。也可长按 LiveContainer 底部标签栏打开本界面。
- 安装时会先关闭本插件界面，再通过 `livecontainer://install?url=…`（失败时回退 `InstallAppNotification`）交给 LiveContainer 处理，**不会自行覆盖安装包**。
- **插件自更新**：在「设置 → 插件更新」可检查并安装 LCAppUpdater 自身的新版本。默认从 `RainHuih/LCAppUpdater` 的 GitHub Releases 下载 `LCAppUpdater.dylib`（仓库名可改）。若仓库是私有的，未填写 Token 时检查会得到 404，需要在设置中填写具备 Contents: Read 权限的 GitHub Token（沿用已有的 `LCAppUpdaterGitHubToken`）。下载后会严格校验是否为 arm64 dylib（fat binary 也必须有有效的 arm64 dylib slice），再原子替换 `Documents/Tweaks/LCAppUpdater.dylib`，并用 LiveContainer 的 ZSign 重新签名，然后提示重启。打开本界面时会在后台自动检查；若有新版本，会在「源管理」顶部显示横幅。

## 如何编译 `.dylib`

本仓库无法在 Linux 上交叉编译，需要 macOS + Xcode（iPhoneOS SDK），或使用 GitHub Actions。

### 用 GitHub Actions（推荐）

1. 把本项目推到一个 GitHub 仓库。
2. 打开仓库的 **Actions** 标签，等待 **Build LCAppUpdater dylib** 工作流完成。
3. 在这次运行的 **Artifacts** 中下载 `LCAppUpdater-dylib`，解压得到 `LCAppUpdater.dylib`。
4. 若推送了 `v*` 标签（例如 `v1.2.4`），工作流还会把 `LCAppUpdater.dylib` 挂到对应的 GitHub Release 上，供插件自更新使用。

也可以在 Actions 页手动运行 **workflow_dispatch**。

### 在 Mac 上本地编译

```bash
git clone <本仓库>
cd LCAppUpdater
./Build/build.sh
# 产物：dist/LCAppUpdater.dylib

sh Tests/run_tests.sh
# 运行 Mach-O 校验逻辑测试
```

需要已安装 Xcode，并能执行 `xcrun --sdk iphoneos --show-sdk-path`。生成的 dylib 是未签名的，导入 LiveContainer 后要用 LC 的证书签名。

## 如何安装到 LiveContainer

1. 打开 LiveContainer，进入 **Tweaks（模块）** 标签。
2. 在**全局** Tweaks 根目录（不要只放到某个 App 的子文件夹）选择 **导入模块**，选中 `LCAppUpdater.dylib`。
3. 点 Tweaks 页的 **签名**，用当前 LiveContainer 证书签名。
4. 打开 **设置**，连点底部版本号 **5 次**，进入 Developer Settings。
5. 打开 **向LiveContainer加载模块**（`Load Tweaks to LiveContainer Itself` / `LCLoadTweaksToSelf`）。
6. **彻底退出** LiveContainer（从多任务中划掉），再重新打开。
7. 重新打开后，在 LiveContainer 的**应用列表**中应看到名为「软件源更新」的图标。点「运行」即可打开四标签更新界面。

请注意：打开「向LiveContainer加载模块」后，**全局 Tweaks 目录里所有合格模块都会加载进 LC 主界面**。不兼容的模块可能导致 LC 无法启动。

## 使用说明

- **打开本插件**：在应用列表中点「软件源更新」的运行按钮。也可以长按底部标签栏。打开后默认进入「更新」标签。请勿对该图标开启 JIT，也无需改动它的数据容器或其他启动选项。
- 如果误删了「软件源更新」图标，彻底退出并重新打开 LiveContainer 后会自动重建。请不要把它当成普通访客应用来签名或导出。
- **添加源**：在「设置 → 源管理」点右上角 `+`，也可以从空白的「更新 / 软件源」页直接添加。粘贴 JSON 地址或 GitHub 链接，插件会提示将添加为哪一类。
- **JSON 源**会同步进 LiveContainer 自带的「源」列表；在本插件里删除，也会从 LC 的列表中移除。
- **GitHub 源**只由本插件管理。建议把仓库绑定到对应已安装应用，更新检测会更准确。
- **设置**：可管理软件源、填写 GitHub Token、修改插件更新仓库、检查自更新，以及可选打开悬浮按钮。Token 建议使用权限尽量小的 fine-grained token（对私有仓库至少需要 Contents: Read），保存在 LiveContainer 的 `UserDefaults`（键名 `LCAppUpdaterGitHubToken`），不是钥匙串。
- **检查插件更新**：打开「设置 → 插件更新」，可见当前版本。点「检查插件更新」。若仓库是私有的且未填写 Token，界面会提示去填写 Token，或将仓库设为公开并发布 Release。发现新版本后可阅读说明并点「立即更新」。插件会把新的 `.dylib` 下载到临时文件、确认是 Mach-O 后再替换，并用 LC 证书签名。完成后需重启 LiveContainer 才会加载新插件。
- 点「更新 / 安装 / 重装」后，会关闭本界面并唤起 LiveContainer 原生安装流程。若该包名已安装，LC 会询问「替换」或「安装为新 App」。选择替换会保留原有数据容器。

## 故障恢复

如果启用插件后 LiveContainer 无法启动或主界面异常：

1. 用系统 **文件** App 打开 LiveContainer 的容器。
2. 进入 **Documents → Tweaks**。
3. 删除 `LCAppUpdater.dylib`（或先改名为 `LCAppUpdater.dylib.disabled`）。
4. 如仍无法启动，再删除 `Documents/Applications/LCAppUpdater.app`（本插件的虚拟入口，删除后下次成功启动会自动重建）。
5. 重新打开 LiveContainer。

JSON 源缓存位于 `Library/Caches/AltStoreSourceCache/`（与 LiveContainer 共用）。GitHub 源缓存位于 `Library/Caches/LCAppUpdater/github/`。软件源应用图标缓存位于 `Library/Caches/LCAppUpdater/icons/`。

## 技术说明

- 仅在 LiveContainer **宿主 UI** 中运行。进入访客 App 或 LiveProcess 时会立即退出，避免干扰子应用。
- 不修改 LiveContainer 源码，也不使用脆弱的 SwiftUI 私有 Hook。
- 多个页面共用同一套刷新状态：刷新进行中再次触发只会合并等待，不会重复请求所有软件源。
- 「软件源更新」是写在 `Documents/Applications/LCAppUpdater.app` 下的虚拟应用条目（`com.lcappupdater.entry`）。LiveContainer 扫描 `*.app` 时不会校验可执行文件，因此它会作为普通应用图标出现。插件在构造函数里（早于 LC 扫描应用列表）用 Foundation / CoreGraphics 创建该条目（不会在 UIApplication 启动前调用 UIKit），并通过 Objective-C 方法拦截 `LCSharedUtils launchToGuestApp…`、`LCUtils launchMultitaskGuestApp…` 以及签名流程；若即将启动的是本入口，会先清除 `selected` 再打开本界面，而不是重启进访客应用。不会 hook `NSUserDefaults`。
- 本插件扫描已安装应用时会忽略这个虚拟条目，避免它出现在更新列表里。
- 本项目为个人研究、自用的 Vibe Coding 代码，MIT 许可，未复制其他 AGPL 项目的源码。
