<div align="center">
  <h1><b>LCAppUpdater</b></h1>
  <p><i>LiveContainer 的软件源管理与更新插件</i></p>
</div>

<div align="center">

[![Release](https://img.shields.io/github/v/release/RainHuih/LCAppUpdater?style=for-the-badge&label=Release&color=2F7BFF)](https://github.com/RainHuih/LCAppUpdater/releases/latest)
[![Platform](https://img.shields.io/badge/Platform-iOS%2015%2B%20%7C%20LiveContainer-4F93FF?style=for-the-badge)](https://github.com/LiveContainer/LiveContainer)
[![License](https://img.shields.io/github/license/RainHuih/LCAppUpdater?style=for-the-badge&label=License&color=22C55E)](./LICENSE)

</div>

<p align="center"><a href="./README.md">English</a> · <b>简体中文</b> · <a href="./CHANGELOG.md">更新日志</a></p>

> 个人项目，仅供备份与参考，不承诺兼容性、稳定性与长期维护。使用风险自负，请先备份数据。

将 `LCAppUpdater.dylib` 注入 [LiveContainer](https://github.com/LiveContainer/LiveContainer)
自身。LiveContainer 3.8.17+ 上它从 `Tweaks/UIAddOns` 加载，拥有独立的官方
**Update** 标签页；旧版 LiveContainer 上则覆盖原生软件源页。两种入口都提供
四个标签页：**已安装 / 软件源 / 插件 / 设置**，安装仍走 LiveContainer
原生流程。最新稳定版 **2.0.1**，iOS 15+，arm64，MIT。

## 功能

- **更新检查** — 筛选、搜索、列表/网格布局；滑动或长按更新、管理、忽略；
  关注应用优先提醒；未匹配应用可关联软件源或 GitHub 仓库（支持按 Bundle ID 批量自动关联）。
- **软件源** — AltStore 风格 JSON 源（与 LiveContainer 原生软件源页共享，
  加密/锁定源自动解码）与 GitHub 仓库源（`.ipa` 发布资产即版本）；
  统一导入入口自动识别插件仓库（`.dylib` / `.deb`）并作为插件导入。
- **下载与安装** — 可续传的多线程下载与完整性校验；安装走原生流程，选「替换」保留数据。
  无需软件源也可「从链接下载 IPA」直链下载或「从文件导入 IPA」本地导入；
  身份按内容哈希计算，改名后重导入不重复。
- **插件管理** — 启用/停用、重命名、删除、导入、单独更新源、更新检查、
  更新前备份与回退、重新签名；同名冲突与失效更新源标红。插件可放在应用
  文件夹、`global/` 或 `UIAddOns/`；跨文件夹移动保留绑定，文件被外部移动后
  会提示转移孤儿绑定。
- **云同步**（设置 → 同步与备份，可选）— 通过私有 GitHub Gist 在多设备间同步
  软件源、关联、关注/忽略等配置，同步密码端到端加密
  （PBKDF2-HMAC-SHA256 + AES-256-CBC/HMAC-SHA256）。翻译设置（含 API Key）
  默认随加密内容同步，可关闭；GitHub Token 本身绝不同步，备份文件也不含 Token 与翻译 Key。
- **翻译** — 默认关，自带 API Key（DeepSeek / OpenAI / Qwen / 自定义
  OpenAI 兼容服务）；更新日志与应用简介自动翻译，可切原文，本地缓存。
- **自更新** — 检查本仓库（固定不可改），校验 dylib（arm64、大小、SHA-256）
  后替换并重新签名；可选 Beta 通道接收预发布版。
- **诊断** — 脱敏日志/诊断包导出；存储清理始终保留受保护文件。
- **语言** — 英文与简体中文，设置 → 界面 → 语言切换。

## 安装

1. 从 [Releases](https://github.com/RainHuih/LCAppUpdater/releases) 下载 `LCAppUpdater.dylib`。
2. **LiveContainer 3.8.17+（推荐）**：放进 `Documents/Tweaks/UIAddOns/`
   （先打开一次 LiveContainer 的插件管理页创建该文件夹，再用文件 App
   移入 dylib）并在那里启用。插件有独立的 **Update** 标签页，无需开发者
   选项。从旧版升级时，位于旧版插件根目录的副本会在新版 LiveContainer
   首次启动时自动复制到 `UIAddOns`。例外：已在 `global/` 或应用子文件夹
   中运行的副本不会自动迁移（迁移会导致插件加载两次），需手动移入
   `UIAddOns` 一次并删除旧副本。
3. **旧版 LiveContainer**：导入到**全局**插件根目录（不要放进应用子
   文件夹），点**签名**，再到 LiveContainer **设置** → 连点底部版本号
   **5 次** → 开发者设置 → 开启**将插件加载到 LiveContainer 自身**。
4. 强退并重开 LiveContainer。

> 旧版开启该选项后，**所有**符合条件的全局插件都会加载进 LiveContainer
> 自身界面。若某个不兼容插件导致无法启动，用文件 App 删除或改名
> （`*.dylib.disabled`）其容器内 `Documents/Tweaks/` 下的文件。

升级：在插件内检查更新，或替换 dylib 后重新签名并重启。卸载：删除 dylib 并重启。

## 使用说明

- **添加软件源**：设置 → 软件源 → 管理 → `+`，每行一个 JSON URL 或 `owner/repo`，可一次多个。
- **GitHub Token**（可选，设置 → GitHub）：避免匿名 API 限流；存钥匙串，
  不进备份、不同步；云同步另需 Gist 权限。
- **软件源格式**：JSON 源为 AltStore 结构（`name`、`apps[]` 含
  `bundleIdentifier` 与 `versions[]` 的 `version` / `date` / `downloadURL` / `size`）；
  无 Bundle ID 的应用可浏览安装，但无法匹配更新。插件更新源接受 GitHub 仓库、
  `.dylib` 直链或 `.deb` 直链。

## 构建

需 macOS + Xcode（iPhoneOS SDK），或用 GitHub Actions 构建后下载
`LCAppUpdater-dylib` 产物。

```bash
git clone https://github.com/RainHuih/LCAppUpdater.git
cd LCAppUpdater
sh Build/build.sh        # 输出 dist/LCAppUpdater.dylib
sh Tests/run_tests.sh    # 单元测试
```

构建产物未签名，导入后用 LiveContainer 证书签名。

## 安全说明

自更新仅安装 SHA-256 与 GitHub 发布资产摘要一致的 dylib（无摘要则不安装）；
无独立发布者签名，信任基于 TLS 与本仓库。每个 Release 附带
`LCAppUpdater.dylib.sha256` 供手动校验（`shasum -a 256 -c`）。
内置与用户软件源均为第三方 HTTP(S) JSON，无内容签名，请按不可信输入对待：
插件校验结构、大小与下载完整性，但被攻陷的源仍可列出错误元数据。
明文 HTTP 受限制：公网插件源使用 HTTP 会被直接拒绝（必须用 HTTPS；
仅可证为本地的地址——局域网、回环、`.local`——可在明确确认后使用
HTTP），公网应用归档的 HTTP 下载会被升级为 HTTPS。
加密源的 XOR 密钥流只是混淆，不是加密。

## 致谢

- [md4c](https://github.com/mity/md4c) — 内置 Markdown 解析器
  （MIT，v0.6.0，`Sources/Vendor/md4c`），用于更新日志渲染。
- [LiveContainer](https://github.com/LiveContainer/LiveContainer) — 本插件的宿主：
  插件加载、安装流程与被覆盖的原生软件源页。
- [Kan9e/LCGridLayout](https://github.com/Kan9e/LCGridLayout) — 软件源覆盖入口
  （覆盖 LiveContainer 原生软件源页而非注入标签页）的思路受其覆盖设计启发；
  仅借鉴思路，未复制代码。
- 认真测试并提交详细 Issue 的用户，尤其
  [@bbnotcode](https://github.com/bbnotcode)（云同步、自身更新源绑定等建议）与
  [@junche94](https://github.com/junche94)（翻译闪退的日志与视频，帮定位了根因）。

## 许可

[MIT](LICENSE)。版本历史见 [CHANGELOG.md](CHANGELOG.md)。
