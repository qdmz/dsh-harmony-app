/**
 * 定时任务的显示文字（自动化列表与任务详情共用）。
 */
import { ScheduleRecord } from './Models';
import { T, TF } from './I18n';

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
    return TF('days_2', seconds / 86400);
  }
  if (seconds % 3600 === 0) {
    return TF('hours_2', seconds / 3600);
  }
  if (seconds % 60 === 0) {
    return TF('min_2', seconds / 60);
  }
  return TF('s', seconds);
}

export function ruleText(r: ScheduleRecord): string {
  if (r.kind === 'every' && r.everySeconds) {
    return TF('every_2', durationText(r.everySeconds));
  }
  if (r.kind === 'after' && r.afterSeconds) {
    return TF('once_after', durationText(r.afterSeconds));
  }
  if (r.kind === 'at') {
    return T('once_at_a_set_time');
  }
  if (r.kind === 'cron' && r.expression) {
    return `cron ${r.expression}${r.timeZone ? '（' + r.timeZone + '）' : ''}`;
  }
  if (r.kind === 'rrule') {
    return TF('recurrence_rule', r.timeZone ? '（' + r.timeZone + '）' : '');
  }
  if (r.time) {
    return `${r.kind} ${r.time}${r.timeZone ? '（' + r.timeZone + '）' : ''}`;
  }
  return r.kind;
}

export function statusText(r: ScheduleRecord): string {
  if (r.executionActive) {
    return T('running');
  }
  if (r.status === 'paused') {
    return T('paused');
  }
  if (r.status === 'ended' || r.status === 'inactive') {
    return T('ended');
  }
  return T('enable');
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
  return TF('next_3', shortTime(d));
}
