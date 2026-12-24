# DSH HarmonyOS Client (native)

Control the DSH (DeepSeek Harness) running on your computer or server from a HarmonyOS phone. Pair by scanning or pasting an invite: direct on the LAN, through a relay otherwise — the relay only ever sees end-to-end encrypted ciphertext.

- Version: **1.1.3** (versionCode 1000013, 2026-12-24, source on main, phase 1 part 1: snapshots + Git pull; not yet built or submitted to AGC, 1.1.1 in invite testing). Bundle `com.qdmz.dshclient`
- Privacy policy: [docs/privacy-policy.md](docs/privacy-policy.md) (zh/en; first-launch consent dialog, no sensitive permission requested before consent)
- Platform: HarmonyOS 6.1.0 (API 23), ArkTS + ArkUI
- 中文说明：[README.md](README.md) · Release notes: [RELEASE_NOTES.md](RELEASE_NOTES.md)
- Like it? Star it on GitHub ⭐ https://github.com/qdmz/dsh-harmony-app

## What's new in 1.1.3 (2026-12-24, phase 1 part 1: snapshots + Git pull)

- **Workspace snapshots & restore**: new "Snapshots" entry in the drawer's Work group (after Files), with an in-page workspace picker (defaults to the current workspace). Snapshot list (newest first, auto/manual badge, time, file count), manual creation with an optional name, comparison against the current workspace (file list, tap a file for the line diff), and restore behind a confirmation (the host snapshots automatically first; files added after the snapshot are deleted, ignored bulk folders are unaffected). The auto-snapshot switch and retention (on by default, keep 20, range 1–200; only excess auto snapshots are deleted, manual ones never are) are settable in-page. The shadow git repo lives in the host data directory and never touches the workspace's own `.git`; non-git workspaces work too. Auto snapshots are taken before each message sent from mobile; turns started on the desktop are not covered.
- **Git pull**: new "Pull" button in the Git page header (next to Push), fast-forward only, never auto-merging. Dirty tree / no upstream / diverged / authentication failure each get a plain-language explanation; pulling asks for confirmation first and reports up-to-date or the number of files updated.
- **Old-host degradation**: when the host plugin has no snapshot/pull API yet (404), the app says the host is too old and disables those actions instead of crashing; a snapshot already cleaned up by retention is reported separately from the version problem.
- 44 new string keys across all three resource sets (base/zh_CN/en_US), zh/en complete. Version 1.1.3 / 1000013. No new permissions; pairing and chat protocol unchanged. This is a source commit, not yet built in DevStation or submitted to AGC.

## What's new in 1.1.2 (2026-12-23, review fixes)

- **Privacy policy & first-launch consent**: new [docs/privacy-policy.md](docs/privacy-policy.md) (zh/en, same wording as Android: camera/microphone/biometrics/pairing/E2EE/no collection or sale). First launch shows the highlights plus a link to the full policy; before consent the app does not enter pairing, request sensitive permissions, or poll for approvals. Consent is persisted; About gains a privacy-policy entry.
- **Release obfuscation**: the release build mode in `entry/build-profile.json5` enables ArkGuard obfuscation (locals/parameters + top-level/export names); see `entry/obfuscation-rules.txt` for the keep rules (protocol JSON property names and router file names are kept wholesale, with reasons documented there).
- **Build config cleanup**: duplicate `products` section removed from the root `build-profile.json5`; signing is now a template, [build-profile.signing.example.json5](build-profile.signing.example.json5) — certificate paths point at a local `signing/` directory (never committed), passwords are injected from environment variables into a local file. See Build below.
- **Extension page hardening**: ArkWeb explicitly sets `.fileAccess(false)` and the file protocol is restricted to the current extension's own cache directory; bridge `fetch` validates that `service` equals the open extension's slug, so an extension can only reach its own service.
- **Localization tail**: remaining hard-coded Chinese (drawer glyphs, device name, chat favorite toasts, widget default text) now goes through the `T()` bilingual resources.
- **Repository cleanup**: hap/app packages under `release/` removed from version control (local files kept, SHA256 records committed); personal-information comments cleaned from the current tree (git history untouched).
- **Custom channel save fix**: creating a model channel now requires an API key and sends it (the host rejects keyless creates with 400); the key is written to the host credential vault over the encrypted envelope and is not stored on the phone. Editing with the field left empty keeps the saved key. Manually typed model IDs are auto-included on save even without tapping Add.
- Version 1.1.2 / 1000012. No new permissions; pairing and chat protocol unchanged.

