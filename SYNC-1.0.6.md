# 鸿蒙版 1.0.6 同步安卓版报告

日期：2026-12-20
对照基线：安卓版 `~/workspace/dsh-android-app` v1.1.0；鸿蒙版同步前 1.0.5，同步后 1.0.6（versionCode 1000006）。
结论先行：**同步前鸿蒙版确实没有一比一复刻安卓版**。会话、聊天、文件、插件、渠道、宿主设置、自动化、接口控制台、工作区/Git、桌面卡片、本地通知等主线已有；但技能管理、MCP、扩展页、收藏、产物、换机同步缺失，概览、协作群、消息通道/QQ、Companion 系、服务器浏览器、统计、设备页等也未补齐。本轮把优先且可行的六项补进代码并统一 UI token；**尚未构建、尚未真机验证，不能宣称可用**。

## 1. 功能对照审计

状态口径：`已有` = 1.0.5 已有对应页面/能力；`本轮补` = 1.0.6 新增代码；`半成品` = 有入口或部分能力但不等价；`缺失` = 无对应页面/能力。证据以文件名为准。

| 功能 | 安卓 v1.1.0 | 鸿蒙 1.0.5 | 1.0.6 后 | 证据 / 说明 |
|---|---|---|---|---|
| 配对、多宿主、会话列表、聊天 | 已有 | 已有 | 已有 | 安卓 `PairScreen.kt`、`SessionListScreen.kt`、`ChatScreen.kt`；鸿蒙 `PairPage.ets`、`SessionListPage.ets`、`ChatPage.ets` |
| 子代理查看/续写/打断 | 已有 | 已有 | 已有 | 安卓 `SubagentsScreen.kt`；鸿蒙 `SubagentPage.ets` |
| 概览 Home | 已有 | 缺失 | 缺失 | 安卓 `HomeScreen.kt`、`Root.kt` 抽屉「概览」；鸿蒙无 Home 页，仍以会话列表为首页 |
| 多 Agent 协作群 | 已有 | 缺失 | 缺失 | 安卓 `GroupScreens.kt`；鸿蒙只有单会话子代理，无群聊/Agent 群页面 |
| Agent 管理 | 已有 | 缺失 | 缺失 | 安卓 `AgentsScreen.kt`；鸿蒙无对应页，依赖 Companion agents 能力 |
| 消息通道 / QQ 绑定 | 已有 | 缺失 | 缺失 | 安卓 `MsgChannelsScreen.kt`、`QqBotScreen.kt`；鸿蒙无通道绑定页 |
| 凭据管理 | 已有 | 缺失 | 缺失 | 安卓 `CredentialsScreen.kt`；鸿蒙设置里只有宿主配对凭据状态，无 Companion 凭据库 |
| 连接器 | 已有 | 缺失 | 缺失 | 安卓 `ConnectorsScreen.kt`；鸿蒙无对应页 |
| 服务器浏览器 | 已有 | 缺失 | 缺失 | 安卓 `ServerBrowserScreen.kt`；鸿蒙 `HostWebPage.ets` 是宿主网页版/普通浏览器，不是 noVNC 服务器浏览器 |
| 内置浏览器 | 已有 | 半成品 | 半成品 | 安卓 `BrowserScreen.kt`；鸿蒙 `HostWebPage.ets` 可输网址/打开宿主网页版，但无书签、历史、预览管道等完整浏览器能力 |
| 终端 | 已有 | 缺失 | 缺失 | 安卓 `TerminalScreen.kt`；鸿蒙无终端页 |
| 接口控制台 | 已有 | 已有 | 已有 | 安卓 `ConsoleScreen.kt`；鸿蒙 `ApiConsolePage.ets` |
| MCP 服务器 | 已有 | 缺失 | 本轮补 | 安卓 `McpScreen.kt`；新增鸿蒙 `McpPage.ets` |
| 技能 skill 管理 | 已有 | 缺失 | 本轮补 | 安卓 `PresetsSkillsScreen.kt` + `Endpoints.kt` 的 `/skill/*`；新增鸿蒙 `SkillsPage.ets`。此前鸿蒙只有会话内可用命令/技能清单口径，没有管理面，所以 Wu 看不到 skill 功能 |
| Agent 预设 | 已有（可从定时任务选预设） | 半成品 | 本轮补 | 鸿蒙 `ScheduleEditPage.ets` 能选预设，但无预设管理页；`SkillsPage.ets` 增加预设 tab |
| 插件管理/市场/自更新 | 已有 | 已有 | 已有 | 安卓 `PluginsScreen.kt`；鸿蒙 `PluginsPage.ets`。细节深度仍可能不等价，需真机逐项验 |
| 模型渠道/默认模型 | 已有 | 已有 | 已有 | 安卓 `ChannelsScreen.kt`；鸿蒙 `ChannelsPage.ets` |
| 宿主设置 | 已有 | 已有 | 已有 | 安卓 `HostSettingsScreen.kt`；鸿蒙 `HostSettingsPage.ets` |
| 定时任务/自动化 | 已有 | 已有 | 已有 | 安卓 `SchedulesScreen.kt`；鸿蒙 `AutomationPage.ets`、`ScheduleEditPage.ets` |
| 工作区、文件、Git | 已有 | 已有/半成品 | 已有/半成品 | 安卓 `WorkspacesScreen.kt`、`FilesScreen.kt`、`GitScreen.kt`；鸿蒙 `WorkspacesPage.ets`、`FilesPage.ets`、`FilePreviewPage.ets`、`GitPage.ets`。Git 无 pull/fetch/PR/commit-message 等安卓/契约差异仍在 |
| GitHub PR | 安卓侧有 Git/PR 相关能力口径 | 缺失 | 缺失 | 鸿蒙 Git 页未做 PR 列表/创建/合并；本轮未补 |
| 扩展页宿主 | 已有 | 缺失 | 本轮补 | 安卓 `ExtensionsScreen.kt`；新增鸿蒙 `ExtensionsPage.ets` |
| 收藏离线库 | 已有 | 缺失 | 本轮补 | 安卓 `FavoritesScreen.kt`、`data/Favorites.kt`（SQLite FTS4）；新增鸿蒙 `FavoritesPage.ets`、`common/Favorites.ets`（preferences JSON + 子串搜索） |
| 划词入口 | 已有 | 缺失 | 缺失 | 安卓 `ProcessTextActivity.kt` + Manifest `ACTION_PROCESS_TEXT`；鸿蒙无等价系统划词入口，本轮未做替代入口 |
| 换机同步 | 已有 | 缺失 | 本轮补（文本版） | 安卓 `DeviceSyncScreen.kt`（二维码 + 同步券）；新增鸿蒙 `DeviceSyncPage.ets`（文本/剪贴板 + 同步券，无 QR 生成） |
| 产物文件管理 | 已有 | 缺失/半成品 | 本轮补 | 安卓 `ArtifactScreen.kt`、`core/Artifacts.kt`；新增鸿蒙 `ArtifactsPage.ets`、`common/ArtifactDetect.ets`，聊天菜单接入 |
| 用量统计 | 已有 | 缺失 | 缺失 | 安卓 `StatsScreen.kt`；鸿蒙无统计页 |
| 设备与连接 | 已有 | 半成品 | 半成品 | 安卓 `DevicesScreen.kt`；鸿蒙设置页能看当前宿主/切换宿主，但无配对设备吊销、中转配置、收件箱等完整设备页 |
| 桌面小组件/卡片 | 已有 | 已有 | 已有 | 安卓 `widget/DshWidget.kt`；鸿蒙 `EntryFormAbility`、`WidgetCard.ets`、`CardData.ets` |
| 推送/通知 | 本地通知 + 前台服务；契约无 FCM | 本地通知；无 Push Kit 远程推送 | 同左 | 安卓 `notify/Notifier.kt`、`WatchService.kt`；鸿蒙 `common/Notifier.ets`。两边都不是完整远程推送：安卓无 FCM，鸿蒙无 Push Kit token 上报 |
| App 自更新 | 已有 | 缺失 | 缺失 | 安卓 `update/AppUpdater.kt`；鸿蒙无自更新页/检查 |
| 分享/文件导入 | 已有 | 半成品 | 半成品 | 安卓 Manifest 分享入口；鸿蒙聊天可图片附件、文件页可上传，但无系统分享/划词等价入口 |

