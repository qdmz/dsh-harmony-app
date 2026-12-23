# 更新记录

## 1.0.10（2026-12-23，审查修复）

- 隐私政策 `docs/privacy-policy.md`（中英）+ 首次启动同意弹窗（要点 + 完整政策链接，同意前不进配对/不申请敏感权限/审批轮询不联网，同意持久化）；关于页隐私政策入口。
- release 混淆开启（`entry/build-profile.json5` + `entry/obfuscation-rules.txt`：局部/顶层/导出名混淆，协议 JSON 属性名与 router 文件名保留并注明原因）。
- 根 `build-profile.json5` 删重复 `products`；签名配置模板 `build-profile.signing.example.json5`（路径本地 `signing/`、密码环境变量注入，README 中英说明）。
- 扩展页 ArkWeb 显式 `.fileAccess(false)` + file 协议只放行当前扩展目录；bridge fetch 校验 service == 当前扩展 slug。
- 残余硬编码中文（抽屉字标/设备名/收藏提示/卡片默认文案等）改走 `T()` 双语，字符串键三份资源同步（每份 1915 键）。
- `release/` 下 hap/app 移出版本库（本地保留、SHA256 留档入仓）；当前树个人信息注释清理（git 历史不动）。
- 版本 1.0.10 / 1000010，无新权限，配对与对话协议未改。

## 1.0.9（2026-12-21，与安卓版界面与功能补齐）

- 共享抽屉组件 `components/NavDrawer.ets`：29 个顶层页面左上角 ☰ 打开同一抽屉，分组条目对齐安卓 27 项 + 文件/网页版/QQ 机器人/关于；单色字标图标；撤顶部 chip 行；宽屏 ≥840vp 概览/会话列表抽屉常驻。
- 新增 5 页：概览 HomePage、用量统计 StatsPage、设备与连接 DevicesPage、内置浏览器 BrowserPage、划词入口 ClipHelpPage（main_pages 共 39 页）。
- 系统分享接收文本（module.json5 sendData + general.text，EntryAbility 解析落划词页）；划词选字菜单入口鸿蒙手机平台不可行（SelectionExtensionAbility 仅 API 24 + 2-in-1 外接键鼠），以分享/粘贴替代，证据见 SYNC-1.0.9.md。
- 换机同步：ScanKit 官方二维码生成（导出/同步券）、扫码导入、同步券消费配对（Pairing 转发 ticketId，配对页扫券同路）。
- Git PR 页签（列表/详情/检查/评论/标可评审/合并）；扩展卡片聊天内渲染 + slug 直达扩展页；技能/预设抽屉两项同页 tab 参数区分；关于页 AppGallery Kit 更新检查。
- 6 页（技能/MCP/扩展/收藏/产物/换机同步）内部文案国际化，新增 365 个字符串键三份资源同步（每份 1870 键）。
- 收藏搜索分词加权；产物保存到系统文件（DocumentViewPicker）、http 音视频直放。
- 版本保持 1.0.9 / 1000009。沙箱无 hvigor 未本地编译，静态验证见 SYNC-1.0.9.md；实践中心构建签名后提交邀请测试。1.0.8 邀请测试已通过。

## 1.0.8（2026-12-21，两版 1.0.7 合并，已提交邀请测试审核中）

- 合并主线 1.0.7（新视觉、Agent 管理、协作群，详见 README「1.0.7 更新内容」）与安卓同步线 1.0.7（以下 6 个新页面），升版 1.0.8 / versionCode 1000008 一次构建发布邀请测试。

- 同步安卓版 v1.1.0 的技能与 Agent 预设管理：技能列表/预览/新建/编辑/停用/回收站恢复，预设读正文/设默认/复制/删除。
- 新增会话产物页：`presentedFiles` 与文本路径识别、宿主存在性/大小核查、HTML/视频/音频/图片/文本预览、其它文件下载到缓存、收藏与复制路径。
- 新增收藏离线库：本地保存、搜索、标签筛选、详情/复制/删除、手动新建、整库 JSON 剪贴板导出/导入；聊天可收藏整段对话。
- 新增扩展页宿主：catalog 清单、逐文件下载与 sha256 核对、ArkWeb 打开；`ReactNativeWebView.postMessage` bridge 支持 ready/error/card/close/toast/fetch/action，fetch 经 `/extension/data` 代取。
- 新增 MCP 服务器管理：列表、启停、添加、编辑、删除；env/headers 不回显、不编辑，避免在手机端暴露密钥。
- 新增换机同步：不含凭据的偏好文本导出/导入、一次性同步券申领与复制。
- 入口：会话列表顶部增加「技能」「收藏」快捷入口，设置工具组增加技能/MCP/扩展页/收藏/换机同步入口，聊天「更多」增加会话产物与收藏本会话；新入口文案接中英双语字符串资源（6 个新页面内部文案暂为中文）。视觉以主线新视觉为准。
- 版本升至 1.0.8（versionCode 1000008），`AppScope/app.json5`、`oh-package.json5`、入口模块版本与 `APP_VERSION` 同步。

> 构建状态：沙箱无 hvigor，未本地编译；走华为实践中心构建、签名后发 AGC 邀请测试，真机冒烟 6 个新页面。同步线报告见 `SYNC-1.0.7.md`。

## 1.0.5

- 多宿主切换、模型渠道与默认模型、steer 插话、接口控制台、插件自更新卡片。详见 README 的 1.0.5 段落。