## What's new in 1.1.0 (2026-12-22, companion / web UI fixes and UX)

- **Companion pages no longer drown in errors (root-cause fix)**: on 1.0.9 devices Terminal, Credentials, Connectors, Server browser, Agent management and Start-a-group showed "preview-eof: host closed the pipe without a complete HTTP response". HarmonyOS `@ohos.net.webSocket` delivers open / message / close / error through separate queued work items with **no ordering guarantee**; the host writes its 502 page (or a Connection: close response) and closes right away, so close often arrives before the last data and the old code settled on close and dropped it (or, with close before open, reported "pipe closed before it was established"). close / error are now recorded and settled after a 0.7 s quiet period (extended by late data), any data counts as open, and the loopback proxy drains before closing the browser socket (same root cause as the web UI / terminal / server browser blank pages).
- **"Not installed" vs "channel broken"**: a port with no service (host 502 page) shows a neutral card with one main install command, other options collapsed; channel failures are classified (`preview-http-<code>` / `preview-eof` / `preview-network` / `preview-timeout` / `preview-empty` / `preview-incomplete`) with a yellow explanation, cause and fix (relay / nginx must pass WebSocket upgrades, etc.) and a collapsed "Not installed yet?". Idempotent requests retry once on pipe hiccups.
- **Web UI / browser** (Android 1.0.5 parity): step-by-step status (/host-web → probe the preview channel → local proxy → load), 15 s timeouts for /host-web and the probe, an error card with code, cause, fix, retry and copy-diagnostics; no silent fallback to the relay URL that always rendered blank; local port equals the computer's web port and also listens on ::1 when possible (Origin check); only main-document errors fail the page, sub-resource errors go to diagnostics; blank-page check at 3 / 8 s with a warning; always-on "Copy diagnostics" (token redacted). The built-in browser opens a bare port or localhost / 127.0.0.1 URL on the computer through the encrypted preview channel.
- **Artifacts**: opening from the drawer / Overview shows a global Artifacts page (recent 12 chats, source chat labelled) instead of "missing session ID"; from a chat it still shows that chat's artifacts.
- **Overview is the default home** after launch and pairing (Android parity); pairing clears the page stack.
- **No more ghosting when switching pages from the drawer**: switching replaces the page, the stack stays "Overview + current top-level page" so the old page (with its web/video surfaces and loopback proxies) is destroyed; Back on a top-level page returns to Overview; deeper stacks return to Overview first and then open the target.
- **Icon and About aligned with Android**: HarmonyOS layered icon (AppScope and entry `layered_image` foreground/background) and `startIcon` generated from the Android launcher icon (indigo with a white "D=" chat bubble); About shows the same name as the launcher ("DSH Mobile"), versionName + versionCode, the AI-generated label note and an Android link; install commands collapsed.
- Unchanged: `E2ee.ets`, pairing and chat protocol. No new permissions.

## What's new in 1.0.9 (2026-12-21, UI and features brought to Android parity)

