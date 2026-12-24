# Release notes / 版本说明

## 1.1.3（versionCode 1000013，2026-12-24）

**中文**

- 工作区快照与回滚：抽屉新增「快照」入口，列表/手动创建/与当前工作区对比（文件清单+行级 diff）/回滚（二次确认，回滚前自动打点）/自动快照开关与保留数设置。影子仓库不碰工作区自己的 `.git`，非 git 工作区也能用。
- Git 页新增「拉取」：只做 fast-forward，脏/无上游/分叉/认证失败分别说明，不自动合并。
- 旧宿主没有新接口时提示「宿主版本过旧」，不崩溃。
- 无新权限，配对与对话协议未改。（源码版，尚未构建/提交 AGC）

**English**

- Workspace snapshots & restore: new "Snapshots" drawer entry with list, manual creation, comparison against the current workspace (file list + line diff), restore (confirmed, auto-snapshot first), and auto-snapshot/retention settings. The shadow repo never touches the workspace's own `.git`; non-git workspaces work too.
- Git page gains "Pull": fast-forward only, with plain-language explanations for dirty tree / no upstream / diverged / authentication failure; never auto-merges.
- Hosts without the new APIs show a "host too old" notice instead of crashing.
- No new permissions; pairing and chat protocol unchanged. (Source only, not yet built or submitted to AGC.)

## 1.1.2（versionCode 1000012，2026-12-23）

**中文**

- 隐私政策（中英，docs/privacy-policy.md）与首次启动同意弹窗：要点 + 完整政策链接，同意前不申请相机/麦克风/生物识别等敏感权限、不进入配对；关于页可随时查看。
- release 构建开启代码混淆；扩展页文件访问收紧（fileAccess 关闭、只放行自身目录、bridge 只能访问自己的 service）。
- 残余硬编码中文文案全部双语化；构建/签名配置清理（签名模板 + 环境变量密码）；release 包移出版本库只留 SHA256。
- 无新权限，配对与对话协议未改。

**English**

- Privacy policy (zh/en, docs/privacy-policy.md) and a first-launch consent dialog: highlights plus a link to the full policy; no camera/microphone/biometric permission is requested and pairing is not entered before consent. Available any time from About.
- Release builds now obfuscate code; extension-page file access is tightened (fileAccess off, only its own directory allowed, bridge limited to its own service).
- Remaining hard-coded Chinese UI text localized; build/signing config cleaned up (signing template + passwords from environment variables); release packages removed from version control, SHA256 records kept.
- No new permissions; pairing and chat protocol unchanged.

## 1.1.1（versionCode 1000011，2026-12-22）

**中文**

- **新用户欢迎引导**（对齐安卓 1.1.4 / 1.1.5）：首次未配对时 4 屏引导（是什么 / 安装 DSH 与必需的 WNLUO dsh-mobile-plugin 移动端插件 / 配对与常见报错 / 可选扩展包），可跳过；设置、关于、配对页可重看。
- **扩展包各页「零字节关闭」不再误判为通道故障**：凭据、连接器、终端、Agent 管理、拉群、服务器浏览器在一些中转线路上会同时显示 `preview-empty`。宿主插件在目标端口没服务时会先发一张 502 页再关管道，但部分中转会在关闭前丢掉这最后一帧，于是「没装 / 没运行」在手机上表现为零字节关闭。现在遇到零字节关闭会再开一条到宿主 localhost:1 的对照管道：对照也收不到失败页 → 显示「服务器扩展包可能未安装或未运行」+ 安装命令（`--all`，服务器浏览器页用 `--browser`）+「已安装？systemctl status dsh-companion」+ 最后才提中转截断；对照能收到失败页 → 「扩展包在运行但没有回应」+ status / restart 命令；对照握手失败 → 仍按线路故障。文案不再说「这不是没安装」；复制诊断保留原始错误。
- **关于页**：版本一行（`v1.1.1 (1000011) · 鸿蒙版`），协议另起一行小字，均居中并加水平内边距；底部长声明精简为一行提示。
- **换机同步**：配对页扫到旧手机导出的换机同步码时不再报「不是配对二维码」，直接转到「换机同步」并预填；未配对的新手机也能打开换机同步（原来会被跳回配对页；配对页新增「从旧手机导入偏好」入口）；页面写清「新手机：换机同步 → 扫码导入，只迁移偏好，不迁移配对和凭据」。导出文本去掉与 prefs 重复的顶层字段（v2），导入兼容旧格式。
- **一台电脑可配对多部手机**：引导配对屏写明，并说明可在电脑端设备列表单独解绑。
- **AI 生成内容标识（上架合规，《人工智能生成合成内容标识办法》/ GB 45438—2025）**：对话页每条 AI 回复、正在生成的回复、本轮摘要卡、旁问答案、协作群成员输出与结论、子代理消息、产物文件行、从会话打开的文件预览，旁边都持续显示「AI 生成」小标签；点「复制」、复制整段对话、长按选择复制 AI 正文后，剪贴板末尾自动附「（内容由 AI 生成）」（英文界面「(AI-generated)」），收藏的会话同样带标识；代码块的「复制」不加（避免粘进终端多一行）。产物「保存到文件」：Markdown / 纯文本 / 代码 / HTML / SVG 等能写注释的文本文件，在开头加一行 AI 生成声明（保留 BOM、#!、<?xml、<!DOCTYPE 在最前，重复保存不叠加）；图片、JSON、CSV 等写不进的，保存前弹窗提示「勿删除或隐匿 AI 生成属性，传播时注明」，确认后才保存。
- **已备案模型提示**：配对页与「模型、渠道与默认模型」页提示「建议在宿主上使用已通过国家生成式人工智能服务备案的大模型（如 DeepSeek 官方 API）」。
- **关于页「投诉举报」**：举报邮箱 qdmzhost@gmail.com（点按复制）、GitHub Issues（点按打开），受理时限；新增「AI 内容标识说明」一行。
- 未改：`E2ee.ets`、配对与对话协议。无新权限。

