/**
 * 外观（亮/暗/跟随系统）。
 *
 * 颜色全部来自 base/dark 两套资源，系统切换时自动换值；这里只负责 App 内「外观」设置的覆盖：
 * applicationContext.setColorMode 设成 DARK / LIGHT / NOT_SET（跟随系统）。
 */
import common from '@ohos.app.ability.common';
import ConfigurationConstant from '@ohos.app.ability.ConfigurationConstant';
import { THEME_DARK, THEME_LIGHT, THEME_SYSTEM } from './Design';
import { getSetting, putSetting } from './Store';
import { applyLanguage, LANG_SYSTEM, SETTING_LANG } from './I18n';

export const SETTING_THEME: string = 'theme_mode';

export function applyThemeMode(context: common.Context, mode: string): void {
  let colorMode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  if (mode === THEME_DARK) {
    colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  } else if (mode === THEME_LIGHT) {
    colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  }
  try {
    context.getApplicationContext().setColorMode(colorMode);
  } catch (e) {
    // 旧系统不支持应用级覆盖时保持跟随系统
  }
}

export async function loadAndApplyTheme(context: common.Context): Promise<string> {
  const mode: string = await getSetting(context, SETTING_THEME, THEME_SYSTEM);
  applyThemeMode(context, mode);
  return mode;
}

export async function saveTheme(context: common.Context, mode: string): Promise<void> {
  await putSetting(context, SETTING_THEME, mode);
  applyThemeMode(context, mode);
}

/** 界面语言（跟随系统 / 中文 / English）：读设置并装配 I18n。 */
export async function loadAndApplyLanguage(context: common.Context): Promise<string> {
  const lang: string = await getSetting(context, SETTING_LANG, LANG_SYSTEM);
  applyLanguage(context, lang);
  return lang;
}

export async function saveLanguage(context: common.Context, lang: string): Promise<void> {
  await putSetting(context, SETTING_LANG, lang);
  applyLanguage(context, lang, true);
}
