/**
 * 页面间共用的小工具：复制、打开链接、格式化。
 */
import common from '@ohos.app.ability.common';
import pasteboard from '@ohos.pasteboard';
import promptAction from '@ohos.promptAction';
import { T } from './I18n';
import { withAiMarkUi } from './AiLabel';

/** 复制纯文本到系统剪贴板，并给一句轻提示。 */
export function copyText(text: string, toast: string): void {
  try {
    const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    void pasteboard.getSystemPasteboard().setData(data).then(() => {
      if (toast) {
        promptAction.showToast({ message: toast });
      }
    }).catch(() => {
      promptAction.showToast({ message: T('copy_failed') });
    });
  } catch (e) {
    promptAction.showToast({ message: T('copy_failed') });
  }
}

/** 复制 AI 生成内容（回复、整段对话、摘要、结论）：末尾自动附「（内容由 AI 生成）」/「(AI-generated)」。 */
export function copyAiText(text: string, toast: string): void {
  copyText(withAiMarkUi(text), toast);
}

/**
 * 长按选择复制 AI 正文后（Text.onCopy，复制已完成、不可拦截）把剪贴板改写成带标识的文本。
 * 选中的只是片段时同样附标识；不弹提示（系统已有「已复制」反馈）。
 */
export function remarkCopiedAiText(value: string): void {
  if (!value || !value.trim()) {
    return;
  }
  try {
    const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, withAiMarkUi(value));
    void pasteboard.getSystemPasteboard().setData(data).catch(() => {
    });
  } catch (e) {
    // 改写失败不影响用户已完成的复制
  }
}

/** http(s) 链接交给系统打开；其他链接（相对路径、file: 等）复制到剪贴板。 */
export function openLinkOrCopy(context: common.UIAbilityContext, href: string): void {
  const url: string = href.trim();
  if (url.startsWith('http://') || url.startsWith('https://')) {
    context.openLink(url).catch(() => {
      copyText(url, T('can_t_open_it_link_copied'));
    });
    return;
  }
  copyText(url, T('link_copied'));
}

export function formatSize(bytes?: number): string {
  if (bytes === undefined || bytes < 0) {
    return '';
  }
  if (bytes < 1024) {
    return `${bytes} B`;
  }
  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(1)} KB`;
  }
  if (bytes < 1024 * 1024 * 1024) {
    return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
  }
  return `${(bytes / 1024 / 1024 / 1024).toFixed(2)} GB`;
}

function pad2(n: number): string {
  return n < 10 ? '0' + n : String(n);
}

/** 毫秒时间戳 → YYYY-MM-DD HH:mm。 */
export function formatTime(ms?: number): string {
  if (!ms) {
    return '';
  }
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

/** 列表里的相对时间：今天显示 HH:mm，今年显示 M-D，否则 YYYY-M-D。 */
export function formatRelative(ms?: number): string {
  if (!ms) {
    return '';
  }
  const d: Date = new Date(ms);
  const now: Date = new Date();
  if (d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth() && d.getDate() === now.getDate()) {
    return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
  }
  if (d.getFullYear() === now.getFullYear()) {
    return `${d.getMonth() + 1}-${d.getDate()}`;
  }
  return `${d.getFullYear()}-${d.getMonth() + 1}-${d.getDate()}`;
}

/** JSON 原文美化；不是合法 JSON 时原样返回。 */
export function prettyJson(raw: string): string {
  if (!raw) {
    return '';
  }
  try {
    const v: Object = JSON.parse(raw) as Object;
    return JSON.stringify(v, null, 2);
  } catch (e) {
    return raw;
  }
}

/** 取路径最后一段（同时认 / 与 \）。 */
export function baseName(path: string): string {
  const trimmed: string = path.endsWith('/') || path.endsWith('\\') ? path.substring(0, path.length - 1) : path;
  const at: number = Math.max(trimmed.lastIndexOf('/'), trimmed.lastIndexOf('\\'));
  return at >= 0 ? trimmed.substring(at + 1) : trimmed;
}

/** 本地生成一个短随机 id（只做 UI 键，不做安全用途）。 */
export function localId(): string {
  return Date.now().toString(36) + Math.floor(Math.random() * 1000000).toString(36);
}