- **Drawer on every top-level page**: shared drawer component (`components/NavDrawer.ets`), ☰ on 29 top-level pages; groups and entries match Android's 27 items (Work / Host / More), plus Files, Web UI, QQ bot and About. Icons are uniform monochrome glyphs, no color emoji. The 1.0.8 top chip row (which pushed title/host/gear off-screen) is gone. On wide screens (≥840vp) the drawer stays pinned on Overview and Sessions.
- **New pages**: Overview (host status, today cards, 25 quick entries, missing-module warning with fix commands), Usage stats (ranges, metric cards, daily stacked bars, composition, model ranking, heatmap), Devices & links (connection / paired-device revoke / relay & LAN / inbox tabs), built-in Browser (address bar, back/forward/reload, bookmarks, history, host web UI entry), Clip to DSH (paste/share text into a new session or favorites; HarmonyOS phones have no text-selection menu entry — see SYNC-1.0.9.md for platform evidence).
- **System share intake**: share text from other apps into DSH Mobile and start a session with it (`ohos.want.action.sendData` + general.text).
- **Device-sync QR codes**: export and sync tickets render QR codes via ScanKit's official generator; scan to import preferences or redeem a sync ticket for pairing (also from the pair page on a new phone); ticketId is forwarded to the host.
- **Git PRs**: list/filter/detail/checks/comments/mark-ready/merge (Squash/Merge), with a clear unavailable notice on non-GitHub remotes. **Extension cards** render in chat and deep-link to the extension. **About-page update check** via AppGallery Kit plus store detail link.
- **Localization completed**: Skills/MCP/Extensions/Favorites/Artifacts/DeviceSync internals are fully zh/en (365 new string keys across all three resource sets).
- **Favorites search** is multi-keyword tokenized and weighted; **artifacts** can be saved to system files and http audio/video plays inline.
- Remaining differences and platform limits are itemized in [SYNC-1.0.9.md](SYNC-1.0.9.md). Version 1.0.9 / 1000009. No hvigor in the sandbox; not compiled locally — build in Huawei DevStation, then submit to invite testing.

## What's new in 1.0.8 (2026-12-21, the two 1.0.7 lines merged, submitted to invite testing, under review)

- **Merge note**: 1.0.7 existed on two parallel lines — the main line (new look, agent management, groups; see below, never released on its own) and an Android-parity line (six new pages). 1.0.8 merges the parity pages into the main line for a single build.
- **Skills & agent presets** (Settings → Tools, or "Skills" atop the session list): list / preview / create / edit / disable / restore skills; read, set-default, copy and delete presets.
- **MCP servers** (Settings → Tools): list, enable/disable, add, edit, delete; env/headers are never shown or edited on the phone.
- **Extension pages** (Settings → Tools): catalog, per-file download with sha256 check, opened in ArkWeb; bridge supports ready/error/card/close/toast/fetch/action, fetch proxied via `/extension/data`.
- **Favorites (offline library)** (Settings → Tools, or "Favorites" atop the session list): local save, search, tag filter, detail / copy / delete, manual entries, whole-library JSON export/import via clipboard; favorite a whole conversation from chat "More".
- **Session artifacts** (chat "More" → Session artifacts): `presentedFiles` plus path detection in text, host existence/size check, HTML / video / audio / image / text preview, other files downloaded to cache, favorite and copy path.
- **Device sync** (Settings → Tools): credential-free preferences export/import as text, one-time sync ticket claim and copy.
- New entry labels are localized (zh/en); the six new pages themselves are still Chinese-only internally for now.
- Version 1.0.8 / 1000008. `E2ee.ets` unchanged. No hvigor in the sandbox; builds run in Huawei DevStation.

## What's new in 1.0.7 (parity with Android 1.0.13, not released separately; merged into 1.0.8)

