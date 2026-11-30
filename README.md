# DSH 鸿蒙客户端（工程骨架）

按 WNLUO 的 `dsh-mobile-plugin` 仓库里的《移动端接口契约》
（`docs/mobile-api-contract.md`，辅以 `lib/shared/e2ee*.js`、`lib/mobile/*.js`
等源码核对字段）新写的 HarmonyOS 原生客户端。目标平台 **HarmonyOS 6.1.0
(API 23)**，ArkTS + ArkUI。它连的是电脑上的 DSH 宿主插件：安卓/iOS 官方 App
未开源，本工程是按同一份契约独立实现的第三个端。

> 状态：骨架 + 契约核心逻辑已实写（配对、v2 信封/签名、会话/消息/目录、SSE）。
> 本机没有 DevEco/hvigor 工具链，**未在本机编译过**；按本文「构建与安装」
> 在 DevEco 里打开后，先跑协议自检，再构建。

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
      ├─ module.json5                  EntryAbility + INTERNET/CAMERA 权限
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
      │  └─ FilesPage.ets              目录浏览（面包屑 + 下钻）
      └─ resources/…                   字符串/颜色/页面清单/图标占位
```

## 在 DevEco Studio 里要做的事

1. **打开工程**：DevEco Studio 打开本目录；SDK 选 HarmonyOS 6.1.0 (API 23)
   （`build-profile.json5` 里 `targetSdkVersion`/`compatibleSdkVersion`
   已写 `6.1.0(23)`，如本机 SDK 版本号写法不同按 DevEco 提示对齐）。
2. **配置签名**（当前 `signingConfigs` 只有占位）：
   `File > Project Structure > Signing Configs`，勾选自动生成签名，登录
   开发者帐号 **hw001929974**，让 DevEco 生成调试证书与 Provision Profile
   并回填 `build-profile.json5`。云手机是调试目标，必须用调试签名。
3. **先跑协议自检**：构建并装到云手机（或模拟器），打开 App → 配对页 →
   点「协议自检」，五项全绿再继续。若某项红，先查 `E2ee.ets` 顶部注释列的
   SDK 细节（算法名字符串、GCM authTag 取法在 `gcmEncrypt` 里有 TODO，
   两种口径都兼容了，按自检结果删掉不走的那条）。
4. **构建 hap**：`Build > Build Hap(s)/APP(s) > Build Hap(s)`。
5. **装到云手机**（实例到期前有效，过期需重新申请实例并换地址）：

   ```
   hdc -t 172.16.1.31:51000 install entry/build/default/outputs/default/entry-default-signed.hap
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
| 插件只读清单 | ✅ | 插件端点 |
| 桌面卡片 2×2 / 2×4 | ✅（独立提交 ec22753，可回退） | — |
| 定时任务新建表单、插件安装启停、子代理续写打断、git/工作区管理、宿主设置 | ⏳ 契约支持，待做 | — |
| 远程推送（Push Kit） | ❌ 契约暂不支持（宿主仅 APNs 通道） | — |
| 通用文件附件 / v3 分片上传 | ❌ 契约暂不支持（仅图片块；分片 AAD §5 待补） | — |

### DevEco 验证要点

1. 先跑协议自检（配对页、设置页均有入口），确认 E2EE 未受影响。
2. ArkUI 编译风险点：Span 的 `onClick` / `textBackgroundStyle`；单页三个 `bindSheet` 与 `bindContextMenu`；`Refresh({ refreshing: $$this.pulling })`；子组件对象型 `@Prop`；卡片内无类型对象字面量。
3. SSE：`requestInStream` 增量帧、断流重连、横幅。
4. `/file/read`：响应头 `content-type`、`x-dsh-file-size` 能否读到。
5. 图库选图与压缩、深色模式状态栏。
6. 桌面卡片构建失败时 `git revert ec22753`。
