# LCAppUpdater

> 个人研究、自用的 Vibe Coding 作品，不是正式发行版，也不承诺兼容性、稳定性或长期维护。

这是我自己通过 Vibe Coding 折腾 LiveContainer 时写的宿主侧源管理与更新插件，主要用于学习和验证 LiveContainer 的插件机制。把 `LCAppUpdater.dylib` 注入 LiveContainer **自身** 后，可以检查已安装应用的更新、浏览软件源、管理 JSON 源和 GitHub 仓库源，并交给 LiveContainer 原生安装流程。

版本：1.4.1　许可：MIT　最低系统：iOS 15+　架构：arm64

## 1.4.1 更新说明（Copilot 代码审查修复）

- **安全**：GitHub Token 只发给 `api.github.com`，直链 / .deb 下载不再携带 Token；替换安装时也会先修 rpath（和导入一致），再校验、重命名、签名。
- **.deb**：损坏的 gzip 不再可能死循环；装包时拒绝 `TweakLoader.dylib`；已停用的插件更新后保持停用（不再在旁边多装一个启用版）；签名失败的包会明确报错，不再报“成功”。
- **更新源**：保存新源会立即丢弃旧源的缓存结果，确认更新时会校验结果是否属于当前源；导入时记录原始下载哈希，保存更新源后不再误报“有更新”。
- **.deb 检查不留垃圾**：没变化的包检查完就删掉解包临时目录；有更新的包在结果被替换/丢弃或安装完成时清理。
- **.framework 导入**：从文件导入 `.framework` 现在真的能装了（校验可执行文件是 arm64 Mach-O，整包复制、修 rpath、签名；签名失败会明确提示）。
- **插件页体验**：根页批量检查的结果在文件夹页面里也能看到；长按文件夹可以重命名或删除（点按仍是进入文件夹）。

## 1.4.0 更新说明（Tweaks 管理与更新）

- **新增「插件」页（第 4 个标签）**：取代 LiveContainer 自带 Tweaks 页的全部功能。顶部是全局 Tweaks，下面按 App 分组（每个文件夹对应一个 App 的插件组）；点文件夹进入该组。行内显示文件名、大小、修改日期、启用状态和已记录的版本（未记录时显示「未知版本」）。`.framework` 也会列出，可以停用/删除，但不支持更新检查。
- **启用/停用/删除/重命名**：开关直接改名（加/去掉 `.disabled` 后缀），和 LiveContainer 的机制一致；删除前会确认；重命名文件夹时会提示使用它的 App 需要重新选择文件夹。`TweakLoader.dylib` 是 LiveContainer 自带的加载器，不参与这些操作。
- **更新源（每个插件单独设置）**：支持三种：GitHub Releases（填 owner/repo，可选资源名，默认自动选 `.dylib` 附件）、直链 `.dylib`、`.deb`。GitHub 按版本号比较；直链和 .deb 下载后按文件哈希比较。当前版本未知时，会直接提示安装最新版。更新前先确认（旧版本/哈希 → 新版本/哈希、大小），安装流程和插件自更新一样：下载 → Mach-O 校验 → 备份 → 原子替换 → 重新签名，签名失败自动回滚旧插件。
- **导入**：右上角 `+` 号可从文件 App 导入 `.dylib` / `.deb` / `.framework`，或粘贴链接导入；导入后会尝试修 rpath 并签名，从链接导入时可顺手把链接保存为该插件的更新源。
- **批量操作**：「检查更新」一次检查当前页所有已设更新源的插件；「为当前文件夹签名」对该文件夹里所有已启用的 `.dylib` 重新签名。
- **生效说明**：全局插件更新后需要重启 LiveContainer（会提供重启按钮）；App 分组里的插件更新后，下次启动对应 App 时生效，不用重启 LiveContainer。
- **.deb 限制**：只支持 `data.tar.gz` 或 `data.tar` 的 .deb，`tar.xz` / `tar.zst` 压缩的会明确报错；单个 .deb 里有多个 .dylib 时会全部装进同一文件夹，并共用同一个更新源。
- **诚实说明**：LiveContainer 自带的 Tweaks 标签页还在（插件无法在不挂钩 SwiftUI 的前提下去掉它），但本插件已覆盖它的全部功能：浏览、启用/停用、删除、导入、签名和更新。

## 1.3.1 更新说明（恢复固定尺寸，清理设置页）

- **行内操作按钮恢复固定尺寸**：安装 / 更新 / 重装按钮回到 68×30（圆角 15），类型角标 54×20、「当前」角标 40×20，添加源按钮回到 132×36；1.3.0 的自适应最小尺寸（44pt 高）已撤销。
- **设置页清理**：删掉「界面与显示 · 入口与悬浮按钮」区（长按入口诊断行、悬浮按钮说明行及底部说明）。悬浮按钮不可隐藏是产品决定，不再需要设置页展示。

## 1.3.0 更新说明（交互改进）

