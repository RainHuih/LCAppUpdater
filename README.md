# LCAppUpdater

LiveContainer 的宿主侧源管理与更新插件。把 `LCAppUpdater.dylib` 注入 LiveContainer **自身** 后，可以检查已安装应用的更新、浏览软件库、管理 JSON 源和 GitHub 仓库源，并一键交给 LiveContainer 原生安装流程（含「替换 / 安装为新 App」对话框，替换时会保留数据）。

版本：1.0.0　许可：MIT　最低系统：iOS 15+　架构：arm64

## 功能

- **更新**：对照已安装应用与软件源，显示「当前版本 → 最新版本」，一键更新；点进应用可查看全部历史版本，安装任意版本（含降级 / 重装）。多个同包名副本会分别列出（文件夹名、备注）。
- **软件库**：搜索并浏览所有 JSON 源和 GitHub 仓库中的应用，安装尚未装过的软件，或选择历史版本 / Release。
- **源管理**（类似 LCsign 的源管理）：
  - **JSON 源**：读写 LiveContainer 自己的 `LCAltStoreSourceURLs`（`NSUserDefaults.standardUserDefaults`），与 LC「源」标签页共用同一份列表。
  - **GitHub 仓库源**：可直接添加 `https://github.com/owner/repo`、`https://github.com/owner/repo/releases` 或 `owner/repo`，保存在 `LCAppUpdaterGitHubRepos`。插件会请求 `https://api.github.com/repos/{owner}/{repo}/releases?per_page=20`，解析带 `.ipa` / `.tipa` 资源的 Release。
  - 添加时自动识别类型。若一个 Release 含多个 IPA，会分别列出供选择。
  - 可将 GitHub 仓库绑定到已安装应用的 `bundleIdentifier`；未绑定时会按名称做模糊匹配，以参与更新检查。
  - 可选配置 GitHub Personal Access Token，避免未登录时每小时 60 次的 API 限制。
- 悬浮「更新」按钮：可拖动并吸附左右边缘，红点显示可更新数量；长按可在本次启动中隐藏。
- 安装时会先关闭本插件界面，再通过 `livecontainer://install?url=…`（失败时回退 `InstallAppNotification`）交给 LiveContainer 处理，**不会自行覆盖安装包**。

## 如何编译 `.dylib`

本仓库无法在 Linux 上交叉编译，需要 macOS + Xcode（iPhoneOS SDK），或使用 GitHub Actions。

### 用 GitHub Actions（推荐）

1. 把本项目推到一个 GitHub 仓库。
2. 打开仓库的 **Actions** 标签，等待 **Build LCAppUpdater dylib** 工作流完成。
3. 在这次运行的 **Artifacts** 中下载 `LCAppUpdater-dylib`，解压得到 `LCAppUpdater.dylib`。
4. 若推送了 `v*` 标签（例如 `v1.0.0`），工作流还会把 dylib 挂到对应的 GitHub Release 上。

也可以在 Actions 页手动运行 **workflow_dispatch**。

### 在 Mac 上本地编译

```bash
git clone <本仓库>
cd LCAppUpdater
./Build/build.sh
# 产物：dist/LCAppUpdater.dylib
```

需要已安装 Xcode，并能执行 `xcrun --sdk iphoneos --show-sdk-path`。生成的 dylib 是未签名的，导入 LiveContainer 后要用 LC 的证书签名。

## 如何安装到 LiveContainer

1. 打开 LiveContainer，进入 **Tweaks（模块）** 标签。
2. 在**全局** Tweaks 根目录（不要只放到某个 App 的子文件夹）选择 **导入模块**，选中 `LCAppUpdater.dylib`。
3. 点 Tweaks 页的 **签名**，用当前 LiveContainer 证书签名。
4. 打开 **设置**，连点底部版本号 **5 次**，进入 Developer Settings。
5. 打开 **向LiveContainer加载模块**（`Load Tweaks to LiveContainer Itself` / `LCLoadTweaksToSelf`）。
6. **彻底退出** LiveContainer（从多任务中划掉），再重新打开。
7. 在 LiveContainer 主界面应看到可拖动的「更新」悬浮按钮。点开即可使用。

请注意：打开「向LiveContainer加载模块」后，**全局 Tweaks 目录里所有合格模块都会加载进 LC 主界面**。不兼容的模块可能导致 LC 无法启动。

## 使用说明

- **添加源**：在「源管理」点右上角 `+`。粘贴 JSON 地址或 GitHub 链接，插件会提示将添加为哪一类。
- **JSON 源**会同步进 LiveContainer 自带的「源」列表；在本插件里删除，也会从 LC 的列表中移除。
- **GitHub 源**只由本插件管理。建议把仓库绑定到对应已安装应用，更新检测会更准确。
- **GitHub Token**（可选）：源管理右上角齿轮。建议使用权限尽量小的 fine-grained token。Token 保存在 LiveContainer 的 `UserDefaults`（键名 `LCAppUpdaterGitHubToken`），不是钥匙串。
- 点「更新 / 安装 / 重装」后，会关闭本界面并唤起 LiveContainer 原生安装流程。若该包名已安装，LC 会询问「替换」或「安装为新 App」。选择替换会保留原有数据容器。

## 故障恢复

如果启用插件后 LiveContainer 无法启动或主界面异常：

1. 用系统 **文件** App 打开 LiveContainer 的容器。
2. 进入 **Documents → Tweaks**。
3. 删除 `LCAppUpdater.dylib`（或先改名为 `LCAppUpdater.dylib.disabled`）。
4. 重新打开 LiveContainer。

JSON 源缓存位于 `Library/Caches/AltStoreSourceCache/`（与 LiveContainer 共用）。GitHub 源缓存位于 `Library/Caches/LCAppUpdater/github/`。

## 技术说明

- 仅在 LiveContainer **宿主 UI** 中运行。进入访客 App 或 LiveProcess 时会立即退出，避免干扰子应用。
- 不修改 LiveContainer 源码，也不使用脆弱的 SwiftUI 私有 Hook。界面为 UIKit 叠加窗口 + 模态页。
- 本项目为原创代码，MIT 许可，未复制其他 AGPL 项目的源码。
