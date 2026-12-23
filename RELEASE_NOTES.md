# Release notes / 版本说明

## 1.0.10（versionCode 1000010，2026-12-23）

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
