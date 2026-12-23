/**
 * 全局审批弹窗（1.0.6）。
 *
 * App 在前台时每 6 秒读一次 GET /monitor：挂着审批的会话会带 pendingCard（审批帧原样，含 rpcId），
 * 不论用户正停在哪一页，都弹一个系统对话框：允许一次 / 拒绝 / 打开会话（点空白处 = 稍后）。
 * 决定只有 allowed-once 与 rejected 两种 —— 插件没有「总是允许」的规则路由（approval/rules 未挂），
 * 不做假的「记住选择」。
 * 正打开着的那条会话不弹（聊天页自己有审批卡）；同一张卡只弹一次，答过或关掉都不再追。
 * 设置里可关（SETTING_GLOBAL_APPROVAL）。
 */
import common from '@ohos.app.ability.common';
import { UIContext } from '@kit.ArkUI';
import promptAction from '@ohos.promptAction';
import { ApiClient } from './ApiClient';
import { ApiError, ApprovalRequest, DeviceIdentity, HostSession, MonitorPending } from './Models';
import { getSetting, loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from './Store';
import { parseMonitorPending } from './Extras';
import { hasPrivacyConsent } from './Privacy';
import { T, TF } from './I18n';

export const SETTING_GLOBAL_APPROVAL: string = 'global_approval';
/** 聊天页把自己正在看的会话号写在这里（离开时清空）。 */
export const KEY_OPEN_SESSION: string = 'dsh_open_session';

const POLL_MS: number = 6000;

export class ApprovalHub {
  private ctx: common.UIAbilityContext;
  private ui: UIContext;
  private timer: number = -1;
  private client: ApiClient | null = null;
  private clientHost: string = '';
  private seen: Set<string> = new Set<string>();
  private showing: boolean = false;
  private polling: boolean = false;

  constructor(ctx: common.UIAbilityContext, ui: UIContext) {
    this.ctx = ctx;
    this.ui = ui;
  }

  start(): void {
    if (this.timer >= 0) {
      return;
    }
    this.timer = setInterval(() => {
      void this.poll();
    }, POLL_MS);
    void this.poll();
  }

  stop(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private async ensureClient(): Promise<ApiClient | null> {
    const session: HostSession | null = await loadHostSession(this.ctx);
    if (session === null || !session.credential) {
      this.client = null;
      return null;
    }
    if (this.client === null || this.clientHost !== session.instanceId) {
      const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(this.ctx, T('device_name_harmonyos_phone'));
      const ctx: common.UIAbilityContext = this.ctx;
      this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
        void saveHostSession(ctx, s);
      });
      this.clientHost = session.instanceId;
      this.seen = new Set<string>();
    }
    return this.client;
  }

  private async poll(): Promise<void> {
    if (this.polling || this.showing) {
      return;
    }
    this.polling = true;
    try {
      // 隐私同意前不联网、不生成设备身份（1.0.10 首次启动同意门）。
      if (!(await hasPrivacyConsent(this.ctx))) {
        return;
      }
      const on: string = await getSetting(this.ctx, SETTING_GLOBAL_APPROVAL, '1');
      if (on !== '1') {
        return;
      }
      const client: ApiClient | null = await this.ensureClient();
      if (client === null) {
        return;
      }
      const json: Record<string, Object> = await client.getMonitor();
      const open: string | undefined = AppStorage.get<string>(KEY_OPEN_SESSION);
      const list: MonitorPending[] = parseMonitorPending(json);
      for (const p of list) {
        const a: ApprovalRequest | null = p.approval;
        if (a === null || this.seen.has(a.approvalId) || (open !== undefined && open === p.sessionId)) {
          continue;
        }
        this.seen.add(a.approvalId);
        await this.ask(client, p, a);
        break;
      }
    } catch (e) {
      // 断网 / 宿主离线 / 旧插件没有 /monitor：静默，下一拍再试
    } finally {
      this.polling = false;
    }
  }

  private describe(a: ApprovalRequest): string {
    const lines: string[] = [];
    if (a.fact) {
      lines.push(a.fact);
    }
    if (a.command) {
      lines.push(a.command.length > 400 ? a.command.substring(0, 400) + '…' : a.command);
    }
    if (a.reason) {
      lines.push(a.reason);
    }
    return lines.length > 0 ? lines.join('\n\n') : T('approval_global_no_detail');
  }

  private async ask(client: ApiClient, p: MonitorPending, a: ApprovalRequest): Promise<void> {
    this.showing = true;
    try {
      const title: string = TF('approval_global_title', a.toolName ? a.toolName : T('approval_global_tool'));
      const res: promptAction.ShowDialogSuccessResponse = await this.ui.getPromptAction().showDialog({
        title: title,
        message: TF('approval_global_session', p.title ? p.title : p.sessionId) + '\n\n' + this.describe(a),
        buttons: [
          { text: T('approval_allow_once'), color: '#4F5BD5' },
          { text: T('approval_reject'), color: '#B3261E' },
          { text: T('approval_open_session'), color: '#5F6368' }
        ]
      });
      if (res.index === 0 || res.index === 1) {
        try {
          await client.respondApproval(a.rpcId, a.sessionId ? a.sessionId : p.sessionId, a.approvalId,
            res.index === 0 ? 'allowed-once' : 'rejected', '');
          this.ui.getPromptAction().showToast({ message: res.index === 0 ? T('approval_done_allow') : T('approval_done_reject') });
        } catch (e) {
          const msg: string = e instanceof ApiError ? e.userText() : (e as Error).message;
          this.ui.getPromptAction().showToast({ message: TF('approval_submit_failed', msg) });
        }
      } else if (res.index === 2) {
        this.ui.getRouter().pushUrl({
          url: 'pages/ChatPage',
          params: { 'sessionId': p.sessionId, 'title': p.title }
        });
      }
    } catch (e) {
      // 点空白处 / 返回键关掉：稍后在会话里处理
    } finally {
      this.showing = false;
    }
  }
}