### skill 为什么此前没有

安卓的 skill 管理在 `PresetsSkillsScreen.kt`，接口在 `core/.../Endpoints.kt`：`GET /skill/list`、`GET /skill/content`、`POST /skill/create|save|delete`、`GET /skill/trash`、`POST /skill/trash/restore`，预设走 `/agent-presets*`。鸿蒙 1.0.5 的页面清单里没有 Skills/Presets 管理页，设置工具组也没有入口；它此前接的是会话、插件、渠道、宿主设置等主线。会话内 `/skills?sessionId=` 是“当前会话可用技能/命令清单”，与“技能文件管理面”不是一回事，所以会出现“聊天里也许能用、但找不到 skill 管理功能”的情况。本轮新增 `SkillsPage.ets` 补管理面。

## 2. UI 对照与统一方案

| 项 | 安卓 v1.1.0 | 鸿蒙 1.0.5 | 1.0.6 处理 |
|---|---|---|---|
| 导航 | 左侧抽屉 25 项三组；宽屏常驻抽屉/rail；Home 概览 | 会话列表顶栏 chip + 设置页工具组；无抽屉、无 Home | 不强行复刻抽屉；会话列表加「技能」「收藏」chip，设置工具组加技能/MCP/扩展/收藏/换机同步。导航仍不等价，报告明示 |
| 主色 | 靛蓝 `#4A5BD4`，暗色 `#9DA9F5` | 蓝 `#3A66F5`，暗色 `#8AB4FF` | `color.json` 双套改到安卓 token |
| 背景 | 亮灰蓝渐变 `#E9ECF3→#DDE2EC`，暗 `#12151C→#1A1F2A` | 白/近黑纯色 | 鸿蒙用同色纯色底（亮 `#E9ECF3`、暗 `#12151C`），未做渐变 |
| 卡片 | 白/`#1E2430`，24dp 圆角 | 白/`#242528`，16vp 圆角 | `surface_raised` 对齐，`Radius.GROUP` 16→24 |
| 控件/chip | 胶囊 chip、56dp 主按钮、14dp 输入框 | chip 14vp、控件 10vp | `Radius.CONTROL` 10→14，chip 保持胶囊口径 |
| 弹层 | 28dp | 24vp | `Radius.SHEET` 24→28 |
| 图标 | Material Icons | 多文本字形/emoji | 本轮未换图标体系，仍是差异 |