- **悬浮按钮常驻，不可隐藏（产品决定）**：1.3.0 起「应用」页的悬浮按钮没有开关、不能隐藏、也没有长按隐藏。之前关掉按钮的用户装上 1.3.0 后按钮一定会重新出现（旧开关存在 UserDefaults 里，重装 1.2.5 是清不掉的，这就是之前“重装也找不回来”的原因；1.3.0 启动时会删掉这个旧键）。
- **更新页**：新增「全部更新」按钮和搜索；列表行显示包大小、发布日期和更新说明首行；点「更新 / 安装 / 重装」前先弹确认框（版本、大小、日期、说明摘要）。
- **全部更新不断链**：批量确认后逐个交给 LiveContainer 安装；中途被打断时，未装完的会记在待安装队列里，下次打开插件顶部有横幅，点按可继续下一个。
- **状态可见**：更新 / 已安装 / 软件源页顶部都显示上次刷新时间和用缓存的源数量；源异常警告会点名是哪个源，点按直接打开该来源的详情页；每个源可单独「重试」，不用全量刷新。
- **设置**：Token 和自更新仓库改为输完即保存，不再有点「保存」才生效、关掉就丢的问题；Token 可点眼睛显示/隐藏，可「测试 Token」并显示 GitHub API 剩余额度；更新说明不再截断，可点开全文查看。
- **添加源**：先预览（源名 + 应用/版本数）再确认添加；失败时在输入框下方红字提示，不会触发全量刷新。
- **无障碍与适配**：操作按钮按标题自适应宽度（最小 44pt 高），长标题不再截断；更新/安装操作有轻触反馈，添加源、Token 测试通过有成功反馈；操作按钮有了明确的 VoiceOver 名称（“更新 XX 到 x.y.z”），与点行进入详情区分开；已安装页图标改为 `apps.iphone`。
- **备用入口**：长按 LiveContainer 底部标签栏仍可打开本插件；1.3.0 补了窗口级兜底（底部约 100pt 区域长按），即使底部栏不是标准 UITabBar 也能触发；设置页「界面与显示」会显示该入口当前是“已挂接标签栏”还是“窗口级兜底已启用”。

## 项目说明

- 本项目仅用于个人研究、学习和自用测试，不是面向普通用户的产品。
- 本项目是一个 Vibe Coding 作品，主要通过 AI 协作完成代码编写、审查和迭代，功能以个人实际使用为准。
- 仓库公开主要用于备份、记录和方便自己换设备后继续折腾，不代表推荐他人安装或使用。
- 不保证适配所有 LiveContainer 版本、iOS 版本或第三方插件组合，也不提供技术支持。
- 使用前请自行备份数据并评估风险；因使用本项目造成的任何问题由使用者自行承担。

## 功能

- 五个标签页：**更新 / 已安装 / 软件源 / 插件 / 设置**。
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
- **应用页悬浮入口**：仅在 LiveContainer 的「应用」页显示一个紧凑的纯图标按钮，离开该页、进入后台或打开本插件界面时会自动隐藏。按钮常驻、不可隐藏，可拖动并吸附左右边缘，有更新时显示数字角标。
- **不再创建虚拟 App 图标**：升级后会自动清理旧版本写入的 `Documents/Applications/LCAppUpdater.app`；长按 LiveContainer 底部标签栏可作为备用入口（1.3.0 另有窗口级兜底，见下）。
- 安装时会先关闭本插件界面，再通过 `livecontainer://install?url=…`（失败时回退 `InstallAppNotification`）交给 LiveContainer 处理，**不会自行覆盖安装包**。
- **插件自更新**：在「设置 → 插件更新」可检查并安装 LCAppUpdater 自身的新版本。默认从 `RainHuih/LCAppUpdater` 的 GitHub Releases 下载 `LCAppUpdater.dylib`（仓库名可改）。若仓库是私有的，未填写 Token 时检查会得到 404，需要在设置中填写具备 Contents: Read 权限的 GitHub Token（沿用已有的 `LCAppUpdaterGitHubToken`）。下载后会严格校验是否为 arm64 dylib（fat binary 也必须有有效的 arm64 dylib slice），再原子替换 `Documents/Tweaks/LCAppUpdater.dylib`，并用 LiveContainer 的 ZSign 重新签名，然后提示重启。打开本界面时会在后台自动检查；若有新版本，会在「源管理」顶部显示横幅。

## 如何编译 `.dylib`

本仓库无法在 Linux 上交叉编译，需要 macOS + Xcode（iPhoneOS SDK），或使用 GitHub Actions。

### 用 GitHub Actions（推荐）

1. 把本项目推到一个 GitHub 仓库。
2. 打开仓库的 **Actions** 标签，等待 **Build LCAppUpdater dylib** 工作流完成。
3. 在这次运行的 **Artifacts** 中下载 `LCAppUpdater-dylib`，解压得到 `LCAppUpdater.dylib`。
4. 若推送了 `v*` 标签（例如 `v1.3.0`），工作流还会把 `LCAppUpdater.dylib` 挂到对应的 GitHub Release 上，供插件自更新使用。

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
7. 重新打开后，切到 LiveContainer 的**应用**页，应看到悬浮更新图标。点按即可打开四标签更新界面；离开该页后图标会自动隐藏。

