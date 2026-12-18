/**
 * 界面文字国际化（1.0.6）。
 *
 * 文字都在资源里：entry/src/main/resources/zh_CN/element/string.json（中文）、
 * en_US/element/string.json（英文），base 目录放中文作兜底。代码里用 T('键') 取一段文字，
 * 带参数的用 TF('键', a, b)（资源里写 {0}、{1}）。
 *
 * 语言切换（设置 → 语言：跟随系统 / 中文 / English）：
 *  - 选定后先用 getOverrideResourceManager 把本进程的资源管理器切到目标语言，T() 立即生效；
 *  - 同时 i18n.System.setAppPreferredLanguage 记下应用偏好语言，系统层资源（$r、权限弹窗
 *    理由等）随下次冷启动切换；「跟随系统」写 'default'。
 * 没有资源管理器（单元测试）时回落到 setFallbackTable 注入的表，再没有就原样返回键名。
 */
import common from '@ohos.app.ability.common';
import resourceManager from '@ohos.resourceManager';
import i18n from '@ohos.i18n';

export const SETTING_LANG: string = 'ui_lang';
export const LANG_SYSTEM: string = 'system';
export const LANG_ZH: string = 'zh';
export const LANG_EN: string = 'en';

let rm: resourceManager.ResourceManager | null = null;
let fallback: Record<string, string> | null = null;
let cache: Map<string, string> = new Map<string, string>();
let english: boolean = false;

/** 单元测试 / 无资源环境用：直接给一张键 → 文字表。 */
export function setFallbackTable(table: Record<string, string> | null): void {
  fallback = table;
  cache = new Map<string, string>();
}

function systemIsEnglish(): boolean {
  try {
    const lang: string = i18n.System.getSystemLanguage();
    return !lang.startsWith('zh');
  } catch (e) {
    return false;
  }
}

/** 当前界面是不是英文（给需要按语言挑参数的地方用，如语音识别语言提示）。 */
export function isEnglish(): boolean {
  return english;
}

/**
 * 按设置值装配资源管理器。EntryAbility 启动时调；设置页切换后再调一次。
 * persist=true（只在用户切换语言时）才写系统层的应用偏好语言，避免启动 / 卡片进程把它改回「跟随系统」。
 */
export function applyLanguage(context: common.Context, lang: string, persist?: boolean): void {
  const base: resourceManager.ResourceManager = context.resourceManager;
  english = lang === LANG_EN || (lang !== LANG_ZH && systemIsEnglish());
  let mgr: resourceManager.ResourceManager = base;
  if (lang === LANG_EN || lang === LANG_ZH) {
    try {
      const cfg: resourceManager.Configuration = base.getOverrideConfiguration();
      cfg.locale = lang === LANG_EN ? 'en_US' : 'zh_CN';
      mgr = base.getOverrideResourceManager(cfg);
    } catch (e) {
      mgr = base;
    }
  }
  if (persist === true) {
    setPreferred(lang);
  }
  rm = mgr;
  cache = new Map<string, string>();
}

function setPreferred(lang: string): void {
  try {
    i18n.System.setAppPreferredLanguage(lang === LANG_EN ? 'en-Latn-US' : (lang === LANG_ZH ? 'zh-Hans' : 'default'));
  } catch (e) {
    // 老系统没有应用偏好语言：只靠覆盖资源管理器
  }
}

/** 取一段界面文字。 */
export function T(key: string): string {
  const hit: string | undefined = cache.get(key);
  if (hit !== undefined) {
    return hit;
  }
  let v: string = '';
  if (rm !== null) {
    try {
      v = rm.getStringByNameSync(key);
    } catch (e) {
      v = '';
    }
  }
  if (!v && fallback !== null) {
    const f: string | undefined = fallback[key];
    v = f !== undefined ? f : '';
  }
  if (!v) {
    return key;
  }
  cache.set(key, v);
  return v;
}

/** 带参数：资源里的 {0}、{1}… 依次换成 args。 */
export function TF(key: string, ...args: (Object | null | undefined)[]): string {
  let s: string = T(key);
  for (let i = 0; i < args.length; i++) {
    s = s.split('{' + i + '}').join(String(args[i]));
  }
  return s;
}
