# Changelog

All notable changes to LCAppUpdater are documented here, newest first.
Each release has an English summary (EN) followed by the detailed notes in
Chinese, kept in the language they were originally written in.

[English README](README.md) · [简体中文 README](README.zh-CN.md)

## Unreleased

- EN: Dev builds after 2.1-beta.11: global tweak folder
  support (host + guest injection scope, cross-scope
  duplicate detection), orphan binding transfer prompts
  when a tweak file moves, install-to-folder picker for
  imports, Search/Import entry merge, and dialog cards
  that size to their content. A second full-code review
  round (147 findings: 10 blocking / 48 major / 89 minor,
  fixed in 6 batches) hardened cloud sync (unreadable
  entries no longer tombstone, clock-clamp freeze,
  purge anti-rollback), tweak state (cross-scope deb
  duplicates, journal identity checks), downloads and
  archives (identity keys, staged-park journal, bounded
  source parsing), self-update (fat-dylib provenance,
  post-sign binding), UI (card fitting, toast, spacing,
  VoiceOver), tests (comment-proof source anchors,
  orchestration sequence tests, parallel runner with
  per-test timeouts and ASan/UBSan on the big suites),
  localization (14 missing keys translated, 50 dead keys
  removed), and docs. Also new: a unified "Download IPA
  from URL" direct-link entry and "Import IPA from File"
  local import (Browse/Installed; .ipa/.tipa detection in
  tweak import), with content-hash identity so re-imports
  dedupe across renames.
- 中文：2.1-beta.11 之后的 Dev 改动：global 插件文件夹适配
  （宿主+客体注入范围、跨范围重复检测）、插件文件移动后的
  孤儿绑定转移提示、导入时安装选文件夹、Search/Import
  入口合并、弹窗卡片贴内容高度。第二轮全代码 review
  （147 条：blocking 10 / major 48 / minor 89，分 6 批修完）
  加固云同步（读不懂条目不再发 tombstone、时钟钳制冻结、
  purge 防重放）、插件状态（跨范围 deb 重复、journal 身份
  校验）、下载与归档（身份键、staged park journal、软件源
  解析有界化）、自更新（fat dylib 来源校验、签名后绑定）、
  界面（卡片贴合、toast、间距、VoiceOver）、测试（防注释
  假绿的源码锚点、编排序列测试、并行 runner 带单测超时与
  大测试 ASan/UBSan）、本地化（补译 14 个缺失 key、删除
  50 个死 key）与文档。新增：统一的「从链接下载 IPA」直链
  入口与「从文件导入 IPA」本地导入（Browse/Installed，
  插件导入识别 .ipa/.tipa），身份按内容哈希计算，改名
  重导入不重复。

## 2.1-beta.11

