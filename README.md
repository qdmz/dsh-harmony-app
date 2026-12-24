# DSH 鸿蒙客户端（HarmonyOS 原生）

用手机连接并控制你电脑或服务器上的 DSH（DeepSeek Harness）。扫码或粘贴邀请即可与宿主配对：局域网直连，不在同一网络时自动走中转，中转只转发端到端加密的密文。

- 当前版本：**1.1.3**（versionCode 1000013，2026-12-24，main 源码，一期第一版：快照 + Git pull；尚未构建/提交 AGC，1.1.1 邀请测试中），包名 `com.qdmz.dshclient`
- 目标平台：HarmonyOS 6.1.0（API 23），ArkTS + ArkUI
- 安装包：`release/` 目录只留各版本 SHA256 留档，安装包走 GitHub Release / 应用市场（`.app` 为上架用发布签名包，只能经应用市场分发，不能直接装机）。**1.0.4 加密层有回退，请勿使用**
- 隐私政策：[docs/privacy-policy.md](docs/privacy-policy.md)（中英，首次启动弹窗展示要点、同意后才申请敏感权限）
- 应用市场：1.0.5 已于 2026-12-16 提交**邀请测试**（测试期至 2027-03-16），1.0.3 邀请测试仍可用（至 2027-03-03）。公开测试/正式上架需先办 APP 备案（鸿蒙平台、包名 `com.qdmz.dshclient`）与 AI 生成合成服务安全评估，暂未开放
- English: [README.en.md](README.en.md) · 版本说明：[RELEASE_NOTES.md](RELEASE_NOTES.md)
- 觉得好用？去 GitHub 点个 Star ⭐ https://github.com/qdmz/dsh-harmony-app

## 1.1.3 更新内容（2026-12-24，一期第一版：快照 + Git pull）

- **工作区快照与回滚**：抽屉「工作」组新增「快照」入口（文件之后），页内选工作区（默认本机当前工作区）。快照列表（新→旧，标注自动/手动、时间、文件数）、手动创建（可起名）、与当前工作区对比（文件清单 + 点文件看行级 diff）、回滚二次确认（回滚前宿主自动打点，快照之后新增的文件会被删掉，被忽略的大目录不受影响）。自动快照开关与保留数（默认开、留 20，1–200；只删超限的自动快照，手动快照永不自动删）可在页内设置。影子 git 仓库存宿主数据目录，不碰工作区自己的 `.git`，工作区不是 git 仓库也能用；自动快照在移动端每轮发送消息前打点，桌面端直接发起的轮次不覆盖。
- **Git 拉取**：Git 页页眉新增「拉取」按钮（推送旁），只做 fast-forward、绝不自动合并；脏工作区 / 无上游 / 本地与远端分叉 / 认证失败分别给出友好中文说明，拉取前二次确认，已是最新与更新文件数都有回执。
- **旧宿主降级**：宿主插件还没有快照/pull 接口（404）时明示「宿主版本过旧」并停用相关操作，不崩溃；快照已被保留策略清理与版本问题分开提示。
- 字符串键三份资源（base/zh_CN/en_US）同步新增 44 键，中英齐全。版本 1.1.3 / 1000013。无新权限，未改配对与对话协议。本版为源码提交，尚未经实践中心构建、未提交 AGC。

## 1.1.2 更新内容（2026-12-23，审查修复）

- **隐私政策与首次启动同意**：新增 [docs/privacy-policy.md](docs/privacy-policy.md)（中英，与安卓共用口径：相机/麦克风/生物识别/配对/E2EE/不收集不出售）；首次启动弹窗展示要点 + 完整政策链接，同意前不进入配对、不申请敏感权限、审批轮询不联网，同意状态持久化；关于页加隐私政策入口。
- **release 混淆**：`entry/build-profile.json5` release 档开启 ArkGuard 混淆（局部变量/参数 + 顶层/导出名），规则与 keep 说明见 `entry/obfuscation-rules.txt`（协议 JSON 属性名与 router 文件名整类保留，原因写在规则文件里）。
- **构建配置清理**：根 `build-profile.json5` 删除重复 `products` 段；签名配置改为模板 [build-profile.signing.example.json5](build-profile.signing.example.json5)，证书路径指向本地 `signing/`（不入库）、密码走环境变量生成本地文件，见下方「从源码构建」。
- **扩展页加固**：ArkWeb 显式 `.fileAccess(false)`，file 协议只放行当前扩展自己的缓存目录；bridge `fetch` 校验 `service` 必须等于当前扩展 slug，只能访问自己的服务。
- **文案国际化收尾**：抽屉单字字标、设备名、聊天收藏提示、桌面卡片默认文案等残余硬编码中文全部改走 `T()` 双语资源（新增字符串键三份资源同步）。
- **仓库清理**：`release/` 下 hap/app 移出版本库（本地文件保留，SHA256 留档入仓）；当前树个人信息注释清理（不改写 git 历史）。
- **自定义渠道保存修复**：新建模型渠道必须填写 API Key 并随保存发送（宿主对无 Key 新建恒回 400，此前保存必失败）；Key 经加密信封写入宿主凭据库、不保存在手机上，编辑时留空沿用已保存的 Key。手输模型 ID 未点「添加」直接保存时自动并入。
- 版本 1.1.2 / 1000012。无新权限，未改配对与对话协议。

## 1.1.0 更新内容（2026-12-22，扩展包 / 网页版修复与体验）

- **扩展包页面不再满屏报错（根因修复）**：终端、凭据、连接器、服务器浏览器、Agent 管理、拉一个群等页面在 1.0.9 真机上普遍报「preview-eof：宿主没有回完整的 HTTP 响应就关闭了管道」。根因是鸿蒙 `@ohos.net.webSocket` 的 open / message / close / error 事件由系统网络栈各自投递到界面线程，**相互之间不保证顺序**；宿主在端口没服务时「写完 502 页立即关管道」、正常响应也常是「写完即关」，close 先于最后一段数据到达，旧实现见 close 就定案，把随后到的数据丢了（close 先于 open 到达时则误报「管道没有建立就被关闭」）。现在 close / error 只记下，静置 0.7 秒（期间来数据顺延）再定案，收到数据即视为已打开；回环代理同样先排空再关浏览器连接（网页版 / 终端 / 服务器浏览器白屏同源）。
- **区分「没装」与「通道不通」**：端口没服务（宿主 502 页）→ 中性提示卡「需要服务器扩展包」+ 一条主安装命令，其余安装方式折叠；通道故障按失败码分类（`preview-http-<码>` / `preview-eof` / `preview-network` / `preview-timeout` / `preview-empty` / `preview-incomplete`），黄色说明 + 原因 + 修法（中转 / nginx 需放行 WebSocket 升级等），「还没安装？」折叠。幂等请求遇管道抖动自动重试一次。
- **网页版 / 浏览器**（对齐安卓 1.0.5）：每步状态（查 /host-web → 试握预览通道 → 开本机代理 → 加载），/host-web 与通道试握各 15 秒超时，失败给错误卡（码、原因、修法、重试、复制诊断）；不再悄悄回落到必然白屏的中转拼址；本机端口与电脑 web 端口同号并尽量同时监听 ::1（Origin 校验）；只对主文档错误报错，子资源错误记入诊断；加载后 3 / 8 秒空白检测与警告条；工具栏常驻「复制诊断」（令牌已脱敏）。内置浏览器输入纯端口号或 localhost / 127.0.0.1 网址时经加密预览通道打开电脑上的端口。
- **产物文件**：抽屉 / 概览进入不再显示「缺少会话 ID」，改为全局「产物文件」页（聚合最近 12 个会话交付的产物，标注来源会话）；从会话进入仍是该会话产物。
- **默认首页改为概览**：启动与配对完成后进入「概览」（对齐安卓），配对完成清空页面栈。
- **抽屉切页不再叠影**：切页改为替换，页面栈始终保持「概览 + 当前顶层页」，旧页（含网页 / 视频等独立渲染层与回环代理）随之销毁；顶层页按返回回到概览；更深层级切页时先回概览再接力打开目标。
- **图标与关于页对齐安卓**：用安卓启动图标（靛蓝底 + 白色对话气泡「D=」）生成鸿蒙分层图标（AppScope 与 entry 的 `layered_image` 前景 / 背景）与启动页图标 `startIcon`；关于页名称与桌面图标名一致（「DSH 移动端」），版本显示 versionName + versionCode，加 AI 生成标识说明、安卓版链接，安装命令折叠。
- 未改：`E2ee.ets`、配对与对话协议。无新权限。