统一原则：以安卓 `Theme.kt` 为基准改鸿蒙 token 与圆角；ArkUI 导航在可行范围内加入口，不假装已复刻抽屉/Home。视觉是否真的对齐，必须构建后手机截图验收，公网/代码检查不能替代。

## 3. 本轮实施内容

新增文件：

- `entry/src/main/ets/pages/SkillsPage.ets`：技能/预设/回收站三 tab；技能列表、预览、编辑、新建、停用、恢复；预设列表、读正文、设默认、复制、删除。接口均带 `API_PREFIX=/api/mobile/v1`。
- `entry/src/main/ets/pages/McpPage.ets`：读 `host-settings` 的 `mcp-manager.servers`，列表、启停、添加、编辑、删除；`mutate` 带 `expectedRevision`。env/headers 不回显、不编辑，页面明示明文风险。
- `entry/src/main/ets/pages/ExtensionsPage.ets`：catalog 清单；按 `files` 逐文件拉取、路径安全校验、sha256 核对、落缓存；ArkWeb `javaScriptProxy` 注入 `ReactNativeWebView.postMessage`；bridge 支持 ready/error/card/close/toast/fetch/action，fetch 经 `/extension/data` 代取，action 仅 `chat.draft` 复制草稿，其余回绝。
- `entry/src/main/ets/pages/FavoritesPage.ets` + `entry/src/main/ets/common/Favorites.ets`：本地离线收藏、搜索、标签筛选、详情、复制、删除、手动新建、整库 JSON 剪贴板导出/导入、打开来源会话。
- `entry/src/main/ets/pages/ArtifactsPage.ets` + `entry/src/main/ets/common/ArtifactDetect.ets`：`presentedFiles` 优先 + 文本路径/URL 识别；`POST /session/artifacts` 查存在/大小；HTML ArkWeb 预览、视频/音频 Video 播放、图片/文本走文件预览、其它文件下载到缓存并复制路径；可收藏。
- `entry/src/main/ets/pages/DeviceSyncPage.ets`：偏好文本导出/导入（主题、通知、宿主名/实例号、收藏计数，不含凭据）；`POST /sync/tickets` 申领一次性同步券并复制。

