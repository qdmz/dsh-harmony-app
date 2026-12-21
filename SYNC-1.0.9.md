# 鸿蒙版 1.0.9 与安卓版补齐报告

日期：2026-12-21
对照基线：安卓版 `~/workspace/dsh-android-app` v1.1.2（抽屉 `ui/Root.kt` 27 项三组）；鸿蒙版 1.0.9（f158164 抽屉初版之上补齐）。
结论先行：主会话向 Wu 明示的差距清单逐项已补齐或给出平台不可行实证；沙箱无 hvigor，未本地编译，静态验证通过项与 ArkTS 风险点见文末。构建/签名/邀请测试由主会话走实践中心，本报告不宣称已构建或已发布。

## 逐项对照

| 项 | 状态 | 实现 / 证据 |
|---|---|---|
| 概览 Home | 已补齐 | `HomePage.ets`：宿主状态卡、切换电脑、缺模块警告+修复命令、今日四卡、快捷入口 25 项（安卓实际 26 项，协作群无独立页未放入口）、AI 标注。接口 `/status`、`/plugins`、`/stats/overview?range=today`、`/monitor`。差：无自更新横幅（鸿蒙无自更新通道）、宿主切换 chips 而非顶栏下拉 |
| 抽屉条目 | 已补齐 | `components/NavDrawer.ets` 对齐安卓 27 项同序同组，另保留文件/网页版/QQ 机器人/关于；技能与 Agent 预设同页 tab 参数区分；协作群落 Agent 管理页（_recent groups + 拉群） |
| 用量统计 | 已补齐 | `StatsPage.ets`：`GET /stats/overview`，范围/原始-图表切换、6 指标卡、每日堆叠柱、构成、模型排行、会话排行、上下文构成、热力图。差：环形图以等比横条+图例替代、热力图 Flex 流式 |
| 设备与连接 | 已补齐 | `DevicesPage.ets` 四页签：本机连接（改名/线路探活/已配对电脑切换删除/解除配对）、已配对设备吊销、中转与局域网（开关/编辑/诊断/重启边车）、收件箱。接口与安卓一致（`/paired-devices`、`/relay/*`、`/inbox/*`、`/narration` 等）。差：无配对时间（本地无 pairedAt）、嵌套值 JSON 摘要 |
| 内置浏览器 | 已补齐（核心） | `BrowserPage.ets`：地址栏/搜索、后退前进刷新停止、进度、书签、历史、起始页、宿主网页版入口、系统浏览器打开。差：无经宿主 HTTP 代理线路、localhost 预览通道、桌面 UA、失败诊断（页面内已明示直连口径） |
| 划词入口 | 平台不可行 + 替代 | 鸿蒙划词服务 SelectionExtensionAbility 官方约束：API 24 起、仅外接键鼠 2-in-1、触屏选字不支持；本项目 SDK 23 phone/tablet 用不了（developer.huawei.com selection-services-intro）。替代：`ClipHelpPage.ets` 说明 + 粘贴/剪贴板 + 新建会话发送/存收藏；系统分享文本自动带入 |
| 系统分享导入 | 已补齐（文本） | `module.json5` 声明 `ohos.want.action.sendData` + `general.text`，EntryAbility `systemShare.getSharedData` 解析（content / 文本文件 uri 前 64KB）落划词页。未声明 general.file：任意文件去向未定，不假装接 |
| 抽屉全页可用 | 已补齐 | 29 个顶层页面左上角 ☰ 打开同一抽屉（PageHeader showMenu / NavMenuButton）；聊天、详情、编辑等子页面保持返回 |
| 图标体系 | 已补齐 | 抽屉统一单色字标（圆角底+单字，accent token），概览快捷入口单色文本字形；彩色 emoji 已撤（会话列表置顶/定时徽标改单色字形） |
| 换机同步二维码 | 已补齐 | ScanKit 官方 `generateBarcode.createBarcode`（QR、纠错 M，SDK 23 可用，官方建议 ≤512 字符，导出/券约 316/323 字符）；扫码导入偏好、消费同步券配对（`Pairing.ets` 转发 ticketId，配对页扫券同路，安卓尚无消费端）。差：收藏导出/导入仍剪贴板 JSON；模拟器不支持码图生成，真机才有码 |
| 6 页国际化 | 已补齐 | Skills/Mcp/Extensions/Favorites/Artifacts/DeviceSync 内部文案全抽 T()/TF()；全批新增 365 键（nav/ov/st/dv/br/clip/sk/mcp/ext/fav/art/dsync/gitpr/extcard/upd），zh_CN/en_US/base 每份 1870 键、键集一致。剩余中文仅注释与设备显示名常量「HarmonyOS 手机」 |
| 宽屏 | 部分 | ≥840vp 概览与会话列表抽屉常驻左侧、内容让位 288vp（onAreaChange + calc 宽度）；其余顶层页宽屏仍浮层抽屉。会话+聊天双栏未做：ArkUI router 页面栈结构下需重构聊天为组件嵌入，风险大于收益，本版不做 |
| Git PR | 已补齐 | GitPage PR 页签：列表/筛选/详情/检查/评论/标可评审/合并（Squash/Merge），接口与安卓 Endpoints 一致；安卓无创建 PR 接口，故未做创建；评论纯文本（安卓 Markdown） |
| 扩展卡片 | 已补齐 | 聊天内渲染 extension_present 卡片（标题/正文/slug 徽标/已更新），`/extension/cards` 回写覆盖，「打开扩展」带 slug 直达扩展页。注：安卓 UI 实际未渲染卡片（接口已定义未调用），鸿蒙此项超前 |
| 收藏搜索 | 已补齐 | 分词多关键词 AND + 字段加权排序，存储格式兼容；node 抽函数 9 项断言全过 |
| 产物保存/视频 | 已补齐 | DocumentViewPicker 保存到系统文件（失败回落缓存+复制路径）；http 音视频 Video 直放。差：无分享/系统打开、http 文件不能保存 |
| App 更新检查 | 已补齐 | 关于页 AppGallery Kit `updateManager.checkAppUpdate` + 系统升级框 + 市场详情 want 直达。官方 FAQ：未正式上架/邀请测试时 checkAppUpdate 抛错，页面已做兜底文案 |