## 1.0.9 更新内容（2026-12-21，与安卓版界面与功能补齐）

- **抽屉导航全页可用**：共享抽屉组件（`components/NavDrawer.ets`），29 个顶层页面左上角都有 ☰；分组与条目对齐安卓版 27 项（工作 / 宿主管理 / 其它），另保留文件、网页版、QQ 机器人、关于。图标为统一单色字标，不用彩色 emoji。撤掉 1.0.8 顶部 chip 行（把标题/宿主/齿轮挤出屏幕）。宽屏（≥840vp）概览与会话列表抽屉常驻左侧。
- **新增页面**：概览（宿主状态、今日四卡、快捷入口 25 项、缺模块警告与修复命令）、用量统计（范围切换、指标卡、每日堆叠柱、构成、模型排行、热力图）、设备与连接（本机连接/已配对设备吊销/中转与局域网/收件箱四页签）、内置浏览器（地址栏/前进后退刷新/书签/历史/宿主网页版入口）、划词入口（说明 + 粘贴/分享文本一键新建会话或存收藏；鸿蒙手机无选字菜单入口，见 SYNC-1.0.9.md 平台实证）。
- **系统分享接收**：其它 App 分享文本到 DSH 移动端，自动带入划词页新建会话（`ohos.want.action.sendData` + general.text）。
- **换机同步二维码**：导出与同步券用 ScanKit 官方码图生成二维码，扫码导入偏好/消费同步券配对（新机在配对页扫券也可），同步券 ticketId 已转发宿主。
- **Git PR**：PR 列表/筛选/详情/检查/评论/标为可评审/合并（Squash/Merge），非 GitHub 远端明示不可用。**扩展卡片**：聊天内渲染 extension_present 卡片并可直达对应扩展页。**关于页更新检查**：AppGallery Kit 查更新 + 应用市场详情直达。
- **国际化补齐**：技能/MCP/扩展/收藏/产物/换机同步 6 页内部文案全部中英双语（新增 365 个字符串键，三份资源同步）。
- **收藏搜索**多关键词分词加权；**产物**可保存到系统文件、http 音视频直接播放。
- 已知差异与平台限制逐项见 [SYNC-1.0.9.md](SYNC-1.0.9.md)。版本 1.0.9 / 1000009。沙箱无 hvigor，未本地编译，构建走华为实践中心后提交邀请测试。

## 1.0.8 更新内容（2026-12-21，两版 1.0.7 合并，已提交邀请测试审核中）

- **合并说明**：1.0.7 有两条并行线——主线（新视觉、Agent 管理、协作群，见下「1.0.7 更新内容」，未单独发布）与安卓同步线（6 个新页面）。1.0.8 以主线为底合入同步线，一次构建发布，避免撞号。
- **技能与 Agent 预设**（设置 → 工具，或会话列表顶部「技能」）：技能列表 / 预览 / 新建 / 编辑 / 停用 / 回收站恢复；预设读正文 / 设默认 / 复制 / 删除。
- **MCP 服务器**（设置 → 工具）：列表、启停、添加、编辑、删除；env/headers 不回显、不编辑，避免手机端暴露密钥。
- **扩展页**（设置 → 工具）：catalog 清单、逐文件下载与 sha256 核对、ArkWeb 打开；bridge 支持 ready/error/card/close/toast/fetch/action，fetch 经 `/extension/data` 代取。
- **收藏（离线库）**（设置 → 工具，或会话列表顶部「收藏」）：本地保存、搜索、标签筛选、详情 / 复制 / 删除、手动新建、整库 JSON 剪贴板导出 / 导入；聊天「更多」可收藏整段对话。
- **会话产物**（聊天「更多」→ 会话产物）：`presentedFiles` 与文本路径识别、宿主存在性 / 大小核查、HTML / 视频 / 音频 / 图片 / 文本预览、其它文件下载到缓存、收藏与复制路径。
- **换机同步**（设置 → 工具）：不含凭据的偏好文本导出 / 导入、一次性同步券申领与复制。
- 新入口文案已接中英双语字符串资源；6 个新页面内部文案暂为中文，英文模式下这几页仍显示中文，后续补齐。
- 版本 1.0.8 / 1000008。`E2ee.ets` 未改动。沙箱无 hvigor，构建走华为实践中心。

## 1.0.7 更新内容（2026-12-18，对齐安卓 1.0.13，未单独发布，已并入 1.0.8）

- **新视觉（全部页面，浅色 + 深色）**：柔和灰蓝渐变背景（不再纯白）、白色圆角 24 卡片与极淡描边 / 轻阴影、分组列表放一张大卡、胶囊 chip、行尾 pill 下拉、二选一大卡（六边形插画）、全宽 56 高大胶囊主按钮、圆角 28 底部弹层，强调色靛蓝 `#4A5BD4`、辅助琥珀 `#D9951F`。颜色全部在 `resources/base|dark/element/color.json`，新组件在 `components/Kit.ets`。
- **Agent 管理**（设置 → 工具 → Agent 管理与协作群）：服务器扩展包扫描 PATH 里的 Claude Code、Codex CLI、Gemini CLI、Qwen Code、OpenCode、Pi 与 DSH 本身（`dsh headless`），列表显示「版本 · 本机 · 命令可用」与启用开关；每个 Agent 可设默认权限（每次询问 / 自动编辑 / 只读）、一键测试（跑一句 hello，显示耗时与输出）；可添加自定义 Agent：命令行模板（`{prompt}` 走参数，否则走 stdin，含工作目录、环境变量、超时）或任何 OpenAI Chat Completions 兼容服务（Base URL、模型、API Key）。秘密只存服务器扩展包加密库。
- **拉一个群**（会话列表右下「拉一个群」或 Agent 管理页，底部弹层）：写目标 → 选「分工做」（汇总者先拆成几份、各做一份、最后汇总）或「各想各的」（各自独立回答、互相看不到、由汇总者合成结论）→ 叫上谁（已启用 Agent 多选）→ 各成员权限 → 在哪个文件夹（复用工作区）→ 开始。
- **群进度**：每个成员一张卡（状态、分到的任务、输出折叠 / 展开 / 复制）、「每次询问」成员的审批（系统对话框弹一次 + 卡内允许一次 / 拒绝）、最终结论卡（Markdown）、取消整个群。
- **能力探测**：扩展包 `/api/status` 的 `features` 含 `agents` / `groups`（`modules.agents.up`）才显示功能；没装扩展包或没开 agents 模块时显示安装命令（`… | sudo bash -s -- --all --agents`），不报错。接口：`/api/agents`、`/api/agents/scan`、`/api/agents/:id`、`/api/agents/:id/test`、`/api/groups`、`/api/groups/:id`、`/cancel`、`/approve`（App 轮询群详情，未用 SSE）。
- 版本 1.0.7 / 1000007。`E2ee.ets` 未改动。