- EN: LiveContainer 3.8.17 Nightly support (#39): the plugin
  now loads from Tweaks/UIAddOns, registers an official
  Update tab with a native badge, a settings page in the
  add-on manager, and tab selection for notifications and
  install handoff; existing installs migrate to UIAddOns
  automatically, and older LiveContainer versions keep the
  overlay entry. Tweaks can move between folders (Manage or
  long-press, conflicts refused, bindings follow), the
  UIAddOns folder is visible in the Tweaks list, and
  enable/disable asks to restart LiveContainer. Self-update
  fixed end to end: GitHub asset redirects under proxy
  fake-IP DNS, rpath patch alignment, and signer-renamed
  file validation. A full-code review round (92 findings in
  8 batches) hardened downloads, archives, cloud sync,
  credentials, tweak state, notifications, and UI; toast no
  longer jumps when a menu opens, Layout is a one-tap toggle
  with Sort merged into the filter menu, Tweak Manage icons
  match App Manage, and recommended tweaks already installed
  without a source binding show Installed again.
- 中文：适配 LiveContainer 3.8.17 Nightly（#39）：插件改从
  Tweaks/UIAddOns 加载，注册官方 Update tab 与原生角标、
  插件管理页设置入口，通知与安装交接走 tab 跳转；已有
  安装自动迁移到 UIAddOns，旧版 LiveContainer 保持
  overlay 入口。Tweak 可在文件夹间移动（Manage 或长按，
  同名冲突拒绝，绑定随迁），Tweaks 列表显示 UIAddOns
  文件夹，开关插件后弹窗重启 LiveContainer。自更新全链
  修复：代理 fake-IP 下 GitHub 资产重定向、rpath patch
  对齐、签名器 rename 后的文件校验。全代码 review 一轮
  （92 条分 8 批）加固下载、归档、云同步、凭据、Tweak
  状态、通知与界面；toast 开菜单不再跳顶，Layout 改一键
  切换、Sort 并入筛选菜单，Tweak Manage 图标对齐 App
  Manage，无源绑定已装的推荐 Tweak 恢复显示 Installed。

## 2.1-beta.10

- EN: Performance: large sources (~8,000 apps) sort and
  filter off the main thread, match/claims indexes build
  outside the global lock, snapshot signatures precomputed,
  lazy cell view-models, and detail-page header appears with
  the page (no late header, no 10pt jump). UI: toast
  feedback (opaque, above the tab bar; failures that need
  action stay modal), Manage source rows get icon tiles and
  Batch Import/Export moves up, Storage selection totals
  stay consistent and tapping responds instantly, Tweaks
  first row no longer hides under the search bar, search
  bars align across Installed/Browse/Tweaks, detail header
  circular action icons, five-column grid.
- 中文：性能：大源（约 8000 个 app）排序与过滤移出
  主线程，match/claims 索引锁外构建，snapshot 签名
  预计算，cell 懒 view-model；详情页 header 随页面
  一起到位（不再晚到、不再跳 10pt）。界面：toast
  反馈（不透明、位于 tab bar 上方；需要处理的失败
  仍用弹窗），Manage 源行加图标砖、Batch
  Import/Export 上移，Storage 勾选合计一致且点击
  即时响应，Tweaks 第一行不再被搜索框遮住，
  Installed/Browse/Tweaks 搜索框对齐，详情 header
  圆形动作图标，五列网格。

## 2.1-beta.9

- EN: Private dev channel for the maintainer (owner-only row,
  token required); Settings icon tiles match iOS Settings.
- 中文：维护者私有 Dev 通道（仅本人可见，需 token）；
  Settings 图标砖对齐系统设置。

## 2.1-beta.8

- EN: Settings icon tiles now match iOS Settings (29pt):
  own subview instead of stock cell imageView, which iOS 26
  sized far beyond the tile.
- 中文：Settings 图标砖对齐系统设置（29pt）：改用自有
  子视图，不再用 iOS 26 会放大尺寸的 stock imageView。

## 2.1-beta.7

- EN: Emergency fix: Settings icon tiles blew up far beyond
  their 29pt size under iOS 26 stock cell layout; the tile
  imageView is now pinned to 29x29, and Cloud Sync rows use
  the same tiles.
- 中文：紧急修复：Settings 图标砖在 iOS 26 stock cell
  布局下远超 29pt；imageView 现钉死 29x29，Cloud Sync
  行统一用图标砖。

## 2.1-beta.6

- EN: Translation crash root cause fixed (#38): chunk
  completions arriving on different session queues could race
  the sequential stepper and deallocate it mid-flight; the
  stepper is now lock-guarded with exactly-once finish.
  Cloud Sync: disabling a layer mid-round takes effect
  immediately, absent layers keep a baseline, enable/confirm
  warn about conflict losses, and pending-cleanup markers
  form a set (appended, removed only when deletion is proven,
  stranded warnings stay pinned). UI: app detail header
  (light Reinstall pill, circular Manage), Settings regrouped
  into seven sections with Sync & Backup and Diagnostics,
  download sheet background button demoted, iOS 26 scroll
  edge-effect blur hidden on small embedded scroll views.
  Security: redirect SSRF guard, private-host downloads only
  from the same source host and port, GitHub asset host
  allowlist, encoded-credential diagnostics redaction.
  README rewritten concisely with acknowledgements.
- 中文：翻译闪退根因修复（#38）：分片完成回调在不同
  session 队列并发到达时可与顺序 stepper 竞态、使其在
  执行中被释放；stepper 现加锁且 finish 恰好一次。
  云同步：轮次中关闭层立即生效，缺失层保留基线，
  enable/confirm 提示冲突丢失，pending-cleanup 标记
  改为集合（追加不覆盖、只移除已证明删除的、stranded
  警告钉住）。界面：应用详情 header（浅色 Reinstall
  pill、圆形 Manage）、Settings 重组为七段（同步与备份、
  诊断）、下载 sheet 后台按钮降级、iOS 26 小滚动区
  edge-effect 模糊隐藏。安全：重定向 SSRF 守卫、私网
  下载仅同源同端口、GitHub asset host 白名单、编码
  凭据诊断脱敏。README 精简重写并加致谢。

## 2.1-beta.5

- EN: Review round: Cloud Sync converge/reset re-reads now
  fail closed on entries this build cannot read instead of
  pushing their deletion; password rotation records a
  pending-cleanup marker so an interrupted old-copy deletion
  is retried on the next verified sync and its warning cannot
  be washed away; an incomplete translation layer keeps a
  local baseline, so a stale value no longer rolls back
  another device's update or resurrects a deleted layer.
  Translation: the Gemini thinking budget now applies to
  gateway-prefixed ids (`google/gemini-…`,
  `publishers/google/models/gemini-…`), the breaker
  recognises more permanent-error wording (model does not
  exist, PERMISSION_DENIED, balance too low), and a
  downgraded parameter shape is remembered only after it
  carries a successful request. Downloads: a weak ETag is
  no longer a range validator (weak-only goes
  single-connection), and a declared-size correction during
  a multi-thread download discards the partial and restarts
  instead of splicing the old chunk plan.
- 中文：review 轮：云同步 converge/reset 重取时对本版本
  读不懂的条目 fail-closed，不再把删除推上云；改密轮换
  落盘 pending-cleanup 标记，旧副本删除被打断后在下一次
  已验证同步时重试，警告不会被洗掉；翻译层不完整时保留
  本地基线，陈旧值不再回滚其他设备的更新、也不复活已删
  层。翻译：Gemini 推理预算覆盖网关前缀 id
  （`google/gemini-…`、`publishers/google/models/gemini-…`），
  熔断识别更多永久错误文案（模型不存在、PERMISSION_DENIED、
  余额不足），降级参数 shape 只在成功请求后才记忆。下载：
  弱 ETag 不再作分片校验器（只有弱 ETag 时走单连接），
  多线程下载中声明大小被更正时丢弃 partial 重启，不再
  拼接旧分片计划。

- EN: Translation auto-retry is capped at 2 breaker
  retries per config fingerprint + text (reset on success
  or a config fix; queue-full/config-changed do not
  count), and a manual tap that hits the breaker now arms
  the same cooldown wakeup as auto-translate instead of
  waiting for a natural reload. A config epoch/fingerprint
  change clears attempted/retry state and displayed
  translations on the Versions rows, the Versions
  description, and the Manage description, then re-autos
  under the new config. The unsupported-parameter
  downgrade budget rises from 2 to 3 (temperature,
  reasoning_effort, and the token-parameter swap).
- 中文：翻译自动重试按配置指纹 + 文本封顶 2 次熔断重试
  （成功或修好配置后重置；队列满/配置变更不计数），手动
  点击撞上熔断时也会像自动翻译一样武装冷却唤醒，不再等
  自然重载。配置 epoch/指纹变化会清掉 Versions 行、
  Versions 描述与 Manage 描述的已尝试/重试状态和已显示
  译文，并按新配置重新自动翻译。不支持参数的降级预算从
  2 提到 3（temperature、reasoning_effort 与 token 参数
  互换）。

- EN: #38 follow-up: Google model ids (`models/gemini-…`)
  normalize to the bare name on storage, read, cache key and
  config fingerprint, so the Gemini reasoning budget applies
  and one model is one config; Google top-level error arrays
  parse with their code/status, unknown-field rejections
  (`Unknown name … Cannot find field`) downgrade by stripping
  the field before any breaker trip on HTTP 400/422, and bare
  `INVALID_ARGUMENT`/`NOT_FOUND` no longer trip the breaker
  (model-not-found still does). Manage/Versions reloads are
  fully coalesced: flush order is reloadData → header →
  reloadData, the gate requires visible-top with no ancestor
  transition, search/rollback/download completions stage
  instead of reloading or mutating the model directly,
  viewWillAppear during a transition defers to the flush,
  and auto-translate starts only after viewDidAppear.
  Markdown rendering is whole-build exception-guarded with a
  plain-text fallback, strips attachment/link/presentation
  attributes, and caps parsing; the needs-translation check
  samples 4096 characters and descriptions are bounded.
  Downloads fetch the policy-resolved URL
  from the first request (http upgraded to https), range
  chunks require a probe validator (ETag/Last-Modified)
  repeated by every chunk or fall back to single-connection
  instead of splicing two versions, attaching to an existing
  download adopts the request's fresher declared size/SHA,
  and self-update replaces the loaded dylib even when it was
  renamed on import instead of a stale exact-name copy.
- 中文：#38 跟进：Google 模型 id（`models/gemini-…`）在存储、
  读取、缓存键与配置指纹处统一归一化为裸名，Gemini 推理预算
  真正生效、同一模型同一配置；Google 顶层错误数组可解析并
  保留 code/status，未知字段拒绝（Unknown name … Cannot find
  field）在 HTTP 400/422 时先降级去掉字段再考虑熔断，裸
  INVALID_ARGUMENT/NOT_FOUND 不再触发熔断（模型不存在仍触发）。
  Manage/Versions 重载全面合并：flush 顺序 reloadData → header
  → reloadData，门控要求可见顶层且无祖先转场，搜索/回滚/下载
  完成只暂存、不直接重载或改模型，转场中的 viewWillAppear
  延到 flush，自动翻译只在 viewDidAppear 后启动。Markdown
  渲染整段异常守卫回退纯文本，去掉附件/链接/presentation
  属性并封顶解析；需翻译判断只采样 4096 字符，描述有界。
  下载从首个请求起使用策略解析后的
  URL（http 升级 https）；分片下载要求探针拿到校验器
  （ETag/Last-Modified）且每个分片重复该校验器，否则回退
  单连接，不再拼接两个版本；附加到已有下载时采用新请求
  更新的声明大小/SHA；自更新替换实际加载的 dylib（即使
  导入时改名），不再误替换同名的陈旧副本。

- EN: Review round: breaker-class auto-retry waits out the
  full cooldown (account 300s / rate-limit 60s) instead of
  re-firing into the open breaker every 30s;
  `invalid` + named-field rejections downgrade like
  unknown-field ones, and a 200 error body downgrades
  before the breaker exactly like HTTP 400/422. Source
  Detail / Sources visible-row reloads are gated on every
  section's row count (a hasTweakReleaseAssets flip no
  longer invalid-updates), and the display signature
  carries that flag. Icon URLs are public http/https only
  (file/LAN/loopback/metadata/intranet rejected, redirects
  re-checked), icons decode as 256px thumbnails with a
  source-pixel cap, and the disk icon cache is capped.
  Delete-source confirmation names the source.
- 中文：review 轮：熔断类自动重试等满整个冷却（账号 300s /
  限流 60s），不再每 30s 撞开着的熔断；invalid + 点名字段的
  拒绝与未知字段一样降级，200 错误体与 HTTP 400/422 一样先
  降级再熔断。Source Detail / Sources 可见行重载按每个
  section 行数门控（hasTweakReleaseAssets 翻转不再 invalid
  update），显示签名带该标记。图标 URL 只允许公网 http/https
  （file/局域网/回环/元数据/内网名拒绝，重定向逐跳复检），
  图标以 256px 缩略图解码并封顶源像素，磁盘图标缓存有上限。
  删除软件源确认框写明源名。

- EN: Cloud Sync hardening: changing or resetting the sync
  password writes a new private Gist, verifies it by reading it
  back, persists the new Gist id, then deletes the old Gist and
  every duplicate copy — the old Gist is never patched, so the
  old encrypted copy does not survive in revision history; a
  deletion failure warns that the old copy may still open with
  the old password. Collect stamps cap at now + max clock skew
  at every collect place, an incomplete layer collect forces a
  full fetch instead of the ETag 304 fast path, and toggling a
  layer off captures its baseline snapshot synchronously, so
  re-enabling cannot overwrite another device's edits. The
  enable form requires a matching confirm password. Turning
  translation sync off warns that settings and API keys already
  in the cloud copy stay there, with the delete-and-re-enable
  removal path. Dropped entries split by side: unreadable cloud
  entries stop sync so they are not deleted, a local-only
  unreadable entry is quarantined on this device with a
  kind/id warning, and an over-limit envelope stops with the
  largest entry kinds named.
- 中文：云同步加固：修改或重置同步密码会写入新的私有 Gist，
  读回验证后保存新 Gist id，再删除旧 Gist 及所有重复副本——
  不再 patch 旧 Gist，旧加密副本不会留在修订历史中；删除
  失败会警告旧副本可能仍可用旧密码打开。collect 时间戳在
  所有 collect 处封顶 now + 最大时钟偏移；同步层读取不完整
  时强制全量拉取、不走 ETag 304 快速路径；关闭同步层时同步
  捕获基线快照，重新开启不会覆盖其他设备的修改。启用表单
  要求确认密码一致。关闭翻译同步会警告已在云端副本中的
  设置与 API Key 仍会保留，并给出删除后重新启用的移除
  路径。被丢弃条目按来源区分：云端不可读条目会停止同步以免
  被删除，本机独有的不可读条目只在本机隔离并以 kind/id
  警告，超限的同步数据会停止并指出占用最大的条目类别。

## 2.1-beta.4

- EN: Translation failure storms are bounded: phrase-classified
  account errors (HTTP 401/402, or auth / payment / quota
  wording including in a 200 body; a plain HTTP 403 alone does
  not trip it — it needs account wording, and HTTP 429 is a
  rate limit unless the body says the quota/balance is gone) open
  a circuit breaker — repeat requests for the same
  provider/base/model/key fail fast with no network request for
  5 minutes or until the config changes; HTTP 429 breaks for
  60 seconds. The breaker outcome lands before the request slot
  is released, so queued work never starts against the
  pre-outcome state. Manual failure alerts coalesce by
  normalized error class + fingerprint (alternating errors and
  varying request ids do not re-alert; a chunk success does not
  clear the state; entries expire with their window and a config
  change clears them), present only while the page is still the
  visible top page — re-checked on every presentation retry —
  and a dropped presentation rolls back only its own coalescing
  entry (token-checked), never a newer one. Provider error
  detail is truncated to 512 characters before
  classification/storage/display; the model list keeps at most
  1,000 ids of at most 256 characters (on top of the 512 KiB
  streamed body cap); a rate-limit trip can only extend an open
  account breaker, never downgrade it. Queue-full / breaker
  rejections no longer consume the auto-translate attempt, and
  small chunks merge back up instead of rejecting within-limit
  text. Provider code/status/type fields ride along in the
  error detail (preserved through the 512-character bound), so
  a generic message with a machine-readable code still
  classifies; a chunk success clears the breaker only when
  the trip predates that chunk's start, never on stale
  in-flight evidence. Gemini models send reasoning_effort
  "low" with a doubled output budget instead of truncating on
  thinking tokens, with the same remembered downgrade when a
  gateway rejects the parameter.
- 翻译失败风暴封顶：账号类错误（HTTP 401/402，或鉴权 / 付费 / 额度
  措辞，含 200 响应体；普通 HTTP 403 本身不触发、需带账号措辞，
  HTTP 429 按限流处理、除非响应体表明额度 / 余额已耗尽）触发熔断——相同
  服务商 / 地址 / 模型 / Key 的后续请求 5 分钟内（或配置变更前）直接
  失败、不再发网络请求；HTTP 429 熔断 60 秒。熔断结果先于请求槽位
  释放落地，排队请求不再按熔断前状态启动。手动失败弹窗按归一化错误
  类别 + 指纹合并（交替错误与变化的 request id 不再重复弹窗；单个
  分段成功不清状态；条目随窗口过期、配置变更时清除），只在页面仍是
  可见顶层页面时呈现（每次呈现重试都重新检查），呈现被丢弃时只回滚
  自己那条合并记录（token 校验），不误删更新的记录。服务商错误详情
  在分类 / 存储 / 展示前截断到 512 字符；模型列表最多保留 1,000 个
  id、单个上限 256 字符（另有 512 KiB 流式响应上限）；限流触发只能延长
  已打开的账号熔断、不能降级。队列满 / 熔断拒绝不再消耗自动翻译
  机会，小分段会合并、不再拒绝限额内的文本。服务商的
  code/status/type 字段随错误详情一起保留（512 字符截断时优先
  保留），通用文案带机器可读 code 时也能正确分类；分段成功只在
  熔断触发早于该分段启动时才清除熔断，不再被在途的过期成功
  证据清掉。Gemini 模型发送 reasoning_effort "low" 并加倍输出
  预算，不再因思考 token 截断；网关拒绝该参数时同样走按配置
  记忆的降级。

- EN: Translation endpoint/config hardening: redirects from the
  configured endpoint are refused (3xx is a configuration error,
  never followed, no breaker trip, nothing cached) for both
  translation and the model list, so the key and source text
  never replay to another host/path. Disabling translation,
  deleting/rotating the key, or switching provider/base/model
  aborts queued and sequential chunks, cancels in-flight
  requests, and discards their results; clearing the cache
  blocks in-flight writeback. The cache key includes the
  normalized endpoint origin, so the same model name on two
  custom endpoints no longer shares cached translations, and
  identical in-flight requests only coalesce under the same
  endpoint/key config. A stored key bound to a different API
  address (or in plaintext) is visible in Settings with an
  explicit clear, key writes clean legacy storage in both
  stores, and an invalid API base URL alerts and aborts the
  key/model flow instead of silently keeping the old endpoint.
  OpenAI reasoning models (o-series, gpt-5) omit temperature and
  use max_completion_tokens; other providers/models are
  unchanged, with a bounded unsupported-parameter downgrade
  retry for custom gateways.
- 翻译接口 / 配置加固：配置接口返回的重定向一律拒绝（3xx 视为配置
  错误，不跟随、不触发熔断、不写缓存），翻译与模型列表均如此，Key
  与原文不会被重放到其他主机 / 路径。关闭翻译、删除 / 轮换 Key 或
  切换服务商 / 地址 / 模型会中止排队与后续分段、取消进行中的请求并
  丢弃其结果；清除缓存会阻止进行中的结果回写。缓存键包含归一化的
  接口地址，两个自定义接口上同名模型不再共享缓存译文；相同并发请求
  只在相同地址 / Key 配置下合并。已保存但对应其他 API 地址（或明文
  存储）的 Key 在设置中可见并可明确清除，写 Key 时清理两个存储中的
  旧版残留；API 地址无效时弹窗并中止 Key / 模型流程，不再静默保留
  旧地址。OpenAI 推理模型（o 系列、gpt-5）不再发送 temperature，改用
  max_completion_tokens；其他服务商 / 模型不变，自定义网关另有有界的
  unsupported-parameter 降级重试。

- EN: Source-refresh publication, zombies, and fetch bounds:
  publishing a snapshot is the only broadcast, and Browse/badge
  only apply the currently published snapshot, so an unpublished
  disk-cache paint or a superseded completion can no longer
  regress pages; a publish superseded before its broadcast runs
  is skipped. Waiters released early during a stale rebuild
  receive the published base, never the discarded pre-change
  build, and satisfied waiters are released immediately instead
  of being held through every rebuild. A fetch finishing after
  its build deadline records no health, rate-limit, or
  tweak-marker state; its success may refresh the disk cache
  only when that cache still exists, predates the build, and
  was not written by a newer fetch, so deleted sources are never
  resurrected and newer state is never overwritten. Fetches
  enqueue oldest-refreshed first (JSON and GitHub interleaved),
  full builds dispatch at most six fetches at a time (queued
  jobs no longer park threads), and the 75-second window starts
  at first dispatch instead of before cache parsing.
  Single-source retry and unlock loads are slot- and
  deadline-bound like full builds. Browse retries (throttled)
  when any enabled source is in error, never refreshed, or past
  the cache TTL, its empty state no longer sticks on Loading
  after an unchanged-snapshot load, and cache-only snapshots
  report the newest cache time, never a fabricated now.
- 源刷新发布、僵尸请求与抓取边界：发布快照成为唯一广播，Browse 与
  角标只应用当前已发布快照，未发布的磁盘缓存或已被取代的完成回调
  不再让页面回退；广播执行前已被取代的发布直接跳过。过期重建时提前
  释放的等待者拿到已发布基线，不再拿到被丢弃的变更前构建；已被满足
  的等待方立即释放，不再被扣留贯穿每次重建。构建截止后才完成的抓取
  不再记录健康状态、限流或 tweak 标记；其成功结果仅在磁盘缓存仍
  存在、早于本次构建且未被更新抓取写过时才可刷新缓存，已删除源的
  缓存不会被复活，更新状态不会被覆盖。抓取按上次刷新时间从旧到新
  入队（JSON 与 GitHub 交错），全量构建最多同时抓取六个源（排队任务
  不再占用线程），75 秒窗口从首次派发开始计、不再包含此前的缓存
  解析。单源重试与解锁抓取和全量构建一样受槽位与截止时间约束。
  Browse 在任一启用源报错、从未刷新或超过缓存 TTL 时会（限流地）
  重试；加载以未变化的快照完成时空状态不再卡在 Loading；仅缓存
  快照报告最新缓存时间，不再伪造当前时间。

- EN: Overview translation crash (#38) round 5: translation-
  driven reloads on the version-history page are coalesced
  (dirty flag, one reloadData per runloop) and deferred
  until the page has appeared and the push transition has
  finished; a row reload whose live data-source counts no
  longer match the table's cached counts merges into that
  full reload instead of issuing reloadRows against stale
  counts, and layout passes only mark the header dirty
  instead of assigning tableHeaderView/contentOffset
  mid-layout. Auto-translate success no longer auto-expands
  every row (manual Translate/Expand still expands). The
  Gemini custom-endpoint auth wording ("API key not valid"
  / API_KEY_INVALID, HTTP 400) now trips the account
  breaker instead of retrying a dead key per row. No new
  translation or model-list request starts while a config
  batch (settings/cloud-sync apply) is in progress; starts
  defer to the batch end and re-validate. Lone surrogates
  in release notes are sanitized before chunking, the cache
  key hashes UTF-16LE code units (distinct texts no longer
  collide; existing entries miss once), and a request body
  that fails to serialize fails invalid instead of sending
  an empty POST. The API-key Keychain read is memoized per
  config epoch/identity, so cell configuration no longer
  hits the Keychain per row. Request completion is atomic
  exactly-once under concurrent finish/cancel.
- 概览翻译崩溃（#38）第五轮：版本历史页的翻译驱动重载改为合并
  （脏标记、每 runloop 最多一次 reloadData）并延迟到页面已出现、
  push 转场结束后执行；行重载时若数据源实时计数与表格缓存计数
  不一致，合并进全量重载，不再对过期计数发 reloadRows；布局
  过程只标记表头脏，不再在布局中赋值 tableHeaderView /
  contentOffset。自动翻译成功不再自动展开每一行（手动
  Translate / Expand 仍展开）。Gemini 自定义接口的鉴权措辞
  （"API key not valid" / API_KEY_INVALID，HTTP 400）现在会
  触发账号熔断，不再逐行重试失效 Key。配置批次（设置 / 云同步
  应用）进行中不再启动新的翻译或模型列表请求，启动延迟到批次
  结束并重新校验。更新日志中的孤立代理字符在分段前净化，缓存键
  改为哈希 UTF-16LE 码元（不同文本不再碰撞；已有缓存条目失效
  一次），请求体序列化失败时直接报无效、不再发送空 POST。API
  Key 的 Keychain 读取按配置 epoch / 身份记忆化，cell 配置不再
  逐行访问 Keychain。请求完成回调在并发 finish / cancel 下
  原子地只执行一次。

- EN: Source-refresh correctness, round 5: deleting a source
  now tombstones it, so a fetch that started before the
  deletion — even one landing inside its deadline, or after
  the source was re-added — can no longer rewrite the cleared
  cache, health, or tweak marker; cache/health/marker writes
  re-check still-configured under the persist lock. Installed,
  Sources, and Source detail mirror Browse: the pull-to-refresh
  spinner is owned by the manual refresh that started it
  (generation + watchdog), and only the published snapshot is
  applied. An IfNeeded refresh no longer reuses an error /
  cache-fallback / failed-after-success status for the rest of
  the TTL — it retries. Cache-only snapshots list every enabled
  source (placeholder when neither cache nor previous snapshot
  has it) and prefer a newer previous status over older disk
  cache. Concurrent single-source refreshes for the same source
  coalesce into one load with all completions sharing the
  result. Snapshot "last refreshed" is the newest successful
  fetch time among actually-fetched sources, or not refreshed
  yet — never the assembly time.
- 源刷新正确性（第五轮）：删除源时写入墓碑，删除前启动的抓取——
  即使在截止时间内完成、或源已被重新添加——也不再能回写已清除的
  缓存、健康状态或 tweak 标记；缓存 / 健康 / 标记写入在持久化锁内
  复查源是否仍在配置中。Installed、Sources 与源详情页与 Browse
  一致：下拉刷新转圈由启动它的手动刷新独占（代次 + 看门狗），且只
  应用已发布快照。IfNeeded 刷新不再在整个 TTL 内复用报错 / 用缓存
  兜底 / 成功后又失败的状态，而是重新抓取。仅缓存快照列出每个启用
  源（缓存与上一快照都没有时显示占位），且上一状态比磁盘缓存新时
  优先用上一状态。同一源的并发单源刷新合并为一次抓取，所有完成
  回调共享同一结果。快照「上次刷新」为实际抓取成功源的最新成功
  时间，没有则显示尚未刷新，不再伪造组装时间。

- EN: Cloud sync enable fixed: confirming the first-sync merge on a
  joining device now actually stores the derived key, so sync keeps
  working afterwards instead of failing until the password is
  re-entered; re-entering the password on an already-enabled device
  no longer crashes (a stray second key adoption with empty pending
  state was removed, and key adoption now refuses missing/short key
  material instead of overwriting the cached key).
- 云同步启用修复：新设备确认首次同步合并后现在会真正保存派生密钥，
  之后同步可直接工作，不再需要重新输入密码才能恢复；在已启用设备上
  重新输入密码不再崩溃（移除了空 pending 状态下的多余第二次密钥
  写入，密钥写入现在会拒绝缺失/过短的密钥材料，不再覆盖已缓存的
  密钥）。

- EN: Page stability and sync safety, final behavior: Manage
  and Versions reloads coalesce and wait out transitions,
  modals, scrolling and row animations; snapshot models swap
  atomically with their reload, pages only show the published
  snapshot (a disk-cache paint is provisional, display-only,
  and replaced on publish), and Auto-Link plans only from the
  latest published snapshot. Manual translation alerts retry
  with bounded backoff only while the page is the visible top
  and the app is active, then drop with rollback. Subtitles
  display at most about 300 characters / 3 lines, collapsed
  version rows render a preview, and leaving a page cancels
  its pending auto-translation. The translation cache loads
  and saves off the main thread, responses are capped at
  512 KiB streamed with an incremental joined-output cap,
  breakers are kept per config (bounded), unsupported-
  parameter downgrades apply only to 400/422 or 200-error
  responses after account/rate classification and are
  remembered per config, and coalesced requests never join a
  leader from before a config change. Cloud sync never
  resurrects a deleted entry, never deletes a cloud
  translation key it could not read locally, skips a layer
  whose cloud API address is invalid (keeping the local key
  binding), and fails instead of silently recreating a cloud
  copy that was deleted mid-sync. Source health/marker/cache
  stamps record fetch start, so a slow older fetch cannot
  block a newer one or flip its success to an error; a GitHub
  rate-limit pause is suppressed when a newer GitHub success
  already landed; single-source retries get a 120-second
  watchdog that re-arms while the retry is in flight.
  Queue-full/breaker auto-translate rejections wake up on
  their own when the retry stamp expires (one coalesced,
  generation-checked timer for the description and the
  version rows) instead of waiting for a scroll or reload;
  Manage's post-source-change refresh stages through the
  same coalesced snapshot path as every other arrival.
  Retained translations are capped (per-row LRU by count and
  characters; rendered notes/descriptions and icons by
  NSCache cost, with >20k text cached by hash of its rendered
  prefix), memory warnings drop the Versions/Manage caches,
  Manage's plain description fallback is bounded like the
  Versions page, and a snapshot whose source vanished clears
  the stale description/subtitle and resets the expanded
  version list.
- 页面稳定性与同步安全（最终行为）：Manage 与版本历史页的重载
  合并执行，并等待转场、弹窗、滚动与行改动画结束；快照模型与
  重载原子切换，页面只显示已发布快照（磁盘缓存先行渲染为临时
  展示、不做角标与决策，发布后即被替换），Auto-Link 只按最新
  已发布快照生成计划。手动翻译弹窗仅在页面为可见顶层且 App
  活跃时有界退避重试，超时丢弃并回滚。副标题最多显示约 300
  字符 / 3 行，折叠的版本行只渲染预览，离开页面取消其待处理
  自动翻译。翻译缓存的加载与保存不在主线程，响应流式上限
  512 KiB 且拼接输出增量封顶，熔断按配置分别保存（有界），
  unsupported-parameter 降级仅在账号 / 限流分类之后对 400/422
  或 200 错误响应执行并按配置记忆，合并请求不会加入配置变更
  前的旧请求。云同步不会复活已删除条目，不会删除本地读不到的
  云端翻译 Key，云端 API 地址无效时跳过该层并保留本地 Key
  绑定，同步中云端副本被删除时直接失败、不静默重建。源健康 /
  标记 / 缓存的时间戳记录抓取开始时间，慢的旧抓取不能阻挡新
  抓取或把其成功翻成错误；已有更新的 GitHub 成功时不再记
  GitHub 限流暂停；单源重试看门狗为 120 秒且重试进行中会
  重新布防。队列满 / 熔断拒绝的自动翻译会在重试时间到期时
  自行唤醒（简介与版本行各一个合并、代次校验的定时器），不再
  等滚动或重载；Manage 在源变更后的刷新与其它快照到达一样走
  合并暂存路径。保留的译文封顶（版本行按条数与字符数 LRU；
  渲染后的更新说明 / 简介与图标按 NSCache cost，超过 20k 的
  文本按渲染前缀的哈希缓存），内存警告时清除 Versions /
  Manage 缓存，Manage 的纯文本简介兜底与版本历史页一样有界，
  快照中源消失时清除过期简介 / 副标题并重置展开的版本列表。

- EN: Cloud sync data-loss paths closed: a failed converge
  clears the ETag so a later 304 cannot swallow local edits;
  clock-clamped readback compares clamp-normalized entries, so
  a concurrent overwrite, deletion, or extra entry re-enters
  converge instead of being certified. Changing the password
  or resetting deletes every duplicate sync Gist except the
  kept copy (including public ones), disable-with-delete
  removes all of them, and a truncated Gist list fails closed.
  Dropped entries fail closed instead of silently deleting
  cloud data; an account switch no longer silently adopts a
  new Gist; only explicitly private Gists are read or written;
  layer toggles roll back cleanly and unreadable layers are
  not resurrected; sync apply is atomic on the main queue;
  warnings survive to the next successful sync (including a
  304) without burning their 24-hour throttle; a pending
  enable key expires after 15 minutes and cancel clears it.
- 云同步数据丢失路径封堵：converge 失败后清除 ETag，后续 304
  不再吞掉本地编辑；时钟钳制条目的回读按钳制归一化精确比较，
  并发覆盖 / 删除 / 多余条目会重新进入 converge，不再被误认证。
  改密或重置会删除除保留副本外的全部 duplicate 同步 Gist（含
  public），关闭并删除云端时全部删除，Gist 列表截断时
  fail-closed。被丢弃的条目 fail-closed，不再静默删除云端
  数据；账号切换不再静默 adopt 新 Gist；只读写明确 private 的
  Gist；层开关可干净回滚、不可读层不再复活；同步 apply 在
  主队列原子执行；警告保留到下一次成功同步（含 304）再显示，
  不误耗 24 小时节流；pending 启用密钥 15 分钟过期，取消时
  清理。

- EN: Sources provisional paint and settled refresh: a
  same-signature provisional disk-cache paint no longer blocks
  the published snapshot from replacing it on Browse,
  Installed, or Manage; Sources Manage cold-loads from cache
  with a loading state instead of falsely showing no sources;
  Auto-Link and the Browse/Installed/Sources/detail spinners
  wait for a settled refresh (latest snapshot, no build in
  flight) instead of an early-released stale base; single-
  source retry fallback is settled too. Deleted sources stay
  deleted in Manage (placeholder, no resurrection), a
  sources-changed spinner gets a 90s/240s watchdog, Installed
  retries stale content on appear, a GitHub search rate limit
  no longer pauses core checks, and the delete gate no longer
  misjudges canonical respellings.
- 软件源临时渲染与 settled 刷新：同签名的磁盘缓存临时渲染不再
  阻挡已发布快照在 Browse / Installed / Manage 上替换它；
  Sources Manage 冷启动先渲染缓存并显示加载状态，不再误报
  没有源；Auto-Link 与 Browse / Installed / Sources / 详情页
  转圈等待 settled 刷新（最新快照且无构建在跑），不再用
  early-release 的旧 base；单源重试兜底同样 settled。Manage
  中已删除的源保持删除（占位、不复活），源变更转圈有
  90 秒 / 240 秒看门狗，Installed 出现时重试过期内容，GitHub
  搜索限流不再暂停核心检查，删除门不再误判 canonical
  重拼写。

## v2.1-beta.1 – v2.1-beta.3 — Cloud Sync / 云同步 (published prereleases)

- EN: Optional cross-device cloud sync (#35) via a private
  GitHub Gist, end-to-end encrypted with a user sync password
  (PBKDF2-HMAC-SHA256 + AES-256-CBC/HMAC-SHA256). Core sources,
  repos, tweak sources, bindings, follows and disabled sources
  sync by default; translation settings (including API key) sync
  inside the encrypted payload while that option is on (on by
  default, can be turned off), and interface preferences are a
  separate opt-in, off by default. The GitHub token
  never syncs. Pushes are verified by reading the cloud copy
  back; if another device overwrote it in between, the sync
  re-merges and pushes again instead of certifying the
  overwritten state. The Last Sync row shows this device's name,
  and local changes overwritten by a newer change from another
  device are reported in the sync status (throttled to once a
  day) instead of being dropped silently.
- 新增可选跨设备云同步（#35）：私有 GitHub Gist 载体，同步密码
  端到端加密（PBKDF2-HMAC-SHA256 + AES-256-CBC/HMAC-SHA256）。核心
  源 / 仓库 / 插件源 / 绑定 / 关注 / 禁用源默认同步；翻译设置（含
  API Key）在该选项开启时随加密内容同步（默认开启，可关闭），界面
  偏好为独立可选开关、默认关闭。GitHub Token 绝不同步。推送后
  会回读云端副本验证；若期间被另一台设备覆盖，会重新合并再推送，
  而不是把被覆盖状态当作已同步。上次同步行显示本机设备名；本机更改
  被另一台设备的较新更改覆盖时会在同步状态中提示（每天最多一次），
  不再静默丢失。

- EN: Installed page paints the cached app list immediately on
  open and refreshes in the background, instead of sitting on
  "Reading Installed Apps" with zero counts until a full network
  refresh finished. Sources page likewise paints cache first and
  no longer gets stuck on All (0) / "Sources are empty" with a
  spinning refresh control: loading state while refreshing,
  timed-out sources keep previous/cached status and fall back to
  disk cache with degraded status, refresh completions are not
  starved by stronger pending rebuilds, the manual-refresh
  spinner is not stopped by intermediate snapshots, the refresh
  watchdog waits for chained builds, cache-first paint never
  invalidates or publishes over a live build, queued fetches
  leave the slot queue at the build deadline instead of blocking
  threads or running late into the next refresh, and repeated
  state changes exhausting the rebuild cap hand waiters the last
  build (or a newer snapshot) instead of a stale/empty one.
- Installed 页打开时先显示缓存的应用列表、后台再刷新，不再停在
  「正在读取应用」且计数为 0 直到全量网络刷新完成。Sources 页同样
  先显示缓存，不再卡在 All (0) /「软件源还是空的」且刷新一直转：
  刷新中显示加载状态，超时源保留上次 / 缓存状态并以降级状态回退
  磁盘缓存，刷新回调不被待重建饿死，中间快照不再误停手动刷新转圈，
  刷新看门狗等待链式构建，缓存先行渲染不打废也不覆盖正在进行的
  构建，排队抓取到构建截止时间即离开槽位队列、不再占线程或迟跑进
  下一次刷新，反复状态变更耗尽重建上限时等待方拿到最后一次构建
  （或更新的快照）、不再拿到过期或空快照。

- EN: Fixed a crash when auto-translation triggered on entering
  an app overview page (#38): translation reloads are deferred
  out of page load/layout, auto-translate failures (overview and
  full-notes alike) present no stacked alerts — manual Translate
  still alerts, never after the page is dismissed — and
  Gemini/OpenAI-compatible response shapes (delta choices,
  single content-part objects, max_tokens finish) parse safely.
  Split-retries share one budget of 8 extra requests per text;
  unknown/non-normal finish reasons no longer cache partial
  content as complete. Auto-translation never pushes the
  settings page.
- 修复进入 App 概览页自动翻译触发闪退（#38）：翻译刷新延后到页面
  加载 / 布局之外，自动翻译失败（概览页与全文页）不再叠弹提示
  （手动翻译仍提示，页面关闭后不再弹），Gemini / OpenAI 兼容响应
  形态（delta choice、单个 content 对象、max_tokens 结束）安全
  解析。拆分重试改为全文共享 8 次额外请求预算；未知 / 非正常
  finish_reason 的部分内容不再当完整译文缓存。自动翻译不再跳转
  设置页。

- EN: Translation billing and payloads are bounded: input is
  capped at 64,000 characters per call (cache hits exempt), at
  most 12 distinct texts are in flight at once with at most
  4 concurrent requests (identical concurrent requests coalesce
  into one; the pending queue is bounded), responses are capped
  while streaming at 4 MiB with a total time limit for slow-drip
  bodies, translated output is capped per response and in total,
  and the translation cache is byte-bounded (2 MiB total,
  oversized entries/files refused).
- 翻译计费与载荷封顶：单次输入上限 64,000 字符（缓存命中不受限），
  最多 12 个不同文本同时在途、最多 4 个请求并发（相同并发请求合并
  为一个，等待队列有上限），响应流式上限 4 MiB 且慢滴响应有总时长
  限制，译文按单响应和总量双重封顶，翻译缓存按字节封顶（总计
  2 MiB，超大条目 / 文件拒绝）。

## v2.0.1 — Self plugin recognition / 自身插件识别

- EN: The Tweaks page now recognises
  LCAppUpdater.dylib itself (#34): it shows the running version
  and the official RainHuih/LCAppUpdater source instead of
  Unknown Version / No update source, shares the self-update
  status, and its Update action runs the self-update pipeline
  (mandatory SHA-256). The official source cannot be edited or
  unbound; a renamed copy behaves as a plain tweak.
- 插件页现在能识别 LCAppUpdater.dylib 本身
  （#34）：显示当前版本与官方源 RainHuih/LCAppUpdater，不再是
  未知版本 / 未设置更新源；状态与自更新共享，更新走自更新
  流程（强制 SHA-256 校验）。官方源不可编辑/解绑；改名后
  按普通插件处理。

## v2.0 — Sources Overlay, hardening & cleanup / 覆盖软件源页、安全加固与清理

> Formal release consolidating 1.5.25-beta.1 to beta.38. Detailed
> per-beta entries follow below.
> 正式版，汇总 1.5.25-beta.1 至 beta.38；各 beta 详细条目见下。

- EN: **New entry: Sources Overlay.** The plugin page now covers
  LiveContainer's own Sources tab (Installed / Sources / Tweaks /
  Settings inside); no extra tab is injected and LiveContainer keeps
  owning tab selection, so returning from the background no longer
  flashes the Apps page. Optional **Hide Tweaks** variant also hides
  LiveContainer's Tweaks tab and restores it on switch back. The
  floating button and Native Tab / Replace entry modes are removed;
  old preferences migrate automatically. A docked fallback button
  remains for secondary LiveContainer installs with no Sources page.
- EN: **Self-update hardening.** Install now requires a valid
  SHA-256 digest from GitHub (missing digest = no install), downloads
  stream to disk with size caps, and each release ships a
  `LCAppUpdater.dylib.sha256` sidecar for manual verification. There
  is no separate publisher signature: trust rests on TLS plus the
  integrity of the RainHuih/LCAppUpdater repository.
- EN: **Credentials.** GitHub token and translation keys stay in the
  Keychain; a plaintext fallback is saved only after explicit consent
  in Settings. Neither is ever included in config backups or
  diagnostics exports.
- EN: **Translation is off by default** behind the Enable Translation
  switch (Settings → Interface → Translation); while off there is no
  auto-translation and no Translate entry. Configured provider/key/
  model are retained.
- EN: **Matching fixes.** A bound GitHub tag that differs from the
  IPA's internal version no longer false-prompts or loops; retention
  0 now really retains none; a manually linked repository with no IPA
  shows Linked + No installable version instead of Unmatched.
- EN: **UI.** Detail header actions are a right column of pills
  (Update/Reinstall/Install + Manage) instead of full-width bars;
  Settings insets and spacing unified; Sources badge no longer
  flickers after foreground/tab switches; embedded search no longer
  collapses its layout or leaves the keyboard up.
- EN: **Under the hood.** ~3,200 lines of dead code removed, large
  modules split, `-Werror` restored, and five full review rounds
  (download/archive/token/source-parsing hardening, HTTP tweak-source
  warning without blocking). Known limits stay documented in the
  README trust note.
- **新入口：覆盖软件源页。** 插件页直接覆盖 LiveContainer 原生
  Sources 页（内含已安装/软件源/插件/设置），不再注入额外标签，
  标签选中归 LiveContainer 管，回前台不再闪 Apps 页。可选
  「覆盖 + 隐藏插件页」同时隐藏原生 Tweaks 页，切回自动恢复。
  悬浮按钮、Native Tab / Replace 入口已移除，旧偏好自动迁移；
  无 Sources 页的副 LiveContainer 仍有底部悬浮入口兜底。
- **自更新加固。** 安装强制要求 GitHub 提供的有效 SHA-256
  （无 digest 不安装），下载流式落盘并限大小，Release 附带
  `LCAppUpdater.dylib.sha256` 供手动校验。无独立发布者签名：
  信任边界为 TLS + RainHuih/LCAppUpdater 仓库完整性。
- **凭据。** GitHub Token 与翻译 Key 存 Keychain；明文回退仅在
  设置里明确同意后保存；两者永不进配置备份与诊断导出。
- **翻译默认关闭**（设置 → 界面 → 翻译 → 启用翻译）；关闭时不
  自动翻译、无翻译入口；已配置的服务商/Key/模型保留。
- **匹配修复。** 绑定仓库标签与 IPA 实际版本不一致不再误报更新/
  循环；保留 0 份真的不保留；手动关联但无 IPA 的仓库显示
  已关联 + 没有可安装的版本，不再报未匹配。
- **界面。** 详情头部操作改右侧 pill 列（更新/重装/安装 + 管理），
  去掉整宽条；设置页边距间距统一；Sources 角标回前台/切页不再
  闪烁；嵌入搜索不再挤压布局或残留键盘。
- **内部清理。** 删除约 3,200 行死代码，拆分大模块，恢复
  `-Werror`，五轮全量审查加固（下载/归档/Token/源解析；HTTP
  插件源仅警告不阻断）。已知限制见 README 信任说明。

## 1.5.25-beta.38

- **1.5.25-beta.38** — EN: A manually linked repository with no IPA in
  its Releases is no longer reported as unmatched. It now
  shows Linked + No installable version in the list, detail
  header and empty version list (Linked to owner/repo · no
  IPA available yet), leaves the Unmatched filter, and keeps
  Change/Unlink in Manage.
- **1.5.25-beta.38**：手动关联但 Releases 里没有 IPA 的仓库不再报
  未匹配。列表、详情头部、空版本区统一显示已关联 + 没有
  可安装的版本（已关联 owner/repo · 暂无可用 IPA），退出
  未匹配筛选，Manage 里保留更换/取消关联。
- **1.5.25-beta.38** — EN: Detail header actions are now a right
  column of same-width trailing pills (Update/Reinstall
  filled on top, Manage light below; unmatched shows only
  Manage at top right) instead of full-width bars; meta
  lines run full width below the icon row and long names
  wrap clear of the pills.
- **1.5.25-beta.38**：详情头部操作改为右侧同宽 pill 列（更新/重装
  实心在上、管理浅色在下；未匹配只有右上管理），不再是
  整宽条；meta 行在图标行下方全宽，长名称避开 pill。

- **1.5.25-beta.38** — EN: Installed Manage header no longer squeezes
  its text lines. Without header buttons the icon was pinned
  top == 12 and centerY == card center at once, locking the
  card at 72pt and compressing the taller label stack (the
  Installed-version line clipped on device); the icon is now
  centered with a top floor so the card grows with the text.
  Same guard added to the Settings header and self-update
  banner; detail headers with buttons are unchanged.
- **1.5.25-beta.38**：已安装 Manage 头部不再挤压文字行。无按钮时图标
  同时被 top=12 和垂直居中锁死，卡片高度固定 72pt，更高的
  文字栈被压缩（已安装版本行真机被裁）；现图标居中加顶部
  下限，卡片随文字高度生长。设置页头部与自更新横幅同加
  保护；带按钮的详情头部不变。

- **1.5.25-beta.38** — EN: Settings row icons no longer hug the card's
  left edge. The compact-row styling disabled superview margin
  inheritance and only set vertical margins, leaving the
  plain-view default (~8pt) on the left while the header icon
  sits at 16pt; the left margin is now explicitly the shared
  16pt cell margin on both sides, so the icon, title,
  separator and chevron-less detail text (Account/Token)
  line up symmetrically. Switches/chevrons unchanged.
- **1.5.25-beta.38**：设置页行图标不再贴卡片左边缘。紧凑行样式关了
  父视图边距继承又只设上下边距，左侧留了默认约 8pt，头部
  图标却是 16pt；现左侧显式设为统一的 16pt 单元格边距，
  图标、标题、分隔线与无箭头右侧文字（账号/Token）左右
  对称对齐，开关/箭头不变。

- **1.5.25-beta.38** — EN: Translation is now behind an Enable
  Translation switch in Translation settings, off by default.
  While off there is no auto-translation and no Translate entry
  on description, release-notes, full-notes, or install-confirm
  pages; an already configured provider/key/model is retained
  and works again once turned on.
- **1.5.25-beta.38**：翻译功能新增开关（翻译设置页「启用翻译」），
  默认关闭。关闭时不自动翻译，描述/更新说明/完整说明/
  安装确认页也不再出现翻译入口；已配置的服务商/Key/模型
  保留，打开后继续可用。

## 1.5.25-beta.37

- **1.5.25-beta.37** — EN: Fix the Sources tab badge flickering
  off for about a second after returning to the foreground or
  switching tabs. The host rebuilds the Sources tab item
  without our badge and the steady-state sync had backed off
  to 1 Hz before re-asserting it; the badge is now
  re-asserted on the fast tick with an equal-value guard, and
  our own badge is no longer captured as the host's original.
- **1.5.25-beta.37**：修复回前台/切 tab 后 Sources 角标
  消失约 1 秒再回来的闪烁。宿主重建 Sources tab 时不带
  我们的角标，而稳态同步已退避到 1Hz 才重申；现改为快
  tick 重申并加等值守卫，且不再把自有角标捕获为宿主原值。

## 1.5.25-beta.36

- **1.5.25-beta.36** — EN: Fix a crash when description
  translation landed on the Versions page (Description
  section growing 1 to 2 rows against the table's cached
  count); the page now reloads fully, like Installed.
- **1.5.25-beta.36**：修复 Versions 页描述翻译完成时
  的崩溃（Description 区行数 1 变 2 与表内缓存计数不
  一致）；改为整表刷新，与 Installed 页一致。
- **1.5.25-beta.36** — EN: Cleanup release since beta.35.
  About 3,200 lines of dead code removed (old entry modes,
  tab injection, snapshot backdrop); two further full
  review rounds fixed roughly 58 finding groups
  (download/archive safety, Hide Tweaks host integration,
  persistence, translation, notifications); structural
  splits (LCUpdaterUI.m 10,510 to 7,754 lines,
  AppDownloads prune/storage split out); saving an HTTP
  tweak source now warns but never blocks. Details below.
- **1.5.25-beta.36**：beta.35 以来的清理版。删除死代码
  约 3,200 行（旧入口模式、tab 注入、快照 backdrop）；
  两轮全量 review 修复约 58 组问题（下载/归档安全、
  Hide Tweaks 宿主集成、持久化、翻译、通知）；结构拆分
  （LCUpdaterUI.m 10,510 行降至 7,754 行，AppDownloads
  的 prune/storage 拆出）；保存 HTTP tweak 源改为警告
  不阻断。明细如下。

- **1.5.25-beta.36** — EN: Structural debt batch 7. Row/grid cells,
  recommended sources and empty-state cell split from
  LCUpdaterUI.m into LCUpdaterUICells.m (855 lines, pure
  move; implementation list verified identical).

- **1.5.25-beta.36** — EN: Structural debt batch 6 (tests). Host
  tests for the typed-storage contract (wrong-class reads,
  non-plist/cyclic write drops) and streaming file SHA-256
  (FIPS vectors, symlink/missing/directory fail-closed,
  descriptor form).

- **1.5.25-beta.36** — EN: Saving a direct/.deb tweak source over
  plain HTTP now shows a warning (tampering in transit)
  with Save Anyway / Cancel; it is never blocked (LAN and
  self-hosted sources stay usable).

- **1.5.25-beta.36** — EN: Structural debt batch 5. Archive prune /
  delete / storage cleanup split from LCUpdaterAppDownloads.m
  into LCUpdaterAppDownloadsPrune.m (category, 1,017 lines)
  with LCUpdaterAppDownloadsInternal.h carrying the shared
  class extension and helper declarations; pure move, method
  list verified identical, ivar access via properties in the
  category.

- **1.5.25-beta.36** — EN: Structural debt batch 4. Onboarding,
  confirm-install card and download-then-install flow split
  from LCUpdaterUI.m into LCUpdaterUIConfirm.m (1,103 lines,
  pure move; six shared helpers de-static'd into
  LCUpdaterUIInternal.h; symbol list verified identical).

- **1.5.25-beta.36** — EN: Structural debt batch 3. Locked-source
  unlock card split from LCUpdaterUI.m into
  LCUpdaterUIUnlock.m (799 lines, pure move; symbol list
  verified identical, build glob picks the file up).

- **1.5.25-beta.36** — EN: Structural debt batch 2. Search setup and
  pill scroll/stack construction shared between Sources and
  Installed (C-06): LCUpdaterInstallSearch /
  LCUpdaterMakePillScrollView, behavior unchanged (embedded
  plain bar vs modal controller, indicator visibility and
  the 36pt height constraint preserved per page).

- **1.5.25-beta.36** — EN: Structural debt batch 1. Typed-storage
  contract (A-07): the NSUserDefaults adapter now drops
  non-property-list writes (nested / non-string keys /
  cyclic) instead of letting NSUserDefaults raise in the
  host app. Snapshot-iterate cleanup (A-13): 19 redundant
  copies of allKeys/allValues removed (already snapshots).
  Dealloc hygiene (C-09): service pairs its observer
  registration with removeObserver in dealloc.

- **1.5.25-beta.36** — EN: Presentation and restore hardening
  (Batch 3+4). Hide Tweaks now merges the cached tab
  across host representations and restores across a flip
  (building a UITab around the cached controller, or
  inserting the cached tab's controller), logging the
  mismatch. PresentFromHost retries briefly (0.2s x 8)
  with PresentResult's busy definition (alert / transient
  card / mid-presentation), verifies the sheet landed,
  and never presents twice. Version-notes translation is
  generation-guarded across refresh/source switch (stale
  results and failure alerts dropped, auto-translate
  attempts reset). Deletion-result alerts queue through
  PresentResult instead of a ~0.6s retry; async choice
  pages (GitHub candidates, tweak asset list) wait for a
  free host; an unlock card that never lands now shows
  Unlock Failed with Retry. Restoring tweak sources
  invalidates the persisted tweak check result and counts
  as a sources restore. The tweak source editor locks
  Cancel/swipe-down with a Saving state while a direct/
  .deb SHA match runs. Add Source keeps the sheet on
  partial failure with added/failed counts and entries;
  clipboard import and recommended Add/Add All report
  failures too. The Tweaks root plus menu gains Check
  for Updates (the native root had no check entry).
  Config backup exports absent non-bool whitelist keys
  as an NSNull sentinel (legacy ignores included), and
  restore removes those keys with the same side effects
  as writing them; follows/baselines reset as a pair.
  Old backups keep merge semantics; new backups on old
  builds degrade to merge semantics.
- **1.5.25-beta.36**：呈现与恢复加固（Batch 3+4）。Hide Tweaks
  缓存跨 host 表示合并，恢复可跨表示翻转（用缓存
  controller 构造 UITab，或插入缓存 tab 的
  controller），并记录 mismatch。PresentFromHost
  短重试（0.2s x 8），busy 判定与 PresentResult
  对齐（alert/瞬态卡/呈现中），完成时校验落地，
  不重复呈现。版本说明翻译加 generation 守卫，
  刷新/切源后丢弃过期结果与失败 alert，自动翻译
  尝试清零。删除结果 alert 改走 PresentResult
  队列，不再 0.6s 重试后丢弃；异步 choice 页
  （GitHub 候选、插件 asset 列表）等 host 空闲；
  unlock 卡始终没落地时弹 Unlock Failed + Retry。
  恢复插件源会失效持久化的插件检查结果，并计入
  sources 恢复。插件源编辑器在 direct/.deb SHA
  匹配期间锁定 Cancel/下滑，显示 Saving 状态。
  Add Source 部分失败时保留 sheet 并报已添加/
  失败数与条目；剪贴板导入与推荐源 Add/Add All
  同样报告失败。Tweaks 根页 plus 菜单新增
  Check for Updates（native 根页此前无检查入口）。
  配置备份把缺失的非 bool 白名单键导出为 NSNull
  哨兵（含 legacy ignores），恢复时删除这些键并
  触发与写入相同的副作用；follows/baselines
  成对重置。旧备份保持 merge 语义；新备份在旧
  版本上降级为 merge 语义。

- **1.5.25-beta.36** — EN: Empty-source and credential hardening.
  A JSON source returning {}, {"apps":[]} or an error
  object, or a GitHub repo whose Releases yield no
  installable app, is now a fetch failure instead of an
  empty success: the empty payload is not cached (it
  pinned an empty source for the whole cache TTL), no
  success health is recorded, and the previous cache is
  used with a "Using cache" error when it still yields
  apps; an already-cached empty JSON payload no longer
  counts as fresh. Pausing a download whose request
  carries a credential (GitHub Bearer token, signed
  redirect URL, token-like query or userinfo) no longer
  persists the NSURLSession resume blob that archives
  that request — the pause keeps the entry and resume
  restarts from scratch, re-adding the token then; the
  resume directory is 0700 and resume files 0600 with
  complete-until-first-unlock protection, including
  pre-existing files tightened at launch. App-binding
  and release-alias/tombstone stores are now written
  under locks (config restore included), so concurrent
  link/unlink/record/restore cannot resurrect a stale
  dictionary. Future timestamps (clock skew / restored
  backup) in install handoffs, backup designations,
  pending download outcomes, alias expiry and source
  cache mtimes clamp to now instead of deferring expiry
  or freshness until the clock catches up.
- **1.5.25-beta.36**：空源与凭据加固。JSON 源返回 {}、{"apps":[]}
  或错误对象，或 GitHub 仓库 Releases 无可安装应用时，
  现在算抓取失败而不是空成功：空 payload 不再写缓存
  （此前会把空源钉满整个缓存 TTL），不记成功健康，
  旧缓存仍有应用时改用旧缓存并报「已使用缓存」；
  已缓存的空 JSON 也不再算新鲜。暂停一个请求带凭据
  的下载（GitHub Bearer token、签名重定向 URL、
  token 类 query 或 userinfo）时，不再落盘那个会归档
  请求的 NSURLSession resume blob——暂停保留条目，
  恢复时从头下载并重新加 token；resume 目录 0700、
  文件 0600 并带首次解锁前完整保护，存量文件启动时
  一并收紧。应用绑定与 release alias/墓碑存储改在
  锁内写入（含配置恢复），并发
  link/unlink/记录/恢复不再复活旧字典。安装 handoff、
  备份 designation、pending 下载结果、alias 过期与
  软件源缓存 mtime 里的未来时间戳（时钟偏移/恢复
  备份）钳制到当前时间，不再把过期/新鲜判定推迟到
  时钟追上为止。
- **1.5.25-beta.36** — EN: Historical-leftover cleanup, no behavior
  change intended: removed the unreachable Native Tab /
  Replace Sources / Floating machinery (~2,900 lines: tab
  injection, foreground guard, snapshot backdrop, dead
  DisplayPolicy helpers and their tests, no-caller exports),
  since entry mode is locked to Sources Overlay variants.
  Also fixed onboarding existing-user detection missing four
  automatic keys (new users could skip onboarding), config
  export materializing the native-tab bool inverted, and
  README install/settings paths; dropped 28 redundant
  NSUserDefaults synchronize calls.
- **1.5.25-beta.36**：历史遗留清理，预期无行为变化：删除不可达的
  Native Tab / Replace Sources / Floating 机制（约 2,900
  行：tab 注入、前台守卫、快照 backdrop、DisplayPolicy
  死函数及其测试、无 caller 导出），入口已锁定 Sources
  Overlay 两变体。另修复 onboarding 既有用户判定漏排除
  4 个自动 key（新用户可能被跳过 onboarding）、配置导出
  把 native-tab bool 物化写反、README 安装/设置路径；
  删除 28 处多余 NSUserDefaults synchronize。
- **1.5.25-beta.36** — EN: Second leftover-cleanup pass, no behavior
  change intended except where noted: removed the dead
  native-tab teardown chain and the Sources-kind cache
  branches (Hide Tweaks is the only cached tab), the
  no-caller Sources Overlay export, and the always-NO /
  ignored DisplayPolicy parameters (host-candidate scoring
  and dock visibility) with their tests; deleted 26 dead
  localization keys and added the missing Chinese string
  for the source-metadata size-mismatch error; unified
  the two file SHA-256 implementations into one hardened
  helper (symlink/non-regular/unstable files now fail
  closed in self-update verification too). Fixes: Hide
  Tweaks now reconciles while the dock-fallback overlay
  is open, so toggling it no longer waits for the overlay
  to close; entry-mode migration preserves Replace
  Sources existing-user evidence so upgraders are not
  re-onboarded; dropped presentations and host
  setViewControllers: overrides are now logged.
- **1.5.25-beta.36**：第二轮历史遗留清理，除注明外预期无行为变化：
  删除 native-tab 死 teardown 链与 Sources 类缓存分支
  （缓存只剩 Hide Tweaks）、无 caller 的 Sources Overlay
  导出、DisplayPolicy 恒 NO/被忽略参数（宿主候选评分与
  dock 可见性）及其测试；删除 26 个死本地化 key，补上
  软件源大小不一致错误的中文；两处文件 SHA-256 合并为
  一个加固实现（自更新校验对符号链接/非常规/读取中变化
  的文件同样 fail-closed）。修复：dock fallback overlay
  打开期间 Hide Tweaks 也会 reconcile，切换不再等
  overlay 关闭；入口迁移保留 Replace Sources 既有用户
  证据，升级用户不再被重新 onboarding；被丢弃的
  presentation 与宿主 setViewControllers: override
  现在有日志。

- **1.5.25-beta.36** — EN: Persisted-store caps and commit/scan
  hardening. Config-backup restore rejects an oversized
  backup whole (16 MiB file, 2000 entries per collection,
  20000 total) before reading or writing anything, instead
  of half-restoring a hostile/corrupted file. Followed
  apps, follow baselines, ignored apps and app bindings
  cap at 1000 entries on every write (manual bindings
  outrank auto ones, which evict oldest-first in one
  sort); source health caps at 1000, disabled/tweak-asset/
  unlocked key sets at 2000, and the archive index at the
  newest 2000 — a restored or corrupted store can no
  longer grow defaults without bound, and the entry just
  written is never the one evicted. A JSON source that
  redirects to a new location now resolves its relative
  icon/download/unlock URLs under the final response URL
  (credentials stripped), and that base persists beside
  the source cache so cache-only rebuilds resolve the
  same way instead of pointing at the pre-move path.
  Archive commit hashes the exact staged inode it
  publishes (directory-fd walk, inode rechecked before
  and after the rename; a swapped-in file is discarded,
  never indexed under the verified record, and a planted
  symlink at the destination slot is refused). Installed-
  app marker scans gate on LCAppInfo mtime/installation
  date before reading Info.plist, so reconcile rescans no
  longer parse both plists of every installed bundle.
  Cache-only rebuilds reuse freshly built source statuses
  instead of shallow-copying every one.
- **1.5.25-beta.36**：持久化存储上限与 commit/scan 加固。配置备份
  恢复整份拒绝超限备份（文件 16 MiB、单集合 2000 条、
  总计 20000 条），在读取/写入任何内容之前判定，不再
  半恢复敌意或损坏文件。关注应用、关注基线、忽略应用
  与应用绑定每次写入上限 1000 条（手动绑定优先于自动
  绑定，自动绑定按最旧优先一次排序淘汰）；软件源健康
  上限 1000，禁用/tweak 资产/已解锁 key 集上限 2000，
  归档索引保留最新 2000——恢复或损坏的存储不再能让
  defaults 无界增长，刚写入的条目也永不被淘汰。JSON
  源重定向到新位置后，相对 icon/download/unlock URL
  改在最终响应 URL 下解析（凭据已剥离），该 base 随
  软件源缓存一并持久化，cache-only 重建解析结果一致，
  不再指向搬迁前路径。归档 commit 对实际发布的 staged
  inode 做 hash（目录 fd 遍历，rename 前后复核 inode；
  被换入的文件直接丢弃，永不以已验证记录入索引，目标
  slot 上的植入符号链接直接拒绝）。已安装应用 marker
  扫描先以 LCAppInfo mtime/安装日期过滤再读
  Info.plist，reconcile 重扫不再解析每个已安装 bundle
  的两份 plist。Cache-only 重建复用新建的软件源状态，
  不再逐个 shallow-copy。

- **1.5.25-beta.35** — EN: Hide Tweaks no longer flickers:
  the host Tweaks tab is now filtered out synchronously in
  the tab-list setters, so a SwiftUI rebuild (tab switch /
  foreground return) never renders it for a frame before the
  poll reconcile hides it again; selection aimed at the
  filtered-out Tweaks tab lands on Sources instead.
  Card Cancel no longer leaves a dimmed ghost page in
  overlay mode: the snapshot backdrop (meant to mask the
  Apps page in the old entry modes) is skipped entirely,
  so there is no static touch-through copy to linger,
  freeze the row highlight, or ghost duplicate rows on
  scroll/push after dismissal.
- **1.5.25-beta.35**：Hide Tweaks 不再闪现：宿主 Tweaks
  tab 改为在 tab 列表 setter 里同步过滤，SwiftUI 重建
  （切 tab / 回前台）时不会先渲染一帧再被轮询隐藏；
  选中被过滤的 Tweaks tab 时改落到 Sources。
  卡片 Cancel 后不再残留变暗重影页：overlay 模式下
  直接跳过快照 backdrop（它本是旧入口模式遮 Apps 页
  用的），不再有静态触摸穿透副本滞留、冻结行高亮，
  或在滚动/推页时重影出重复行。
- **1.5.25-beta.34** — EN: Device fixes. Language and other
  choice entries (translation provider/model, tweak
  restore/asset pickers) open again: the choice-push guard
  mistook the overlay container ancestor for a covered host
  and silently dropped the tap; it now allows host-or-ancestor
  visibility while still blocking double-taps, modals, and
  hidden pages, and logs final drops. Cancelling a card no
  longer leaves the dimmed snapshot hanging: the backdrop is
  removed (0.2s fade) as soon as the sheet is gone instead of
  after a 1-2s poll, and the row highlight is finished before
  snapshotting so it cannot freeze in the backdrop.
- **1.5.25-beta.34**：真机修复。Language 等选择入口
  （翻译 provider/model、tweak 恢复/资产选择）恢复可点：
  choice 推送门控把 overlay 容器祖先误判为 host 被遮挡，
  静默丢弃点击；现放行 host 本人或祖先可见，仍拦截双击、
  modal 与隐藏页，最终丢弃打日志。卡片 Cancel 后不再残留
  变暗快照：sheet 消失即 0.2s 淡出移除 backdrop，不再等
  1-2s 轮询；快照前先结束行高亮，避免冻结在 backdrop 里。
- **1.5.25-beta.33** — EN: Third-round review follow-up:
  setTabs select-after now bails off-main / when
  the entry is off like augmentation does, and a
  subclass-only selection setter no longer drops re-entrant
  calls; the free-space gate is overflow-safe against
  hostile declared sizes near INT64_MAX; single-connection
  downloads cancel past declared*2 + 64 MB like the range
  path; restored multi-thread partials and resume blobs
  reject symlinked/oversized leaves; self-update and tweak
  asset downloads are size-capped while streaming (declared
  size / 32 MB Mach-O ceiling, 272 MB asset ceiling)
  instead of after landing in RAM/disk; ConfirmInstall and
  icon-loader parameters that legitimately receive nil are
  marked _Nullable.
  Second-round review follow-up: log redaction
  regexes are compiled once via dispatch_once instead of per
  log line; pure-logic extractions for host tests
  (SafeValue parsing out of Model, self-update
  newer/tag/digest decisions, token consent gate, log
  trimming, notified-identifier 500-entry eviction) with new
  unit tests; README documents the make shortcuts.
  Releases now attach the .sha256 sidecar next to the dylib
  (CI artifact and release assets).
- **1.5.25-beta.33**：第三轮复审后续：setTabs 后选 tab 与 augment 一致，
  off-main/入口关闭时直接放行；子类独有 selection
  setter 重入不再丢调用；磁盘预检对接近 INT64_MAX 的
  恶意 declared size 溢出安全；单连接下载超过
  declared*2 + 64 MB 取消，与 range 路径一致；恢复的
  multi partial 与 resume blob 拒绝 symlink/超大文件；
  自更新与 tweak 资产下载改为流式限大小（declared
  size / 32 MB Mach-O 上限、资产 272 MB 上限），不再
  全量进内存/落盘后才查；ConfirmInstall 与图标加载
  合法传 nil 的参数标 _Nullable。
  第二轮复审后续：日志脱敏正则改为
  dispatch_once 预编译，不再每行重编译；抽纯逻辑供
  host 测试（SafeValue 解析自 Model 迁出、自更新
  newer/tag/digest 判定、token 同意门控、日志 trimming、
  已通知标识 500 条淘汰）并新增单元测试；README
  补充 make 快捷命令说明。Release 现在随 dylib
  附带 .sha256 校验文件（CI artifact 与 release 资产）。
- **1.5.25-beta.32** — EN: CI fix. Nullability annotations
  completed in LCUpdaterCore.h (SEL out-parameter) and
  LCUpdaterUIInternal.h (whole file wrapped in
  NS_ASSUME_NONNULL like the other headers, with genuinely
  nullable parameters, returns and handlers marked
  _Nullable); unused block/C
  parameters marked __unused and unused locals removed after
  a repo-wide scan, clearing the restored -Werror
  nullability-completeness and unused warnings in the dylib
  build. Follow-up in the same beta.32: unused predicate /
  completion block parameters marked __unused; embedded
  search bars no longer pass nil to the nonnull
  UISearchResultsUpdating method (they call the rebuild /
  debounced-filter path directly); LCUpdaterConfirmInstall's
  version parameter marked _Nullable (archived installs pass
  nil); deprecated scrollIndicatorInsets replaced with
  verticalScrollIndicatorInsets and the Manage button's
  image/title edge insets with UIButtonConfiguration
  imagePadding.
- **1.5.25-beta.32**：CI 修复。补齐 LCUpdaterCore.h
  （SEL 出参）与 LCUpdaterUIInternal.h（整文件包
  NS_ASSUME_NONNULL，与其他头文件一致，真实可为 nil 的
  参数/返回值/handler 逐个标 _Nullable）的
  nullability 标注；全仓扫描后未用 block/C 参数标
  __unused、删除未用局部变量，消除 dylib 构建中恢复的
  -Werror nullability-completeness 与 unused 警告。
  同为 beta.32 的后续修复：未用 predicate/completion
  block 参数标 __unused；嵌入式搜索栏不再向 nonnull 的
  UISearchResultsUpdating 方法传 nil（直接走重建/
  防抖过滤路径）；LCUpdaterConfirmInstall 的 version
  参数标 _Nullable（归档安装传 nil）；已弃用的
  scrollIndicatorInsets 换 verticalScrollIndicatorInsets，
  Manage 按钮 image/title edge insets 换
  UIButtonConfiguration imagePadding。
- **1.5.25-beta.31** — EN: CI fix. The translation cache
  loader now receives its order out-parameter through a local
  temporary instead of the static mirror variable, clearing
  the ARC write-back error; a repo-wide scan found no other
  non-local out-parameter addresses.
- **1.5.25-beta.31**：CI 修复。翻译缓存加载的 order
  出参改经局部临时变量接收，不再传 static 镜像变量
  地址，ARC write-back 错误消除；全仓扫描无其他
  非局部出参地址。

- **1.5.25-beta.30** — EN: CI fix. The archive-provenance
  test now compares the recorded actualSize as an NSNumber
  instead of NSInteger vs NSUInteger, clearing the restored
  -Werror sign-compare check; a repo-wide sign-compare scan
  found no other true positives.
- **1.5.25-beta.30**：CI 修复。归档溯源测试的 actualSize
  改按 NSNumber 比较，不再 NSInteger 对 NSUInteger，
  恢复的 -Werror 符号比较检查通过；全仓符号比较扫描
  无其他真阳性。
- **1.5.25-beta.29** — EN: CI fix. Malformed-input test
  fixtures (non-NSNumber exemption key, non-string tab
  titles, malformed follow pairs) are now built through
  untyped mutable collections instead of typed literals,
  so the restored -Werror literal-conversion check passes
  without weakening the malformed-data coverage.
- **1.5.25-beta.29**：CI 修复。畸形输入测试数据（非
  NSNumber 豁免 key、非字符串 tab 标题、畸形 follow
  pairs）改经无类型可变集合构造，不再用带类型字面量，
  恢复的 -Werror 字面量转换检查通过，畸形数据覆盖不减。
- **1.5.25-beta.28** — EN: Second clearance batch. Token and
  translation-key plaintext consent dialogs now use queued
  presentation with visible not-saved states (translation keys
  gained the same consent gate as the GitHub token; declining
  touches nothing). Disk precheck headroom and unknown-size
  download gate; translation cache in-memory mirror; provider
  table single source; badge own-repo constants; log redaction
  extracted to a tested policy; entry migration predicate
  tested; .sha256 sidecar uploaded with artifact and release.
- **1.5.25-beta.28**：第二批清零。Token 与翻译 Key 明文确认
  改排队呈现+未保存可见状态（翻译 Key 补齐与 GitHub Token
  相同的 consent 门控，拒绝时什么都不动）；磁盘预检余量与
  未知大小下载门控；翻译缓存内存镜像；provider 表单一数据源；
  角标自有 repo 常量收口；日志脱敏抽为可测 policy；入口迁移
  谓词加测试；.sha256 随 artifact 与 Release 上传。


- **1.5.25-beta.27** — EN: Pre-2.0 clearance round. Hook
  replacements isolated into a dedicated adapter file;
  entry-mode migration moved out of the read path; source
  decode errors surfaced and unrecognized JSON rejected;
  Mach-O fat-arch cap unified at 64; -Werror restored with
  FORTIFY; hostile-size guards for range plans, service
  fetches (64 MB cap), IPA downloads (8 GB cap) and deb
  extraction; UDID no longer follows cross-host redirects;
  uninstall captures data containers before deleting the
  bundle and validates containment; refresh rebuilds capped
  and source fetches concurrency-limited; snapshot statuses
  copied before mutation; download waiters keyed by stored
  provenance; commit errors distinguish SHA mismatch from
  I/O failure.
- **1.5.25-beta.27**：2.0 前清零轮。Hook 替换隔离到专用适配
  文件；入口模式迁移移出读路径；源解码错误透出、无法识别的
  JSON 改为报错；Mach-O fat arch 上限统一 64；恢复 -Werror
  并加 FORTIFY；Range 计划、服务抓取（64MB 上限）、IPA 下载
  （8GB 上限）、deb 解包加恶意尺寸防护；UDID 不再跟随跨 host
  重定向；卸载先捕获数据容器再删 bundle 并校验 containment；
  refresh 重建设上限、源抓取限并发；快照 status 变更前拷贝；
  下载 waiter 用存储的 provenance key；commit 错误区分 SHA
  不匹配与 IO 失败。


- **1.5.25-beta.26** — EN: Settings header fixes. The Check
  Updates button now sizes to its title instead of squeezing
  into the fixed row pill, and section cards plus the page
  switcher narrow to the header card's inset (app detail,
  tweak manage and the self-update banner included).
- **1.5.25-beta.26**：设置页头部修复。「检查更新」按钮按文案
  自适应宽度，不再挤进固定行 pill；分区卡片与顶部段选收窄
  到头部卡片的边距对齐（应用详情、模块管理、自更新横幅一并）。

- **1.5.25-beta.25** — EN: Embedded search bar fix. Sources /
  Installed in overlay mode now use a plain search bar in the
  header (like Tweaks); the search-controller bar embedded in
  the stack broke its layout on tap. Switching pages now
  dismisses the keyboard.
- **1.5.25-beta.25**：嵌入搜索栏修复。覆盖模式下 Sources /
  Installed 改用普通搜索栏（与 Tweaks 一致）；原搜索控制器
  栏嵌入栈布局后点按即变形。切换页面时收起键盘。

- **1.5.25-beta.24** — EN: Remaining review items. Disk-space
  prechecks, strict JSON type whitelists, typed storage reads,
  indexed source grouping, LRU cache eviction, Tweaks locking,
  Dynamic Type card heights, snapshot diffing, -Werror build.
- **1.5.25-beta.24**：剩余审查项。磁盘预检、JSON 类型白名单、
  类型化存储读取、软件源分组索引、缓存 LRU 淘汰、Tweaks 加锁、
  卡片高度跟随 Dynamic Type、快照差分、-Werror 构建。

- **1.5.25-beta.23** — EN: Full review sweep (54 findings).
  .deb gzip/member caps, SelfUpdate cache lock, translation
  API key never over plain http (loopback exempt), archive
  downloads upgraded to https, Tweaks/translation-cache locks,
  newest-stable release selection, notified-ID caps, disk
  precheck, observer-token cleanup, -Werror build, Deb tests.
- **1.5.25-beta.23**：全量审查修复（54 项）。deb 解压/成员
  上限、自更新缓存锁、翻译 Key 不走明文 http（本机除外）、
  归档下载升级 https、Tweaks/翻译缓存锁、最新稳定版选择、
  通知 ID 上限、磁盘预检、observer 注销、-Werror、Deb 测试。

- **1.5.25-beta.22** — EN: Review hardening. Self-update now
  requires a well-formed SHA-256 digest from the GitHub Release
  (missing digest = no install), downloads to a file instead of
  RAM (streaming hash, memory-mapped Mach-O check), and the
  fixed self-update repo has no defaults-key/setter left. GitHub
  token plaintext UserDefaults fallback now needs explicit
  consent in Settings; without it nothing is saved. Source
  decode: non-JSON responses are errors (not empty plaintext),
  ysign wrapper needs all of y/d/s, single JSON parse. Version
  order: components past LLONG_MAX order distinctly, +build
  metadata ignored, hotfix/patch rank above release. Token
  store reads are lock-guarded; fallback-entry flags are atomic.
- **1.5.25-beta.22**：审查加固。自更新强制要求 GitHub
  Release 提供合法 SHA-256 摘要（缺失不安装），下载落盘
  而非进内存（流式哈希、内存映射 Mach-O 校验），固定
  自更新仓库不再留 defaults 键/setter。GitHub Token 明文
  回退 UserDefaults 需在设置页明确确认，否则不保存。
  软件源解码：非 JSON 响应报错（不再当空源），ysign
  包装需 y/d/s 三者齐全，JSON 只解析一次。版本排序：
  超 LLONG_MAX 分量可区分，+build 元数据忽略，
  hotfix/patch 高于正式版。Token 存储读取加锁；
  兜底入口标志原子化。

- **1.5.25-beta.21** — EN: Segment titles no longer carry
  badge counts ("Installed (1)" read oddly and truncated);
  the total still badges the host tab. Bottom content
  inset in native/overlay modes now measures the maximum
  overlap over every visible tab bar (the first found
  could be a stale bar) plus 12pt clearance, so the last
  row rests clear of the floating tab bar. Settings:
  Check Updates moved onto the header card's right side
  (Update pill when a newer build exists, Checking… while
  checking); the separate Check row is gone and the header
  card is tighter. Entry Mode is now Sources Overlay by
  default (no longer experimental; Native Tab and Replace
  Sources options removed, old values migrate to Overlay)
  plus a Sources Overlay + Hide Tweaks variant that hides
  LiveContainer's Tweaks tab and restores it on switch
  back. Settings regrouped from seven sections to six
  (plugin Beta channel + release notes moved into Update
  Checks) with compact spacing: tighter section headers,
  footers, cell margins and header card.
- **1.5.25-beta.21**：段选标题不再带角标计数
  （「Installed (1)」看着怪且会截断）；总数仍挂宿主
  标签。原生/覆盖模式底部 inset 改为取所有可见
  tab bar 的最大重叠（先找到的可能是旧 bar）再加
  12pt 间距，最后一行不再压在悬浮标签栏下。设置页：
  「检查更新」移到头部卡片右侧（有新版时变 Update，
  检查中显示 Checking…），删掉单独的检查行，头部卡
  更紧凑。入口方式改为默认覆盖软件源页（去掉实验
  标记；删除原生标签页与替换软件源两项，旧值自动
  迁移），新增「覆盖软件源页+隐藏模块」，隐藏
  LiveContainer 的模块标签，切回时恢复。设置页由七组
  并为六组（插件 Beta 通道与更新日志并入更新检查），
  组头、组尾、行边距与头部卡间距全面收紧。

- **1.5.25-beta.20** — EN: New experimental Entry Mode,
  Sources Overlay (Settings → Interface → Entry Mode).
  No tab is injected and no selection is redirected: the
  plugin page covers LiveContainer's own Sources page as
  a child view controller, so LiveContainer keeps owning
  tab selection and foreground return cannot flash Apps.
  The native Sources nav buttons/search are hidden while
  covered and restored when switching modes; the update
  badge rides the native Sources tab. If no Sources page
  exists (secondary LiveContainer), the dock fallback
  button is the entry. Native Tab and Replace Sources
  are unchanged.
- **1.5.25-beta.20**：新增实验入口方式「覆盖软件源页」
  （设置 → 界面 → 入口方式）。不注入标签、不劫持选中：
  插件页面作为子控制器覆盖 LiveContainer 自身的软件源
  页，标签选中完全由 LiveContainer 管理，回前台不再闪
  Apps。覆盖期间隐藏原生软件源页导航按钮/搜索，切走
  模式时原样恢复；更新角标挂在原生软件源标签上。没有
  软件源页时（副 LiveContainer）用 dock 备用按钮进入。
  原生标签页 / 替换软件源模式不变。

- **1.5.25-beta.19** — EN: Tweaks native-root search header
  now sets an explicit tableHeaderView frame (60pt) and the
  first section header gets its own 34pt band; "Global
  Tweaks" no longer overlaps the search row. Add Source
  sheet presents async without the snapshot backdrop
  (present/cancel stutter). Foreground flash: selection
  re-asserts after setTabs: even when augmentation was a
  no-op, a new host takes over during the guard window,
  and skip reasons are logged. Was-selected persists
  across process kill; augmented-nil reasons logged.
- **1.5.25-beta.19**：Tweaks 原生根页搜索头显式设置
  tableHeaderView frame（60pt），首个 section 标题有
  独立 34pt 高度，「Global Tweaks」不再与搜索框重叠。
  添加源弹窗改为异步呈现且不钉快照背板（弹出/取消卡顿）。
  回前台闪烁：setTabs: 后即使未注入也重选 Update，
  guard 窗口内新宿主可接管，跳过原因记日志。
  wasSelected 持久化（进程被杀可恢复），注入 nil 原因记日志。

- **1.5.25-beta.18** — EN: Diagnostics setTabs IMP log now
  lists only setTabs:/setTabs:animated: overrides (it reused
  the full selection-override list). Internal-sheet
  detection recurses the whole native container subtree
  instead of 2 levels, so deeper presenters no longer read
  as external modals. PageSheet ignores
  definesPresentationContext, so sheets from the native tab
  now pin a dimmed snapshot of the Update page under the
  sheet; the exposed area above it can no longer show the
  host Apps page after a SwiftUI rebuild.
- **1.5.25-beta.18**：诊断日志 setTabs IMP 只列
  setTabs:/setTabs:animated: 覆写（之前复用了全部
  selection 覆写列表）。内部 sheet 检测改为递归整个
  原生容器子树（之前只扫 2 层），深层 presenter 不再
  被误判外部弹窗。PageSheet 忽略
  definesPresentationContext，原生 tab 内 sheet 现在
  在其下钉一张 Update 页的暗化快照，sheet 上方露底
  不再会因 SwiftUI 重建露出宿主 Apps 页。

- **1.5.25-beta.17** — EN: Foreground selection guard no
  longer self-defeats: it uses its own armed flag instead
  of the background record that DidBecomeActive clears, so
  setter-level interception stays live for the whole 1s
  window after activation. Sync re-assert also stands down
  during install handoff (badge poll pending) instead of
  pulling selection back to Update over the install UI.
  Host tab rebuilds (ours=0) now inject and reselect our
  tab synchronously inside setTabs:, including when the
  SwiftUI host subclass overrides setTabs: without super;
  diagnostics log the setTabs IMP-owning class.
- **1.5.25-beta.17**：回前台选中保护不再自毁：改用独立
  armed 标志，不再依赖 DidBecomeActive 会清掉的后台记录，
  激活后整个 1 秒窗口内 setter 级拦截持续有效。安装交接
  期间（badge 轮询中）sync 也不再把选中拉回 Update 压住
  安装界面。宿主重建 tab 列表（ours=0）时在 setTabs: 内
  同步注入并重新选中，包括 SwiftUI 宿主子类覆写 setTabs:
  不调 super 的情况；诊断日志记录 setTabs IMP 所属类。

- **1.5.25-beta.16** — EN: Sheets presented from inside the
  native Update tab (download card, install confirm, Add
  Source) no longer clear selection protection: internal
  sheets keep Update selected behind them, only external
  modals (floating-entry manager, host sheets) release it.
  Fixes sheet backgrounds dropping to the host Apps page
  when SwiftUI rebuilt underneath a sheet.
- **1.5.25-beta.16**：原生 Update 页内弹出的 sheet（下载
  卡片、安装确认、添加软件源）不再清掉选中保护：内部
  sheet 期间 Update 保持选中，只有外部弹窗（悬浮入口
  管理器、宿主 sheet）才释放。修复 SwiftUI 在 sheet 下
  重建时背景掉回宿主 Apps 页。

- **1.5.25-beta.15** — EN: Foreground flash fix, round 2:
  selection guard is continuous for its 1s window (SwiftUI
  writes selection twice; one-shot let the second write land
  on Apps), arms at scene-level foreground/background and
  re-arms on DidBecomeActive, and hooks selection setters on
  the actual host class chain when a subclass overrides them
  without calling super (host class + overrides logged once
  to diagnostics). A real user tap still cancels instantly.
  Tweaks native root gets a search row with "+" beside it,
  aligned with Sources (search filters tweaks/folders); the
  switcher-row "+" is gone. All sheets/alerts present from
  the native container in native mode, so sheet backgrounds
  show the Update page instead of the host Apps page.
  Tweak download ring is the same fixed ring as app
  downloads (fixed quarter arc, no spin).
- **1.5.25-beta.15**：回前台闪 Apps 第二轮修复：选中保护
  在 1 秒窗口内持续拦截（SwiftUI 连写两次选中，一次性保护
  放过了第二次）；scene 级前台/后台即布防，DidBecomeActive
  兜底续期；宿主子类覆写选中 setter 且不调 super 时直接
  hook 子类（宿主类与覆写清单记入诊断日志一次）。用户真点
  仍立即取消保护。Tweaks 原生根页新增搜索行、「+」在搜索
  旁，与 Sources 对齐（搜索过滤插件/文件夹）；段选行「+」
  移除。原生模式所有 sheet/弹窗改从原生容器呈现，背景
  显示 Update 页，不再透出宿主 Apps 页。Tweak 下载环与
  App 下载环一致（固定四分之一弧，不旋转）。

- **1.5.25-beta.14** — EN: Review fixes: Tweaks "+" menu
  builds lazily (was nil when Tweaks was not the initial
  page); badge sync types the native page container by its
  protocol, not UITabBarController; foreground selection
  guard is one-shot / 1s (user tap or deep link after the
  reset is never redirected) and no longer disabled by a
  pending badge refresh; collapsing backdrop fades during
  pull-to-refresh overscroll so the spinner shows; page
  container emits selectedIndex KVO on reset.
- **1.5.25-beta.14**：Review 修复：Tweaks「+」菜单懒构造
  （初始页不是 Tweaks 时原为 nil）；角标同步按协议类型
  处理原生页面容器；前台选中保护改一次性/1 秒（重置后
  用户点按/深链不再被重定向），且不再被待刷新角标禁用；
  下拉刷新过滚时背板淡出露出 spinner；页面容器重置
  selectedIndex 发 KVO。

- **1.5.25-beta.13** — EN: Native mode pages now live in a
  plain page container (only the selected page's view is in
  the hierarchy; the nested hidden-bar tab controller ghosted
  stale pages on foreground return and segment switch).
  Collapsing-header backdrop is solid grouped color instead
  of blur material (no stale blur snapshot, no gray band
  split from the page in dark mode). Tweaks "+" moved into
  the segmented-switcher row. Foreground return no longer
  flashes the Apps page: host selection resets during the
  foreground guard window are redirected to the Update tab
  synchronously.
- **1.5.25-beta.13**：原生模式页面改普通页面容器（只有
  选中页视图在层级里；嵌套隐藏底栏的 tab controller
  会在回前台/切页时残影）。折叠头背板改实色分组背景
  （无模糊快照残影，深色下不再与页面背景割裂）。
  Tweaks「+」移到段选行。回前台不再闪 Apps 页：前台
  保护窗口内宿主选中重置同步重定向回 Update 标签。

- **1.5.25-beta.12** — EN: UI ghosting fixes from device
  videos: blur backdrop behind the collapsing pill header
  (content no longer shows through the gaps), opaque
  navigation bars and page backgrounds, non-selected page
  views removed on segment switch, forced redraw on
  returning from background (pages and sheets), solid
  sheet background re-applied on foreground. Native mode:
  empty navigation bar hidden on root pages (no blank row
  above search); search moves into the header stack, with
  the Sources "+" beside it and the Tweaks "+" menu in the
  header area; bottom content inset now covers the
  floating host tab bar.
- **1.5.25-beta.12**：修复真机视频里的 UI 残影：折叠
  胶囊头加毛玻璃背板（内容不再从间隙透出）、导航栏与
  页面背景不透明、段选切换移除非选中页视图、回前台
  强制重绘（页面与 sheet）、sheet 回前台重刷实色背景。
  原生模式：根页隐藏空导航栏（搜索框上方不再有大空白）；
  搜索移入头部栈，软件源「+」在搜索旁、模块「+」菜单
  在头部区；底部内容 inset 覆盖悬浮宿主 tab bar。

- **1.5.25-beta.11** — EN: Floating button removed; the
  native tab is the only entry. Entry Mode is now Native
  Tab / Replace Sources + Hide Tweaks (experimental);
  legacy floating settings migrate to Native Tab. Replace
  Sources now also removes LiveContainer's Tweaks tab
  (Update / Apps / Settings, 3 tabs); switching back to
  Native Tab restores Sources and Tweaks, and a failed
  replacement falls back to the plain fifth tab. If
  native-tab injection is not rendered, the dock fallback
  (and long-press tab bar) remain so there is no dead
  end. Native root pages drop the X / title / refresh
  header row (segmented switcher names the page;
  pull-to-refresh stays). Hardening: token/API-key
  plaintext fallback (Keychain unavailable) is now
  labelled "Saved (not in Keychain)" in settings instead
  of silent; host private-selector calls gained
  exception guards; builds compile with -Wall -Wextra; build/test scripts surface warnings, clean temp files, and only emit CI annotations in CI. Fixes: first-run onboarding no longer suppressed by automatic entry-mode migration; teardown restores selection after installing restored tabs; fallback-source tried/disabled keys use the same canonical space as candidates; Settings marks fallback entry; steady-state overlay polling backs off to 1Hz.
- **1.5.25-beta.11**：去掉悬浮按钮，原生标签页为唯一入口。
  「入口方式」只剩原生标签页 / 替换软件源+隐藏模块（实验）；
  旧悬浮设置自动迁移到原生标签页。替换软件源同时去掉
  LiveContainer 的「模块」标签（更新 / App / 设置，共 3 个
  标签）；切回原生标签页恢复软件源和模块，替换失败回退
  普通第五标签。原生注入未显示时保留停靠入口（及长按
  底栏），不留死胡同。原生根页去掉 X / 标题 / 刷新行
  （段选已标明页面，下拉刷新保留）。加固：钥匙串不可用时
  Token/API Key 明文回退在设置里标「已保存（未存入钥匙串）」，
  不再静默；宿主私有选择器调用加异常守卫；编译开
  -Wall -Wextra。修复：入口迁移不再误 suppress 首次引导；拆除时先装回标签再恢复选中；备用源已试/禁用 key 与候选统一规范化；设置里标注备用入口；稳定态轮询降到 1Hz。

- **1.5.25-beta.10** — EN: Native Tab UI rewritten: the
  plugin's inner tab bar is gone in native mode (no double
  bottom bar); Installed / Sources / Tweaks / Settings
  switch via a top segmented control with badge counts in
  the titles, and content pins to the host safe area.
  Floating/sheet entry unchanged. Floating button and
  Native Tab are mutually exclusive: the pill hides while
  the native tab is rendered; if injection fails the dock
  fallback (and pill) remain so there is no dead end.
  Entry Mode picker (Floating / Native Tab / Replace
  Sources experimental) replaces the separate toggles,
  mutually exclusive by design, migrating old settings.
  Replace Sources puts Update in the Sources slot keeping
  4 tabs; switching away restores Sources, and a failed
  replacement falls back to the plain fifth tab.
- **1.5.25-beta.10**：原生标签页界面重写：原生模式去掉
  插件内层底栏（不再双层 tab bar），已安装 / 软件源 /
  插件 / 设置改顶部段选切换（角标数在标题里），内容区
  贴宿主 safe area。悬浮/sheet 入口不变。悬浮按钮与原生标签互斥：原生
  标签实际显示时悬浮按钮隐藏；注入失败时保留停靠入口
  （及悬浮按钮），不留死胡同。「入口方式」单选（悬浮按钮 /
  原生标签页 / 替换软件源（实验））替代分开的开关，天然互斥，
  自动迁移旧设置。替换软件源让「更新」占软件源位置共 4 个
  标签；切走恢复软件源，替换失败回退普通第五标签。

- **1.5.25-beta.9** — EN: Native Tab root cause found from
  device diagnostics: LiveContainer's SwiftUI
  UIKitTabBarController reports viewControllers == [] with
  four real tab-bar items, so the host scored -1 and no tab
  was ever added (beta.6-8). Known titles are now counted
  from tab-bar items / UITab titles directly, a vc==0 host
  is accepted, and the Update tab is injected as a real
  iOS 18+ UITab (setTabs: augmentation, identifier-matched,
  badge on the tab) instead of a view controller. When
  UITab injection is unavailable or the tab is not visibly
  rendered, a docked Update button above the host tab bar
  toggles the plugin embedded over the host page instead;
  it hides under modals, outside the host UI, and when the
  real tab is present. Scene lookup falls back to any
  connected scene with windows. Plugin self-update checks
  are throttled in memory (no per-second check/log spam)
  and the same version is never reported as newer.
  Device verification pending. Review fixes: real-tab
  visibility requires the tab rendered in tabBar.items,
  apply readback prevents false strip counting, canonical
  title counting in the setTabs path.
- **1.5.25-beta.9**：真机诊断定位原生标签根因：
  LiveContainer 的 SwiftUI UIKitTabBarController 的
  viewControllers 为空、tabBar items 有 4 个真实标签，
  宿主评分 -1 被拒，beta.6-8 从未加上标签。现在已知
  标题直接从 tabBar items / UITab 标题计数，接受 vc=0
  宿主，并以 iOS 18+ 真 UITab 注入「更新」标签
  （setTabs: 追加、identifier 匹配、角标在标签上）。
  UITab 注入不可用或标签未实际渲染时，标签栏上方显示
  停靠「更新」按钮，点按在宿主页上嵌入打开插件；
  模态窗下、宿主 UI 外、真标签已出现时自动隐藏。
  Scene 查找回退到任意带窗口的已连接 scene。
  插件自更新检查加内存节流（不再每秒刷检查/日志），
  同版本永不报「有新版」。真机验证待确认。Review 修复：
  真标签可见须在 tabBar.items 实际渲染，apply 回读防
  误计 strip，setTabs 路径 canonical 标题计数。

- **1.5.25-beta.8** — EN: Native Tab host detection widened
  after beta.7 still showed no fifth tab on device: candidates
  are also found through the view hierarchy (tab bar responder
  chain) and the selected hosting controller, and a
  structurally valid 2-4 tab host bar is accepted even when
  SwiftUI tab titles are unreadable. Throttled diagnostics now
  log candidate counts, known-title counts, tab counts and
  tab-bar item titles so a remaining failure is diagnosable
  from the exported log. Strip breaker is 8 strips/10s and
  counts only strips observed missing at tick time — a host
  rebuild the setter successfully augments is not a strip;
  backoff resets after 60s continuously present. The setter
  swizzle is gated off while Native Tab is disabled (atomic
  gate). A sustained host rebuild storm (>=6/s for 10s) trips
  the same breaker even though each re-add is invisible
  between ticks; normal refreshes never count. First setter
  adoption also accepts a shallow 2-3 tab host with unreadable
  titles.
  Device verification pending.
- **1.5.25-beta.8**：beta.7 真机仍无第五个标签后，扩大原生
  标签宿主识别：候选也经视图层级（tab bar 响应链）与当前
  hosting controller 查找；结构合法的 2-4 标签宿主栏即使
  SwiftUI 标签标题读不到也接受。限流诊断日志记录候选数、
  已知标题数、标签数与 tabBar item 标题，剩余失败可从
  导出日志定位。熔断为 10 秒内 8 次；持续重建风暴
  （10 秒内达到 6 次/秒）同样熔断，正常刷新不计。
  浅层 2-3 标签且标题不可读的宿主也可首次接管。
  真机验证待确认。

- **1.5.25-beta.7** — EN: Native Tab host detection (device: still no tab): host
  detection now reads child-controller titles and the shipped
  English/Chinese tab titles (not only tab-bar item titles),
  our tab is appended inside the host's viewControllers setter
  so a SwiftUI reset cannot strip it, and the strip breaker
  retries with 30-240s backoff instead of giving up for the
  session.
- **1.5.25-beta.7**：原生标签宿主识别（真机仍未出现）：宿主识别改读子控制器
  标题与中英文标签名（不再只看 tabBar item 标题），在宿主
  viewControllers setter 内追加我们的标签，SwiftUI 重置剥不掉；
  熔断改为 30-240 秒退避重试，不再本会话放弃。

- **1.5.25-beta.6** — EN: Optional Native Tab (Settings →
  Interface, off by default): adds an Update tab to
  LiveContainer's own tab bar with the full plugin UI in its own
  safe area; the floating button stays either way.
- **1.5.25-beta.6**：可选原生标签页（设置 → 界面，默认关）：
  在 LiveContainer 自身标签栏加一个「更新」标签，插件完整界面
  在自己的安全区内显示；悬浮按钮照常保留。
- **1.5.25-beta.6** — EN: Native Tab hardening: install from the
  tab hands off directly and switches back to a LiveContainer
  tab; selection re-assert expires after 1.5s so programmatic /
  VoiceOver switches win; no modal stacking over the tab; turning
  it off fully cleans up; if LiveContainer keeps stripping the
  tab (4× in 10s) it gives up for the session and keeps the
  floating button; a host growing to five tabs removes ours
  instead of hiding it; language changes refresh the tab too.
  Config backup/restore now actually carries Boolean toggles
  (Native Tab, Beta Channel, Fallback Source, Multi-Thread
  Download, Update Alerts) instead of dropping them.
- **1.5.25-beta.6**：原生标签页加固：从标签内安装直接交接并
  切回 LiveContainer 标签；选中重申 1.5 秒后过期，程序化 /
  VoiceOver 切换优先；标签之上不再叠模态窗；关闭时彻底清理；
  LiveContainer 反复剥离标签（10 秒内 4 次）则本会话放弃原生
  标签、保留悬浮按钮；宿主涨到 5 个标签时移除我们的标签而非
  隐藏；切换语言同步刷新原生标签。配置备份/恢复现在真正带上
  布尔开关（原生标签、Beta 通道、备用源、多线程下载、更新
  提醒），不再丢弃。

- **1.5.25-beta.5** — EN: When a release tag differs from the
  installed IPA version, the detail header, Installed/Browse
  lists and grid now show the actual version with the tag,
  e.g. "Up to date: 1.1.5 (v1.2.7)"; a build-only difference
  shows the actual build too.
- **1.5.25-beta.5** — EN: Faster tab switching with large
  sources: alias matching is indexed per snapshot instead of
  rescanning the whole library for every listing, and the
  index invalidates when bindings/aliases change. Indexes
  for the last few snapshots stay cached (LRU), so switching
  back and forth between tabs no longer rebuilds them, and
  the display signature is cached per snapshot too.
- **1.5.25-beta.5**：大源切换标签更快：alias 匹配按快照建索引，
  不再为每条 listing 重扫整个库；绑定/alias 变化时索引失效重建。
  最近几个快照的索引 LRU 缓存，标签来回切换不再重建；显示签名
  也按快照缓存。
- **1.5.25-beta.5**：发布标签与已安装 IPA 版本不一致时，详情页、
  已安装/浏览列表与网格显示实际版本加标签，如「已是最新版本
  1.1.5 (v1.2.7)」；仅 build 不一致时也显示实际 build。

- **1.5.25-beta.4** — EN: A GitHub source whose declared bundle
  ID is unknown (name-based suggestion failed) now matches the
  app it installed: the recorded release alias proves the origin,
  and a proven install also persists an app binding actual
  bundle -> repo. Previously such an app showed "No matching
  source" with an empty version history after install (#32).
- **1.5.25-beta.4**：声明 bundle ID 未知（名称猜测失败）的
  GitHub 源现在能匹配它安装的应用：已记录的版本 alias 证明
  来源，证明安装成功时还会持久化实际 bundle -> 仓库的应用
  绑定。此前这类应用安装后显示「未匹配软件源」、版本历史为
  空（#32）。
- **1.5.25-beta.4** — EN: Keep 0 deletes a finished install's
  archive immediately even when success is not proven (dontSign,
  signing failure) or attribution is ambiguous; previously the
  unexpired-handoff exemption plus the 30-minute grace stranded
  a just-installed archive in Download Manager. Prune now logs
  why a keep-0 archive was kept (backup / handoff / pending
  outcome). Keep 0 is now unconditional: no mtime grace, no
  matching requirement — launch / foreground / Download
  Manager open deletes every archive except a designated
  backup, an install still in progress, and a pending
  background-download confirm not yet tapped, and never the
  archive whose install confirm card is on screen.
- **1.5.25-beta.4**：保留 0 份时，安装已结束的归档立即删除，
  即使未证明成功（dontSign、签名失败）或归因有歧义；此前未过期
  交接豁免加 30 分钟宽限会让刚安装的归档滞留在下载管理。清理
  现在会记录保留原因（备份/交接/待确认）。保留 0 份改为无条件
  清理：无宽限、无匹配要求，启动/回前台/打开下载管理即删全部
  归档，仅豁免指定备份、安装进行中、未点通知的后台下载确认，
  以及确认卡还在屏上的那份归档。

- **1.5.25-beta.4** — EN: Alias attribution hardened: reverse
  matching is GitHub-only (a JSON source key shared by every
  listing no longer matches them all), picks only the most
  recent repo, and survives upgrade/rollback version changes.
  Auto-binding only fires when the declared bundle is
  nil/mismatched, is marked auto so a later proven official
  repo can repoint it (manual links never move), and Unlink
  now sticks via a tombstone until an explicit Link. Existing
  installs self-heal from archive provenance. Keep-0 pruning
  gained in-flight/alias-pending exemptions, pending-confirm
  precedence, handed-archive protection through the
  attribution window, delete-failure retry, and honest copy:
  keep 0 deletes uninstalled archives too.
- **1.5.25-beta.4**：alias 归因加固：反向匹配仅限 GitHub（JSON
  源 key 被全部条目共享，不再全匹配），只取最近的仓库，且不随
  升级/回滚版本变化失效。自动绑定仅在声明 bundle 为空/不匹配
  时触发并标记 auto，后续证明的官方仓库可改指（手动链接永不
  移动）；解除关联以 tombstone 生效至显式重新链接。已有安装
  可由归档来源自愈。保留 0 清理新增 in-flight/alias 待记录
  豁免、待确认优先、交接归档保护至归因窗口、删除失败重试，
  文案如实说明保留 0 时未安装归档同样删除。

- **1.5.25-beta.3** — EN: Keep 0 now really retains none: any
  archive that is not a designated backup, a protected handoff,
  the just-downloaded file, or referenced by an unexpired
  pending background-download confirm is pruned, not only one
  strictly matching the installed copy — an older-version,
  not-installed or identity-mismatched residual no longer
  strands in Download Manager. A just-downloaded archive gets
  a 30-minute grace so a foreground install confirm still on
  screen keeps its IPA.
- **1.5.25-beta.3**：保留 0 份现在真的不保留：除指定备份、受保护
  交接、刚下载的文件和未过期后台下载确认引用的归档外，其余归档
  全部清理，不再只删与已安装版本严格匹配的那份——旧版本、未安装
  或身份不一致的残留不再滞留在下载管理。刚下载的归档有 30 分钟
  宽限，前台安装确认卡还在时不会被删。

- **1.5.25-beta.2** — EN: Keep-0 cleanup now also runs on launch,
  foreground and opening Download Manager, so an archive that was
  installed and confirmed before upgrading (no handoff or
  delete-pending state left) is deleted instead of stranding
  until Keep IPAs is re-toggled (#23). Matching uses the IPA's
  actual identity and requires a proven successful install;
  designated backups and protected handoffs stay exempt.
- **1.5.25-beta.2**：保留 0 份清理现在也会在启动、回到前台和打开
  下载管理时运行，升级前已安装确认、无交接/待删状态残留的归档会
  被删除，不再要重新切换「保留 IPA」才清理（#23）。匹配按 IPA
  实际身份且须证明安装成功；指定备份与受保护交接仍豁免。

- **1.5.25-beta.1** — EN: Fix false update loop when a bound GitHub
  release tag differs from the IPA's internal version (#32): the
  installed tag-to-actual version is recorded on confirmed install
  and that release is no longer re-reported. Keep-0 archives are
  now auto-deleted after a confirmed install even when the tag and
  IPA versions differ (#23). Attribution is strict: handoffs and
  backups record the IPA's actual internal version/build, aliases
  are keyed by installed bundle + source + declared version/build
  + the exact asset, recorded only for uniquely attributed
  installs (including reinstalls from Downloads and background
  downloads), refreshed by a proven same-tag repack, and expire;
  records without an actual target fail closed. A backup whose
  update was cancelled is released once a later install of the
  app succeeds, instead of blocking keep-0 cleanup. Keep-0
  cleanup also completes when confirmation arrives after the
  30-minute protection window (retained through the grace
  window with a final boundary scan, busy deletes retry), a
  backup is only superseded by an install strictly newer than
  the backup itself, and declared "version (build)" tags key
  aliases consistently. Backup/rollback selection also compares
  the archive's actual internal version (recorded at download),
  so the installed copy is still found as the backup when its
  tag differs; the installed asset variant wins a same-tag tie
  over other variants; and a background download's confirm
  reconstructed after relaunch keeps its backup/rollback
  strictness.
- **1.5.25-beta.1**：修复绑定 GitHub 仓库标签与 IPA 实际版本不一致时
  误报更新循环（#32）；保留 0 份时确认安装后自动删除归档，不再因
  版本不一致残留在下载管理（#23）。别名按已安装 Bundle ID + 源 +
  声明版本/构建 + 具体资源记录，仅唯一归因的确认安装才记录
  （含下载管理重装与后台下载），同标签重新打包会刷新；取消更新
  后又成功安装新版时，旧备份保护自动解除，不再阻塞保留 0 份清理。
  保留 0 份时，30 分钟保护期后才确认的安装也会完成清理（宽限期内
  保留并在边界做最后一次扫描，忙碌删除会重试）；备份仅被严格更新
  的安装取代；声明的「版本 (构建)」标签别名键保持一致。备份/回滚
  选择改按归档的实际内部版本（下载时记录）比较，标签不一致时仍能
  找到已安装版本的备份副本；同标签多资源时已安装的变体优先；后台
  下载在重启后重建的确认卡保留备份/回滚严格校验。

## v1.5.24 — Follow alerts, multi-thread & background downloads / 关注提醒、多线程与后台下载

> Formal release consolidating 1.5.24-beta.1 to beta.10: language
> consistency fixes and a unified GitHub import entry (IPA source or
> tweak repo auto-detected); Tweaks Select floating action bar;
> fallback-source retry on download failure, pre-update backup with
> one-tap rollback, changelog keyword highlighting, redacted
> diagnostics export and a storage cleanup page; Follow app with
> priority update alerts; encrypted-source Unlock hardening with
> UDID-only recovery and persistence; app detail file size, download
> ring starting exactly at 12 o'clock, per-source search/sort;
> synthetic bundle-ID/size mismatch warn-and-allow for encrypted
> sources; multi-threaded Range downloads with automatic fallback;
> background downloads with completion notifications (tap to
> confirm); tweak download ring and conflict precheck; swipe
> left/right on Sources/Installed to switch source/filter.

正式版变更（经 1.5.24-beta.1 至 beta.10 迭代，最新在前）：

- **1.5.24-beta.10** — EN: Swipe left/right on the Sources
  and Installed lists to switch pills (All + each source /
  status filters), wrapping at both ends; the pill bar
  scrolls to the selection; a quick flick switches, Installed
  row swipe actions remain on drag-and-hold. 中文：源/已安装
  页面左右滑切换胶囊（全部+各源 / 状态筛选），两端循环，
  胶囊栏自动滚到选中项；快速滑动切换，已安装行滑动操作
  改为拖住触发。
- **1.5.24-beta.9** — EN: Tweak downloads and updates now use
  the same progress ring as app downloads (indeterminate
  quarter arc starting at 12 o'clock) instead of a spinner;
  tweak imports too. Enabling a tweak now warns first when it
  conflicts with an already-enabled tweak in an overlapping
  scope — same name (would inject twice) or same update
  source — with Enable Anyway / Cancel; batch enable shows
  one aggregated card. 中文：插件下载/更新改用与应用下载相同
  的进度圆圈（不确定态四分之一弧、从 12 点起弧），不再是转
  圈等待卡；插件导入同样。启用插件前新增冲突预检：与重叠
  范围内已启用的插件同名（会重复注入）或更新源相同时先
  弹窗警告，可选「仍要启用」/「取消」；批量启用合并为一
  张卡。Also: a backgrounded download's install-confirm /
  error card now presents on notification tap (foreground
  banner tap included), built fresh against the current host
  instead of auto-popping on return bound to the pre-
  background page — tapping Install on that stale card did
  nothing when the page was gone. No notification permission
  falls back to presenting in-app. 中文：后台下载完成后的
  安装确认/错误卡改为点通知（前台横幅同样）才弹出，并按
  当前页面新建，不再回到前台自动弹出且绑定后台前的旧页
  面——旧页面已消失时点「安装」毫无反应。无通知权限时回
  退为应用内直接弹出。
- **1.5.24-beta.8** — EN: Background downloads. The download
  dialog gains a Download in Background button: the card
  dismisses, the download keeps running (progress, pause and
  cancel stay in Settings > Download Manager), and completion
  or failure posts a notification; tapping it returns to the
  install confirmation. Permission is requested only on the
  first background tap. 中文：后台下载。下载弹窗新增「后台下载」
  按钮：弹窗关闭、下载继续（进度/暂停/取消在设置 > 下载管理），
  完成或失败发通知，点通知回到安装确认。通知权限只在首次点
  后台下载时请求。
- **1.5.24-beta.7** — EN: The download progress ring now
  starts exactly at 12 o'clock. The arc uses a butt line cap
  (a round cap extends half the line width before the start
  point, so the tail poked counterclockwise past the top and
  the ring never read as starting at zero); roundness at the
  leading end is a dot centred on the arc end, spinning with
  the indeterminate arc. 0% is an empty ring, progress sweeps
  clockwise from the top. 中文：下载进度圆圈现在严格从 12 点
  方向起弧。圆弧改用平头线帽（圆头线帽会越过起点半个线宽，
  尾巴逆时针探出顶部，看起来不像从 0 开始）；前端的圆头改
  为居中于弧端的圆点，不确定态旋转时一起转。0% 为空环，
  进度从顶部顺时针扫。Also: multi-threaded Range download for
  large IPAs (declared size at least 16 MB): a 1-byte probe
  proves the server honours ranges, then 8 MB chunks download
  over 4 parallel connections into one assembled file, with the
  same progress/speed/ETA, pause/resume (completed chunks
  survive relaunch), cancel, fallback-source, size/SHA-256
  validation and archive handoff as single downloads. Servers
  that reject ranges fall back to the single connection
  automatically; Settings > Downloads has the toggle (default
  on). Idea borrowed from LC-SanHeYi, independently implemented.
  中文：大 IPA（声明大小至少 16 MB）多线程 Range 下载：先用
  1 字节探针确认服务器支持 Range，再以 8 MB 分片、4 条并行
  连接下载组装；进度/速度/ETA、暂停恢复（已完成分片跨重启
  保留）、取消、备用源切换、大小/SHA-256 校验与归档交接与
  单连接一致。不支持 Range 的服务器自动回退单连接；设置 >
  下载里有开关（默认开）。思路借鉴 LC-SanHeYi，独立实现。
- **1.5.24-beta.6** — EN: Encrypted-source installs no longer
  fail with "The downloaded content does not match its source"
  when the source declares a synthetic bundle ID or a rounded
  size: an ordinary install now warns on the confirm card
  (declared vs actual bundle ID/version/size, with the actual
  bundle ID shown and used for the handoff) and proceeds on
  confirm, keeping the archive instead of deleting it and
  looping through fallback sources. A declared-size mismatch
  alone never rejects a download or archive reuse. Rollback
  and backup-guarded installs keep strict identity, declared
  SHA-256 stays a hard integrity check, and corrupt/non-IPA
  content, self-update and tweak identity checks are unchanged.
  中文：加密源声明合成 Bundle ID 或取整大小时，普通安装不再以
  「下载内容与记录的来源不一致」失败：确认卡会警告并对照显示
  声明与实际的 Bundle ID/版本/大小（实际 Bundle ID 会显示并
  用于交接），确认后继续安装，归档保留、不再删除并循环尝试
  备用源。仅大小不一致不再拒绝下载或归档复用。回滚与有备份
  保护的安装仍严格校验身份，声明的 SHA-256 仍为硬性完整性
  校验，损坏/非 IPA 内容、自更新与插件身份校验不变。
- **1.5.24-beta.5** — EN: App detail pages (Installed and
  Sources) and the Manage page now show a labeled **File Size**
  for the target/latest downloadable version (falling back to
  the latest version when nothing is downloadable), and version
  rows show a size whenever one is known: the source-declared
  size (only positive integral values are accepted; the
  canonical `size` also verifies the download, while the
  alternate `fileSize` / `downloadSize` spellings and app-level
  sizes beside `versions` are display-only),
  else the actual size of an archived IPA matching the same
  bundle ID and version/build. Unknown sizes stay hidden. The
  download progress ring now starts exactly at 12 o'clock and
  sweeps clockwise: 0% is an empty ring (no round-cap dot), the
  first progress value lands without sweeping in from a full
  ring, and the indeterminate arc also starts at the top.
  Encrypted/locked sources: the UDID entered in the Unlock
  dialog is now kept as soon as Unlock is tapped, even when
  the code fails or the blank-code check cannot confirm the
  unlock, so it no longer has to be retyped (a different UDID
  is only prefilled, never sent to already-unlocked sources,
  until an unlock actually succeeds; a malformed UDID is
  refused before anything is stored or sent); and blank-code
  recovery now also recognizes servers that drop the lock
  flag once unlocked (download URL filled, lock cleared) for
  listings without a bundle ID, so the unlocked state is
  saved instead of the source re-locking on every refresh.
  Settings → source management: tapping into a source now
  offers search and sorting (Default Order / Recently
  Updated / Name A–Z, same as Sources) for its app list, and
  the status dot and JSON/GitHub badge on source rows are
  vertically centered with the full row.
  - 文件大小：已安装 / 软件源详情页和管理页显示带标签的
    「文件大小」（目标 / 最新可下载版本，无可下载版本时为
    最新版本），版本行在已知大小时也显示。大小来源：软件源
    声明的大小（仅接受正整数；规范的 `size` 同时用于下载
    校验，`fileSize` / `downloadSize` 写法与 `versions` 旁的
    应用级大小仅用于显示），无声明时用同 Bundle ID、同版本 / 构建号的已归档
    IPA 实际大小；未知时不显示，不估算。下载进度环从
    12 点方向开始顺时针扫过：0% 为空环（无圆头端点圆点），
    首个进度值直接落位、不再从满环扫入，不确定进度弧同样
    从顶部开始。加密源：解锁对话框输入的 UDID 在点「解锁」
    时即保留，解锁码失败或留空检查未能确认时也不丢失，不再
    需要反复重输（与已存不同的 UDID 在解锁成功前仅用于预填，
    不会发送给已解锁的软件源；格式不正确的 UDID 会在保存或
    发送前被拒绝）；留空恢复检查现在也能识别解锁后去掉锁定
    标记的服务器（已填下载地址、lock 清除）对无 Bundle ID
    条目的解锁状态，解密状态会被保存，不再每次刷新重新
    锁定。设置 → 软件源管理：点进每个软件源后，其应用列表
    支持搜索和排序（默认排序 / 最近更新 / 名称 A–Z，与软件
    源页一致）；软件源行左侧状态点和右侧 JSON/GitHub 标签
    改为与整行内容垂直居中。
- **1.5.24-beta.4** — EN: Follow / priority alerts. Follow an app
  from its Installed or Sources detail page (or Manage page) to get
  exactly one priority notification naming the app and version when
  it updates, independent of the ordinary Update Alerts toggle and
  never double-counted in the ordinary notification. Follow wins
  over Ignore for notifications (badge unchanged); unmatched
  installed apps follow by bundle ID; source apps followed before
  install alert only on versions strictly newer than the follow
  baseline (respellings/downgrades do not alert), and a locked or
  otherwise undownloadable newest source version alerts once it
  becomes downloadable. Settings → Followed Apps
  manages the list; follows are in the config backup. Locked-source
  unlock recovery: leave the code blank in the Unlock dialog to
  check an already-authorized UDID without consuming a code;
  http-configured locked sources authorize/fetch via their https
  variant, and a code is never redeemed when no authorization
  could be persisted. Blank-code recovery also works when the
  source provides no (or only an http) unlock address, the
  Unlock dialog names both hosts that receive the UDID, and
  unlocked source caches are keyed to the UDID they were
  fetched for, and a configured http URL embedding ?udid=
  is fetched over https (never cleartext). Follows recorded
  under both identities of a bound app unfollow together and
  share one baseline; restoring a config backup reconciles
  follows and baselines as a pair (orphan baselines dropped,
  missing baselines seeded so the current version does not
  alert immediately). The Sources error row gains a compact
  **Retry** pill (44pt hit region) for the selected source.
  - 关注提醒：在已安装 / 软件源详情页（或管理页）关注应用，更新时发
    一条注明应用与版本的优先通知，独立于普通「更新提醒」开关，也不会
    在普通通知里重复计数。通知上关注优先于忽略（角标行为不变）；
    未匹配的已安装应用可按 Bundle ID 关注，之后有软件源匹配时提醒；
    未安装的软件源应用关注后以关注时版本为基线，只有严格新于基线的
    版本/构建号才提醒（改写拼法如 v2.0、降级不提醒），提醒后基线随之
    前进；最新源版本被锁定或暂不可下载时不提醒、也不占用去重，解锁
    可下载后同一版本再提醒。
    无 Bundle ID 的应用不提供关注入口（无稳定标识可匹配），
    LCAppUpdater 本身由插件更新检查提醒，同样不提供（聚合匹配中任一
    来源为其自身仓库即排除，镜像源不能绕过）。关注时才请求
    通知权限（后台检查永不弹窗）；权限被拒时关注仍保存，并弹卡片说明
    需在系统设置允许通知（可直接打开设置）。同一版本取消关注再关注
    不重复提醒，新版本/新构建号再次提醒；关注/取消关注不会让普通
    通知重复触发。设置 → 已关注应用可查看、左滑取消关注、全部取消
    关注（确认卡片）。关注列表与基线进配置备份，导入时校验去重
    （Bundle ID 大小写不敏感，畸形条目丢弃）；优先提醒去重记录不进
    备份，恢复备份不会吞掉本机从未提醒过的更新。锁定源解锁恢复：
    解锁弹窗中解锁码留空即可检查已授权的 UDID，不消耗解锁码；
    http 配置的锁定源改走 https 变体授权/拉取，无法保存授权时
    不会先兑换消耗解锁码；软件源没有提供解锁地址（或只有 http
    地址）时也能留空解锁码做 UDID 恢复检查，解锁弹窗会写明接收
    UDID 的两个主机，已解锁的软件源缓存按拉取所用 UDID 隔离；
    配置的 http 地址内嵌 ?udid= 时改走 https 拉取，绝不明文发送。
    同一绑定应用在两个标识下关注时，取消关注会一并移除、基线共用
    一份；恢复配置备份时关注与基线成对校准（孤儿基线丢弃、
    缺失基线以当前版本播种，不会恢复后立刻提醒当前版本）。
    软件源页选中源加载失败时，错误行右侧
    有紧凑的「重试」胶囊按钮（触控区扩展到 44pt）。
- **1.5.24-beta.3** — EN: fallback-source retry for failed app
  downloads (same bundle ID + version, up to two other configured
  sources), pre-update backup protection with one-tap rollback,
  changelog keyword highlighting, redacted diagnostics export, and
  a storage cleanup page that never deletes protected files.
  - 备用源自动切换（设置 > 软件源，默认开启）：应用
    下载失败（下载错误、下载内容与源声明不符、下载的 IPA 包名与
    源声明不一致、下载链接不受支持）时，
    自动改从其他已配置软件源重试同一 Bundle ID、同一版本，最多尝试
    2 个备用源，同一软件源与同一下载链接不重复尝试；备用下载走相同
    的下载后确认流程，确认页显示备用源的版本/构建号与来源。禁用源、
    锁定（付费）条目与已忽略应用不参与自动切换，用户主动暂停/取消
    也不触发。全部尝试失败后只显示一次错误，并注明已尝试备用源。
    软件源加载失败时，匹配与角标原本即会使用其他已启用源中的同一
    应用条目（聚合匹配），本次不改动该行为。
  - 更新前自动备份 + 一键回退。更新（或回退）前，
    若下载管理中已有当前已安装版本的 IPA，该份会被标记为更新前备份，
    在安装确认成功前不受保留份数、2 GB 上限与「清空全部下载」的自动
    清理影响（仍可单独手动删除）；确认成功后恢复普通保留规则，保留
    0 份时与已安装 IPA 一样自动删除。已安装应用无法提取为 IPA：没有
    当前版本归档时确认页会如实显示无备份，不虚构。应用更新确认页新增
    备份状态行，插件/自更新确认页同步显示「更新前会备份当前版本」。
    下载管理中低于已安装版本的归档按钮改为「回退」，应用管理页在有
    上一版本归档时新增「回退到上一版本」一行（与插件管理页同名同
    图标），点按走原有确认流程安装归档的旧版 IPA；回退前当前版本
    同样先标记备份，可再回退回来。回退不计入更新角标，也不改变
    应用的忽略状态。
  - 更新日志关键词高亮。详情页版本行、安装确认页与
    全文更新日志（原文与译文一致）中，breaking change / security /
    critical / important / warning / deprecated / fix 等英文关键词
    （大小写不敏感、整词匹配，prefix 不会误标）与破坏性 / 安全 /
    修复 / 重要 / 注意 / 警告 / 弃用等中文关键词以粗体加浅橙底色
    标出，长日志里一眼看到要紧行；链接、代码片段与代码块内的文字
    不高亮，应用简介不高亮。
  - 诊断包导出（设置 > 数据 > 导出诊断包）。点按先弹
    预览卡片列明包含内容，确认后经分享面板导出 .txt：插件/iOS/
    LiveContainer 版本与设备型号、软件源/应用/插件/下载数量、软件源
    列表（仅主机名，GitHub 为 owner/repo）、白名单设置（递归脱敏，
    源地址只留主机名）、最近 300 行日志（导出前再脱敏）。绝不包含
    GitHub Token、翻译 API Key、UDID 与解锁码：已保存的凭据值按原文
    剔除，日志中的 Token/UDID/解锁码/带凭据链接等形状一并 scrub，
    整包导出前再过一遍脱敏。「查看日志」的分享同样导出脱敏副本，
    不再分享原始日志文件（设备上查看仍为原文）。
  - 存储清理页（设置 > 数据 > 存储空间）。按类别显示
    占用：已下载 IPA、重复 IPA（同一 Bundle ID + 版本 + 大小一致，
    且两份都有归档时记录的实际 SHA-256 并一致才算重复——仅构建号
    一致或源声明的 SHA-256 不算证明；保留最新一份，受保护副本
    优先保留）、插件备份、软件源缓存、图标缓存、
    翻译缓存与其他缓存（孤立的续传数据等），总计不重复计算重复 IPA。
    每类可一键清理，清理前弹确认卡片显示将删除的数量与大小、受保护
    保留的数量与大小，清理后显示实际释放空间。待安装归档（安装交接
    30 分钟保护期内）、标记为更新前备份的归档、正在下载/已暂停的
    同版本归档与续传数据永不被批量清理删除，删除时还会按最新状态
    重新判定，确认后变为受保护的文件同样保留。清缓存只删缓存文件，
    不动设置、软件源健康状态与错误信息，下次刷新自动重建。
- **1.5.24-beta.2**：修复插件页 Select 多选工具栏被悬浮 tab bar 遮挡
  （Enable/Disable/Done 在 tab bar 下方、无法退出选择）：改为 tab bar
  上方的悬浮操作条，显示已选数量，Enable/Disable 无可变更选择时禁用；
  菜单项改名「选择以启用/禁用…」说明用途。
  审计修复：Installed/Sources 列表与网格底部留白跟随悬浮 tab bar
  高度、搜索键盘弹起时同步增高，最后一行不再被遮挡；插件页选择
  模式细节——刷新后已选数量与 Enable/Disable 状态同步更新、选择中
  禁用下拉刷新、文件夹长按在选择中不再误入管理页、无可选项时
  Select 菜单禁用、内置 TweakLoader 不再显示无效选择圈、底部操作
  条留白按实际高度（大字号下不再遮挡）；切换界面语言后，已有的
  软件源/下载/插件源错误信息按新语言重新显示，翻译截断提示补齐
  中文；翻译失败、模型列表加载失败等异步结果在有弹窗打开时排队
  显示，不再被静默丢弃。统一导入检测统一为最近 100 个 Release
  的同一窗口（添加软件源此前只看 20 个、插件页最多翻 500 个，
  会误报「没有 .ipa」并被远古资源带偏路由；检测失败仍走正常
  添加、不拦截）；含多个 .dylib 的 .deb 导入后一次提示、全部
  绑定更新源（GitHub 与链接导入一致）；重复导入插件改为下载前
  提示「已导入」，可直接检查更新/保存更新源/启用禁用副本/替换，
  不再下载完才报已存在、也不再生成启用+禁用冲突副本，资源选择
  列表标注已导入；添加软件源重复输入已添加的仓库可直接「导入
  为插件」；同时有 .ipa 和插件文件的仓库在源详情也显示「导入
  为插件」，禁用状态下该入口保留。
  审查修复：重复导入的「替换」改为替换实际匹配到的那份（改名后
  绑定的插件、禁用副本均保持原文件名与启用状态，不再生成启用
  副本）；同时有启用+禁用两份时卡片可直接替换启用副本（或删除
  禁用副本后替换），.deb 从 GitHub/链接/本地文件导入一致——
  解包后先提示再安装，绝不只更新禁用副本而让启用副本继续加载
  旧版；多选本地文件严格排队，重复提示未处理完不会导入下一个；
  替换已绑定插件同步更新登记的版本/SHA/资源名（本地替换更新
  SHA、不虚构版本），不再出现幽灵更新；下载失败、软件源解码/
  缓存提示与插件源错误在切换语言后按新语言完整重显（不再变成
  「未知错误」或丢失细节，插件源警告在语言切换重建界面后保留）；
  配置备份包含插件仓库标记，插件改名只改大小写时更新源登记
  跟随新文件名。
- **1.5.24-beta.1**：修复中英文夹杂——系统错误（NSURLError 等）此前按
  设备语言显示（如英文界面出现「似乎已断开与互联网的连接」），现按界面
  语言映射；翻译模块硬编码英文错误、系统 Done/Cancel 按钮、日期格式
  缓存旧语言一并修复。GitHub 仓库改为统一导入入口「从 GitHub 仓库
  导入」：添加软件源与插件页 + 共用同一入口，按 Releases 中的资源自动识别
  ——有 .ipa 添加为软件源，只有 .dylib/.deb 导入为插件（.deb 资源现可
  直接导入并绑定更新源），两者都有时让用户选，都没有时给出说明但仍可
  添加；已误加为软件源的插件仓库可在源详情/浏览页一键「导入为插件」（#30）。
- Beta builds are published as GitHub prereleases and are only offered to
  users who enable the beta channel in Settings (see README).

## v1.5.23 — Encrypted sources, translation, notifications / 加密源、翻译、更新通知

> EN: English-primary localization and copy audit,
> Cards layout removed, update notifications, batch auto-link, clipboard
> source import/export, Add Source sheet, per-app ignore, source health,
> swipe gestures, five recommended sources, encrypted/locked sources with
> unlock flow, source enable/disable and duplicate merging, Tweaks batch
> enable/disable with conflict/dead-source flags, GitHub-wide search
> binding, auto-check interval, token Keychain, onboarding, changelog and
> description auto-translation (bring your own key), language picker,
> unified card dialogs, download speed/ETA and pre-install IPA info,
> dark-mode solid card backgrounds, long-press copy of tweak source
> addresses.

正式版变更（经 1.5.23-beta.1 至 beta.11 迭代，最新在前）：

- **1.5.23-beta.11**：修复更新通知把 LCAppUpdater 自身重复计数
  （同时出现在「应用更新」与插件更新里）；下载完成后的安装确认页
  更新日志同样自动翻译（已配置 Key 且语言不同时），插件自更新与
  Tweaks 更新确认页一致；Restart Required 等全部剩余系统弹窗
  统一为卡片 sheet 风格（实色背景、圆角 28、并排小按钮）。

- **1.5.23-beta.10**：修复深色模式下下载卡片被系统 Liquid Glass 材质透白、
  背后页面透出的问题，下载 / 等待 / 安装确认卡片改用实色背景；
  解锁弹窗改卡片 sheet（与下载卡片同风格，UDID / 解锁码输入框、
  并排小按钮、购买入口），不再是系统弹窗的大按钮堆叠；
  Tweaks 列表与管理页长按可复制更新源地址（GitHub 复制 owner/repo，
  直链/.deb 复制 URL）。
- **1.5.23-beta.9**：下载显示速度与剩余时间（平滑采样，下载卡片与下载列表；自更新同样）；安装确认页显示 IPA 实际信息（解析包内 Info.plist：Bundle ID、版本/构建号、文件大小、最低 iOS），与源标注的 Bundle ID/版本不一致时橙色警告。
- **1.5.23-beta.8**：锁定（付费）源解锁：lock 应用显示「解锁」而非「安装」，
  输入 UDID + 解锁码兑换（unlockURL + udid/code），成功后带 UDID 刷新源并
  直接下载；源详情新增启用/禁用开关，禁用源不刷新、不浏览、不计角标；
  修复翻译设置点 Model 误弹 API Key 输入框。
  忽略改为按应用而非按版本：忽略后该应用任何新版本都不计角标、不进
  可更新筛选、不通知，取消忽略才恢复；旧版按版本忽略记录自动迁移为
  按应用忽略（旧备份恢复同样迁移）。
  更新日志翻译完整化：详情页 notes 不再 480 字截断，长日志分块翻译
  （每块 max_tokens 4096，截断自动拆半重试）；已配置 Key 且日志语言
  与界面不同时自动翻译，无需手动点，同语言不再显示翻译按钮。
  应用描述（简介与副标题）同样自动翻译：详情页与管理页打开即译，
  可切回原文，同语言不显示翻译按钮。

- **1.5.23-beta.7 审查修复**：翻译 Key 改为绑定完整 origin（协议/主机/端口/路径），
  配置恢复把同主机降级为 http 或改端口/路径时不再发送 Key；Keychain 写入失败
  时以回退存储为准，旧 Key 不再遮蔽新 Key。结果弹窗不再叠在等待/下载卡片上
  （卡片消失会连带吞掉结果），改为排队等待空闲宿主且不再 30 秒静默丢弃；
  同一插件的安装/回滚/签名/导入/自更新按目标文件/文件夹统一互斥且不超时
  放行；只改过设置的老用户不再误显首次引导；等待卡片呈现失败会明确报错；
  加密源兼容 UA 重试绕过本地缓存，避免缓存的拒绝响应被重放。
- **1.5.23-beta.7 加密源兼容请求**：部分加密源对不识别的客户端返回 appstore_v2 拒绝，自动以兼容 UA 重试一次，拿到明文/appstore 数据后正常解码。
- **1.5.23-beta.7 弹窗统一卡片化**：等待弹窗（下载/导入/签名/回滚等）改为卡片 sheet（小按钮），本插件自更新下载使用与应用下载相同的环形进度卡片；确认弹窗、选择页、下载卡片、引导页同为卡片/sheet 风格。
- **1.5.23-beta.7 更新日志翻译**：自备 API Key（Keychain 保存，按服务商分别存），服务商预设 DeepSeek / OpenAI / 通义千问 / 自定义，填 Key 后自动拉取模型列表选择；版本详情与全文更新日志有「翻译」按钮，可切回原文，译文本地缓存不重复计费。
- **1.5.23-beta.7**：首次使用引导（添加软件源 / 关联应用 / 一键更新三步，可跳过，只出现一次；老用户不显示，完成后直达软件源页）。
- **1.5.23-beta.6**：下载卡片去掉与环形重复的进度条，只保留环形进度；
  布局改居中纵向（环形放大居中，名称/详情居中其下，暂停/取消并排）。
- **1.5.23-beta.5**：加密源仅内置 keystream（移除外置导入入口与设置行）；
  推荐源 / 剪贴板导入判重修复（规范身份键，变体拼写不再重复添加）。
- **1.5.23-beta.4**：内置 keystream（应要求打包，加密源开箱解码）；
  说明性页脚全面删除；软件源胶囊只显示仓库名；设置标签精简并重组为
  七个分区；添加源弹窗紧凑化（推荐源一屏可见）；重复源按规范身份合并；
  「全部」同 Bundle ID 合并显示、详情页可选源；下载弹窗改紧凑卡片
  （环形进度 + 并排小按钮）。
- **1.5.23-beta.3**：加密源解码（appstore XOR / ysign 去签名重请求，
  当时为外置导入 keystream，beta.4 起内置、beta.5 起仅内置）；选择列表页
  替代全部 actionSheet；等待弹窗可取消；下载进度动画；Tweaks 批量
  启用/禁用、同名冲突与失效源红色提示、备份全部/从备份恢复；五个推荐
  软件源；GitHub 全网搜索关联；自动检查间隔；GitHub Token 移入钥匙串；
  全量文案审计（大小格式化中英一致等）。
- **1.5.23-beta.2**：首帧/刷新时胶囊行高度跳动修复；下载管理左滑删除/
  分享本地化与 IPA 分享；软件源长按复制地址/分享；添加源分段控件防压缩；
  详情页醒目「管理」按钮；版本列表默认最新 3 个（当前/目标固定）；
  详情头更新按钮 / 最新版卡片；搜索历史；悬浮按钮长按快速检查。
- **1.5.23-beta.1**：英文为主的本地化与文案优化；胶囊行间距收紧；
  软件源左滑/右滑手势；悬浮按钮 Liquid Glass。
- **1.5.23-beta.1 添加软件源改版**：「添加软件源」改为弹窗，分「输入」/「剪贴板」两段，
  多行文本框每行一个 JSON 软件源地址或 GitHub 仓库，可一次添加多个；
  自动检测并以数量和列表预览，重复（与已有软件源或文本内重复）和无效行
  分别计数，至少有一个新的有效软件源时「添加」才可用。
- **1.5.23-beta.1 卡片布局移除**：已安装 / 软件源页布局只剩列表 / 3 列 / 4 列网格；
  旧版保存的卡片偏好自动迁移为列表。（1.5.22 说明中的卡片布局为历史
  记录，该布局已在本开发版移除。）
- **1.5.23-beta.1 自动关联真正生效**：「未匹配软件源」筛选的「自动关联」先刷新全部
  已配置软件源（包括此前加载失败 / 尚未加载的），再按 Bundle ID 精确
  匹配批量关联；GitHub 仓库以其保存的 Bundle ID 为准（按名称猜测的不算），
  仓库尚未加载成功也可先关联、加载后生效；有歧义的应用跳过，未能加载的
  软件源单独报数。
- **1.5.23-beta.1 更新通知**：设置新增「更新通知」开关（默认关，开启时才请求通知权限）。
  应用 / 插件（Tweaks）/ 本插件三路后台检查合并为一条通知（约 3 秒防抖
  等齐整波），同一组更新不重复通知；某一路检查失败或尚未完成时不会误清
  去重记录，避免同一组更新被重复通知。
- **1.5.23-beta.1 忽略版本**：可忽略某个目标版本（左滑 / 长按 / 管理页），被忽略版本
  不计入角标、不显示在可更新筛选，出现更新版本后自动恢复；设置新增
  「已忽略版本」列表可恢复。
- **1.5.23-beta.1 软件源健康与批量导入导出**：软件源管理显示每个源的健康状态、应用
  数量与上次成功刷新，详情页显示上次成功 / 失败时间与错误；软件源列表
  可批量复制到剪贴板 / 从剪贴板导入（校验、去重、预览计数）。
- **1.5.23-beta.1 界面与无障碍修复**：已安装列表行、下载按钮（暂停 / 继续 / 重试 /
  取消）和已归档 IPA 安装按钮的 VoiceOver 标签补齐应用与来源信息；
  版本行角标（当前 / 已忽略 / 目标 / 最新）在固定 40pt 宽度内缩小字体
  显示，不再截断；上滑隐藏胶囊行在拖回、恢复或程序展开后不再误触发
  松手展开；后台角标轮询的快照去重覆盖全部渲染与目标字段，未变化时
  不再重建列表。

## v1.5.22 — UI redo, beta channel / 界面重做、测试版渠道

> EN: Four tabs (Installed / Sources / Tweaks / Settings), unified pill layouts with collapsing header, Update All removed in favor of download-then-confirm, redesigned confirm sheet, Downloads moved into Settings, opt-in beta channel for prerelease self-updates.

- **四个标签页**：已安装 / 软件源 / 插件 / 设置。原「更新」页已移除，可更新应用在「已安装」页顶部胶囊筛选查看；更新角标挂在已安装标签和悬浮按钮上，点悬浮按钮有更新时直达可更新筛选。
- **已安装 / 软件源页统一布局**：顶部胶囊筛选（已安装：全部/可更新/已是最新/未匹配；软件源：全部+各源），胶囊行右侧为排序/布局小控件；布局可选列表/3列/4列/卡片（注：卡片布局已在未发布开发版移除，见上方 Unreleased）；上滑时胶囊行动画隐藏，下滑恢复。搜索框常驻。
- **「全部更新」已移除**：逐个更新，下载完成后弹确认窗再交给 LiveContainer 安装；取消则归档保留在下载管理。安装后角标自动刷新。
- **确认窗重做**：应用图标、版本胶囊（旧 → 新）、大小·日期、更新日志卡片；应用/插件/插件自更新共用。
- **更新日志排版优化**：标题/正文字号与间距收紧，正文主色。
- **下载管理移到设置页**：「设置 → 下载」一行显示已存大小，点进管理下载与归档。
- **测试版渠道**：「设置 → 插件更新 → 接收测试版更新」开关（默认关）。打开后自更新会接收 GitHub prerelease 测试版；关闭只接收正式版。
- **设置页**：选择项改为设置式列表页；四页标题统一为 inline 样式。
- 更新仓库仍固定为 RainHuih/LCAppUpdater，不可改。

## v1.5.21 — Compact pills, tweak badge, Settings choice pages / 紧凑胶囊、插件角标、设置选择页

> EN: Source/sort/layout pills shrunk to the reference spec (fixed height,
> 13pt, no Dynamic Type), managed-tweak updates counted in the floating
> badge (count only, no red dot, Issue #26), Settings pickers become
> Settings-style choice list pages, changelog typography fixes, UI-audit
> small fixes, 44pt hit regions for compact controls.

- **胶囊紧凑化**：软件源 / 排序 / 布局胶囊按参考规格缩小（固定高度、13pt
  semibold、不跟 Dynamic Type），标题为「名称（数量）」。
- **插件更新计入角标（Issue #26）**：受管理插件的更新在启动 / 回到前台时
  后台检查（60 分钟节流），计入悬浮按钮合并角标（应用 + 插件 + 本插件，
  只显示数字、去掉红点），插件标签页角标同步。
- **设置选择页**：刷新间隔、保留份数、悬浮按钮页面等选择项改为设置式
  列表页，不再用 actionSheet。
- **更新日志排版**：版本页标题为应用名，裸标签行（如「简体中文」）在摘录中
  跳过，标题 / 正文字号与间距收紧。
- **界面小修**：汇总弹窗最多列 5 项、「已复制」截断 60 字、图标按钮补
  VoiceOver 标签、下载行最小触控高度、角标宽度自适应、日志 / 添加源页
  支持 Dynamic Type、源详情重试按钮；紧凑控件触控区扩展到 44pt
  （视觉尺寸不变）。

## v1.5.20 — Sources layouts, source pills, sorting, detail enhancements / 软件源页布局、源胶囊、排序、详情增强

> EN: Switchable Sources layouts (list / 3- / 4-column grid / cards), source pills replacing grouped sections, sorting options, richer version-history page (description, copy IPA link), browse layout/sort in config backup, source-identity and archive-provenance fixes.

- **软件源页布局可切换**：列表（默认）/ 3 列网格 / 4 列网格 / 横排卡片，点顶部「布局」菜单切换并记住选择。网格显示图标、名称、版本，点按进版本历史页安装；横排卡片带介绍文字和安装 / 更新 / 重装按钮。所有安装仍走原来的下载、归档、确认流程。
- **源胶囊替代分组折叠**：顶部一排胶囊（全部 + 每个源）点按切换只看某个源；「全部」时每个应用标注来源，同名应用来自不同源会分别列出、各自从自己的源安装。选中的源被删除后自动回到「全部」；选中源加载失败时会显示错误并可重试。
- **排序可选**：默认排序（按源、按名称，和以前一样）/ 最近更新（按最新版发布日期，无日期的排最后）/ 名称 A-Z，点顶部「排序」菜单切换并记住选择。搜索在当前胶囊和排序之上过滤，输入有防抖。
- **版本历史页增强**：源数据带应用简介时新增「简介」一节（副标题显示在顶部卡片里）；新增「复制最新版 IPA 直链」，长按某个版本行也可复制该版本的 IPA 直链或包名。版本行本来就显示日期和大小，保持不变。
- **配置备份**：备份白名单新增浏览布局与排序两项，恢复后下次打开软件源页生效；GitHub Token 仍不进备份。
- **来源身份与归档来源修复**：同名同版本但来自不同源的 IPA 不再共用归档槽位，也不会互相冒用或误删；下载链接只允许 http/https（本地 JSON 源的本地文件除外，`file://主机名/路径` 会被拒绝）；源声明的大小为 0、小数或校验值无效时不再让已下载的 IPA 永远装不上；带签名的下载链接在归档索引、暂停记录和待安装队列里只保存哈希标记，不保存明文凭据。升级后旧归档仍可查看和手动安装，第一次从新版下载时可能重新下载一份。
- 其他不变：安装确认与保留 0 份、悬浮按钮页面模式、Tweaks 状态与备份都和 1.5.19 一样；更新仓库仍固定为 RainHuih/LCAppUpdater，不可改。

## v1.5.19 — Delete after install, keep-0, floating-button pages, tweak source & backup fixes / 安装后删除、保留 0 份、悬浮按钮页面、Tweaks 更新源与备份修复

> EN: Confirmed installs release IPA delete protection immediately (Issue #23), per-app retention supports 0, floating button page modes (Apps / Sources / Both, still no full hide), rollback and source-edit state cleanup, backups follow renames and are cleaned up on delete.

- **安装完成后可立即删除 IPA（Issue #23）**：旧版交给 LiveContainer 安装后直接加 30 分钟保护，安装成功也不会解除；左滑删除被跳过时界面又没有提示，只能彻底退出重开 LiveContainer 等内存里的保护消失。现在会把安装交接（文件、包名、时间）持久化，读取 LiveContainer 为对应应用写下的 `installationDate` 确认安装完成并立即解除保护；若确实还没装完，会说明仍在保护中以及最晚何时可以重试；文件被占用、无权限、已不存在或其他删除失败也会给出对应提示。取消或失败不会确认安装；同一应用存在多个未确认交接时，安装结束后会解除手动删除保护，但不会自动删除任何一份，避免误判是哪份 IPA 触发了安装。
- **每个应用保留份数支持 0 份**：设置页「下载」可改为 0/1/2/3 份。0 份表示仅在确认安装成功且对应 IPA 不再被占用后自动删除；安装失败、取消、签名失败或暂时无法确认结果时会保留文件以便重试。确认安装成功不只看 LiveContainer 写下的安装时间，还会校验已安装主程序的签名并逐页比对代码哈希：签名损坏、重签中断或文件被改动时一律不自动删除，宁可多留一份。旧设置原样兼容，未设置时仍默认 2 份，2 GB 总量上限继续生效。
- **悬浮按钮显示页面可自定义**：设置页新增「界面与显示 → 悬浮按钮显示页面」，可选仅「App」页（默认）、仅「源」页或两页都显示，修改后立即生效。按钮仍只有一个实例；在非目标页、详情页、本插件界面或进入后台时隐藏，找不到源页时会安全回退到 App 页。仍不提供完全隐藏选项：长按底部标签栏只是备用入口，在部分机型和 LiveContainer 版本上并不可靠；长按入口继续保留。
- **回退后不再立刻显示“已是最新”**：以前回退成功只清了版本号和 SHA，但原始下载哈希缓存还在；下次保存更新源会自动把旧版哈希填回来，直链/.deb 的 HEAD 基线也没清，下一次检查可能把刚回退的旧版误判为最新。现在回退成功会清掉版本号、payload SHA、直链/.deb HEAD 基线和原始下载哈希缓存，并且不会从刚重新签名的磁盘文件回填哈希，下一次检查会重新提示更新。
- **编辑更新源不再沿用旧源的状态**：同一插件更换 GitHub 仓库/资源名、直链或来源类型时，旧源的已记录版本、安装哈希和 HEAD 基线不再带入新源；只有来源目标没变时重复保存才会保留，并且不再重复下载匹配 SHA，避免把回退后清空的状态又覆盖掉。直链/.deb 更换或新设目标后会重新匹配 SHA，并优先保留已知的原始安装包哈希：远端哈希不同就按“有更新”处理，不会把远端 SHA 误记成已安装版本；没有已知哈希时仍保留 1.5.11 的自动匹配兜底。
- **备份跟着插件走，删除不再留垃圾**：重命名插件时对应备份目录会一起改名；重命名 App 文件夹时其下所有子插件的备份树也一起迁移。删除插件或文件夹时会清理对应备份（已停用插件仍和启用版共用一份备份）。重命名遇到同名备份目录时合并保留，不覆盖已有备份；同一秒内产生的多份备份按编号排序，回退和保留份数清理都以编号最大（最新）的一份为准。迁移/清理失败只记诊断日志，不影响重命名或删除本身。
- 其他不变：IPA 下载与回退、软件源缓存、签名接口兼容、GitHub 限流退避、插件备份回退、诊断日志都保留；更新仓库仍固定为 RainHuih/LCAppUpdater，不可改。

## v1.5.18 — Fix self-update signing after LiveContainer selector rename / 修自更新签名：新版 LiveContainer 的签名接口改名了

> EN: Signing now tries the new `signFilesWithURLs:` selector first with the old ZSign name as fallback; missing signing API and missing certificate are reported separately.

- **问题**：1.5.17 的自更新在新版 LiveContainer 上一直失败，提示“没有可用的签名证书或 ZSign 接口”，即使证书已经导好了。原因是插件调用的签名接口名是旧的：LiveContainer 把 `signFilesWithZSignWithURLs:completionHandler:` 改成了 `signFilesWithURLs:completionHandler:`，插件找不到旧接口就直接认为不能签名，报错信息也误导人。
- **改法**：签名接口现在动态找：先找新名字，找不到再找旧名字（老版本 LiveContainer 还能用）；两个接口的参数一模一样，都是文件 URL 数组加一个完成回调，所以调用方式不用变。签名入口集中到一处，插件自更新和 Tweaks 页签名都走它。
- **报错分开了**：LiveContainer 根本没有提供签名接口时，提示“当前 LiveContainer 版本没有提供可用的签名接口，请更新 LiveContainer 后重试”；有接口但证书没配好时，才提示去配置证书。
- 其他不变：IPA 下载管理、源缓存、插件备份回退、诊断日志都和 1.5.17 一样；更新仓库仍固定为 RainHuih/LCAppUpdater，不可改。

## v1.5.17 — IPA download management: download, archive, roll back / IPA 下载管理：下载、归档、回退

> EN: Download-before-install with pause/resume and SHA-256/size verification, local archive (keep last 2 per app by default, 2 GB cap), reinstall/rollback from archive without re-downloading, two-phase Update All.

这一版给应用更新加了下载管理（Livebox 思路）：更新前先把 IPA 下载下来、存一份在本地，安装走本地文件，不用每次都重新下载；旧版本留着可以回退。

- **安装前先下载**：点“更新”或“安装”确认后，先下载 IPA（显示百分比、已下载/总量，可以暂停或取消），下完再交给 LiveContainer 安装。下载是落盘的，不会把整个 IPA 读进内存；GitHub 仓库来源还会按 Release 的 SHA-256 校验，JSON 源按大小校验；下到的不是 IPA（比如登录页）会直接报错不保存。
- **已下载的版本不用重复下载**：同一个版本已经下过一次，确认后直接用本地文件安装，不再发网络请求。
- **下载页**：更新页顶部新增「下载」一行（显示进行中数量和已存总量），点进去是下载页：进行中的下载可以暂停/继续/取消/重试，已下载的 IPA 显示大小和日期，可以安装或左滑删除；底部有总量和「清空全部下载」。下载页也在设置页「下载」分组里能打开。1.5.19 起，安装完成后即可左滑删除；仍在保护中或其他原因删不掉时会明确提示。
- **每个应用留最近 2 份**：已下载的 IPA 放在 `Documents/LCAppUpdaterDownloads/`（文件 App 里看得到），每个应用默认保留最近 2 个版本，总量上限 2 GB，超了自动删最旧的；保留份数可以在设置页改成 1/2/3 份（1.5.19 增加 0 份），改小会立即清理多余的。正在安装的文件不会被清理删掉。
- **应用回退**：下载页里旧版本的 IPA 点“安装”，就是回退——走 LiveContainer 自己的替换安装，不直接换 .app 文件夹。更新前不做整包快照。
- **全部更新分两步**：先逐个下载这一批的 IPA（一次一个，某个失败会跳过继续，最后汇总告诉你哪几个失败了），下完再按以前那样逐个确认安装。下载好的用本地文件装，离线也能装；全部下载都失败时不进安装流程。
- **暂停能续传**：下载中途关掉插件或 LiveContainer，下次打开已暂停的下载可以继续（不断点续传）；服务器不支持续传时，继续会从头开始下。下载页会显示每项的真实状态。
- 其他不变：源缓存、刷新间隔、插件备份回退、直链 HEAD 预检、限流退避、诊断日志都和 1.5.16 一样；更新仓库仍固定为 RainHuih/LCAppUpdater，不可改。

## v1.5.16 — Restart-prompt fixes, source cache, tweak backup/rollback, HEAD pre-check, rate-limit backoff, logs / 重启提示修复、源缓存、更新前备份回退、直链 HEAD 预检、限流退避、日志

> EN: Four restart-prompt bugs fixed, 15-minute source cache with adjustable refresh interval, pre-update tweak backups with rollback, HEAD pre-check for direct/.deb sources, GitHub rate-limit backoff, diagnostic log.

这一版修了重启提示的几个问题，给软件源加了缓存，更新插件前会先备份旧版以便回退，直链检查改成先发 HEAD 请求，GitHub 限流后会等 15 分钟再试，还加了诊断日志。

- **重启提示的 4 个 bug 修了**：① 从下往上滑关闭更新源编辑页时，重启提示会丢——现在滑动关闭也会触发；② 导入到 App 文件夹的插件，提示只弹一次的逻辑会把后面全局插件的重启提示也吃掉——现在“重启提示”和“下次启动生效提示”各算各的一次；③ 签名失败时，“要不要保存更新源”这个询问会丢——现在先显示错误，等错误弹窗关掉再问；④ 取消更新源编辑页还会把源存下来——现在取消就是取消，异步回调里会检查，不再保存。英文提示里句子之间也补了空格（以前是 "Enabled X.Please restart…"）。
- **软件源有了缓存，打开更快**：以前每次打开都要重新下载全部软件源。现在 15 分钟内再次打开直接用缓存，不重新下载；超过 15 分钟才重新下载。下拉刷新和刷新按钮仍然强制重新下载。缓存和 LiveContainer 自己的 Sources 页共用，任一边刷新过，另一边 15 分钟内也不重复下载。
- **源刷新间隔可调**：设置页“软件源”分组新增「源刷新间隔」一行：15 分钟 / 1 小时 / 8 小时 / 每次都刷新（默认 15 分钟）。改完下次检查就生效；已缓存的内容不会被清空。
- **浏览页关闭修了**：独立弹出的浏览页现在能正常关闭。
- **更新插件前先备份，可回退（Livebox 思路）**：更新插件替换文件之前，先把旧版 `.dylib` 备份一份（放在 Tweaks 文件夹外面的 `LCAppUpdaterTweakBackups` 里，不会出现在插件列表中），每个插件保留最近 3 份。插件管理页有备份时会出现「回退到上一版本」一行，点进去确认后会把备份装回去并重新签名——回退前当前版本也会先备份，所以回退本身也能再回退。回退后插件的已记录版本会清空，下次检查会重新提示更新。备份失败不影响更新（只记一条日志）。
- **直链/.deb 检查先发 HEAD 请求（Livebox 思路）**：以前每次检查直链或 .deb 更新都要把整个文件下载下来再算 SHA。现在先发一个 HEAD 请求，对比服务器返回的 ETag / Last-Modified / Content-Length 和上次记下的值：没变就直接跳过下载、不提示更新；变了才下载全文再比对。文件名里带版本号（如 `Foo_1.5.0.dylib`）时，跳过下载的情况下也能显示出版本号。服务器不给这些信息、或者 HEAD 请求失败时，仍按老办法下载全文比对——不会因为 HEAD 出问题就误报“没有更新”。
- **GitHub 限流后会等 15 分钟再试（Livebox 思路）**：以前 GitHub 返回 403/429 只显示一条消息，下次检查马上又去请求。现在遇到 429、或 403 且明确是限流时，会记下“限流到 15 分钟后”，这期间的检查不再发网络请求，直接显示“GitHub API 限流中，请 N 分钟后再试。”；有缓存的源仍用缓存显示。单纯的 403（通常是私有仓库或 Token 不对）不算限流，不会触发等待。
- **批量更新的卡住检测没做**：看过现有实现后确认不需要——应用的“全部更新”是用户一个一个确认安装的（每次都要回到插件里点继续），插件也没有批量安装，只有批量检查且每次请求都有 25–30 秒超时，不会出现单个更新卡 120 秒没进展的情况。Livebox 的检测是给它自己那种自动串行下载循环用的，上游没有这种循环，所以不加。
- **新增诊断日志**：设置页新增「诊断」分组，里面有「查看日志」。日志记在 `Caches/LCAppUpdater.log`（上限约 256 KB，满了删掉最旧的一半），记录插件更新检查、插件安装/回退结果、限流、直链 HEAD 跳过下载、源下载失败等；GitHub Token 会写成 `***`、主目录路径会写成 `~`，导出分享是安全的。日志页可以分享导出（系统分享单），也可以清空（先确认）。
- 其他不变：仓库导入、直链导入、更新弹窗瘦身、重启提示都和 1.5.15 一样；更新仓库仍固定为 RainHuih/LCAppUpdater，不可改。

## v1.5.15 — Restart prompt after import / 导入完提示重启

> EN: Importing or toggling a tweak now prompts to restart LiveContainer (global) or notes next-launch effect (per-app folder), once per page session.

- **问题**：以前从仓库、直链或文件导入新插件后，界面只静悄悄刷新一下，什么也不说；刚导入的全局插件要重启 LiveContainer 才生效，用户不知道，就以为没装上。开关插件也一样：拨一下开关只改了文件名（加/去 `.disabled`），生效同样要重启或等 App 下次启动，却没有任何提示。更新插件时一直有「需要重启」提示（带「立即重启」按钮），导入和开关却没有。
- **改法**：导入成功后和更新一样：全局插件弹「需要重启」，点「立即重启」就直接重启 LiveContainer，点「稍后」就先不重启；装到某个 App 文件夹里的插件则提示「下次启动对应 App 时生效」。开关插件后也是同一个提示（「已启用/已停用」+ 重启或下次启动）。同一个页面里不管导入还是开关几次，提示只弹一次——前面那次的重启还没做，后面的改动等同一次重启就行。提示会等「保存更新源」这一步走完再弹（点了「不用」，或者保存/取消了更新源编辑页，都会弹），不会为了重启丢了绑定更新源的机会；一次多选几个文件导入也只弹一次。
- 其他不变：仓库导入、直链导入、更新弹窗瘦身都和 1.5.14 一样。

## v1.5.14 — Import tweaks from GitHub repositories / 导入新插件支持 GitHub 仓库

> EN: Import a tweak from a GitHub repo (asset picker across release history), repo links accepted in Import from URL, optional update-source binding after import.

- **导入新插件现在可以走 GitHub 仓库**：Tweaks 页右上角 + 菜单新增「从 GitHub 仓库导入」。输入仓库名（`owner/repo`）或 GitHub 仓库链接，会列出这个仓库 Release 历史里的 `.dylib`；只有一个就直接用，有多个就点选一个，下载后校验 Mach-O、写入 Tweaks 文件夹并签名，和直链导入一样。
- **「从链接导入」也认 GitHub 仓库链接**：以前往链接框里粘 GitHub 仓库地址会报错「只支持 .dylib 和 .deb 链接。」。现在粘仓库链接会自动走仓库导入；粘 `.dylib`/`.deb` 直链还是原来的直链导入。
- **导入完顺手绑更新源**：从仓库导入后会问要不要保存更新源，点「保存」就打开更新源编辑页，仓库和资源名都已按这次导入填好；保存时把这次的 Release 版本一起记下来，所以刚导入的插件不会马上又提示“有更新”。多插件仓库（比如 `dompling/LC-SS-widget-export`）按资源名在 Release 历史里找各自的最新版。
- 其他不变：直链/.deb 导入、文件导入、更新弹窗瘦身都和 1.5.13 一样。

## v1.5.13 — Slimmer update dialogs / 更新弹窗瘦身：标题不再顶边、日志只显示一小段

> EN: Shorter tweak-update title, version line plus 3-line notes excerpt, app confirm meta merged into one line.

- **插件更新提示**：标题从 "Tweak Update Available" 缩短为 "Update Available"，不再一整行顶到弹窗边缘；正文不再把更新日志全文（最多 1500 字）按正文字号铺满整个弹窗，改成一行版本号（"1.5.12 → 1.5.13"）加最多 3 行小字灰色摘录，完整说明仍在「查看完整说明」里看。
- **应用安装/更新确认**：版本、大小、发布日期原来各占一行，改成并成一行（"2.3.1 · 40.6 MB · Oct 1, 2026"）；更新日志首行如果只有一个词（比如 "New"），不再单独占一行。交接说明（"交给 LiveContainer 安装……"）仍是小字灰色脚注。
- 其他不变：跨 Release 多插件匹配、独立管理页、自动匹配 SHA 都和 1.5.12 一样。

## v1.5.12 — Cross-release multi-tweak matching, dedicated Manage pages, reliability / 跨 Release 多插件匹配、独立管理页、可靠性与缓存优化

> EN: Tweak matching scans up to 500 releases by asset name (stable preferred over prerelease), Installed and Tweaks Manage become dedicated pages, shared release-page cache and digest verification.

- **问题**：1.5.11 只看仓库最新的 Release。有些仓库不是把多个插件放进同一个 Release，而是不同 Release 分别发布不同插件；这时旧插件会在最新 Release 里找不到自己的 `.dylib`，或者被最新 Release 里唯一的另一个 `.dylib` 顶替。
- **改法**：检查更新和保存更新源时，改为最多扫描最近 500 个 Release，按资源名在历史中找到这个插件自己的最新 Release。显式填写的资源名必须精确命中；没填时优先找与已安装文件同名的资源；整个历史只有一个不同 `.dylib` 时才自动采用，否则要求指定资源名，不再随便拿别的插件。
- **版本优先级**：同一个资源出现在多个 Release 时，优先使用最新稳定版；只有没有稳定版时才使用最新 pre-release。比如 `dompling/LC-SS-widget-export` 最新稳定版是 `LCFloatingMenu.dylib`，较早的 pre-release 里还有 `SideStoreTranslator.dylib`，现在两个插件可以各自正确检查和更新。
- **已安装页 Manage 改为独立管理页**：不再弹出拥挤的系统菜单。管理页会显示应用图标、版本、包名、更新状态和当前更新源，并分组提供更新、重装、绑定/更换/解除绑定、复制包名和卸载。绑定失效、共享应用不可卸载等状态也会直接说明；绑定或解绑后页面和已安装列表会同步刷新。
- **Tweaks 页管理也改为独立页面**：点击插件不再弹出更新/更新源/重命名/删除挤在一起的系统菜单，而是进入插件管理页；更新、检查更新、设置/编辑更新源、查看版本和文件信息、重命名、删除都分组展示。文件夹仍点击进入内容，长按改为进入文件夹管理页；列表里的更新按钮和启用开关继续保留。`TweakLoader.dylib` 显示为只读信息页，Framework 不显示更新相关操作。
- **可靠性优化**：同一仓库多个插件的批量检查会复用 60 秒内的 Release 分页，并合并同时进行的相同请求，减少 GitHub 限流；检查失败会清掉旧的“有更新”结果；更新完成时即使页面已经关闭也会清理缓存和解包目录。GitHub 更新在替换前会校验文件大小，并在 Release 提供 digest 时校验 SHA-256。
- 其他不变：直链/.deb 自动匹配 SHA、多资源选择、签名与回滚流程都和 1.5.11 一样。

## v1.5.11 — SHA auto-match after adding a link; multiple tweaks per repo / 加链接后自动匹配 SHA；一个仓库多个插件

> EN: Direct/.deb sources download once on save to record the real SHA; multi-dylib repos get asset picking / same-name matching / explicit errors, and unchanged assets no longer prompt.

- **加直链/.deb 链接后自动匹配 SHA**：以前绑了直链或 .deb 链接后，Tweaks 是拿磁盘上那个文件（导入时改过 rpath、重新签过名）的哈希去和链接里的文件比，肯定对不上，于是马上提示有更新，只能把同一个版本重装一遍才认。现在点「保存」后会先下载一次链接，把链接里那个文件的 SHA 记成已安装的 SHA，再回到列表检查——版本没变就不会再催你重装。下载失败会提示你（源已经保存了），下次检查仍可能提示更新，重装一次即可。
- **一个仓库里有多个插件**：比如一个仓库的 Release 里同时挂了两个 .dylib。以前没填资源名就默认拿第一个，很容易把另一个插件装到这个插件头上。现在分三层解决：① 保存 GitHub 更新源时如果没填资源名，会先拉一下最新 Release 的 .dylib 列表，只有一个就自动填上，有多个就让你点选；② 检查更新时，没填资源名会优先找和你这个插件同名的文件；③ 实在分不清就报错「这个 Release 里有多个 .dylib，请在更新源里指定资源名。」，不会再悄悄装错。
- **同仓库多插件不再每次全提示更新**：几个插件共用一个仓库版本号，以前仓库一发新版，所有插件都提示更新，哪怕其中某个文件根本没变。现在检查时会拿 GitHub 给的那个文件的 SHA（Release 资产自带）和你已装的 SHA 比，文件没变就不提示，只提示真正变了的那个。没有 SHA 的老 Release 还是按版本号比。
- 其他不变：自身更新、GitHub 授权区都和 1.5.10 一样。

## v1.5.10 — Self-update no longer leaves a stale tweak version / 自身更新后，Tweaks 里不再显示旧版本催更新

> EN: Self-update writes the new version and SHA into the tweak registry and clears the cached update result.

- **问题**：插件自己也在 Tweaks 列表里。走自身更新升到新版本后，Tweaks 里还是显示旧版本，还提示有更新。根因：Tweaks 显示的版本号存在 `LCAppUpdaterTweakSources` 登记表里，只有走 Tweaks 自己的安装流程才会写；自身更新是直接替换 dylib 文件，没经过 Tweaks，所以登记表里的版本一直停在旧的，Tweaks 一比就觉得有更新。
- **改法**：自身更新替换成功后，顺手把新版本号和下载包的 SHA 写进登记表，并把之前缓存的那条「有更新」结果清掉。这样 Tweaks 里显示的就是新版本，也不会再催你更新刚升好的插件。
- 其他不变：GitHub 授权区、自身更新进度、弹窗小字说明都和 1.5.9 一样。

## v1.5.9 — GitHub Access redesign / GitHub 授权区按 dompling 的设计重做

> EN: Read-only account/token status rows with dialog editing, Verify connection, and confirmed credential clearing; token storage unchanged.

- **不再有内嵌的 Token 输入框**：1.5.7/1.5.8 两轮修对齐（图标错位、图标和文字重叠）都没修利索，根子是安全输入框 + 眼睛 + 标签塞在表格行里本身就难摆。改成 dompling/LC-SS-widget-export（LCFloatingMenu 的 GitHub 访问页，AGPL，只借鉴做法，没抄代码）的做法：表格里只显示状态，编辑走弹窗。
- **状态只读显示**：「账号：RainHuih / 未配置」「Token：已保存 / 未配置」，一眼看清，不用再盯着一长串圆点猜。
- **编辑账号与 Token**：点开弹窗，两个框——账号（可选）、Token（留空保留原值）。账号是新存的，只用来核对 Token 对应的是不是这个用户；保存后 Token 不会留在弹窗里。
- **验证连接**：替代原来的「测试 Token」。有 Token 才去调 `api.github.com/user`；成功显示「连接成功，当前账号：RainHuih」，同时在行下面留一行结果；如果填了账号但 Token 对不上，就提示「Token 对应的账号与已配置账号不一致，请检查账号或 Token。」；没 Token 先提示去配置。
- **清除凭据**：替代原来的「清除 Token」，现在先弹确认框再清，账号和 Token 一起清掉，之后走匿名访问。
- **没变的地方**：Token 还是存在 LiveContainer 的 UserDefaults 里（和以前一样，没悄悄挪去钥匙串——dompling 是放钥匙串的，我们这版没动存储）；配置备份照旧不导出 Token，账号可以备份（就是个公开用户名）；「Token 说明」里补了一句账号是可选的。
- 另外顺手修了一个旧文案：Token 失效的报错之前写的是「请在源管理中重新填写」，现在改成「请在设置中重新填写」。

## v1.5.8 — Fix 1.5.7 token-row misalignment and duplicate icon / 修 1.5.7 Token 行的错位与重复图标

> EN: Token row icon uses the system cell image view (no more layoutMarginsGuide anchoring) and a lock symbol distinct from Test Token.

- **错位**：1.5.7 给 Token 行加的图标钉在 `layoutMarginsGuide.leading` 上，但这个锚点在设置页的表格里是 52pt——正好是文字起始位置，不是图标位置，所以图标和「Token」都往右跑了一大截。改法：图标改用系统 `cell.imageView`，由 UIKit 和下面几行摆在完全一样的位置；「Token」文字本来就该钉在 layoutMargins 上（52pt，和「Test Token」对齐），保持不动。真机截图实测：图标墨色起点从 52.7pt 回到 21pt，文字起点 52.3pt，和下面几行一致。
- **重复图标**：Token 行的图标从钥匙换成锁（`lock`），因为「Test Token」行已经是钥匙，两个一样分不出来。
- 其他不变：掩码短显示、自身更新进度、弹窗小字说明都和 1.5.7 一样。

## v1.5.7 — Self-update progress, dialog footnote styling, token row / 自身更新显示进度、弹窗说明小字、Token 行图标与短显示

> EN: Live self-update download percentage, smaller gray handoff footnote in install dialogs, token row icon and masked short display.

- **自身更新显示进度**：点「立即更新」后不再是一行静止的文字。下载改成带回调的下载任务，弹窗实时显示下载百分比（`正在下载 LCAppUpdater.dylib… 45%`；拿不到总大小时显示已下载字节数），下完后显示「正在校验并签名…」，直到完成。下载走和原来一样的临时会话与重定向规则，Token 只发往 api.github.com；校验（Mach-O、大小）与替换签名流程不变。
- **安装/更新弹窗的说明文字**：交接说明（「将关闭本界面并交给 LiveContainer 安装……」）现在是小一号的灰色字（正文 13pt，说明 12pt 灰），和上面的版本/大小/更新说明区分开。全部更新弹窗同样处理。如果系统不支持，自动退回原来的纯文本显示。
- **GitHub Token 行**：前面加了钥匙图标，和下面几行一致；保存后不再显示整串 Token，只显示短的掩码形式（前 4 位…后 4 位，如 `ghp_…X7k2`，实际显示为一小串圆点），点进输入框编辑时才恢复完整 Token 再保存。清空 Token 后恢复占位提示。
- 其他不变：悬浮按钮挂载方式、客 App 门禁、备份内容白名单（Token 永不进备份）都和 1.5.6 一样。插件更新（Tweaks 页）的进度弹窗这次没改，还是原来的静态提示。

## v1.5.6 — Install dialog and Settings cleanup / 安装/更新弹窗与设置页去冗余

> EN: Markdown markers stripped in confirm dialogs, bold default button, redundant Settings explanations removed behind explicit info dialogs.

- **安装/更新确认弹窗**：更新说明先去掉 Markdown 标记再显示，`## What's Changed` 这类标题不再原样出现；「将关闭本界面并交给 LiveContainer 安装」那句说明和更新说明之间空了一行，不再像更新说明的续句；「更新/安装」按钮现在是加粗的默认按钮；全新安装时不再显示 `? → 1.3.2`，直接显示版本号。全部更新弹窗同样处理。
- **设置页 GitHub 授权**：删掉了「测试 Token」行下面的说明文字和分区底部的「Token 仅用于访问 GitHub API，保存在本地。」——完整说明本来就在带 ⓘ 图标的「Token 说明」里，点开就能看；测完 Token 后结果仍显示在行下面。
- **设置页配置备份**：两行下面的说明文字删掉了。点「备份配置」先弹出说明（导出什么、Token 不包含在内），再点「导出」才打开文件选择器；点「恢复配置」同样先看说明，再点「选择文件」。
- 其他不变：悬浮按钮挂载方式、客 App 门禁、备份内容白名单（Token 永不进备份）都和 1.5.5 一样。

## v1.5.5 — Fix 1.5.4 flicker: floating button mount point / 修 1.5.4 的闪烁：悬浮按钮不再和 LCGridLayout 抢最上层

> EN: Floating button moves to the host tab-bar controller's view so it no longer fights LCGridLayout's overlay for the top layer.

- **1.5.4 的挂载点选错了**：按钮挂在「我的应用」页自己的视图里，而 LCGridLayout 的网格覆盖层也挂在同一个视图里，两个定时器（0.1 秒和 0.15 秒）轮流把各自的视图置顶，按钮就被网格盖住又露出来，一直闪烁；盖住的时候网格图标还会抢走按钮的点击。现在按钮改挂在宿主标签栏控制器的视图上，比页面高一级，结构上就在 LCGridLayout 的覆盖层之上，两个定时器不再抢同一个父视图，不会再打架。打开其他 App 时按钮照样消失（整个标签栏控制器都离屏），只在应用列表页显示。
- 按钮本身的大小、图标、拖动吸附、角标、红点都不变；客 App 门禁（`lcGuestAppId`）保持 1.5.4 的做法。

## v1.5.4 — Floating button hides with guest apps / 悬浮按钮打开其他 App 时消失，按 LCGridLayout 的方式

> EN: Button mounts in the host page instead of its own window and respects the `lcGuestAppId` guest-app gate.

- **悬浮按钮不再用独立窗口**：以前按钮挂在自己单独的窗口里（层级比正常窗口高 75），打开其他 App 时它还浮在客 App 上面。现在按 LCGridLayout 的方式，按钮直接挂在宿主「我的应用」页自己的视图里——客 App 打开时宿主页离屏，按钮自然跟着消失；回来时 0.15 秒轮询重新挂载并置顶，SwiftUI 在底下重建页面也不怕。按钮本身的大小、图标、拖动吸附、角标、红点都不变。
- **客 App 门禁补上 `lcGuestAppId`**：按 LCGridLayout 的 `LGHost()`，`NSUserDefaults.lcGuestAppId` 非空就判定为客 App 环境，不装悬浮按钮。以前只看 `guestAppInfo`，它为空时拦不住。

## v1.5.3 — Real Markdown rendering: headings and lists / 真正渲染 Markdown：标题和列表

> EN: Line-based block rendering (headings, bullet/numbered lists, paragraphs) with system inline parsing, shared by notes pages and dialogs.

- **Markdown 渲染重做**：1.5.2 直接把整段说明交给系统 Markdown 解析，但系统解析器是把标题、列表、段落结构存成 presentationIntent，文本框和标签根本不渲染它——所以标题还是正文字号、列表没有圆点、段落还粘在了一起，看着和没渲染一样。现在改成按行自己处理块结构：`##` 标题按级放大加粗、`-` 列表换成圆点并缩进、`1.` 有序列表保留编号、空行保留分段；行内的加粗、斜体、行内代码、链接仍走系统解析。完整更新说明页、版本说明预览、更新提示弹窗都用同一份渲染。

## v1.5.2 — Fix grabber overlap, Markdown notes / 修复顶部小横条压住「全部更新」按钮、更新说明渲染 Markdown

> EN: Sheet top inset so the grabber no longer covers Update All; release notes rendered as Markdown with plain-text fallback.

- **修复顶部小横条重叠**：管理器以 sheet 方式弹出时，系统的小横条（拖动把手）和导航栏的按钮挤在同一行，压住了「全部更新」按钮。现在给整个标签页加了 16pt 顶部间距，导航栏下移、小横条保留，顶部不再重叠。
- **更新说明渲染 Markdown**：更新说明（GitHub Release 内容本身就是 Markdown）以前是原样显示，`##`、`-`、`**` 这些标记都露在外面。现在完整更新说明页、版本说明预览和更新提示弹窗都用系统自带的 Markdown 解析渲染：标题、加粗、列表、链接、行内代码都正常显示；解析失败时回退到纯文本。说明预览里标题字号压到和正文一样，不会撑乱格子；Token 说明页是普通说明文字，保持纯文本不变。

## v1.5.1 — Smaller Manage, source linking, exact cache times, launch self-check, folders, config backup / 管理更小、绑定更新源、精确缓存时间、启动自检、Tweaks 新建文件夹、软件源快捷添加、配置备份

> EN: Manage capped at 4 actions, bind unmatched apps to update sources, cache times to the second, once-per-launch self-update check, fixed update repo, Tweaks New Folder, Sources + button, tab re-tap pops to root, config backup/restore (token never exported).

- **「管理」弹窗更小**：最多 4 个操作 + 取消。版本历史和复制包名移出弹窗——点行本身就能打开版本页，版本页新增「包名」一行，点它可复制包名。
- **「管理」新增绑定更新源**：没有匹配到更新源的已安装应用，可以把软件源里的应用（或手动输入的 GitHub 仓库 / JSON 源地址）绑定为它的更新源，绑定后参与更新检查；已绑定的应用可以在弹窗里更换绑定或解除绑定。绑定存在本地（`LCAppUpdaterAppBindings`），绑定的源被删后应用自动恢复未匹配状态。
- **缓存时间精确到秒**：上次刷新、源详情和每源「刷新于」都显示精确时间加相对时间，例如「11月30日 11:02:33（3分12秒前）」。
- **启动自动检查插件更新**：首次打开插件界面时自动检查一次插件自身更新（每小时最多检查一次，不弹提示）。有新版本时悬浮按钮左上角出现一个红点，设置页顶部卡片里也能看到。
- **更新仓库不可改**：设置页不再显示或编辑更新仓库，插件自更新固定使用默认仓库 `RainHuih/LCAppUpdater`（旧版本保存过的自定义仓库不再生效）。
- **设置页文字精简**：各分组的说明缩短为一行；完整的 Token 说明移到「Token 说明」详情页，Token 保存/测试/清除功能不变。
- **Tweaks 页新增「新建文件夹」**：右上角「+」菜单里，根目录可以新建文件夹（名称不能为空、不能包含 `/`、不能以 `.` 开头、不能重名）。
- **Tweaks 页「检查更新」改为图标按钮**：文字按钮改为 `arrow.clockwise` 图标，检查中仍会禁用。
- **软件源页新增「+」按钮**：右上角刷新图标旁新增添加按钮，和「源管理」里一样打开添加源流程，添加后列表自动刷新。
- **点标签页回到该页首页**：切换标签页或重复点当前标签页时，该页回到自己的首页，不再停留在之前打开的子页面（例如设置 > 源管理后切走再点回来，回到设置首页）。
- **设置页新增「配置备份」**：可以把插件的配置导出为 `LCAppUpdater.json`（通过文件 App 保存到本地或 iCloud 云盘），也可以从备份文件恢复。备份内容只有：JSON 软件源、GitHub 仓库源、插件更新源、应用绑定、语言、悬浮按钮位置；**GitHub Token 不会进备份文件**，待安装队列、缓存、原始下载哈希等临时状态也不备份。恢复时只写入白名单里的键，文件里即使有 Token 或别的键也会被忽略；不是备份文件或一项都恢复不了时会明确报错。恢复后源和绑定立即生效，语言和悬浮按钮位置在下次打开插件时生效。（1.5.17 起备份还包含下载保留份数；1.5.19 起包含悬浮按钮显示页面，恢复后立即生效；1.5.20 起包含软件源页布局与排序，恢复后下次打开软件源页生效。）

## v1.5.0 — Tighter UI, Settings redesign, Installed Manage / 界面收紧、设置页重构、已安装页「管理」

> EN: Settings header card and grouped rows, tighter list layouts, per-row Manage (update / reinstall / history / copy bundle ID / uninstall), Copilot review fixes.

- **修复设置页更新按钮重叠**：更新按钮不再放在表格行的 `accessoryView`（Auto Layout 按钮在那里会被摆到行首、盖住标题），改为放在顶部卡片里用 Auto Layout 正常布局。
- **设置页重构**：顶部新增卡片（图标 + 插件名 + 当前版本 + 更新状态一目了然，新版本时卡片右侧就是更新按钮）；三个分组——软件源、插件更新、GitHub 授权——每行带 SF Symbol 图标；Token 改为「Token + 安全输入框 + 眼睛」的一行卡片，不再留大片空白；版本号和关于信息移到卡片里，不再单独成行。所有原有功能（源管理、自更新检查/安装/更新说明、仓库编辑、Token 保存/测试/清除）保持不变。
- **三页布局收紧**：更新 / 已安装 / 软件源的行距和内边距收紧；行内不再重复显示包名和来源（详情页里都有），更新行只保留大小和发布日期，源行不再显示 URL（详情页里有完整地址）。
- **已安装页新增「管理」按钮**：每行一个「管理」按钮，点开可选择更新到新版本、重装、查看版本历史、复制包名或卸载。卸载前会确认，存在应用数据时可选择是否一并删除；共享应用不提供卸载。注意：钥匙串里的残留项无法从插件中清除（LiveContainer 的清理方法是 Swift 内部方法，插件调不到），卸载后 LiveContainer 自己的应用列表在下次打开时刷新。
- **Copilot 代码审查修复（PR #4 的 9 条）**：重定向到 `api.github.com` 时也要求 HTTPS（Token 不再可能发到明文请求）；停用/启用插件时也迁移原始下载哈希，不再误报更新；.deb 导入替换已有插件时也记录原始哈希；.deb 更新装到选中插件的实际路径（改名/停用过的插件不再装错位置）；.framework 导入时校验可执行文件名，解析符号链接并拒绝指向包外的文件；删除/重命名/停用插件时清理对应的缓存检查结果（含文件夹子项）；确认更新或安装进行中时，批量重查不会删掉正在用的解包目录；文件夹页面的检查结果即使中途返回上级页面也会保存；根页批量检查完成后，当前可见的文件夹页面也会刷新。

## v1.4.1 — Copilot review fixes / Copilot 代码审查修复

> EN: Token only sent to api.github.com, .deb hardening, update-source cache invalidation, working .framework import, folder-page check results.

- **安全**：GitHub Token 只发给 `api.github.com`，直链 / .deb 下载不再携带 Token；替换安装时也会先修 rpath（和导入一致），再校验、重命名、签名。
- **.deb**：损坏的 gzip 不再可能死循环；装包时拒绝 `TweakLoader.dylib`；已停用的插件更新后保持停用（不再在旁边多装一个启用版）；签名失败的包会明确报错，不再报“成功”。
- **更新源**：保存新源会立即丢弃旧源的缓存结果，确认更新时会校验结果是否属于当前源；导入时记录原始下载哈希，保存更新源后不再误报“有更新”。
- **.deb 检查不留垃圾**：没变化的包检查完就删掉解包临时目录；有更新的包在结果被替换/丢弃或安装完成时清理。
- **.framework 导入**：从文件导入 `.framework` 现在真的能装了（校验可执行文件是 arm64 Mach-O，整包复制、修 rpath、签名；签名失败会明确提示）。
- **插件页体验**：根页批量检查的结果在文件夹页面里也能看到；长按文件夹可以重命名或删除（点按仍是进入文件夹）。

## v1.4.0 — Tweaks management and updates / Tweaks 管理与更新

> EN: New Tweaks tab: global/per-app tweaks, enable/disable/rename/delete, per-tweak update sources (GitHub / direct / .deb) with backup and rollback, import from files or links, batch check and signing.

- **新增「插件」页（第 4 个标签）**：取代 LiveContainer 自带 Tweaks 页的全部功能。顶部是全局 Tweaks，下面按 App 分组（每个文件夹对应一个 App 的插件组）；点文件夹进入该组。行内显示文件名、大小、修改日期、启用状态和已记录的版本（未记录时显示「未知版本」）。`.framework` 也会列出，可以停用/删除，但不支持更新检查。
- **启用/停用/删除/重命名**：开关直接改名（加/去掉 `.disabled` 后缀），和 LiveContainer 的机制一致；删除前会确认；重命名文件夹时会提示使用它的 App 需要重新选择文件夹。`TweakLoader.dylib` 是 LiveContainer 自带的加载器，不参与这些操作。
- **更新源（每个插件单独设置）**：支持三种：GitHub Releases（填 owner/repo，可选资源名，默认自动选 `.dylib` 附件）、直链 `.dylib`、`.deb`。GitHub 按版本号比较；直链和 .deb 下载后按文件哈希比较。当前版本未知时，会直接提示安装最新版。更新前先确认（旧版本/哈希 → 新版本/哈希、大小），安装流程和插件自更新一样：下载 → Mach-O 校验 → 备份 → 原子替换 → 重新签名，签名失败自动回滚旧插件。
- **导入**：右上角 `+` 号可从文件 App 导入 `.dylib` / `.deb` / `.framework`，或粘贴链接导入；导入后会尝试修 rpath 并签名，从链接导入时可顺手把链接保存为该插件的更新源。
- **批量操作**：「检查更新」一次检查当前页所有已设更新源的插件；「为当前文件夹签名」对该文件夹里所有已启用的 `.dylib` 重新签名。
- **生效说明**：全局插件更新后需要重启 LiveContainer（会提供重启按钮）；App 分组里的插件更新后，下次启动对应 App 时生效，不用重启 LiveContainer。
- **.deb 限制**：只支持 `data.tar.gz` 或 `data.tar` 的 .deb，`tar.xz` / `tar.zst` 压缩的会明确报错；单个 .deb 里有多个 .dylib 时会全部装进同一文件夹，并共用同一个更新源。
- **诚实说明**：LiveContainer 自带的 Tweaks 标签页还在（插件无法在不挂钩 SwiftUI 的前提下去掉它），但本插件已覆盖它的全部功能：浏览、启用/停用、删除、导入、签名和更新。

## v1.3.1 — Restore fixed sizes, Settings cleanup / 恢复固定尺寸，清理设置页

> EN: Row pills back to fixed 68×30, badges 54×20 / 40×20, Add Source CTA 132×36; floating-button settings section removed.

- **行内操作按钮恢复固定尺寸**：安装 / 更新 / 重装按钮回到 68×30（圆角 15），类型角标 54×20、「当前」角标 40×20，添加源按钮回到 132×36；1.3.0 的自适应最小尺寸（44pt 高）已撤销。
- **设置页清理**：删掉「界面与显示 · 入口与悬浮按钮」区（长按入口诊断行、悬浮按钮说明行及底部说明）。悬浮按钮不可隐藏是产品决定，不再需要设置页展示。

## v1.3.0 — Interaction improvements / 交互改进

> EN: Floating button always on (cannot be hidden), Update All with pending queue, search, confirm-before-install, status timestamps and per-source retry, autosaving token/repo settings, source add preview, accessibility labels.

- **悬浮按钮常驻，不可隐藏（产品决定）**：1.3.0 起「应用」页的悬浮按钮没有开关、不能隐藏、也没有长按隐藏。之前关掉按钮的用户装上 1.3.0 后按钮一定会重新出现（旧开关存在 UserDefaults 里，重装 1.2.5 是清不掉的，这就是之前“重装也找不回来”的原因；1.3.0 启动时会删掉这个旧键）。
- **更新页**：新增「全部更新」按钮和搜索；列表行显示包大小、发布日期和更新说明首行；点「更新 / 安装 / 重装」前先弹确认框（版本、大小、日期、说明摘要）。
- **全部更新不断链**：批量确认后逐个交给 LiveContainer 安装；中途被打断时，未装完的会记在待安装队列里，下次打开插件顶部有横幅，点按可继续下一个。
- **状态可见**：更新 / 已安装 / 软件源页顶部都显示上次刷新时间和用缓存的源数量；源异常警告会点名是哪个源，点按直接打开该来源的详情页；每个源可单独「重试」，不用全量刷新。
- **设置**：Token 和自更新仓库改为输完即保存，不再有点「保存」才生效、关掉就丢的问题；Token 可点眼睛显示/隐藏，可「测试 Token」并显示 GitHub API 剩余额度；更新说明不再截断，可点开全文查看。
- **添加源**：先预览（源名 + 应用/版本数）再确认添加；失败时在输入框下方红字提示，不会触发全量刷新。
- **无障碍与适配**：操作按钮按标题自适应宽度（最小 44pt 高），长标题不再截断；更新/安装操作有轻触反馈，添加源、Token 测试通过有成功反馈；操作按钮有了明确的 VoiceOver 名称（“更新 XX 到 x.y.z”），与点行进入详情区分开；已安装页图标改为 `apps.iphone`。
- **备用入口**：长按 LiveContainer 底部标签栏仍可打开本插件；1.3.0 补了窗口级兜底（底部约 100pt 区域长按），即使底部栏不是标准 UITabBar 也能触发；设置页「界面与显示」会显示该入口当前是“已挂接标签栏”还是“窗口级兜底已启用”。