## 静态验证（沙箱，无 hvigor）

- 三份 string.json 解析通过，每份 1870 键、键集一致、无重复；全部 T()/TF() 键在资源中存在；颜色 token 引用全部存在。
- main_pages 39 页，注册文件全部存在；相对 import 全部可解析；无 `any`；29 个顶层页均含抽屉浮层与打开入口。
- 括号配平脚本对 Markdown.ets / ArtifactDetect.ets / Design.ets 有既有误报（正则/注释内括号、注释示例 `app.color.xxx`），三文件本批未改动。

## ArkTS 编译风险点（实践中心构建时优先看）

1. 首次使用的官方 API：`@kit.ShareKit` systemShare 类型、`@kit.AppGalleryKit` updateManager、`generateBarcode.createBarcode`、DocumentViewPicker.save、ArkWeb controller.stop/onProgressChange/onTitleReceive/accessForward——均按官方文档写，本仓无先例。
2. `width('calc(100% - 288vp)')` 宽屏让位写法、onAreaChange 的 Area 类型与 Number(newArea.width)。
3. StatsPage build 内 reduce 箭头函数、DevicesPage 对象字面量数组传参、catch 变量转换。
4. NavDrawer ForEach 内嵌 ForEach + filter、@Prop 回调字段。
5. EntryAbility 热启动分享 loadContent 重载会重置页面栈（取舍已注明）。
6. 概览单色字形（▦▣◔⇄✂ 等）鸿蒙字体是否缺字，真机截图确认。

## 真机冒烟清单（邀请测试装机后）

1. 抽屉：会话列表与任意顶层页 ☰ 打开、条目跳转、当前项高亮；横屏/平板宽屏常驻。
2. 概览四卡数字与宿主一致、快捷入口逐个可达、缺模块警告（如有）命令可复制。
3. 统计各范围切换、图表/原始切换；设备四页签、吊销一个测试设备、中转开关。
4. 内置浏览器打开网页、书签/历史增删；分享一段文本到 DSH 移动端落划词页并新建会话。
5. 换机同步：导出码/券码真机显示、另一台扫码导入、扫券配对新机。
6. Git PR 列表/详情/合并（测试仓）；聊天扩展卡片渲染与直达；关于页检查更新不崩。
7. 英文模式抽查技能/MCP/扩展/收藏/产物/换机同步六页无中文残留。