## 1.0.6 更新内容（2026-12-17，对齐安卓 1.0.12）

- **修复协议自检**：1.0.5 真机自检唯一一条失败「kit.gcm.seal pair：build context for init failed!」——这一步自检用的是旧调用形状（algName `GCM` + 0 字节 authTag），鸿蒙 GCM 加密 init 要求 16 字节 authTag 占位。业务加密（`E2ee.ets` 的 gcmEncrypt）本来就是正确写法，**配对 / 对话不受影响**；自检已改成与业务代码逐行一致，并新增「GCM 加密 init 参数」「空明文封/解」两项。`E2ee.ets` 未改动
- **消息通道**（设置 → 消息通道，或会话页顶部「通道」）：管理 DSH 插件 [dsh-mobile-channels](https://github.com/qdmz/dsh-mobile-channels)——企业微信 / 飞书 / 微信 ClawBot / 钉钉 / Telegram 的消息进 DSH 会话。能力探测区分「没装 / 已加载但没登记到手机 / 加载失败 / 没重启」，给一键安装命令与 profile 手动命令；通道列表（启停、状态、收发计数、待审批角标、24 小时窗口提醒、另一 DSH 进程持有时的 standby 提示）；配置表单（凭据只写，钉钉 / Telegram 代理与消息格式）；扫码绑定（二维码在手机本地画出，微信需要时输入 PIN）；谁可以对话 + 一次性配对码；待审批 同意 / 拒绝（3 秒刷新）；日志；测试推送；会话跳转
- **QQ 机器人**（腾讯官方插件）：生成二维码扫码绑定、AppID / AppSecret 只写表单、群聊 @ / 流式 / 访问模式设置、配对码、解绑；服务器插件早于 0.2.2 时显示升级命令（表单仍显示但禁用）；状态词中文化
- **服务器扩展包 DSH Mobile Companion**（能力探测；纯 DSH 时显示「需要安装扩展包」与命令，不报错）：
  - 凭据安全卡：只存手机 / 服务器自用 / 两者并存；手机端秘密存系统关键资产存储，进入 / 查看 / 批准前系统身份认证；TOTP 现算；agent 请求「只存手机」凭据时在「审批」里批准，一次性下发；审计；一键把凭据 MCP 加到 DSH
  - 连接器：GitHub、Gmail / Google Drive、阿里云盘（连接、测试、断开、加到 DSH）
  - 终端（经 DSH 加密通道，xterm.js）：多标签、Esc/Tab/方向键/Ctrl/Alt 等键栏、复制、粘贴（系统粘贴按钮）、字号、重连
  - 服务器浏览器：查看 / 操作宿主上的 Chromium，读状态，一键把 Playwright MCP 加到 DSH，安装与管理命令、示例提示词
- **预览管道**：新增 `/api/mobile/v1/preview` 客户端（WebSocket 字节管道 + 手机本机回环代理），扩展包、终端、服务器浏览器都走它；「电脑网页版」改为优先经管道打开（中转线路也能用），失败回落旧方式
- **界面**：靛蓝主色 #4F5BD5 亮 / 暗两套配色与语义色，卡片描边、提示条、空状态、状态药丸、命令框等共享组件；亮 / 暗 / 跟随系统切换沿用设置页「外观」
- **关于页**：项目地址与 Star、消息通道插件、扩展包说明与安装命令
- **会话增强**：输入框上方排队坞，排队消息可编辑 / 撤回 / 改为插话；消息行显示「已排队」「已插话」；最后一轮下方的本轮摘要卡（做了什么、看到了什么、没做完的、改动文件与产出文件）；旁问面板（不写进会话、不打断本轮；电脑上的插件不支持时如实提示）；团队模式开关；Forge / 工作树只读面板
- **语音输入**：会话页麦克风。电脑上的 DSH 有语音转写时录 16 kHz 音频交给电脑识别，否则用手机系统语音识别；设置 → 语音输入可选 自动 / 电脑识别 / 手机识别。首次使用会申请麦克风权限（新权限 `ohos.permission.MICROPHONE`）
- **全局审批弹窗**：App 在前台时，任何会话需要审批都会在当前页面弹窗（允许一次 / 拒绝 / 打开会话），正在看的会话除外；设置 → 审批可关闭。只有「允许一次」与「拒绝」——插件没有「总是允许」的规则接口，不做假选项
- **定时任务详情**：自动化列表点卡片进入，显示规则、下次运行、投递目标与运行记录（分页加载，宿主清理或升级前的记录如实说明），可立即运行 / 编辑 / 暂停 / 恢复
- **Git 概览**：Git 页新增「概览」标签（提交数、贡献者、标签、文件与行数、近 30 天增删、近 12 周提交、语言占比、GitHub 星标），切换仓库时重新统计
- **移动会话**：会话列表长按 →「移动到工作区…」
- **英文界面**：设置 → 语言：跟随系统 / 中文 / English；全部界面文字在 `resources/{base,zh_CN,en_US}/element/string.json`
- 截图：1.0.9 云模拟器实截见下方「运行效果」与 [docs/screenshots/v1.0.9](docs/screenshots/v1.0.9)

## 1.0.5 更新内容（2026-12-16）

- 修复 1.0.4 真机加密自检失败（HMAC/GCM `create C obj failed`）、会话刷新 `update failed` 与无法新建会话（E2ee.ets 恢复 `createMac('SHA256')`、`GcmParamsSpec` + `update`/`doFinal(null)`）
- 修复 ArkTS 编译错误（`InputType.Number`）；华为 AI 开发者空间 hvigor 编译通过（commit 11e099b）
- 新增功能见下方「1.0.5 功能」

## 1.0.4 更新内容（2026-12-14，已知加密回退，勿用）

- 合并 parity 分支：插件管理、定时任务、Git/工作区、子代理、宿主设置、桌面卡片、会话缓存与事件流、Markdown 渲染
- 配对/会话加密统一切到 `@kit.CryptoArchitectureKit`，修复真机上创建 Mac/Cipher 失败导致的配对问题
- 新增电脑网页版/内置浏览器（经加密通道打开宿主 Web UI）
- 工作区文件管理：新建、改名、删除、上传
- 修复 ArkTS 编译错误，补 hvigor 配置

## 1.0.5 功能

- 多宿主切换：保存多台已配对宿主并在 App 内切换（已完成：设置页「已配对的电脑」列表点选切换/单独删除/配对另一台；旧版单宿主配对自动迁移不丢；会话缓存、阅读位置、当前工作区按宿主隔离；切换后会话列表/设置/文件/自动化页切回时跟随当前宿主）
- 模型渠道管理（已完成：设置页「模型渠道与默认模型」查看自建/外部渠道、新建/编辑/删除自建渠道、拉取模型清单并勾选、编辑模型能力字段；新建渠道必须填写 API Key（经加密信封写入宿主凭据库、不保存在手机上），编辑时留空沿用已保存的 Key、填了则更换；默认模型可查看并更换——写入落点在运行时从宿主设置里确认、写后读回复验，确认不了时只读并说明，不猜配置）
- steer 插话（已完成：Agent 运行中输入栏上方二选一——「排队 · 等本轮结束」或「插话 · 立即打断注入」，插话走 `/session/send` 的 `mode:'steer'`，本地行标记已插话注入/已排队，发出即复位回排队；非运行中保持原发送）
- 接口控制台（已完成：设置页「接口控制台」内置常用只读端点目录——状态/连接候选/中转诊断/渠道/模型目录/插件自更新等点选即发；可自定义 method/path/body（path 可省前缀、查询串自动拆分、body 做 JSON 对象校验），写操作标注并二次确认；回包 JSON 格式化高亮展示，带成功/失败状态、耗时与中文错误）
- 插件自更新卡片（已完成：插件页顶部卡片展示宿主插件运行/已装版本，自动更新开关、检查更新（最新版/更新说明）、有更新时立即更新并轮询状态至完成/失败并展示上次结果；无自更新外壳或老宿主时只读说明不报错）

## 运行效果

1.0.9 于华为开发者空间鸿蒙云模拟器（HarmonyOS 7.0）连接测试宿主 DSH-Demo1 实截：

| 概览 | 左侧抽屉 | 会话列表 | 聊天 | 用量统计 |
|---|---|---|---|---|
| ![概览](docs/screenshots/v1.0.9/01-overview.jpeg) | ![抽屉](docs/screenshots/v1.0.9/02-drawer.jpeg) | ![会话](docs/screenshots/v1.0.9/03-sessions.jpeg) | ![聊天](docs/screenshots/v1.0.9/04-chat.jpeg) | ![统计](docs/screenshots/v1.0.9/05-stats.jpeg) |

## 功能

- 与 DSH 对话：流式回复、思考过程、工具调用与审批、追问排队 / 插话、中途停止
- 会话管理：新建、切换、搜索，离线缓存，断线自动重连
- 多宿主：可配对多台电脑并在设置里切换当前宿主，每台的凭据、会话缓存与当前工作区互相隔离
- 模型选择、图片附件、文件预览；定时任务、插件管理（含自更新）、工作区与 Git、宿主设置、模型渠道与默认模型、接口控制台
- 消息通道（企业微信 / 飞书 / 微信 ClawBot / 钉钉 / Telegram）与 QQ 机器人——需要 DSH 插件 dsh-mobile-channels
- 凭据安全卡、连接器、终端、服务器浏览器——需要服务器扩展包 DSH Mobile Companion
- 电脑网页版（经加密预览管道）、亮 / 暗 / 跟随系统主题、桌面卡片、协议自检

### 纯 DSH 与插件 / 扩展包的功能差异

| 功能 | 只装 DSH + 移动端插件 | 另装 dsh-mobile-channels | 另装扩展包 Companion |
|---|---|---|---|
| 会话、文件、工作区 / Git、插件、模型、定时任务、宿主设置、网页版 | ✅ | ✅ | ✅ |
| 消息通道、QQ 机器人 | 显示安装命令 | ✅ | — |
| 凭据（服务器端）、连接器、终端、服务器浏览器 | 显示安装命令（凭据可「只存手机」） | — | ✅ |

## 部署与使用

### 1. 部署 DSH 宿主（电脑或 Linux 服务器）

需要 Node.js 22+（推荐 24）。

```bash
mkdir -p ~/dsh && cd ~/dsh
npm i @deepseek-ai/dsh dsh-mobile-plugin
# 用 DeepSeek 官方 Key
export DEEPSEEK_API_KEY=sk-...
# 或者走自己的 OpenAI 兼容网关（例如 new-api），Key 填网关令牌
# export DEEPSEEK_BASE_URL=https://your-newapi.example.com
npx dsh web --no-open --port 3080
```

浏览器打开 `http://<宿主IP>:3080`，在「插件」里启用 **dsh-mobile-plugin**。长期运行建议用 systemd：

```ini
# /etc/systemd/system/dsh.service
[Unit]
Description=DSH host
After=network-online.target

[Service]
WorkingDirectory=/opt/dsh/app
Environment=DSH_HOME=/opt/dsh/.dsh
Environment=DEEPSEEK_BASE_URL=https://your-newapi.example.com
EnvironmentFile=-/opt/dsh/env
ExecStart=/usr/bin/node node_modules/@deepseek-ai/dsh/lib/bin.js web --no-open --port 3080
Restart=always

[Install]
WantedBy=multi-user.target
```

`systemctl enable --now dsh`。手机与宿主不在同一网络时，在插件的「远程访问」里填中转地址（自建中转或官方中转均可），中转只能看到密文。

### 2. 安装 App

- 应用市场邀请测试：1.0.5 已提交邀请测试（群组 DSH，2026-12-16 至 2027-03-16），通过后受邀用户点邀请链接即可在应用市场安装；想参与测试请联系作者加入测试群组；
- 自行编译：克隆本仓库，`ohpm install` 后 `hvigorw assembleHap --mode module -p product=default`，用自己的调试证书签名后 `hdc install -r` 安装（需开发者模式）。仓库里发布签名的包无法直接装到个人设备。

### 3. 配对

1. 宿主网页 → 插件 → 移动配对，生成二维码/邀请（`dshpair://v1?data=…`，一次性、限时）。
2. 手机打开 App，扫码，或复制邀请原文后点「用粘贴的内容配对」。
3. 配对成功后自动进入会话列表；凭据过期或被吊销时会提示重新扫码。

### 4. 可选：消息通道插件（企业微信 / 飞书 / 微信 / 钉钉 / Telegram / QQ）

在 DSH 所在电脑上，以运行 DSH 的普通用户执行（不要 sudo；脚本自动识别装了移动端插件的 profile）：

```bash
curl -fsSL https://github.com/qdmz/dsh-mobile-channels/releases/latest/download/install.sh | bash
```

装好后重启 DSH（移动宿主服务如 `sudo systemctl restart dsh-host`），App 里「消息通道」点「重新检测」。改配置 / 审批需要这台手机在 DSH 设备管理里有写权限（files.write）。说明见 https://github.com/qdmz/dsh-mobile-channels

### 5. 可选：服务器扩展包 DSH Mobile Companion（凭据、连接器、终端、服务器浏览器、Agent 管理与协作群）

在 DSH 所在 Linux 服务器上（root）：

```bash
curl -fsSL https://cdn.jsdelivr.net/gh/qdmz/dsh-android-app@main/host-tools/companion/install.sh | sudo bash -s -- --all
```

jsDelivr 不通时把地址换成 `https://raw.githubusercontent.com/qdmz/dsh-android-app/main/host-tools/companion/install.sh`。全部端口只绑 127.0.0.1，App 经加密预览管道访问。第一次打开相关页面时自动与扩展包配对；换手机后在服务器上执行 `sudo dsh-companion reset-pairing`。说明见 https://github.com/qdmz/dsh-android-app/tree/main/host-tools/companion

### 常见问题

- **协议自检「kit.gcm.seal pair：build context for init failed!」**：1.0.5 自检本身的写法问题（不影响配对与对话），1.0.6 已修复。
- **消息通道页「插件已运行，但没有登记到手机」**：插件没装在移动端插件所在的 profile，按页面上的命令重装并重启 DSH。
- **扩展包页面「连不上」/ 预览管道握手失败**：经中转时，中转需放行 WebSocket 升级（nginx 配 `Upgrade` / `Connection` 头）。

- **upstream error: tunnel closed**：1.0.2 及更早版本会发送中文设备名头导致宿主断连，升级到 1.0.3。
- **503 that host is not connected to this relay**：宿主没在线或没连上中转，检查宿主进程和远程访问设置。
- **e2ee-clock-skew**：手机与宿主时间相差超过 5 分钟，校准时间。

## 从源码构建

DevEco Studio 6.x 打开工程，或命令行：

```bash
hvigorw assembleHap --no-daemon -p buildMode=release
```

发布签名：仓库内 `build-profile.json5` 不含证书路径与密码，默认出未签名包。签名构建二选一：
① 按 [build-profile.signing.example.json5](build-profile.signing.example.json5) 模板，把 `signingConfigs` 填入本地副本——证书/Profile/keystore 路径指向本地 `signing/` 目录（已 gitignore），密码从环境变量 `DSH_SIGN_STORE_PASSWORD` / `DSH_SIGN_KEY_PASSWORD` 注入生成 `signing/build-profile.signed.json5`（不入库），构建时临时覆盖根 `build-profile.json5`、构建后还原；
② 构建未签名 `.app`（`hvigorw assembleApp -p buildMode=release`）后用 SDK 的 `hap-sign-tool.jar sign-app` 整包签名，密码同样走环境变量传参、不落文件。
填好的签名配置与密码切勿提交入仓。

---

## 开发说明（协议实现）


按 WNLUO 的 `dsh-mobile-plugin` 仓库里的《移动端接口契约》
（`docs/mobile-api-contract.md`，辅以 `lib/shared/e2ee*.js`、`lib/mobile/*.js`
等源码核对字段）新写的 HarmonyOS 原生客户端。目标平台 **HarmonyOS 6.1.0
(API 23)**，ArkTS + ArkUI。它连的是电脑上的 DSH 宿主插件：安卓/iOS 官方 App
未开源，本工程是按同一份契约独立实现的第三个端。

> 状态：1.0.5 (1000005) 已于 2026-12-16 编译发布并提交邀请测试（修复 1.0.4 加密回退）。1.0.4 于 2026-12-14 合并 parity 分支
> （插件管理、定时任务、Git/工作区、子代理、宿主设置、桌面卡片、会话缓存/
> 事件流、Markdown 渲染等），并把配对/会话加密本体 E2ee.ets 与协议自检统一
> 切到 `@kit.CryptoArchitectureKit`（老模块在真机创建 Mac/Cipher 失败），
> 1.0.4 已提交应用市场邀请测试（公开测试待备案与 AI 安全评估）。1.0.5 计划功能（开发中）：多宿主切换（已完成）、
> 模型渠道管理（已完成，默认模型写入运行时确认落点+读回复验、确认不了只读）、
> steer 插话（已完成）、接口控制台（已完成）、插件自更新卡片（已完成）。
> 本机没有 DevEco/hvigor 工具链，**未在本机编译过**；构建走实践中心，
> 发布前须真机跑协议自检与扫码配对，再发布签名提审 AGC。

## 契约要点（实现依据）

### 连接与配对（协议 v2）

- 二维码原文是 `dshpair://v1?data=<encodeURIComponent(JSON)>`，JSON 里有
  `instanceId`、一次性票据 `ticket`（32 字节，只在二维码里出现，**绝不经过
  中转**）、候选地址（`lanUrls` / `relayUrl(s)` / `directUrl` / `routes`）。
- 配对密钥：`pairKey = HKDF-SHA256(ikm=ticket, salt=instanceId 的 UTF-8,
  info="dsh-pair-v2")`。
- 配对请求 `POST /api/mobile/v1/pair`（无鉴权）：把
  `{ deviceKey, keyId, device }` 用 pairKey 以 AES-256-GCM 封成 `sealed`
  （标准 base64），AAD = `pair|v2|<instanceId>`。
- 回包 `{ ok, proto:2, sealed }` 用同一把钥匙解封，得到长期凭据 `token`
  （T1 凭据，token / cookie / deviceCredential 是同一枚）、`deviceId`、
  `credentialExpiresAt`、`serverTime` 等。**回包必须当密文读，不允许回退
  明文**；配对成功后票据/配对码即被宿主作废，一次性。
- 请求凭据携带：请求头 `X-Dsh-Device-Credential: <token>`（或
  `Authorization: Bearer <token>`）。401 的明文 code 有 `device-revoked` /
  `device-expired` / `unauthorized`——都意味着重新扫码，不要盲目重连。
- **没有手输六位码**：那是 v1 旧形状，契约明确说新客户端不应再实现；
  手动入口是「粘贴邀请原文」，与扫码同一条路径。
- 候选顺序：局域网/直连在前，中转在后逐个试；配对成功后立刻用新凭据打一发
  `GET /status`（全信封往返）验证可用，才进会话列表。

### v2 链路加密（中转只见密文）

- 会话密钥由设备主密钥派生：`HKDF-SHA256(ikm=deviceKey, salt=空)`，
  info 分别为 `dsh-v2|up` / `dsh-v2|down` / `dsh-v2|sig`，三钥分离。
- 请求信封：body = `{"v":2,"c":"<base64>"}`，c 是 up 密钥封的明文 JSON，
  AAD = `v2|up|<METHOD>|<PATH>`；密文形状恒为 `nonce(12) || 密文 || tag(16)`。
- 私密查询参数（`path` / `query` / `refs`）不进 URL，封进 `X-Dsh-Params`
  头（AAD = `v2|params|<ts>|<nonce>`）；其余参数留在 URL。
- 签名：规范串
  `v2\n<METHOD>\n<PATH>\n<QUERY>\n<TS>\n<NONCE>\n<HEX(sha256(线上密文字节))>`
  用 sig 密钥做 HMAC-SHA256，base64url 后放 `X-Dsh-Sig`；另带
  `X-Dsh-Proto: 2`、`X-Dsh-Instance`、`X-Dsh-Key-Id`、`X-Dsh-Ts`、
  `X-Dsh-Nonce`。本机与宿主时钟偏差超 ±5 分钟会被拒（400
  `e2ee-clock-skew` 带 `serverTime`），客户端按偏移校准后重发一次。
- 响应信封 `{ v:2, n, c }` 用 down 密钥解，AAD =
  `v2|down|<METHOD>|<PATH>|<请求ts>|<请求nonce>`；**列表类响应**是外层明文
  （`ok`/`revision`/`generatedAt`）+ 内层 `env` 信封，两边都要读。
- 错误响应永远明文（401/403/503 与带 code 的错误），解不开信封也要能读出
  错误——客户端先按错误处理再谈解封。
- 中转只是普通 HTTP 转发面：向中转 base 发同样的路径 + `X-Dsh-Instance`
  头即可，所以客户端侧「局域网/中转」只是 base 不同、代码同一套。

### 第一期用到的端点

| 方法 | 路径 | 用途 |
|---|---|---|
| POST | `/api/mobile/v1/pair` | 配对（无鉴权，sealed 往返） |
| GET | `/api/mobile/v1/status` | 状态快照 / 配对后凭据验证 |
| GET | `/api/mobile/v1/sessions` | 会话列表（`rev` 条件刷新，`archived=1` 分页） |
| GET | `/api/mobile/v1/session/messages` | 消息（`afterSeq` 增量 / `beforeSeq` 回翻 / `limit`） |
| POST | `/api/mobile/v1/session/send` | 发送（必带 `clientMessageId` 去重） |
| POST | `/api/mobile/v1/session/read` | 标记已读 |
| POST | `/api/mobile/v1/session/stop` | 停止当前轮 |
| GET | `/api/mobile/v1/session/stream` | SSE 流式（见下） |
| GET | `/api/mobile/v1/directory/listing` | 目录浏览（`path` 走 X-Dsh-Params） |

### 流式（SSE）

`GET /session/stream?sessionId=…&lastSeq=…`，线上是标准 SSE 记录
（`retry:`、可选 `id:`、`data: <JSON>`，另有 `:` 开头的填充注释行忽略）。
v2 时每帧 `data` 是信封 `{v,n,c}`，用 down 密钥解，
AAD = `v2|down|sse|<path>|<流请求ts>|<流请求nonce>|<帧序号>`，帧序号从 1
起逐帧 +1。帧 payload 常见类型：`assistant/chunk`（`data.chunk.text` 文本
增量）、`assistant/message`（整条定稿）、`session/heartbeat`、
`session/live-steps`、`session/resync-required` 等。流不可用时回落
`/session/messages` 的 `afterSeq` 轮询——契约明示这是等价通道。

### 正确性裁判

宿主仓库 `test/e2ee-vectors.json` 是官方测试向量（固定
ticket/deviceKey/instanceId 下的 pairKey、三把会话钥、签名样本）。
本工程 `E2eeSelfTest.ets` 已内置契约 §3 印出的期望值，配对页有「协议
自检」按钮；**联调前先把自检跑绿**。向量文件里的 pairSealed/upSealed
解封两条还没进自检（需要把该 json 的 hex 字段引进来），是联调前的补项。

## 工程结构

```
dsh-harmony-app/
├─ AppScope/app.json5                  应用级配置（bundleName com.qdmz.dshclient）
├─ build-profile.json5                 构建/签名配置（签名待 DevEco 回填，见下）
├─ oh-package.json5 / hvigorfile.ts
└─ entry/
   ├─ build-profile.json5 / oh-package.json5 / hvigorfile.ts
   └─ src/main/
      ├─ module.json5                  EntryAbility + INTERNET/CAMERA/ACCESS_BIOMETRIC/MICROPHONE 权限
      ├─ ets/entryability/EntryAbility.ets
      ├─ ets/common/
      │  ├─ Bytes.ets                  base64/base64url/hex/UTF-8 字节工具
      │  ├─ Models.ets                 契约数据结构（配对/会话/消息/目录）
      │  ├─ E2ee.ets                   HKDF / AES-GCM / HMAC / AAD / 签名
      │  ├─ E2eeSelfTest.ets           官方向量自检
      │  ├─ Store.ets                  preferences：设备身份 + 宿主会话/凭据
      │  ├─ Pairing.ets                二维码解析、候选排序、配对全流程
      │  └─ ApiClient.ets              v2 信封请求、时钟校准、SSE 流
      ├─ ets/pages/
      │  ├─ Index.ets                  启动分发（已配对→列表，未配对→配对页）
      │  ├─ PairPage.ets               扫码 / 粘贴邀请 / 协议自检
      │  ├─ SessionListPage.ets        会话列表（rev 条件刷新 + 15 秒轮询）
      │  ├─ ChatPage.ets               聊天（SSE 流式 + 轮询回落、发送、停止）
      │  ├─ FilesPage.ets              目录浏览 + 文件管理（新建/改名/删除/上传）
│  ├─ HostWebPage.ets            电脑网页版（一次性令牌）/ 内置浏览器
      │  ├─ ScheduleEditPage.ets       定时任务新建 / 编辑表单
      │  ├─ PluginsPage.ets            插件管理（已安装 / 市场）
      │  ├─ SubagentPage.ets           子代理对话、续写、打断
      │  ├─ WorkspacesPage.ets         工作区列表、切换、新建、重命名、移除
      │  ├─ GitPage.ets                Git 状态 / diff / 暂存 / 提交 / 分支 / 历史 / 推送
      │  └─ HostSettingsPage.ets       宿主设置读取与按字段修改
      └─ resources/…                   字符串/颜色/页面清单/图标占位
```

## 在 DevEco Studio 里要做的事

1. **打开工程**：DevEco Studio 打开本目录；SDK 选 HarmonyOS 6.1.0 (API 23)
   （`build-profile.json5` 里 `targetSdkVersion`/`compatibleSdkVersion`
   已写 `6.1.0(23)`，如本机 SDK 版本号写法不同按 DevEco 提示对齐）。
2. **配置签名**：`File > Project Structure > Signing Configs`，登录自己的
   开发者帐号生成调试证书与 Provision Profile，或按
   `build-profile.signing.example.json5` 模板手填本地签名配置（密码走
   环境变量、填好的文件不入库，见上方「从源码构建」）。云手机是调试目标，
   必须用调试签名。
3. **先跑协议自检**：构建并装到云手机（或模拟器），打开 App → 配对页 →
   点「协议自检」，五项全绿再继续。若某项红，先查 `E2ee.ets` 顶部注释列的
   SDK 细节（算法名字符串、GCM authTag 取法在 `gcmEncrypt` 里有 TODO，
   两种口径都兼容了，按自检结果删掉不走的那条）。
4. **构建 hap**：`Build > Build Hap(s)/APP(s) > Build Hap(s)`。
5. **装到云手机 / 真机**（地址以自己的设备为准）：

   ```
   hdc -t <设备地址:端口> install entry/build/default/outputs/default/entry-default-signed.hap
   ```

   （hap 实际输出路径以构建结果为准。）
6. **真机联调**：电脑上开 DSH 插件的移动端配对页 → App 扫码 →
   会话列表出现电脑上的会话 → 进聊天发一条、看流式增量 →
   文件页从主目录下钻一层。四步都通，第一期即达标。

## 已知桩 / TODO（诚实清单）

- `E2ee.ets` GCM 加密的 authTag 取法做了双口径兼容 + TODO，需在 DevEco
  按 SDK 版本确认后收敛为一条（自检 + 向量解封是裁判）。
- `E2eeSelfTest.ets` 还差 pairSealed 解封 / upSealed 复现两条向量（要引
  `test/e2ee-vectors.json` 的 hex 字段），联调前补齐。
- `ApiClient.openSessionStream` 用 `requestInStream` 做 SSE，事件名/回调
  签名标了 TODO 需按目标 SDK 核对；即使流接不上，聊天页会自动回落轮询，
  功能不断档。
- `keyId` 的生成：契约只规定形状（16 位 hex）与「宿主按它查 deviceKey」，
  未规定派生方式（向量里的 keyId 是独立给定值），本工程独立随机生成并与
  deviceKey 成对落盘。
- 响应压缩（信封 `z` 字段）：客户端从不发 `X-Dsh-Accept-Enc: g`，正常
  不会收到；真收到会明确报错，不假装能解（契约 §5 压缩流程本身待补）。
- 图标是 1×1 占位 PNG；应用名、文案是初稿。

## 第二期清单

- **审批点按**：`session/question` 的问题帧渲染 + `/session/respond`
  （或 `/question/respond`，以契约 §4 的分组为准逐个对源码）提交回答。
- **文件下载/上传**：下载走 `/file/content` 的分帧信封
  （AAD = `v2|down|file|<path>|<nonce>|<seq>`）；上传走 v3 分片
  `/upload/begin|chunk|finish|abort`（分片 AAD 独立口径，见契约 §5）。
- **Push Kit**：杀进程后的完成提醒——先向宿主注册
  `POST /push-token`（契约端点已留），再接 Push Kit 的 token 与点击拉起。
- **离线历史**：配对回包的 `historyKey` 已存下，待做加密快照
  （`/sync/tickets` + 快照信封）的离线只读。
- 其余契约端点按需接：新建会话（`/session/create`）、命令面板
  （`/commands`）、git 状态、定时任务、子代理、主机设置等。

## 构建记录

- 2026-11-25：在华为鸿蒙开发实践中心（HarmonyOS 6.1.0 / API 23）首次构建成功，
  `hvigorw assembleHap --mode module -p module=entry -p product=default -p buildMode=debug --no-daemon`，
  产出未签名 debug 包 `entry-default-unsigned.hap`（273,499 字节）。
- 实践中心环境要点（本地 DevEco 构建不需要）：
  - 需 `hvigor/hvigor-config.json5`：`{"modelVersion": "6.1.0", "dependencies": {"@ohos/hvigor-ohos-plugin": "file:/root/command-line-tools/hvigor/hvigor-ohos-plugin"}}`
    （该插件不在 npmjs/ohpm 公共 registry，只能引环境本地路径）。
  - 项目根 `.npmrc`：`@ohos:registry=https://ohpm.openharmony.cn/ohpm/` 与
    `registry=https://registry.npmjs.org/`；用户目录下也需有 `.npmrc`。
  - `build-profile.json5` 已移除占位的 signingConfigs（缺证书材料时 schema 校验不过）；
    装机前需在 AGC 申请调试证书 + Profile 后回填签名配置，产出才会是 signed HAP。

## 功能清单（feat/parity-with-reference）

参考 [stlin256/DSH-Harmony](https://github.com/stlin256/DSH-Harmony) 的功能与交互设计（该项目为 AGPL-3.0，本工程**只借鉴设计，代码全部独立实现**，未复制其源码、图标或截图），后端仍走 WNLUO `dsh-mobile-plugin` 契约与 v2 E2EE。

| 功能 | 状态 | 契约端点 |
|---|---|---|
| Markdown / 代码高亮 / 表格 / diff 渲染 | ✅ | — |
| 工具过程折叠与步骤详情 | ✅ | `/session/step` |
| 审批（允许一次 / 拒绝） | ✅ | `/approval/respond` |
| 提问与计划评审 | ✅ | `/question/respond` |
| 停止当前轮 | ✅ | `/session/stop` |
| 输入栏图片附件（压缩后内联） | ✅ | `/session/send` 图片块 |
| 模型选择 | ✅ | `modelSelection` |
| SSE 断线重连、看门狗、轮询兜底 | ✅ | `/session/stream` |
| 本地缓存 + 增量同步、阅读位置恢复 | ✅ | `afterSeq` / `beforeSeq` |
| 文件只读预览（文本/代码/Markdown/图片） | ✅ | `/file/read` |
| 会话列表即时刷新、搜索、置顶、归档、新建 | ✅ | `/events/stream` 等 |
| 前台/后台本地通知 | ✅ | — |
| 设置页（地址、凭据、重新配对、外观、自检、版本） | ✅ | — |
| 亮暗模式 / 跟随系统 | ✅ | — |
| 定时任务运行/暂停/恢复/删除 | ✅ | 自动化端点 |
| 定时任务新建 / 编辑表单（名称、提示词、间隔或 cron、工作目录、Agent 预设、启用开关） | ✅ | `/schedule/create`、`/schedule/update`、`/agent-presets` |
| 插件管理：已安装 / 市场、安装、卸载、启用停用、进度与取消 | ✅ | `/plugin/market*`、`/plugin/catalog` |
| 子代理会话页：查看对话、续写、打断 | ✅ | `/subagents`、`/subagents/prompt`、`/subagents/interrupt`、`/session/messages`（带父地址） |
| 工作区：列表、切换（本机当前工作区）、新建（目录浏览/新建文件夹）、重命名、移除 | ✅ | `/workspaces`、`/directory/list`、`/directory/create`、`/workspace/create|rename|delete` |
| Git：状态、diff、暂存/取消暂存、提交、分支切换/新建、历史与提交详情、推送 | ✅ | `/git/repo|status|diff|log|show|branches|stage|unstage|commit|checkout|push` |
| 宿主设置：读取与按字段修改 | ✅ | `/host-settings`、`/host-settings/mutate` |
| 桌面卡片 2×2 / 2×4 | ✅（独立提交 ec22753，可回退） | — |
| 远程推送（Push Kit） | ❌ 契约暂不支持（宿主仅 APNs 通道） | — |
| 通用文件附件 / v3 分片上传 | ❌ 聊天附件仍仅图片块；工作区上传走 v2 分片（见下行） | — |
| 电脑网页版 / 内置浏览器 | ✅（2026-12-14 新增，未真机验证） | `/host-web` |
| 工作区文件管理：新建文件/文件夹、改名、删除、上传到当前目录 | ✅（2026-12-14 新增，未真机验证） | `/file/create|rename|delete`、`/directory/create`、`/upload/begin|chunk|finish|abort` |

### 契约不支持 / 只能部分实现的地方（本轮）

- **定时任务「模型」**：`/schedule/create|update` 的字段只有 `title / prompt / timing / target`，没有 model。
  表单改为选 **Agent 预设**（`target.create.agentPreset`），模型由预设或宿主默认决定；工作目录走
  `target.create.cwd`，只对「新会话」类投递生效。新建接口没有 `active`，「建好即停用」= 新建后紧跟 `/schedule/pause`。
  手机端只编辑「固定间隔」和「cron」两种规则，daily / weekly / at / rrule 编辑时保持原规则不动。
- **Git 拉取（pull / fetch）**：宿主 `git.js` 明确不做 fetch、pull、merge、rebase、丢弃改动、强推、删远端分支，
  契约里也没有对应端点，**未实现**；推送只推当前分支到已有上游（没上游 / 落后远端时宿主拒绝）。
  AI 生成提交信息（`/git/commit-message`）需要选 provider/model，本轮未接；GitHub PR 相关端点（`/git/prs` 等）也未接。
- **工作区「切换」**：契约没有宿主侧「当前工作区」概念。App 把选中的工作区记在本机，
  新建会话时把它的目录作为 `/session/new` 的 `cwd`；Git 页按 workspaceId 打开。
- **私密参数**：`path` 一律走 `X-Dsh-Params`；但宿主只把 `path / query / refs` 三个键从密文头搬回查询串，
  所以 Git 的 `repo`（仓库根绝对路径）和插件市场的搜索词 `q` **只能留在 URL 上**（中转能看到这两个值，正文仍全程加密）。
- **子代理实时流**：子会话没有给手机的独立 SSE 入口，子代理页用 3 秒一次的 `afterSeq` 轮询；
  步骤详情（`/session/step`）没有子会话地址参数，子代理页点步骤只提示去电脑端看。子代理续写只发文本（宿主图片能力需探测，未接）。
- **宿主设置**：只改宿主 `fields` 里根层的 boolean / enum / number / string 字段；`map` 型字段（如权限档 presets）、
  没有 `fields` 的命名空间、密钥槽一律只读（契约不下发密钥值，手机端不写密钥）。宿主 `writable=false` 时整页只读。
- **插件**：承载本 App 连接的 `dsh-mobile-plugin` 不给停用 / 卸载入口（宿主也会 403）；插件更新（`/plugin/market/update`）、
  npm 源选择（`/registries`）、说明文档（`/detail`）、`/plugin/self*` 自更新本轮未接。

### DevEco 验证要点

1. 先跑协议自检（配对页、设置页均有入口），确认 E2EE 未受影响。
2. ArkUI 编译风险点：Span 的 `onClick` / `textBackgroundStyle`；单页三个 `bindSheet` 与 `bindContextMenu`；`Refresh({ refreshing: $$this.pulling })`；子组件对象型 `@Prop`；卡片内无类型对象字面量。
3. SSE：`requestInStream` 增量帧、断流重连、横幅。
4. `/file/read`：响应头 `content-type`、`x-dsh-file-size` 能否读到。
5. 图库选图与压缩、深色模式状态栏。
6. 桌面卡片构建失败时 `git revert ec22753`。
7. 本轮新增页面（ScheduleEditPage / SubagentPage / WorkspacesPage / GitPage / HostSettingsPage）与改版的 PluginsPage：
   - ArkUI 风险点：`@Builder` 参数里传箭头函数（chip / smallChip / actionChip）；`Flex({ wrap: FlexWrap.Wrap })` 里混 `if` 与 builder 调用；
     `ListItem` 内 if/else 分支；`TextInput.type(InputType.Number / NUMBER_DECIMAL)`；列表里 `Toggle` 的 `onChange` 在重建时是否误触发
     （代码已用「新值 ≠ 当前值」守卫）；PluginsPage 的模块级 `sleep()`（`new Promise<void>((resolve) => …)`）。
   - 定时任务：新建「每 1 天」与 cron `0 9 * * 1-5`、指定工作目录与 Agent 预设、关闭启用后保存 → 列表应显示「已暂停」；
     电脑上改同一条后手机再保存应提示冲突（`schedule_conflict`）。
   - 插件：市场页能否读到社区清单（宿主需能访问外网）；安装一个小插件看进度条与「需重启 / 已生效」提示；启停开关与取消确认后开关回弹；
     卸载确认；`dsh-mobile-plugin` 行不应出现开关与卸载。
   - 子代理：在派过子代理的会话「⋯」里点子代理 → 能看到对话；可继续子代理发一条、运行中点「打断」；一次性子代理只读。
   - 工作区与 Git：添加工作区（浏览目录、新建文件夹、设为工作区）、重命名、移除确认；切换当前工作区后在会话列表新建会话，
     会话 cwd 应为该目录；Git 页看 diff（未暂存 / 已暂存 / 历史提交内文件）、单文件与全部暂存、提交、新建并切换分支、
     有改动时切分支应提示 DIRTY、推送确认（无上游时提示）。
   - 宿主设置：切一个 boolean、点一个 enum、改一个 number（越界提示）；restart 生效项先弹确认；电脑端同时改动后应提示冲突并刷新。

### 2026-12-14 新增：网页版 / 浏览器 / 文件管理（待实践中心构建 + 真机验证）

- **电脑网页版**：会话列表「网页版」与设置页「工具」均有入口。经加密通道
  `GET /host-web` 现取宿主 web 端口与一次性登录令牌（guarded，只有已配对设备
  拿得到），拼地址在 ArkWeb 里以已登录身份打开；令牌只活内存、不落盘不进日志、
  地址栏不显示。宿主回 `available=false`（no-port / no-launch-token）时如实提示
  并退回「请在电脑上打开网页版」。局域网/直连候选换端口直达；中转候选拼中转
  源站，中转是否转发网页版**未实测**（宿主另有 preview 管道 `mode=webapp`
  本地代理方案，本轮未实现），打不开时可用「系统浏览器打开」或回电脑打开。
- **浏览器**：同一页地址栏输入任意网址打开（无协议自动补 http/https），
  「系统浏览器打开」经 `openLink` 交给系统浏览器；网页版地址也可这样打开，
  但带一次性令牌，不要转发分享。
- **工作区文件管理**：文件页工具栏新建文件（可带初始内容）、新建文件夹、
  上传到当前目录（系统文件选择器选任意文件，v2 base64 分片带 `destPath`，
  上限 64MB，重名宿主自动加后缀）；文件行「改名 / 删除」（删除二次确认）。
  宿主只改/删文件不动车目录，目录行无此入口；同名 409 确认后才覆盖；
  写操作只在允许区（已登记工作区 ∪ 会话项目目录），越界 403 如实显示。
- ArkUI 风险点：`@kit.ArkWeb` Web 组件属性/事件签名、`@kit.CoreFileKit`
  DocumentViewPicker、`fs.readSync` 带 offset/length 选项、`ClickEvent.stopPropagation`，
  均待实践中心构建核对。