**English**

- **Welcome guide** for new users (Android 1.1.4 / 1.1.5 parity): 4 screens on first launch when nothing is paired (what it is / installing DSH and the required WNLUO dsh-mobile-plugin / pairing and common errors / optional extension); skippable, reopen from Settings, About or the pairing page.
- **Zero-byte closes on extension pages are no longer reported as a channel fault**: when a pipe opens and closes with no bytes, the app opens a control pipe to the host's localhost:1. If that also returns nothing, it shows "The server extension may not be installed or running" with the install command (`--all`; `--browser` on the server browser page), then "Already installed? systemctl status dsh-companion", and only then a relay-truncation note. If the control gets the host's failure page, it shows "running but not answering" with status/restart commands; if the control handshake fails it stays a channel fault. Copy diagnostics keeps the raw error.
- **About**: version on one line (`v1.1.1 (1000011) · HarmonyOS`), protocol on a smaller second line, centered with horizontal padding; the long notice at the bottom is now one short line.
- **Device sync**: scanning a device-sync code on the pairing page opens Device sync with the text prefilled instead of "not a pairing QR code"; unpaired phones can open Device sync; the page explains it only moves preferences. Export JSON v2 drops fields duplicated from prefs; import still accepts older formats.
- **One computer can pair several phones** — stated on the guide's pairing screen.
- **AI-generated content labels (store compliance)**: every AI reply in chat, the streaming reply, the turn summary card, side-question answers, group member outputs and conclusion, subagent messages, artifact rows and file previews opened from a session now show a persistent "AI-generated" tag. Copy, copy-conversation, and long-press copy of AI text append "(AI-generated)" ("（内容由 AI 生成）" in Chinese); favorited conversations carry it too. Code-block copy is left unmarked. "Save to file" adds an AI-generated notice line at the top of text files that allow comments (keeps BOM, #!, <?xml, <!DOCTYPE first; not duplicated); images, JSON, CSV and similar get a confirmation dialog before saving.
- **Filed-model hint** on the pairing page and the model/channel page: use a model that has completed China's generative AI filing (e.g. the official DeepSeek API).
- **About → Complaints & reports**: email qdmzhost@gmail.com (tap to copy), GitHub Issues (tap to open), response times; plus an "AI content labels" note.
- Unchanged: `E2ee.ets`, pairing and chat protocol. No new permissions.

## 1.1.0（versionCode 1000010，2026-12-22）

**中文**

- **扩展包页面不再满屏报错（根因修复）**：终端、凭据、连接器、服务器浏览器、Agent 管理、拉一个群等页面在 1.0.9 真机上普遍报「preview-eof：宿主没有回完整的 HTTP 响应就关闭了管道」。根因是鸿蒙 `@ohos.net.webSocket` 的 open / message / close / error 事件由系统网络栈各自投递到界面线程，**相互之间不保证顺序**；宿主在端口没服务时「写完 502 页立即关管道」、正常响应也常是「写完即关」，close 先于最后一段数据到达，旧实现见 close 就定案，把随后到的数据丢了（close 先于 open 到达时则误报「管道没有建立就被关闭」）。现在 close / error 只记下，静置 0.7 秒（期间来数据顺延）再定案，收到数据即视为已打开；回环代理同样先排空再关浏览器连接（网页版 / 终端 / 服务器浏览器白屏同源）。
- **区分「没装」与「通道不通」**：端口没服务（宿主 502 页）→ 中性提示卡「需要服务器扩展包」+ 一条主安装命令，其余安装方式折叠；通道故障按失败码分类（`preview-http-<码>` / `preview-eof` / `preview-network` / `preview-timeout` / `preview-empty` / `preview-incomplete`），黄色说明 + 原因 + 修法（中转 / nginx 需放行 WebSocket 升级等），「还没安装？」折叠。幂等请求遇管道抖动自动重试一次。
- **网页版 / 浏览器**（对齐安卓 1.0.5）：每步状态（查 /host-web → 试握预览通道 → 开本机代理 → 加载），/host-web 与通道试握各 15 秒超时，失败给错误卡（码、原因、修法、重试、复制诊断）；不再悄悄回落到必然白屏的中转拼址；本机端口与电脑 web 端口同号并尽量同时监听 ::1（Origin 校验）；只对主文档错误报错，子资源错误记入诊断；加载后 3 / 8 秒空白检测与警告条；工具栏常驻「复制诊断」（令牌已脱敏）。内置浏览器输入纯端口号或 localhost / 127.0.0.1 网址时经加密预览通道打开电脑上的端口。
- **产物文件**：抽屉 / 概览进入不再显示「缺少会话 ID」，改为全局「产物文件」页（聚合最近 12 个会话交付的产物，标注来源会话）；从会话进入仍是该会话产物。
- **默认首页改为概览**：启动与配对完成后进入「概览」（对齐安卓），配对完成清空页面栈。
- **抽屉切页不再叠影**：切页改为替换，页面栈始终保持「概览 + 当前顶层页」，旧页（含网页 / 视频等独立渲染层与回环代理）随之销毁；顶层页按返回回到概览；更深层级切页时先回概览再接力打开目标。
- **图标与关于页对齐安卓**：用安卓启动图标（靛蓝底 + 白色对话气泡「D=」）生成鸿蒙分层图标（AppScope 与 entry 的 `layered_image` 前景 / 背景）与启动页图标 `startIcon`；关于页名称与桌面图标名一致（「DSH 移动端」），版本显示 versionName + versionCode，加 AI 生成标识说明、安卓版链接，安装命令折叠。
- 未改：`E2ee.ets`、配对与对话协议。无新权限。
- 验证：沙箱无 hvigor，未本地编译。tscheck / apicheck / membercheck 零新增；harmony-test106 全部用例（含新增 test110 乱序事件 19 项）通过；预览管道拷成 TS 对真实 dsh-mobile-plugin 0.5.197 预览服务 + 真实扩展包 hub 跑通（含模拟乱序投递：旧实现复现真机报错，新实现全部通过）。构建与真机冒烟走实践中心 + 邀请测试。

**English**

- **Companion pages no longer drown in errors (root-cause fix)**: on 1.0.9 devices Terminal, Credentials, Connectors, Server browser, Agent management and Start-a-group showed "preview-eof: host closed the pipe without a complete HTTP response". HarmonyOS `@ohos.net.webSocket` delivers open / message / close / error through separate queued work items with **no ordering guarantee**; the host writes its 502 page (or a Connection: close response) and closes right away, so close often arrives before the last data and the old code settled on close and dropped it (or, with close before open, reported "pipe closed before it was established"). close / error are now recorded and settled after a 0.7 s quiet period (extended by late data), any data counts as open, and the loopback proxy drains before closing the browser socket (same root cause as the web UI / terminal / server browser blank pages).
- **"Not installed" vs "channel broken"**: a port with no service (host 502 page) shows a neutral card with one main install command, other options collapsed; channel failures are classified (`preview-http-<code>` / `preview-eof` / `preview-network` / `preview-timeout` / `preview-empty` / `preview-incomplete`) with a yellow explanation, cause and fix (relay / nginx must pass WebSocket upgrades, etc.) and a collapsed "Not installed yet?". Idempotent requests retry once on pipe hiccups.
- **Web UI / browser** (Android 1.0.5 parity): step-by-step status (/host-web → probe the preview channel → local proxy → load), 15 s timeouts for /host-web and the probe, an error card with code, cause, fix, retry and copy-diagnostics; no silent fallback to the relay URL that always rendered blank; local port equals the computer's web port and also listens on ::1 when possible (Origin check); only main-document errors fail the page, sub-resource errors go to diagnostics; blank-page check at 3 / 8 s with a warning; always-on "Copy diagnostics" (token redacted). The built-in browser opens a bare port or localhost / 127.0.0.1 URL on the computer through the encrypted preview channel.
- **Artifacts**: opening from the drawer / Overview shows a global Artifacts page (recent 12 chats, source chat labelled) instead of "missing session ID"; from a chat it still shows that chat's artifacts.
- **Overview is the default home** after launch and pairing (Android parity); pairing clears the page stack.
- **No more ghosting when switching pages from the drawer**: switching replaces the page, the stack stays "Overview + current top-level page" so the old page (with its web/video surfaces and loopback proxies) is destroyed; Back on a top-level page returns to Overview; deeper stacks return to Overview first and then open the target.
- **Icon and About aligned with Android**: HarmonyOS layered icon (AppScope and entry `layered_image` foreground/background) and `startIcon` generated from the Android launcher icon (indigo with a white "D=" chat bubble); About shows the same name as the launcher ("DSH Mobile"), versionName + versionCode, the AI-generated label note and an Android link; install commands collapsed.
- Unchanged: `E2ee.ets`, pairing and chat protocol. No new permissions.
- Verified: no hvigor in the sandbox, not compiled locally. tscheck / apicheck / membercheck show no new findings; all harmony-test106 suites pass (new test110: 19 out-of-order event cases); the preview pipe compiled to TS ran against the real dsh-mobile-plugin 0.5.197 preview service and a real companion hub, including simulated out-of-order delivery (the old code reproduces the device error, the new code passes). Build and device smoke test via DevStation + invite testing.

## 1.0.9（versionCode 1000009，2026-12-21）

**中文**

- 与安卓版界面与功能补齐：抽屉菜单全顶层页可用（☰，分组条目对齐安卓，单色字标图标，宽屏常驻），修复 1.0.8 顶部 chip 挤出标题/宿主/齿轮。
- 新增概览、用量统计、设备与连接、内置浏览器、划词入口五页；系统分享文本可直接新建会话。
- 换机同步二维码生成与扫码导入、同步券扫码配对；Git PR 列表/详情/合并；扩展卡片聊天内渲染；关于页应用市场更新检查。
- 技能/MCP/扩展/收藏/产物/换机同步六页文案中英双语齐全；收藏搜索分词加权；产物可保存到系统文件。
- 平台限制如实说明：鸿蒙手机无选字菜单划词入口（改用分享/粘贴），其余差异见 SYNC-1.0.9.md。无新权限。沙箱无 hvigor 未本地编译，构建与真机冒烟走实践中心 + 邀请测试。

**English**

- Brought to Android parity: drawer menu on every top-level page (☰, same groups/entries, monochrome glyph icons, pinned on wide screens), fixing 1.0.8's top chips pushing title/host/gear off-screen.
- New Overview, Usage, Devices & links, built-in Browser and Clip to DSH pages; system-shared text can start a session directly.
- Device-sync QR generation and scan import, sync-ticket pairing by scan; Git PR list/detail/merge; extension cards in chat; AppGallery update check on About.
- Skills/MCP/Extensions/Favorites/Artifacts/DeviceSync fully localized zh/en; tokenized weighted favorites search; artifacts save to system files.
- Platform limits stated plainly: no text-selection clip entry on HarmonyOS phones (share/paste instead); see SYNC-1.0.9.md for the rest. No new permissions. No hvigor in the sandbox; build and on-device smoke test via DevStation + invite testing.

## 1.0.8（versionCode 1000008，2026-12-21）

**中文**

- 两版 1.0.7 合并：主线（新视觉、Agent 管理、「拉一个群」、群进度，见下 1.0.7 条，未单独发布）为底，合入安卓同步线 6 个新页面——技能与 Agent 预设、MCP 服务器、扩展页宿主、收藏离线库、会话产物、换机同步。
- 入口：设置 → 工具新增五项；会话列表顶部「技能」「收藏」；聊天「更多」新增会话产物、收藏本会话对话。新入口文案中英双语；6 个新页面内部文案暂为中文。
- 未改：`E2ee.ets`、配对与对话协议。无新权限。
- 验证：合并冲突 9 处按口径解决（视觉/颜色/README 以主线为准，页面注册取并集，入口嫁接进主线结构）；新页面引用的颜色、Design token、common 符号逐项核对存在。沙箱无 hvigor，未本地编译，构建与真机冒烟走华为实践中心 + 邀请测试。

**English**

- Merges the two 1.0.7 lines: the main line (new look, agent management, start-a-group, group progress; see 1.0.7 below, never released alone) plus six Android-parity pages — skills & agent presets, MCP servers, extension pages, favorites offline library, session artifacts, device sync.
- Entries: five new rows under Settings → Tools; "Skills" / "Favorites" atop the session list; session artifacts and favorite-conversation in chat "More". New entry labels are localized; the six pages are Chinese-only internally for now.
- Unchanged: `E2ee.ets`, pairing and chat protocol. No new permissions.
- Verified: 9 merge conflicts resolved per plan (visuals/colors/README from main, page registry union, entries grafted into main structure); colors, design tokens and common symbols referenced by the new pages checked present. No hvigor in the sandbox — build and device smoke test go through Huawei DevStation and invite testing.

## 1.0.7（versionCode 1000007，2026-12-18）

**中文**

- 新视觉：全部页面换成柔和灰蓝渐变背景 + 白色圆角 24 卡片（深色同结构），新增共享组件 `components/Kit.ets`（Agent 图标、胶囊 chip、pill 下拉、二选一大卡、全宽主按钮、弹层标题、页底说明）；配色与圆角统一在 `color.json` / `Design.ets`。
- 新增 Agent 管理页、「拉一个群」底部弹层（会话列表 / Agent 管理页打开）、群进度页（成员卡、审批、最终结论、取消），中英文。
- 依赖服务器扩展包 1.0.8+ 的 agents / groups 模块（`/api/status` → `features`，安装加 `--agents`）；没装或旧版只显示安装 / 升级命令。
- 未改：`E2ee.ets`、配对与对话协议。无新权限。
- 验证：沙箱 tscheck（类型检查、ArkTS 规则、组件 API、组件成员名与内置属性冲突检查）与基线一致；Node 单测 43/43、47/47、新增 16/16（扩展包能力探测、Agent / 群解析、接口路径与请求体）；协议自检模拟 21/21。未在 DevEco / 真机编译运行。

**English**

- New look: every page now uses a soft blue-grey gradient with white 24-radius cards (same structure in dark mode); new shared components in `components/Kit.ets` (agent icon, capsule chip, pill dropdown, two-choice card, full-width primary button, sheet title, footnote); colors and radii centralised in `color.json` / `Design.ets`.
- New: Agent management page, "Start a group" bottom sheet (from the session list or the agents page), group progress page (member cards, approvals, final conclusion, cancel), in Chinese and English.
- Requires the agents / groups module of server companion 1.0.8+ (`/api/status` → `features`, install with `--agents`); without it the install / upgrade command is shown.
- Unchanged: `E2ee.ets`, pairing and chat protocol. No new permissions.
- Verified with sandbox tscheck (types, ArkTS rules, component APIs, struct members vs built-in attributes) at baseline; Node tests 43/43, 47/47 and 16/16 new; self-test simulation 21/21. Not yet compiled in DevEco or run on a device.

## 1.0.6（versionCode 1000006，2026-12-17）

**中文**

- 修复协议自检「kit.gcm.seal pair：异常：build context for init failed!」。根因：这一步自检沿用了 1.0.4 合并前的旧写法（`GcmParamsSpec.algName = 'GCM'`、加密时 `authTag` 给 0 字节、`doFinal(明文)`），鸿蒙 GCM 加密模式 `init` 要求 16 字节 authTag 占位，于是 init 失败。业务加密 `E2ee.ets` 的 gcmEncrypt 一直是正确写法（`GcmParamsSpec` + 16 字节占位 + `update` / `doFinal(null)`、空数据不 update），同一份自检里「gcm.seal pair / up / down / params」都通过——**1.0.5 的真实配对与对话不受影响**。修复只改自检：该步与 gcmEncrypt 逐行一致；新增「kit.gcm.init encrypt params」（正确形状必须 init 成功，旧形状预期被拒）与「gcm.seal/open empty」。`E2ee.ets` 与 v1.0.5 逐字节相同。
- 新增：消息通道（dsh-mobile-channels）、QQ 机器人、服务器扩展包能力探测、凭据安全卡、连接器、终端、服务器浏览器、预览管道、电脑网页版经管道打开、靛蓝配色与共享组件、关于页。详见 README「1.0.6 更新内容」。
- 新权限：`ohos.permission.ACCESS_BIOMETRIC`（凭据页的系统身份认证）。
- 验证：沙箱 tscheck（类型检查 + ArkTS 规则 + 组件 API）通过；协议自检在 Node 模拟（按鸿蒙 GCM init 规则）下 1.0.5 版复现同一失败、1.0.6 版 21/21 通过；新页面未在 DevEco / 真机编译运行。

**English**

- Fixes the protocol self-test failure "kit.gcm.seal pair: build context for init failed!". Root cause: that step kept the pre-1.0.4 call shape (`algName 'GCM'`, 0-byte `authTag` in encrypt mode, `doFinal(plain)`); HarmonyOS GCM encrypt-mode `init` requires a 16-byte authTag placeholder. Production `gcmEncrypt` in `E2ee.ets` always used the correct shape and the vector steps "gcm.seal pair / up / down / params" passed — **real pairing and chat on 1.0.5 were not affected**. Only the self-test changed; it now mirrors gcmEncrypt and adds "kit.gcm.init encrypt params" and "gcm.seal/open empty". `E2ee.ets` is byte-identical to v1.0.5.
- New: message channels, QQ bot, companion probe, credentials, connectors, terminal, server browser, preview pipe, web UI via the pipe, indigo theme and shared components, About page.
- New permission: `ohos.permission.ACCESS_BIOMETRIC`.
- Verified in the sandbox with tscheck; the self-test run under a Node simulation of HarmonyOS GCM init rules reproduces the 1.0.5 failure and passes 21/21 on 1.0.6. Not yet compiled in DevEco or run on a device.

## 1.0.6 补充（同一版本号 1000006，2026-12-18）/ 1.0.6 addendum

**中文**

- 新增：排队坞（编辑 / 撤回 / 改插话）、本轮摘要卡、语音输入（电脑转写优先、手机识别回落）、旁问（插件不支持时如实提示）、团队模式、Forge 只读、定时任务详情与运行记录、Git 概览、移动会话到工作区、全局审批弹窗、英文界面与语言切换（设置 → 语言）。
- 设置新增：语言（跟随系统 / 中文 / English）、语音输入（自动 / 电脑 / 手机）、全局审批弹窗开关。
- 新权限：`ohos.permission.MICROPHONE`（语音输入，首次使用时申请）。
- 未改：`E2ee.ets` 仍与 v1.0.5 逐字节相同；版本号仍为 1.0.6 / 1000006。
- 验证：沙箱 tscheck 与基线一致；Node 单测 43/43 + 新增 47/47（WAV 头、排队、摘要、语音能力、/monitor、Git 概览、定时记录、中英文表）；协议自检模拟 21/21。未在 DevEco / 真机编译运行。

**English**

- New: queue dock (edit / withdraw / steer), turn summary card, voice input (computer transcription first, phone recognition fallback), side question (honest message when the plugin doesn't support it), team mode, read-only Forge, schedule details with run history, Git overview, move session to workspace, global approval popup, English UI with a language switch.
- Settings: Language (System / 中文 / English), Voice input (Auto / Computer / Phone), global approval popup on/off.
- New permission: `ohos.permission.MICROPHONE` (requested on first use).
- Unchanged: `E2ee.ets` is still byte-identical to v1.0.5; version stays 1.0.6 / 1000006.
- Verified with sandbox tscheck (baseline-equal), Node tests 43/43 + 47/47 new, self-test simulation 21/21. Not yet compiled in DevEco or run on a device.

## 1.0.5（versionCode 1000005，2026-12-16）

见 README「1.0.5 更新内容」/ see README.
