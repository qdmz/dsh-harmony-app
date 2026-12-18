/**
 * 定时任务的显示文字（自动化列表与任务详情共用）。
 */
import { ScheduleRecord } from './Models';

function pad2(n: number): string {
  return n < 10 ? '0' + n : String(n);
}

/** 月-日 时:分（本机时区）。 */
export function shortTime(d: Date): string {
  return `${d.getMonth() + 1}-${d.getDate()} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

/** ISO 时间 → 年-月-日 时:分（本机时区）；解析不了原样返回。 */
export function fullTime(iso: string): string {
  if (!iso) {
    return '';
  }
  const t: number = Date.parse(iso);
  if (isNaN(t)) {
    return iso;
  }
  const d: Date = new Date(t);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

export function durationText(seconds: number): string {
  if (seconds % 86400 === 0) {
    return `${seconds / 86400} 天`;
  }
  if (seconds % 3600 === 0) {
    return `${seconds / 3600} 小时`;
  }
  if (seconds % 60 === 0) {
    return `${seconds / 60} 分钟`;
  }
  return `${seconds} 秒`;
}

export function ruleText(r: ScheduleRecord): string {
  if (r.kind === 'every' && r.everySeconds) {
    return `每 ${durationText(r.everySeconds)}`;
  }
  if (r.kind === 'after' && r.afterSeconds) {
    return `${durationText(r.afterSeconds)}后执行一次`;
  }
  if (r.kind === 'at') {
    return '指定时间执行一次';
  }
  if (r.kind === 'cron' && r.expression) {
    return `cron ${r.expression}${r.timeZone ? '（' + r.timeZone + '）' : ''}`;
  }
  if (r.kind === 'rrule') {
    return `重复规则${r.timeZone ? '（' + r.timeZone + '）' : ''}`;
  }
  if (r.time) {
    return `${r.kind} ${r.time}${r.timeZone ? '（' + r.timeZone + '）' : ''}`;
  }
  return r.kind;
}

export function statusText(r: ScheduleRecord): string {
  if (r.executionActive) {
    return '运行中';
  }
  if (r.status === 'paused') {
    return '已暂停';
  }
  if (r.status === 'ended' || r.status === 'inactive') {
    return '已结束';
  }
  return '启用';
}

export function nextRunText(r: ScheduleRecord): string {
  if (!r.scheduledAt || r.state !== 'active') {
    return '';
  }
  const t: number = Date.parse(r.scheduledAt);
  if (isNaN(t)) {
    return '';
  }
  const d: Date = new Date(t);
  return `下次 ${shortTime(d)}`;
}