- **New look on every page (light + dark)**: soft blue-grey gradient background, white 24-radius cards with a faint border and light shadow, grouped lists in one card, capsule chips, pill dropdowns, big two-choice cards with hexagon art, full-width 56-high capsule primary buttons, 28-radius bottom sheets; accent indigo `#4A5BD4`, secondary amber `#D9951F`. Colors live in `resources/base|dark/element/color.json`; new components in `components/Kit.ets`.
- **Agent management** (Settings → Tools → Agents & groups): the server companion scans PATH for Claude Code, Codex CLI, Gemini CLI, Qwen Code, OpenCode Pi and DSH itself (`dsh headless`). Each row shows "version · local · command available" with an enable switch; set a default permission (Ask each time / Auto edit / Read only), run a one-line test (latency + output), or add a custom agent — a CLI command template (`{prompt}` as an argument, otherwise stdin; working dir, env, timeout) or any OpenAI Chat Completions compatible service (Base URL, model, API key). Secrets are stored only in the companion's encrypted vault.
- **Start a group** (bottom sheet from the session list or the agents page): goal → "Split the work" (the lead splits the goal, each member does a part, the lead merges) or "Think separately" (members answer independently without seeing each other, the lead merges) → who → per-member permissions → folder (workspaces) → Start.
- **Group progress**: one card per member (status, assigned part, collapsible output, copy), approvals for "Ask each time" members (a system dialog once, plus allow-once / reject in the card), the final conclusion (Markdown), cancel.
- **Capability probe**: shown only when the companion's `/api/status` lists `agents` / `groups` in `features` (`modules.agents.up`); otherwise the install command (`… | sudo bash -s -- --all --agents`) is shown instead of an error. Endpoints: `/api/agents`, `/api/agents/scan`, `/api/agents/:id`, `/api/agents/:id/test`, `/api/groups`, `/api/groups/:id`, `/cancel`, `/approve` (the app polls group details; SSE not used).
- Version 1.0.7 / 1000007. `E2ee.ets` unchanged.

## What's new in 1.0.6 (parity with Android 1.0.12)

