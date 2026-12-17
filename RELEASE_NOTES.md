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

## 1.0.5（versionCode 1000005，2026-12-16）

见 README「1.0.5 更新内容」/ see README.