接入与版本：

- `main_pages.json` 注册 6 个新页（共 23 页）。
- 设置页工具组新增：技能与 Agent 预设、MCP 服务器、扩展页、收藏（离线库）、换机同步。
- 会话列表顶栏新增「技能」「收藏」chip。
- 聊天「⋯」菜单新增「会话产物（mp4 / html / 文件）」「收藏本会话对话」。
- UI token：亮/暗 `color.json` 对齐安卓；`Design.ets` 圆角 GROUP 24、SHEET 28、CONTROL 14。
- 版本：`AppScope/app.json5` 1.0.6 / 1000006；根与 entry `oh-package.json5` 同步 1.0.6；`ApiClient` 的 `X-Dsh-App-Version` 改 1.0.6。
- 文档：README 当前版本与 1.0.6 段落、新增 `CHANGELOG.md`、本报告。

已知实现差异（不是假装等价）：

- 收藏：安卓 SQLite FTS4；鸿蒙 preferences JSON + 本地子串搜索。数据量大时性能/容量弱于安卓。
- 换机同步：安卓二维码导出/扫码导入；鸿蒙无 QR 生成库接入，本轮用文本/剪贴板。同步券消费端（新机扫码配对带 ticket）未接。
- 扩展：安卓整包 zip 优先；鸿蒙逐文件拉取。`chat.draft` 安卓开新对话预填，鸿蒙复制到剪贴板。扩展卡片未在聊天内渲染。
- 产物：其它文件类型只下载到 App 缓存并复制路径，无系统保存 picker/分享/系统打开；视频非边下边播；单文件上限 128MiB。
- MCP：只编辑 transport/command/url/enabled 基础项；args/env/cwd/headers/toolLoading 不回显、不编辑，但编辑保存时保留原 raw 高级字段；改 ID 时同批 unset 旧 ID。仍需真机确认宿主 mutate 接受整条 entry。

## 4. 构建验证

已做静态检查：

- `git diff --check` 通过。
- `main_pages.json`、亮/暗 `color.json`、根/entry `oh-package.json5` JSON 解析通过；注册的 23 个页面文件均存在。
- 新页面无 `any`、无 TODO；新接口路径均带 `API_PREFIX`。
- 颜色引用除注释里的 `app.color.xxx` 示例外，亮/暗资源均有定义。

未做构建：当前沙箱无 `hvigor`、`hvigorw`、`ohpm`、`hdc`、`java`，仓库也无 hvigor wrapper；既有路径是华为实践中心或本地 DevEco。子任务不能操作浏览器登录实践中心，因此**没有产出** `~/workspace/your_files/dsh-harmony-1.0.6-unsigned.hap`，也没有字节数/sha256 可报。不要把 1.0.5 的包当 1.0.6。

构建卡点与下一步：