- **Protocol self-test fix**: the one failing step on a 1.0.5 device, "kit.gcm.seal pair: build context for init failed!", used a stale call shape (algName `GCM` + 0-byte authTag); HarmonyOS GCM encrypt-mode `init` needs a 16-byte authTag placeholder. The production cipher (`E2ee.ets` gcmEncrypt) already used the correct shape, so **pairing and chat were not affected**. The step now mirrors gcmEncrypt exactly; two new steps cover encrypt-init parameters and empty-plaintext seal/open. `E2ee.ets` is unchanged.
- **Message channels** for the DSH plugin [dsh-mobile-channels](https://github.com/qdmz/dsh-mobile-channels) (WeCom / Feishu / WeChat ClawBot / DingTalk / Telegram): probe that tells "not installed / loaded but not registered / failed / not restarted" apart with install commands; channel list (enable, state, counters, pending badges, 24-h window, standby notice); write-only credential forms (DingTalk, Telegram proxy & parse mode); QR binding drawn on the phone + WeChat PIN; access mode + one-time pair codes; approvals Approve / Reject (3 s refresh); logs; test send; sessions.
- **QQ bot** (Tencent's official plugin): Generate-QR binding, write-only AppID / AppSecret, settings, pair codes, unbind; upgrade prompt for channels plugin < 0.2.2; localized status words.
- **Server companion (DSH Mobile Companion)** with capability probe — pure-DSH hosts get an install command instead of an error: credentials vault (phone-only / server / both; phone secrets in the system Asset store behind user authentication; TOTP; approvals; audit; one-tap credentials MCP), connectors (GitHub, Gmail / Drive, Aliyun Drive), terminal (PTY over the DSH channel, xterm.js, tabs, key bar, copy / paste, font size, reconnect), server browser (view / control the host's Chromium, status, one-tap Playwright MCP).
- **Preview pipe**: client for `/api/mobile/v1/preview` (WebSocket byte pipe + local loopback proxy) used by the companion pages; the computer web UI now opens through the pipe first (works over relays), falling back to the old direct URL.
- **UI**: indigo #4F5BD5 light / dark palettes with semantic colours, shared cards / banners / empty states / status chips / command boxes; Light / Dark / System switch in Settings.
- **About** page: project link + Star, channels plugin, companion guide and install commands.
- **Chat**: queue dock above the composer — edit / withdraw / turn into steer; "queued" / "steered" markers; turn summary card under the last turn (what was done, what was seen, unfinished items, changed and produced files); side question panel (not written to the session, doesn't interrupt the turn; says so plainly when the host plugin doesn't support it); team mode switch; read-only Forge / worktree panel.
- **Voice input**: mic button in chat. Uses DSH speech transcription on the computer when available (16 kHz audio), otherwise the phone's speech recognition; Settings → Voice input: Auto / Computer / Phone. New permission `ohos.permission.MICROPHONE`, requested on first use.
- **Global approval popup**: while the app is in the foreground, any session that needs approval pops up on the current page (Allow once / Reject / Open session), except the session you're viewing; can be turned off in Settings. No "always allow" — the plugin has no rules API, so no fake option.
- **Schedule details**: tap a schedule in Automation for its rule, next run, delivery target and paged run history; run now / edit / pause / resume.
- **Git overview** tab (commits, contributors, tags, files and lines, 30-day churn, 12-week commits, languages, GitHub stars), recounted when you switch repos.
- **Move session** to another workspace from the session list.
- **English UI**: Settings → Language: System / 中文 / English; all UI text lives in `resources/{base,zh_CN,en_US}/element/string.json`.

## Features vs. what the host has installed

| Feature | DSH + mobile plugin only | + dsh-mobile-channels | + Companion |
|---|---|---|---|
| Sessions, files, workspaces / Git, plugins, models, schedules, host settings, web UI | ✅ | ✅ | ✅ |
| Message channels, QQ bot | install command shown | ✅ | — |
| Credentials (server side), connectors, terminal, server browser | install command shown (phone-only credentials work) | — | ✅ |
| Agent management, multi-agent groups (1.0.7) | install command shown | — | ✅ (companion with `agents` / `groups`) |

## Deployment

1. Host: Node.js 22+, `npm i @deepseek-ai/dsh dsh-mobile-plugin`, run `npx dsh web --no-open --port 3080`, enable **dsh-mobile-plugin**, pair from the plugin's mobile pairing page (details in the Chinese README).
2. Optional — message channels (run as the user that runs DSH, no sudo):
   ```bash
   curl -fsSL https://github.com/qdmz/dsh-mobile-channels/releases/latest/download/install.sh | bash
   ```
   then restart DSH (e.g. `sudo systemctl restart dsh-host`). The phone needs write permission (files.write) to change settings or approve.
3. Optional — server companion (root, Linux):
   ```bash
   curl -fsSL https://cdn.jsdelivr.net/gh/qdmz/dsh-android-app@main/host-tools/companion/install.sh | sudo bash -s -- --all
   ```
   If jsDelivr is blocked use `https://raw.githubusercontent.com/qdmz/dsh-android-app/main/host-tools/companion/install.sh`. All ports bind 127.0.0.1; the app reaches them through the encrypted preview pipe. A relay must pass WebSocket upgrades.

## Build

DevEco Studio 6.x, or `hvigorw assembleHap --mode module -p product=default -p buildMode=release --no-daemon` (release mode is required for AppGallery). Release-signed packages can only be distributed through AppGallery.

Signing: the committed `build-profile.json5` contains no certificate paths or passwords and builds unsigned by default. Either (1) fill `signingConfigs` into a local copy from the [build-profile.signing.example.json5](build-profile.signing.example.json5) template — paths point at a local `signing/` directory (gitignored), passwords are injected from the `DSH_SIGN_STORE_PASSWORD` / `DSH_SIGN_KEY_PASSWORD` environment variables into `signing/build-profile.signed.json5` (never committed), used to temporarily replace the root `build-profile.json5` for the build; or (2) build an unsigned `.app` (`hvigorw assembleApp -p buildMode=release`) and sign it whole with the SDK's `hap-sign-tool.jar sign-app`, passwords passed from environment variables. Never commit a filled-in signing config or passwords.

## Screenshots

1.0.9 captured on the Huawei DevStation HarmonyOS cloud emulator (HarmonyOS 7.0) paired with the DSH-Demo1 test host:

| Overview | Drawer | Sessions | Chat | Usage stats |
|---|---|---|---|---|
| ![Overview](docs/screenshots/v1.0.9/01-overview.jpeg) | ![Drawer](docs/screenshots/v1.0.9/02-drawer.jpeg) | ![Sessions](docs/screenshots/v1.0.9/03-sessions.jpeg) | ![Chat](docs/screenshots/v1.0.9/04-chat.jpeg) | ![Stats](docs/screenshots/v1.0.9/05-stats.jpeg) |
