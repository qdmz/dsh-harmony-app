# DSH 移动端隐私政策 / Privacy Policy

生效日期 / Effective date：2026-12-23
适用范围 / Scope：DSH 移动端（Android 与 HarmonyOS 客户端，包名 `com.qdmz.dshclient`）。
联系方式 / Contact：https://github.com/qdmz/dsh-harmony-app/issues

## 中文

DSH 移动端是连接用户自己电脑或服务器上 DSH 宿主的客户端。应用本身不提供账号注册，
不运营收集用户内容的服务器，不出售个人信息，不接入广告或行为分析 SDK。

### 我们处理什么、为什么处理

- **配对与连接信息**：扫码或粘贴邀请后，应用在本机保存设备身份、宿主标识、连接候选地址
  和宿主签发的设备凭据，用于再次连接用户自己的宿主。一次性配对票据只用于完成配对。
  解除配对或清除应用数据可删除本机保存的对应记录；宿主侧设备记录需在宿主上吊销。
- **会话与文件内容**：用户输入的消息、选择的图片/文件、会话列表、工作区文件和工具结果，
  在用户与自己配置的 DSH 宿主之间传输，以完成对话和远程操作。宿主再调用的模型或第三方
  服务由用户在宿主侧配置，其数据处理受相应服务条款约束。
- **端到端加密（E2EE）**：经中转传输时，配对与会话内容按应用协议加密，中转只转发密文，
  不能读取消息正文。中转仍可能看到连接所必需的网络元数据（如源 IP、连接时间、数据量
  和宿主标识）。局域网直连时内容直接发往用户宿主。
- **相机**：仅在用户主动扫码配对、扫码导入或扫描同步券时申请和使用，用于识别二维码。
  应用不拍摄、保存或上传相机画面。拒绝相机权限仍可粘贴邀请文本配对。
- **麦克风**：仅在用户主动使用语音输入时申请和使用。录音按用户设置交给自己宿主转写，
  或交给手机系统语音识别；应用不后台录音，也不把录音发往开发者服务器。
- **生物识别 / 身份认证**：仅在凭据安全卡等敏感操作前调用系统人脸、指纹或锁屏密码
  验证。生物识别特征由操作系统处理，应用不读取、不保存、也不向宿主发送生物特征。
- **剪贴板、分享与文件选择**：只在用户主动粘贴、分享、导入、导出或选择文件时读取相应
  内容；不会后台扫描剪贴板或相册。
- **本地存储**：偏好设置、收藏、会话缓存、阅读位置和上述配对信息保存在应用沙箱中。
  卸载应用或清除应用数据会删除这些本地数据（系统备份策略除外）。

### 权限与同意

首次启动时应用先展示隐私要点。用户同意前，应用不申请相机、麦克风或生物识别等敏感
权限，也不初始化需要这些权限的功能。相机和麦克风仍只会在用户实际使用对应功能时
再次由系统弹窗申请，用户可在系统设置中随时撤销。

### 共享、出售与第三方

应用开发者不收集、不出售、不出租用户的消息、文件、配对凭据或设备信息。数据只会发往
用户配对的宿主、用户配置的中转，以及用户在宿主侧配置的模型/工具服务。扩展页只能经
宿主访问其登记的服务，应用不向扩展页注入配对凭据。

### 保留与删除

本机数据保留到用户解除配对、删除收藏/缓存、清除应用数据或卸载为止。宿主上的会话、
文件和设备记录由用户自己的宿主管理，请在宿主侧删除或吊销。经中转的密文不由应用
开发者留存；自建中转的日志保留由中转运营者决定。

### 儿童、安全与变更

本应用面向能自行部署和管理 DSH 宿主的用户，不以儿童为对象。应用使用系统沙箱和
端到端加密降低传输风险，但任何软件都不能保证绝对安全，请妥善保管配对二维码和宿主
凭据。政策变更会更新本文件和生效日期；涉及权限或数据用途的重大变更，会在应用内
重新提示。

---

## English

DSH Mobile is a client for a DSH host running on the user's own computer or
server. The app has no account registration, operates no server that collects
user content, does not sell personal information, and includes no advertising
or behavioural-analytics SDK.

### What is processed and why

- **Pairing and connection data**: after scanning or pasting an invite, the
  app stores the device identity, host identifier, candidate connection
  addresses and the device credential issued by the host on the phone, so it
  can reconnect to the user's own host. One-time pairing tickets are used only
  to complete pairing. Unpairing or clearing app data removes the local
  records; host-side device records must be revoked on the host.
- **Conversations and files**: messages, selected images/files, session lists,
  workspace files and tool results travel between the user and their own
  configured DSH host to provide chat and remote operation. Model or
  third-party services invoked by the host are configured by the user on the
  host and are governed by those services' own terms.
- **End-to-end encryption (E2EE)**: when traffic goes through a relay, pairing
  and conversation content is encrypted under the app protocol; the relay
  forwards ciphertext and cannot read message bodies. A relay may still see
  network metadata needed to route connections (such as source IP, connection
  times, traffic volume and host identifier). On a LAN, content goes directly
  to the user's host.
- **Camera**: requested and used only when the user actively scans a pairing,
  import or sync-ticket QR code. The app does not capture, store or upload
  camera images. Pairing by pasting an invite remains available if camera
  access is denied.
- **Microphone**: requested and used only when the user actively uses voice
  input. Audio is transcribed by the user's own host or by the phone's system
  speech recognition, per the user's setting. The app does not record in the
  background and does not send recordings to a developer server.
- **Biometrics / user authentication**: system face, fingerprint or lock-screen
  authentication is invoked only before sensitive actions such as opening the
  credentials vault. Biometric traits are handled by the operating system;
  the app never reads, stores or sends biometric data to the host.
- **Clipboard, sharing and file picking**: content is read only when the user
  actively pastes, shares, imports, exports or picks a file. The app does not
  scan the clipboard or photo library in the background.
- **Local storage**: preferences, favorites, session cache, reading positions
  and the pairing data above are kept in the app sandbox. Uninstalling the app
  or clearing its data deletes this local data (subject to system backup
  behaviour).

### Permissions and consent

On first launch the app shows the privacy highlights first. Before the user
agrees, the app does not request sensitive permissions such as camera,
microphone or biometrics, and does not initialise features that need them.
Camera and microphone are still requested by the system only when the
corresponding feature is actually used, and can be revoked at any time in
system settings.

### Sharing, sale and third parties

The developer does not collect, sell or rent the user's messages, files,
pairing credentials or device information. Data goes only to the host the
user paired with, the relay the user configured, and model/tool services the
user configured on the host. Extension pages can reach only their registered
services through the host; the app injects no pairing credentials into them.

### Retention and deletion

Local data is kept until the user unpairs, deletes favorites/cache, clears
app data or uninstalls. Sessions, files and device records on the host are
managed by the user's own host and should be deleted or revoked there.
Relayed ciphertext is not retained by the app developer; log retention for a
self-hosted relay is decided by its operator.

### Children, security and changes

The app is intended for users who deploy and manage their own DSH host and is
not directed at children. The app uses the system sandbox and end-to-end
encryption to reduce transmission risk, but no software can guarantee absolute
security; keep pairing QR codes and host credentials safe. Policy changes
update this file and its effective date; material changes to permissions or
data use will be prompted again in the app.
