/**
 * 设计规范常量：字号、间距、圆角、控件高度、动效时长。
 *
 * 颜色不在这里：颜色走资源 `resources/base/element/color.json`（浅色）与
 * `resources/dark/element/color.json`（深色），页面里用 `$r('app.color.xxx')` 取，
 * 系统亮暗切换时自动换值，App 内「外观」设置通过 applicationContext.setColorMode 覆盖。
 *
 * 取值参考了社区鸿蒙客户端的公开设计说明（中性灰阶 + 蓝色强调、4 的倍数间距、
 * 44vp 触控热区），数值与实现均为本工程独立编写。
 */

/** 字号（fp）。新增层级先改这里，页面里不要散落魔法数。 */
export class FontSize {
  static readonly PAGE_TITLE: number = 20;
  static readonly HEADER: number = 18;
  static readonly TITLE: number = 15;
  static readonly BODY: number = 15;
  static readonly ROW: number = 14;
  static readonly COMPACT: number = 13;
  static readonly SECTION: number = 12;
  static readonly CAPTION: number = 11;
  static readonly MICRO: number = 10;
  static readonly CODE: number = 13;
  static readonly H1: number = 20;
  static readonly H2: number = 18;
  static readonly H3: number = 16;
}

/** 间距（vp）：只用 2/4/8/12/16/20/28。 */
export class Space {
  static readonly XXS: number = 2;
  static readonly XS: number = 4;
  static readonly S: number = 8;
  static readonly M: number = 12;
  static readonly L: number = 16;
  static readonly XL: number = 20;
  static readonly XXL: number = 28;
  /** 全页水平内边距。 */
  static readonly PAGE: number = 16;
  /** 1.0.7：分节间距。 */
  static readonly SECTION: number = 24;
}

/** 圆角（vp）。 */
export class Radius {
  static readonly BADGE: number = 6;
  static readonly COMPACT: number = 8;
  static readonly CONTROL: number = 14;
  static readonly ROW: number = 16;
  static readonly CHIP: number = 14;
  /** 1.0.7 新视觉：卡片 / 分组卡 / 输入卡 24。 */
  static readonly GROUP: number = 24;
  /** 底部弹层 28。 */
  static readonly SHEET: number = 28;
  /** 胶囊（chip / pill / 主按钮）：取足够大的值即全圆角。 */
  static readonly PILL: number = 999;
}

/** 控件高度（vp）。触控热区不低于 44。 */
export class Size {
  static readonly CHIP: number = 28;
  static readonly DENSE: number = 32;
  static readonly INLINE: number = 36;
  static readonly ROW: number = 44;
  static readonly ROW_STD: number = 48;
  static readonly HEADER: number = 52;
  static readonly ROW_DOUBLE: number = 60;
  static readonly ICON_HIT: number = 44;
  /** 消息里单张图片的最长边。 */
  static readonly IMAGE_MAX: number = 240;
  /** 输入栏附件缩略图边长。 */
  static readonly THUMB: number = 64;
  /** 1.0.7：全宽主按钮高度。 */
  static readonly BUTTON: number = 56;
}

/** 动效时长（ms）。 */
export class Motion {
  static readonly SHORT: number = 100;
  static readonly MEDIUM: number = 200;
  static readonly LONG: number = 300;
}

/** 等宽字体族：鸿蒙系统自带等宽字体名称不固定，按常见名依次回退。 */
export const MONO_FONT: string = 'HarmonyOS Sans Mono, monospace';
/** 正文字体族（系统默认）。 */
export const SANS_FONT: string = 'HarmonyOS Sans';

/** 外观模式（设置页「外观」）。 */
export const THEME_SYSTEM: string = 'system';
export const THEME_LIGHT: string = 'light';
export const THEME_DARK: string = 'dark';

/** AppStorage 键：App 是否在前台（通知模块据此决定要不要弹本地通知）。 */
export const KEY_APP_FOREGROUND: string = 'dsh_app_foreground';
