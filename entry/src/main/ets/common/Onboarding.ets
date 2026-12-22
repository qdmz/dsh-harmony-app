/**
 * 新用户欢迎引导（与安卓 1.1.4 对齐）：命令与显示条件，界面在 pages/WelcomeGuidePage.ets。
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
/** 无图形界面的服务器：终端打印配对二维码与邀请文本。 */
export const GUIDE_PAIR_CLI: string = 'dsh-mobile-plugin-pair';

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