1. 主会话走华为实践中心（登录选主账号）上传本仓源码，或 Wu 本地 DevEco 打开工程。
2. 实践中心需按 README 构建记录处理 `hvigor/hvigor-config.json5` 的 `@ohos/hvigor-ohos-plugin` 本地路径与 `.npmrc`；根 `build-profile.json5` 有重复 `products` 键且后一份引用未定义的 `signingConfig: default`，构建未签名包时要核对。
3. 命令口径：`hvigorw assembleHap --mode module -p module=entry -p product=default -p buildMode=debug --no-daemon`，产出未签名 HAP 后复制到 `~/workspace/your_files/dsh-harmony-1.0.6-unsigned.hap` 并报字节+sha256。
4. ArkTS 风险点优先看编译报错：`javaScriptProxy` 对象形状、`runJavaScript`、`Video`、`pasteboard.getData/getPrimaryText`、`fs.writeSync(ArrayBuffer)`、Record/Object 索引、ForEach key、Toggle onChange。

## 5. 仍缺什么及原因

- 概览 Home、协作群、Agent 管理、消息通道/QQ、凭据、连接器、终端、服务器浏览器：多依赖 Companion 8932/8933/8934 经 preview 管道或专门协议，鸿蒙此前未接；本轮优先补可直接走 `/api/mobile/v1/*` 的管理面，未硬凑半成品入口。
- 统计、设备与连接完整页、GitHub PR、App 自更新：可做但本轮未排入优先六项。
- 划词：安卓 `ACTION_PROCESS_TEXT` 在鸿蒙无直接对应；需另行确认鸿蒙分享/文本处理入口，不能声称已复刻。
- 远程推送：契约只支持 APNs 口径，鸿蒙 Push Kit token 上报与宿主转发未接；现为本地通知。
- 完整内置浏览器：现有 HostWeb 只是网页版/地址打开，书签、历史、下载、预览管道未补。
- 插件市场细节、Git 细节、文件保存/分享：已有主线但与安卓深度可能不等价，需真机逐项对照。

## 6. Wu 真机验收步骤

前置：先完成实践中心/DevEco 构建，拿到 1.0.6 未签名或调试签名包；用已配对宿主（插件为当前版）验收。每项记录：能打开、数据对、操作后宿主侧真变、失败时报错是否说人话。

1. 版本与 UI：设置/关于或包信息确认 1.0.6；亮/暗各截会话列表、设置、技能页，核对靛蓝主色、灰蓝底、24vp 卡片、chip；与安卓同页并排看。
2. 技能：会话列表点「技能」→ 列表应出现宿主技能；打开一篇看正文；新建测试技能保存后回列表确认；编辑保存；停用后到回收站恢复；预设 tab 读正文、复制、设默认、删除副本。验收后删测试技能/预设副本。
3. MCP：设置→MCP 服务器；已有服务器应列出；启停一个测试项后新会话看工具变化；添加 stdio/HTTP 测试项再删除。带 env/headers 的正式服务器只做启停或复制测试项验证保留字段，不要直接改正式项。
4. 扩展页：设置→扩展页；打开一个带静态资源的扩展，确认 CSS/JS/图片不丢；触发 toast/close；触发需要 fetch 的功能，确认经宿主代取有回包或明确报错；chat.draft 应复制草稿。
5. 收藏：聊天「⋯」收藏本会话；会话列表「收藏」搜索标题/正文/标签；详情复制、打开来源会话、删除；导出 JSON 后清空一条再导入确认恢复。断网后仍能看收藏。
6. 产物：找有 mp4/html/图片/文档交付的会话，聊天「⋯」→会话产物；核对大小/缺失标记；分别打开 html、mp4、图片、文本、zip/文档；收藏一个产物后到收藏页确认。
7. 换机同步：设置→换机同步；复制导出文本确认不含凭据；改主题后导入旧文本确认主题/通知恢复；申领同步券确认有文本且 10 分钟口径提示，不要把券发给别人。
8. 回归：配对/切宿主、会话发送、审批/提问、文件预览、插件页、渠道页、自动化、接口控制台各打开一次，确认新 token/圆角没把旧页挤坏。

验收通过前，1.0.6 只能称“代码已同步、待构建真机验证”，不能称已发布或已一比一复刻。
