<div align="center">
  <h1><b>LCAppUpdater</b></h1>
  <p><i>LiveContainer 宿主侧软件源管理与更新插件 · 浏览软件源 · 检查更新 · 管理插件与下载</i></p>
</div>

<div align="center">

[![Release](https://img.shields.io/github/v/release/RainHuih/LCAppUpdater?style=for-the-badge&label=Release&color=2F7BFF)](https://github.com/RainHuih/LCAppUpdater/releases/latest)
[![Platform](https://img.shields.io/badge/Platform-iOS%2015%2B%20%7C%20LiveContainer-4F93FF?style=for-the-badge)](https://github.com/LiveContainer/LiveContainer)
[![License](https://img.shields.io/github/license/RainHuih/LCAppUpdater?style=for-the-badge&label=License&color=22C55E)](./LICENSE)

</div>

<p align="center"><a href="./README.md">English</a> · <b>简体中文</b> · <a href="./CHANGELOG.md">更新日志</a></p>

> 个人研究、自用的 Vibe Coding 作品，不是正式发行版，也不承诺兼容性、稳定性或长期维护。

## 项目简介

LCAppUpdater 是给 [LiveContainer](https://github.com/LiveContainer/LiveContainer)
写的宿主侧软件源管理与更新插件。把 `LCAppUpdater.dylib` 注入 LiveContainer
**自身**后，可以检查已安装应用的更新、浏览软件源、管理 JSON 软件源和
GitHub 仓库软件源、管理插件（Tweaks），并把安装交给 LiveContainer 的原生
安装流程。

- 最新正式版：**2.0.1**
- 系统要求：iOS 15+，arm64 · 许可：MIT
- 四个标签页：**已安装 / 软件源 / 插件 / 设置**。没有单独的「更新」页，也没有
  「全部更新」——可更新应用在「已安装」页筛选后逐个更新。首次启动有简短引导
  （添加软件源 → 关联应用 → 更新），老用户不打扰。

## 功能特性

### 已安装与更新

- 列出全部已安装应用，顶部胶囊按全部 / 可更新 / 已是最新 / 未匹配软件源
  筛选，支持搜索、排序（默认顺序 / 名称 A-Z）与列表 / 3 列 / 4 列网格布局。
  上滑时胶囊行动画隐藏，下滑恢复；搜索框常驻。
- 点进应用可看详情与版本历史。列表布局右滑点「更新」，左滑「管理」/「忽略」；
  网格布局长按进「管理」（更新、重装、关联更新源、卸载），也可忽略此应用。
- 忽略按应用而非版本：该应用全部更新不计入角标、不显示在可更新筛选里
  （「全部」里仍显示并带已忽略标记），取消忽略才恢复。
- **关注**应用（详情页 ⋯ 菜单或管理页）：更新时发一条注明应用与版本的
  优先提醒，独立于「更新提醒」开关；通知上关注优先于忽略（角标不变）。
  未匹配的已安装应用可按 Bundle ID 关注，之后有软件源匹配时提醒；
  未安装的软件源应用关注后，新版本发布时提醒（关注时的版本不提醒）。
  在「设置 → 已关注应用」管理列表。无 Bundle ID 的软件源应用无法关注
  （没有可匹配的稳定标识）。
- 未匹配应用可关联到软件源中的应用或 GitHub 仓库，可按 Bundle ID 精确匹配
  批量「自动关联」，也可在管理页「搜索 GitHub」按 Bundle ID / 名称查找仓库
  并关联（关联前先确认候选）。

### 软件源

- 浏览所有 JSON 软件源和 GitHub 仓库软件源中的应用；顶部软件源胶囊切换
  全部 / 单个软件源，布局、排序（默认顺序 / 最近更新 / 名称 A-Z）与上滑隐藏
  胶囊行和已安装页一致。
- 软件源管理列表显示每个软件源的健康状态、应用数量与上次成功刷新时间，
  详情页显示上次成功 / 上次失败的完整时间与错误，并有「启用」开关
  （禁用的软件源不刷新、不浏览、不计角标）。
- 软件源列表可批量复制到剪贴板 / 从剪贴板导入（JSON 数组 / 对象或纯文本行，
  导入前校验、去重并预览数量）。
- 同一软件源的不同写法自动合并为一个；同一应用来自多个软件源时在「全部」
  里只显示一个，详情页可选择从哪个软件源安装 / 更新。
- 空白的软件源页与「添加软件源」里有五个推荐软件源。
- 加密源（appstore XOR / ysign 包装）自动解码；锁定（付费）应用显示「解锁」
  而非「安装」——输入 UDID 与解锁码兑换后自动刷新软件源并开始下载。
  此 UDID 已解锁（如此前已兑换过解锁码）时，解锁码留空点「解锁」即可
  检查，不消耗解锁码；UDID 与解锁码只走 HTTPS（http 配置的软件源改走
  其 https 变体拉取）。

### 下载与安装

- **先下载、后确认**：更新或安装时先把 IPA 下载到本地（显示进度、速度与
  剩余时间，可暂停 / 继续 / 取消；校验大小，GitHub 软件源还校验 SHA-256），
  再弹确认窗（图标、旧 → 新版本、大小 / 日期、更新日志，以及 IPA 包内实际
  的 Bundle ID / 版本 / 最低 iOS，与软件源标注不一致时橙色警告），确认后才
  交给 LiveContainer 安装。
- 取消则下载保留在归档中；重装或回退到已下载的版本不用重复下载。
- **备用源自动切换**（设置 → 软件源，默认开启）：下载失败时，自动改从其他
  已配置软件源重试同一 Bundle ID、同一版本（最多 2 个备用源；禁用源、
  锁定条目与已忽略应用不参与，主动暂停 / 取消不触发），仍走相同的
  安装确认流程。
- **更新前备份与回退**：更新前，若下载管理中有当前已安装版本的 IPA，该份
  会被标记为更新前备份并在安装确认成功前免于清理，确认页会显示备份状态；
  下载管理中低于已安装版本的归档可点「回退」安装，应用管理页在有上一
  版本归档时提供「回退到上一版本」。
- **下载管理**（设置页）管理已归档的 IPA（每个应用保留 0/1/2/3 份，默认
  2 份；总量上限 2 GB），可安装、分享、左滑删除。保留 0 份即不保留：
  归档自动清理（启动 / 回前台 / 打开下载管理时），受保护的进行中条目
  （更新前备份、安装交接、待确认）除外。

### 插件（Tweaks）

- 管理全局与各应用分组的插件：启用 / 停用（含多选批量启用 / 停用）、
  重命名、删除、导入（`.dylib` / `.deb` / `.framework`、直链或 GitHub 仓库）、
  每个插件单独的更新源、检查更新、更新前备份与回退、重新签名。
- 同名冲突与失效的更新源会红色标出；插件页菜单可备份全部插件 / 从备份恢复。
- 长按插件（或其管理页的「当前更新源」行）可复制更新源地址——GitHub 源复制
  `owner/repo`，直链 / .deb 源复制 URL。保存明文 HTTP 的直链 / .deb 源时
  会警告传输中可能被篡改（仍要保存 / 取消），永不阻断，局域网 / 自建源
  照常可用。

### 设置、翻译与更多

- 设置分为更新检查（自动检查间隔 1/3/6/12/24 小时或手动；更新通知默认关，
  仅在开启或关注应用时请求通知权限，同一组更新不重复通知；已关注应用与
  已忽略应用列表）、软件源、下载、界面
  （语言、翻译、入口方式）、
  同步与备份（云同步与配置备份 / 恢复——软件源、插件更新源、
  关联、已忽略应用、已关注应用与设置，GitHub Token 与翻译 Key 永不进备份文件）、
  GitHub 授权、诊断（诊断日志、导出诊断包与存储空间）。
- **云同步**（设置 → 同步与备份；可选，手动开启后才生效）：通过私有 GitHub Gist
  在多台设备间同步核心配置（软件源、仓库、插件更新源、关联、已关注 / 已忽略
  应用、已禁用软件源），内容用同步密码端到端加密（PBKDF2-HMAC-SHA256 +
  AES-256-CBC/HMAC-SHA256；密码至少 12 位且含小写 / 大写 / 数字 / 符号中的
  3 类，或至少 16 位）。已保存的 GitHub Token 需要 Gist 权限来读写该 Gist，
  Token 本身绝不同步。翻译设置（含 API Key）在该选项开启时随加密内容
  同步（默认开启，可关闭）；界面偏好是独立可选开关，默认关闭。关闭翻译
  同步仅停止该设备发送和应用翻译设置，已在云端副本中的翻译设置与 API Key
  仍会保留。如需从云端删除，请删除云端副本（停用云同步 → 删除云端副本），
  然后在所有设备上关闭翻译同步后重新启用云同步；仍包含翻译设置的设备会
  再次上传 Key。在第一台设备启用时设置同步密码（确认密码必须一致），
  其他设备启用时输入同一密码加入已有云端副本；
  请使用独立密码（不要用常见密码，也不要与 GitHub 密码相同）——密码
  无法找回，忘记后只能重置云端副本并用新密码重新加入。修改或重置密码会
  写入新的私有 Gist、验证后删除旧 Gist 及所有重复同步副本，旧加密副本
  不会留在 Gist 修订历史中；如删除失败，应用会警告旧副本可能仍可用旧
  密码打开。加密副本有大小上限（Gist API 会截断超过 1 MB 的文件）；同步
  数据超过上限时同步会停止并指出占用最大的条目类别，不会写入无法读回的
  副本。这与配置备份文件不同：
  备份永不包含 Token 与翻译 Key，同步的翻译 Key 只存在于加密的 Gist 中。
- **导出诊断包**（设置 → 诊断）：经预览确认后分享脱敏的 .txt（版本、数量、
  软件源仅主机名、白名单设置、最近日志），绝不包含 Token、API Key、UDID
  与解锁码。**查看日志**的分享同样导出脱敏副本，绝不分享原始日志文件
  （在设备上查看仍为原文）。**存储空间**（设置 → 诊断）按类别显示占用
  （已下载 IPA、重复 IPA——同一 Bundle、版本与大小一致，且两份都有
  归档时记录的实际 SHA-256 并一致——插件备份、软件源 / 图标 / 翻译 /
  其他缓存），一键清理时
  受保护文件（待安装归档、更新前备份、正在使用的续传数据、正在更新或
  回退的插件的备份）始终保留。
- 更新日志关键词（breaking change / security / fix / 重要 / 警告 / 修复等）
  在详情页版本行、安装确认页与全文更新日志（原文与译文）中高亮标出。
- **覆盖软件源页入口**：插件页面覆盖 LiveContainer 自身软件源页，
  不注入标签，标签选中仍归 LiveContainer（设置 → 界面 → 入口方式：
  覆盖软件源页为默认；或覆盖软件源页+隐藏模块，同时隐藏
  LiveContainer 的模块标签，切回恢复）。没有软件源页（副
  LiveContainer）时，底栏上方停靠按钮（及长按底部标签栏）仍可打开。
- **插件自更新**：检查 `RainHuih/LCAppUpdater`（固定，不可改），下载后校验
  （arm64 Mach-O、大小、SHA-256），原子替换并重新签名，然后提示重启
  LiveContainer。
- **翻译**：默认关闭，由「启用翻译」开关控制（设置 → 界面 → 翻译）；
  关闭时不自动翻译，各处也不出现翻译入口。自备 API Key（DeepSeek /
  OpenAI / 通义千问 / 自定义 OpenAI 兼容服务商，填 Key 后自动拉取模型
  列表选择，Key 按服务商存钥匙串；明文回退需你明确同意）。打开开关后，
  更新日志与应用描述 / 副标题在语言与界面不同时自动翻译，可切回
  原文；译文本地缓存（总计 2 MiB，最旧条目先淘汰——被淘汰的条目下次打开会
  重新翻译并重新计费）。长日志分块翻译，单次上限 64,000 字符；超过上限会
  直接报错拒绝，不会只翻译一部分。
- **多语言**：支持简体中文和英语；设置 → 界面 → 语言可选跟随系统 /
  English / 中文，立即生效，其他系统语言回退到英语。

## 依赖

| 项目 | 说明 |
| --- | --- |
| [LiveContainer](https://github.com/LiveContainer/LiveContainer) | **必需依赖。** LCAppUpdater 以插件（`dylib`）形式注入 LiveContainer 自身，依赖其模块加载机制、安装流程与应用列表；离开 LiveContainer 无法独立运行。 |

## 安装

1. 从 [Releases](https://github.com/RainHuih/LCAppUpdater/releases) 下载
   `LCAppUpdater.dylib`（或自行编译，见下）。
2. 打开 LiveContainer 的 **Tweaks（模块）** 页，把 dylib 导入**全局** Tweaks
   根目录（不要只放到某个应用的子文件夹）。
3. 点 Tweaks 页的**签名**，用当前 LiveContainer 证书签名。
4. 打开 LiveContainer **设置**，连点底部版本号 **5 次**进入 Developer
   Settings，打开**向 LiveContainer 加载模块**
   （`Load Tweaks to LiveContainer Itself` / `LCLoadTweaksToSelf`）。
5. **彻底退出** LiveContainer 再重新打开，点按「软件源」标签，插件界面
   覆盖在原生软件源页上。

> 打开「向 LiveContainer 加载模块」后，**全局 Tweaks 目录里所有合格模块都会
> 加载进 LC 主界面**。不兼容的模块可能导致 LC 无法启动；遇到时用系统「文件」
> App 进入 LiveContainer 容器的 `Documents/Tweaks/`，删除或改名
> （加 `.disabled` 后缀）出问题的 dylib 即可恢复。

## 升级与卸载

- **插件内升级**：「设置 → 更新检查 → 检查更新」，安装后重启 LiveContainer
  生效；在同一处打开「测试版」可接收 prerelease 测试版（见下）。
- **手动升级**：下载新版 `LCAppUpdater.dylib`，替换全局 Tweaks 根目录中的
  旧文件，重新签名，再重启 LiveContainer。
- **卸载**：删除全局 Tweaks 根目录中的 `LCAppUpdater.dylib`，重启
  LiveContainer 即可。

## 使用说明

### 1. 打开插件

点 LiveContainer 的「软件源」标签，插件页面覆盖其上（覆盖软件源页，默认入口）。「设置 → 界面 → 入口方式」可切到覆盖软件源页+隐藏模块，同时隐藏 LiveContainer 的模块标签，切回恢复。没有软件源页时用 dock 备用按钮（或长按底部标签栏）打开。默认进入「已安装」页，有更新时自动切到
可更新筛选。

### 2. 更新应用

「已安装 → 可更新」里，列表布局右滑应用行点「更新」；也可点进应用用版本行
的更新按钮，或左滑 / 长按进「管理」点「更新到 …」。先下载 IPA，再在确认窗
确认，由 LiveContainer 完成安装（选「替换」保留应用数据）。安装后角标
自动刷新。

### 3. 添加软件源

「设置 → 软件源管理」点右上角 `+`（或从空白的「软件源」页添加）。
「添加软件源」弹窗分「输入」/「剪贴板」两段，多行文本框每行一个 JSON 地址
或 GitHub 仓库，可一次添加多个（加密源地址也可以）；检测到的软件源以数量和
列表预览（重复与无效行分别计数），至少有一个新的有效软件源时「添加」才可用。
推荐软件源可在同一弹窗逐个或一键全部添加。

GitHub 仓库只有一个统一导入入口：在这里添加单个 `owner/repo`（或用
「插件 → + → 从 GitHub 仓库导入」），由 Release 资源决定去向——`.ipa`
Release 成为软件源，`.dylib` / `.deb` Release 导入为插件，两者都有时
询问要哪一种，都没有时说明暂时没有可导入的内容，但仍可添加。

### 4. 关联更新源

未匹配软件源的已安装应用可在其管理页关联到软件源中的应用或 GitHub 仓库，
更新检查更准确。「未匹配软件源」筛选里还有「自动关联」：先刷新全部已配置
软件源，再按 Bundle ID 精确匹配批量关联，有歧义的应用跳过，未能加载的
软件源会单独报出。未匹配应用还可在管理页「搜索 GitHub」按 Bundle ID / 名称
查找仓库并关联（关联前先确认候选）。

### 5. 忽略应用

长按应用（或在详情 / 管理页）忽略其全部更新，不论出现什么版本；在管理页或
「设置 → 已忽略应用」里取消。旧版按版本忽略记录自动迁移为按应用忽略。

### 6. GitHub Token（可选）

「设置 → GitHub 授权」。fine-grained token（私有仓库至少需要
Contents: Read）可避免匿名 API 限流。Token 保存在钥匙串（旧版本存在
LiveContainer `UserDefaults` 里的 Token 会在首次读取时自动迁移；钥匙串
不可用时，只有你在设置页明确同意才明文回退到 `UserDefaults`，否则
什么都不保存），不会进入配置备份，也不会被云同步（云同步只是用它——需
Gist 权限——访问你的私有 Gist）。

## 软件源格式

支持两类应用源：

- **JSON 软件源**：AltStore 风格的软件源 JSON，与 LiveContainer 自带的
  「软件源」标签页共用同一份列表（存于 `LCAltStoreSourceURLs`）。最小结构：

  ```json
  {
    "name": "My Source",
    "apps": [
      {
        "name": "Example",
        "bundleIdentifier": "com.example.app",
        "versions": [
          {
            "version": "1.0.0",
            "date": "2026-01-01",
            "downloadURL": "https://example.com/Example-1.0.0.ipa",
            "size": 12345678,
            "localizedDescription": "What changed."
          }
        ]
      }
    ]
  }
  ```

  `subtitle`、`iconURL`、`developerName` 等可选字段有则使用。下载链接只允许
  http/https（本地文件仅限本地 JSON 软件源）。加密变体
  （`{"appstore": "<base64 XOR>"}` 与 ysign 包装源）自动解码；锁定应用
  （`lock` 且 `downloadURL` 为空，顶层带 `unlockURL` / `payURL`）走上述解锁
  流程。没有 `bundleIdentifier` 的应用可浏览、安装，但无法匹配更新。

- **GitHub 仓库软件源**：添加 `owner/repo`、`https://github.com/owner/repo`
  或其 `/releases` 链接即可。带 `.ipa` / `.tipa` 资源的 Release 会成为可安装
  版本；一个 Release 有多个 IPA 时分别列出。仅由本插件管理。同一个入口会
  自动识别插件仓库：Release 只有 `.dylib` / `.deb` 资源的仓库会提示导入为
  插件，而不是作为软件源报错；两者都有的仓库会询问要哪一种。

插件更新源（在「插件」页为每个插件单独设置）支持 GitHub 仓库（可选
`.dylib` / `.deb` 资源名）、`.dylib` 直链和 `.deb` 直链。

## 测试版渠道

「设置 → 更新检查 → **测试版**」开关（默认关）。打开后自更新会接收 GitHub
prerelease 测试版（如 `2.1-beta.N`）；关闭只接收正式版。测试版用于验证
新功能，稳定性可能不如正式版。

## 编译

需要 macOS + Xcode（iPhoneOS SDK），无法在 Linux 上交叉编译。也可以用
GitHub Actions：推送到 GitHub 仓库后，在 **Build LCAppUpdater dylib** 工作流
的 Artifacts 中下载 `LCAppUpdater-dylib`（推送 `v*` 标签还会把 dylib 挂到
对应 Release 上）。

```bash
git clone https://github.com/RainHuih/LCAppUpdater.git
cd LCAppUpdater
sh Build/build.sh        # 产物：dist/LCAppUpdater.dylib
sh Tests/run_tests.sh    # 运行单元测试
```

`make build` 与 `make test` 是上面两条命令的等价快捷方式。

生成的 dylib 未签名，导入 LiveContainer 后需用 LC 证书签名（见「安装」）。

## 更新日志

版本历史与各版更新说明见 [CHANGELOG.md](CHANGELOG.md)。

## 许可

[MIT](LICENSE)。本项目为个人作品，公开主要用于备份与记录；使用前请自行
备份数据并评估风险。


> 说明：加密源内置的 XOR keystream 只是混淆，不是加密。默认软件源是上游
> JSON，没有内容签名。自更新信任边界：插件只安装 SHA-256 与 GitHub 报告的
> Release 资产摘要一致的 dylib（缺摘要则不安装）；没有独立的发布者签名，
> 信任建立在 TLS 以及 RainHuih/LCAppUpdater GitHub 账号与仓库的完整性上。
> 手动安装可用同样方式校验：每个 Release 都附带
> `LCAppUpdater.dylib.sha256`，注入前运行
> `shasum -a 256 -c LCAppUpdater.dylib.sha256`。内置默认源是经 HTTPS 从其
> 配置主机拉取的第三方 JSON，内容未签名、未做哈希固定（固定会破坏软件源
> 的正常更新），应视为不可信输入——插件校验结构、大小与下载完整性，但
> 被攻陷的软件源仍可列出错误元数据。prerelease（beta）构建与正式版分开
> 打标签。
