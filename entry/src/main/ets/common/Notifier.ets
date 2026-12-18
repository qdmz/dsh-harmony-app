/**
 * 本地通知：会话「完成 / 出错 / 需要你处理（审批、提问）」时在通知栏提醒。
 *
 * 契约边界：宿主的远程推送只走 APNs（lib/mobile/push-notify.js 经总控转发），没有鸿蒙 Push Kit
 * 的 token 上报端点，所以 App 被杀或被系统冻结后收不到远程推送（README 标注「契约暂不支持」）。
 * 这里只做 App 进程活着时的本地通知：会话列表刷新（事件流信号 / 轮询）发现状态变化，
 * 且 App 不在前台时才弹，前台时页面本身就会显示，不打扰。
 *
 * 用户可在设置页关闭（SETTING_NOTIFY = 'off'）。
 */
import common from '@ohos.app.ability.common';
import notificationManager from '@ohos.notificationManager';
import wantAgent, { WantAgent } from '@ohos.app.ability.wantAgent';
import Want from '@ohos.app.ability.Want';
import { KEY_APP_FOREGROUND } from './Design';
import { getSetting, putSetting } from './Store';
import { SessionSummary } from './Models';
import { T, TF } from './I18n';

export const SETTING_NOTIFY: string = 'notify';

let enabledCache: boolean | null = null;
let nextId: number = 1000;

export async function isNotifyEnabled(context: common.Context): Promise<boolean> {
  if (enabledCache !== null) {
    return enabledCache;
  }
  enabledCache = (await getSetting(context, SETTING_NOTIFY, 'on')) !== 'off';
  return enabledCache;
}

export async function setNotifyEnabled(context: common.UIAbilityContext, on: boolean): Promise<void> {
  enabledCache = on;
  await putSetting(context, SETTING_NOTIFY, on ? 'on' : 'off');
  if (on) {
    await ensurePermission(context);
  }
}

/** 首次需要时向用户申请通知权限（系统弹窗）；拒绝也不影响 App 其他功能。 */
export async function ensurePermission(context: common.UIAbilityContext): Promise<boolean> {
  try {
    const ok: boolean = await notificationManager.isNotificationEnabled();
    if (ok) {
      return true;
    }
    await notificationManager.requestEnableNotification(context);
    return await notificationManager.isNotificationEnabled();
  } catch (e) {
    return false;
  }
}

function inForeground(): boolean {
  const v: boolean | undefined = AppStorage.get<boolean>(KEY_APP_FOREGROUND);
  return v === true;
}

async function publish(context: common.UIAbilityContext, title: string, text: string): Promise<void> {
  if (!(await isNotifyEnabled(context)) || inForeground()) {
    return;
  }
  try {
    const want: Want = {
      bundleName: context.abilityInfo.bundleName,
      abilityName: context.abilityInfo.name
    };
    const info: wantAgent.WantAgentInfo = {
      wants: [want],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    const agent: WantAgent = await wantAgent.getWantAgent(info);
    const normal: notificationManager.NotificationBasicContent = { title: title, text: text };
    const content: notificationManager.NotificationContent = {
      notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
      normal: normal
    };
    nextId += 1;
    const request: notificationManager.NotificationRequest = {
      id: nextId,
      content: content,
      wantAgent: agent
    };
    await notificationManager.publish(request);
  } catch (e) {
    // 没有权限或系统拒绝：静默
  }
}

/**
 * 比较前后两次会话列表，状态从「进行中」变成「有新回复/出错」时提醒。
 * 只比较两边都有的会话；首次加载（prev 为空）不提醒。
 */
export async function notifyListChanges(context: common.UIAbilityContext, prev: SessionSummary[],
  next: SessionSummary[]): Promise<void> {
  if (prev.length === 0) {
    return;
  }
  const before: Map<string, SessionSummary> = new Map<string, SessionSummary>();
  for (const s of prev) {
    before.set(s.sessionId, s);
  }
  for (const s of next) {
    const old: SessionSummary | undefined = before.get(s.sessionId);
    if (old === undefined) {
      continue;
    }
    const title: string = s.title ? s.title : T('session');
    if (s.pendingInteraction && s.pendingInteraction !== old.pendingInteraction) {
      await notifyInteraction(context, title, s.pendingInteraction === 'approval' ? 'approval' : 'question');
      continue;
    }
    if (old.running && !s.running) {
      if (s.lastTurnError) {
        await publish(context, TF('hit_an_error_this_turn', title), T('tap_to_view_details'));
      } else {
        const preview: string = s.lastMessage && s.lastMessage.text ? s.lastMessage.text : T('new_reply');
        await publish(context, TF('finished', title), preview.length > 80 ? preview.substring(0, 80) + '…' : preview);
      }
    }
  }
}

/** 收到审批/提问卡但 App 在后台时提醒。 */
export async function notifyInteraction(context: common.UIAbilityContext, sessionTitle: string,
  kind: string): Promise<void> {
  await publish(context, kind === 'approval' ? T('an_action_is_waiting_for_your') : T('a_question_is_waiting_for_your'), TF('session_3', sessionTitle));
}
