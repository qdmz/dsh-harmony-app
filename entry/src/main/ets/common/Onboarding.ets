/**
 * 新用户欢迎引导（与安卓 1.1.5 对齐）：命令与显示条件，界面在 pages/WelcomeGuidePage.ets。
 * 命令与 dsh-android-app 仓库 docs/beginner-guide.md、scripts/install-linux.sh、install-windows.ps1 一致。
 * 本文件不依赖界面与网络，单测可直接跑。
 */
import { companionInstallCommand } from './Companion';
import { MC_INSTALL_COMMAND } from './MobileChannels';

/** 设置键：看过（或跳过）引导 = '1'。 */
export const SETTING_GUIDE_SEEN: string = 'guide_seen';
export const GUIDE_PAGE_COUNT: number = 4;
export const GUIDE_RAW_CDN: string = 'https://cdn.jsdelivr.net/gh/qdmz/dsh-android-app@main';
export const GUIDE_RAW_GITHUB: string = 'https://raw.githubusercontent.com/qdmz/dsh-android-app/main';
export const GUIDE_DOC_ZH: string = 'https://github.com/qdmz/dsh-android-app/blob/main/docs/beginner-guide.md';
export const GUIDE_DOC_EN: string = 'https://github.com/qdmz/dsh-android-app/blob/main/docs/beginner-guide.en.md';
/** 手机连接必需：DSH 官方移动端插件（作者 WNLUO），一键脚本会自动装进 profile。 */
export const GUIDE_PLUGIN_NAME: string = 'dsh-mobile-plugin';
export const GUIDE_PLUGIN_AUTHOR: string = 'WNLUO';
export const GUIDE_PLUGIN_REPO: string = 'https://github.com/WNLUO/dsh-mobile-plugin';
/** 无图形界面的服务器：终端打印配对二维码与邀请文本。 */
export const GUIDE_PAIR_CLI: string = 'dsh-mobile-plugin-pair';

/** 已经装好 DSH 的用户只需装插件（与 install-linux.sh / install-windows.ps1 同一条）。 */
export function guidePluginAdd(profile: string): string {
  return `dsh plugin --profile ${profile} add ${GUIDE_PLUGIN_NAME}`;
}

/** 装完插件后以 profile 方式重启（`dsh web` 即 `dsh --profile web`；插件作为 profile bundle 自动加载）。 */
export function guideRestartCommand(profile: string): string {
  return profile === 'web' ? 'dsh web' : `dsh --profile ${profile}`;
}

/** 插件装在 profile 的 node_modules 里，配对命令默认不在全局 PATH，用完整路径最稳。 */
export function guidePairCommand(profile: string): string {
  return `~/.dsh/profiles/${profile}/node_modules/.bin/${GUIDE_PAIR_CLI}`;
}

/** 首次启动：没有已配对的电脑、也没看过引导时才自动显示。 */
export function guideShouldAutoShow(pairedHosts: number, seenFlag: string): boolean {
  return pairedHosts === 0 && seenFlag !== '1';
}

/** Linux / macOS 一键部署（普通用户运行，不要 sudo 整个脚本）。 */
export function guideUnixInstall(github: boolean): string {
  return `curl -fsSL ${github ? GUIDE_RAW_GITHUB : GUIDE_RAW_CDN}/scripts/install-linux.sh | bash`;
}

/** Windows 一键部署（普通 PowerShell；先下到临时目录再执行，失败不会关掉当前窗口）。 */
export function guideWindowsInstall(github: boolean): string {
  return `irm ${github ? GUIDE_RAW_GITHUB : GUIDE_RAW_CDN}/scripts/install-windows.ps1 -OutFile $env:TEMP\\dsh-install.ps1; ` +
    'powershell -ExecutionPolicy Bypass -File $env:TEMP\\dsh-install.ps1';
}

/** profile 方式启动（一键脚本生成的启动脚本里就是这条）。 */
export function guideStartCommand(profile: string, port: number): string {
  const dir: string = `~/.dsh/profiles/${profile}/node_modules/dsh-mobile-plugin`;
  return `dsh web --no-open --port ${port} --patch ${dir}/cordis.patch.yml --patch ${dir}/cordis.mobile-host.yml`;
}

/** 服务器扩展包全部模块。 */
export function guideCompanionInstall(github: boolean): string {
  return companionInstallCommand(['all'], github, true);
}

/** 消息通道插件。 */
export function guideChannelsInstall(): string {
  return MC_INSTALL_COMMAND;
}