请注意：打开「向LiveContainer加载模块」后，**全局 Tweaks 目录里所有合格模块都会加载进 LC 主界面**。不兼容的模块可能导致 LC 无法启动。

## 使用说明

- **打开本插件**：在 LiveContainer 的「应用」页点悬浮图标按钮，也可以长按底部标签栏（长按约 1 秒）。打开后默认进入「更新」标签。悬浮按钮 1.3.0 起不可隐藏，所以它永远是主入口，长按只是备用。
- **添加源**：在「设置 → 源管理」点右上角 `+`，也可以从空白的「更新 / 软件源」页直接添加。粘贴 JSON 地址或 GitHub 链接，插件会提示将添加为哪一类。
- **JSON 源**会同步进 LiveContainer 自带的「源」列表；在本插件里删除，也会从 LC 的列表中移除。
- **GitHub 源**只由本插件管理。建议把仓库绑定到对应已安装应用，更新检测会更准确。
- **设置**：可管理软件源、填写 GitHub Token、修改插件更新仓库、检查自更新，以及查看长按入口的挂接状态。Token 建议使用权限尽量小的 fine-grained token（对私有仓库至少需要 Contents: Read），保存在 LiveContainer 的 `UserDefaults`（键名 `LCAppUpdaterGitHubToken`），不是钥匙串；输入后立即保存，不用再点「保存」。
- **检查插件更新**：打开「设置 → 插件更新」，可见当前版本。点「检查插件更新」。若仓库是私有的且未填写 Token，界面会提示去填写 Token，或将仓库设为公开并发布 Release。发现新版本后可阅读说明并点「立即更新」。插件会把新的 `.dylib` 下载到临时文件、确认是 Mach-O 后再替换，并用 LC 证书签名。完成后需重启 LiveContainer 才会加载新插件。
- 点「更新 / 安装 / 重装」后，会关闭本界面并唤起 LiveContainer 原生安装流程。若该包名已安装，LC 会询问「替换」或「安装为新 App」。选择替换会保留原有数据容器。

## 故障恢复

### 找不到插件入口了（1.2.5 的死锁，1.3.0 已修）

1.2.5 有个死锁：悬浮按钮的开关存在 UserDefaults（`LCAppUpdaterShowFloatingButton`）里，**删 dylib 重装不会清掉它**。如果之前是在设置里关掉了按钮，重装 1.2.5 只会恢复同一个“关”状态；同时 1.2.5 启动时会删掉旧版的虚拟 `LCAppUpdater.app` 入口，唯一剩下的重进方式就是长按标签栏，而长按本身在部分机型/版本上不可靠——三者合起来就是“关了就永远进不去”，重装也没用。

1.3.0 的修法：**悬浮按钮不可隐藏**。装上 1.3.0 后按钮必然出现，哪怕之前是关的（启动时会删掉旧的开关值）。恢复方法就是直接在 Tweaks 页导入 1.3.0 的 `LCAppUpdater.dylib`、签名、重启 LiveContainer 即可，不需要先装回旧版本。

### 启用插件后 LiveContainer 无法启动或主界面异常：

1. 用系统 **文件** App 打开 LiveContainer 的容器。
2. 进入 **Documents → Tweaks**。
3. 删除 `LCAppUpdater.dylib`（或先改名为 `LCAppUpdater.dylib.disabled`）。
4. 重新打开 LiveContainer。

JSON 源缓存位于 `Library/Caches/AltStoreSourceCache/`（与 LiveContainer 共用）。GitHub 源缓存位于 `Library/Caches/LCAppUpdater/github/`。软件源应用图标缓存位于 `Library/Caches/LCAppUpdater/icons/`。

## 技术说明

- 仅在 LiveContainer **宿主 UI** 中运行。进入访客 App 或 LiveProcess 时会立即退出，避免干扰子应用。
- 不修改 LiveContainer 源码，也不使用脆弱的 SwiftUI 私有 Hook。
- 多个页面共用同一套刷新状态：刷新进行中再次触发只会合并等待，不会重复请求所有软件源。
- 应用页悬浮按钮使用独立透明窗口，只在识别到 LiveContainer 的应用列表页时显示；离开该页、打开本插件界面或进入后台时隐藏，不会覆盖其他标签页。1.3.0 起按钮不可隐藏；长按底部标签栏是备用入口，除标准 UITabBar 挂接外还有窗口级兜底（底部约 100pt 区域长按，0.65 秒，可与标签栏手势共存）。
- 不再创建虚拟 App 条目，也不再拦截应用启动或签名流程；旧版本留下的 `LCAppUpdater.app` 会在插件启动时删除。
- 本项目为个人研究、自用的 Vibe Coding 代码，MIT 许可，未复制其他 AGPL 项目的源码。
