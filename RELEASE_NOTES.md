# Release notes / 版本说明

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
