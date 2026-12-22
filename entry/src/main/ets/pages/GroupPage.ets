/**
 * 1.0.7 群进度页：每个成员一张卡（状态、子任务、输出折叠、审批），最终结论卡，取消。
 * 每 2.5 秒轮询 GET /groups/:id，群结束后停。成员要写文件 / 执行命令（权限 = 每次询问）时，
 * 新出现的审批项用与全局审批相同样式的系统对话框弹一次（允许一次 / 拒绝 / 稍后），卡片里也可随时处理。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  AGENTS_INSTALL_MODULES, AgentsConn, GroupApproval, GroupInfo, GroupMember, MODE_SPLIT, connectAgents, groupFinished,
  pendingApprovals, permissionLabel, statusLabel, statusTone
} from '../common/Agents';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { HostSession } from '../common/Models';
import { loadHostSession } from '../common/Store';
import { baseName, copyAiText, remarkCopiedAiText } from '../common/Util';
import { T, TF } from '../common/I18n';
import { CompanionGate, companionDeviceName } from '../components/CompanionGate';
import { AgentIcon, FootNote, PrimaryButton } from '../components/Kit';
import { MarkdownView } from '../components/MarkdownView';
import { AiTag, EmptyState, InfoBanner, PageHeader, SectionTitle, StatusChip } from '../components/Ui';

interface GroupRouteParams {
  groupId?: string;
}

const POLL_MS: number = 2500;
const FOLD_CHARS: number = 600;

@Entry
@Component
struct GroupPage {
  @State phase: string = 'connecting';
  @State gateError: string = '';
  @State group: GroupInfo | null = null;
  @State loadError: string = '';
  @State expanded: string[] = [];
  @State busyItem: string = '';
  @State cancelling: boolean = false;
  private groupId: string = '';
  private conn: AgentsConn | null = null;
  private timer: number = -1;
  private seen: Set<string> = new Set<string>();
  private dialogOpen: boolean = false;
  private alive: boolean = true;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as GroupRouteParams;
    this.groupId = params && params.groupId ? params.groupId : '';
    await this.connect();
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.stopPoll();
  }

  async connect(): Promise<void> {
    this.phase = 'connecting';
    const session: HostSession | null = await loadHostSession(this.ctx());
    const api: ApiClient | null = await openClient(this.ctx());
    if (!api || !session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    const c: AgentsConn = await connectAgents(api, session.instanceId, companionDeviceName());
    this.conn = c;
    this.gateError = c.error;
    this.phase = c.phase;
    if (c.phase === 'ready') {
      await this.reload();
      this.startPoll();
    }
  }

  private startPoll(): void {
    this.stopPoll();
    this.timer = setInterval(() => {
      if (this.group !== null && groupFinished(this.group.status)) {
        this.stopPoll();
        return;
      }
      void this.reload();
    }, POLL_MS);
  }

  private stopPoll(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  async reload(): Promise<void> {
    if (!this.conn || !this.conn.client || !this.groupId) {
      return;
    }
    try {
      const g: GroupInfo = await this.conn.client.group(this.groupId);
      if (!this.alive) {
        return;
      }
      this.group = g;
      this.loadError = '';
      void this.popNewApprovals(g);
    } catch (e) {
      this.loadError = (e as Error).message;
    }
  }

  /** 新出现的待审批项弹一次系统对话框（同一项只弹一次）。 */
  async popNewApprovals(g: GroupInfo): Promise<void> {
    if (this.dialogOpen) {
      return;
    }
    for (const m of g.members) {
      for (const a of pendingApprovals(m)) {
        if (!a.itemId || this.seen.has(a.itemId)) {
          continue;
        }
        this.seen.add(a.itemId);
        this.dialogOpen = true;
        try {
          const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
            title: TF('ag_approval_title', m.name),
            message: this.approvalTitle(a) + (a.detail ? '\n\n' + this.clipText(a.detail, 1200) : ''),
            buttons: [
              { text: T('approval_allow_once'), color: '#4A5BD4' },
              { text: T('approval_reject'), color: '#B3261E' },
              { text: T('ag_later'), color: '#5F6368' }
            ]
          });
          if (res.index === 0 || res.index === 1) {
            await this.answer(a, res.index === 0);
          }
        } catch (e) {
          // 点空白处关掉 = 稍后，卡片里还能处理
        }
        this.dialogOpen = false;
        return;
      }
    }
  }

  async answer(a: GroupApproval, allow: boolean): Promise<void> {
    if (!this.conn || !this.conn.client) {
      return;
    }
    this.busyItem = a.itemId;
    try {
      await this.conn.client.approve(this.groupId, a.itemId, allow);
      promptAction.showToast({ message: allow ? T('ag_allowed') : T('ag_rejected') });
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
    this.busyItem = '';
  }

  async cancel(): Promise<void> {
    if (!this.conn || !this.conn.client) {
      return;
    }
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('ag_cancel_group'),
        message: T('ag_cancel_group_msg'),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('ag_cancel_group_confirm'), color: '#B3261E' }
        ]
      });
      if (res.index !== 1) {
        return;
      }
    } catch (e) {
      return;
    }
    this.cancelling = true;
    try {
      await this.conn.client.cancel(this.groupId);
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
    this.cancelling = false;
  }

  private approvalTitle(a: GroupApproval): string {
    if (a.title) {
      return a.title;
    }
    return a.kind === 'apply' ? T('ag_approval_apply') : T('ag_approval_generic');
  }

  private clipText(t: string, n: number): string {
    return t.length > n ? t.substring(0, n) + ' …' : t;
  }

  private memberMeta(m: GroupMember): string {
    let s: string = permissionLabel(m.permission);
    if (m.phase === 'plan' && m.status === 'running') {
      s += ' · ' + T('ag_phase_plan');
    } else if (m.phase === 'apply' && m.status === 'running') {
      s += ' · ' + T('ag_phase_apply');
    }
    if (m.ms > 0) {
      s += ' · ' + (m.ms / 1000).toFixed(1) + 's';
    }
    return s;
  }

  private isOpen(key: string): boolean {
    return this.expanded.indexOf(key) >= 0;
  }

  private flip(key: string): void {
    const i: number = this.expanded.indexOf(key);
    if (i >= 0) {
      const next: string[] = this.expanded.slice();
      next.splice(i, 1);
      this.expanded = next;
    } else {
      this.expanded = this.expanded.concat([key]);
    }
  }

  private shownOutput(m: GroupMember): string {
    if (this.isOpen(m.agentId) || m.output.length <= FOLD_CHARS) {
      return m.output;
    }
    return m.output.substring(0, FOLD_CHARS) + ' …';
  }

  private modeText(g: GroupInfo): string {
    return g.mode === MODE_SPLIT ? T('ag_mode_split') : T('ag_mode_parallel');
  }

  private leadName(g: GroupInfo): string {
    for (const m of g.members) {
      if (m.agentId === g.leadAgentId) {
        return m.name;
      }
    }
    return g.leadAgentId;
  }

  @Builder
  approvalCard(a: GroupApproval) {
    Column() {
      Text(this.approvalTitle(a))
        .fontSize(FontSize.ROW)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
      if (a.detail) {
        Text(this.clipText(a.detail, 3000))
          .fontSize(FontSize.SECTION)
          .fontFamily(MONO_FONT)
          .fontColor($r('app.color.text_secondary'))
          .copyOption(CopyOptions.LocalDevice)
          .width('100%')
          .padding(Space.S)
          .margin({ top: Space.XS })
          .backgroundColor($r('app.color.code_bg'))
          .borderRadius(Radius.COMPACT)
      }
      Row({ space: Space.S }) {
        Button(T('approval_reject'), { type: ButtonType.Capsule })
          .height(36)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .backgroundColor($r('app.color.danger_surface'))
          .enabled(this.busyItem !== a.itemId)
          .onClick(() => {
            void this.answer(a, false);
          })
        Button(T('approval_allow_once'), { type: ButtonType.Capsule })
          .height(36)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_on_accent'))
          .backgroundColor($r('app.color.accent'))
          .enabled(this.busyItem !== a.itemId)
          .onClick(() => {
            void this.answer(a, true);
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .margin({ top: Space.S })
    }
    .width('100%')
    .padding(Space.M)
    .margin({ top: Space.S })
    .backgroundColor($r('app.color.warning_surface'))
    .borderRadius(Radius.ROW)
  }

  @Builder
  memberCard(m: GroupMember, g: GroupInfo) {
    Column() {
      Row() {
        AgentIcon({ agentKey: m.agentId, boxSide: 32 })
        Column() {
          Row() {
            Text(m.name)
              .fontSize(FontSize.TITLE)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
            if (m.agentId === g.leadAgentId) {
              Text(T('ag_lead_tag'))
                .fontSize(FontSize.MICRO)
                .fontColor($r('app.color.amber'))
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .borderRadius(Radius.BADGE)
                .border({ width: 1, color: $r('app.color.amber') })
                .margin({ left: Space.S })
            }
          }
          Text(this.memberMeta(m))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: Space.M })
        if (m.status === 'running') {
          LoadingProgress().width(18).height(18).color($r('app.color.accent')).margin({ right: Space.XS })
        }
        StatusChip({ text: statusLabel(m.status), tone: statusTone(m.status) })
      }
      .width('100%')

      if (m.task) {
        Text(TF('ag_subtask_x', m.task))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: Space.S })
      }
      if (m.output) {
        Row() {
          AiTag()
        }
        .width('100%')
        .margin({ top: Space.S })
        Text(this.shownOutput(m))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_primary'))
          .copyOption(CopyOptions.LocalDevice)
          .onCopy((value: string) => {
            remarkCopiedAiText(value);
          })
          .width('100%')
          .margin({ top: Space.S })
        Row({ space: Space.L }) {
          if (m.output.length > FOLD_CHARS) {
            Text(this.isOpen(m.agentId) ? T('ag_collapse') : T('ag_expand'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.accent'))
              .onClick(() => {
                this.flip(m.agentId);
              })
          }
          Text(T('copy'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .onClick(() => {
              copyAiText(m.output, T('copied'));
            })
        }
        .width('100%')
        .margin({ top: Space.XS })
      } else if (m.status === 'queued' || m.status === 'running') {
        Text(m.status === 'queued' ? T('ag_waiting_turn') : T('ag_working'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: Space.S })
      }
      if (m.error) {
        Text(m.error)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .margin({ top: Space.S })
      }
      ForEach(pendingApprovals(m), (a: GroupApproval) => {
        this.approvalCard(a)
      }, (a: GroupApproval) => a.itemId)
    }
    .width('100%')
    .padding(Space.L)
    .backgroundColor($r('app.color.surface'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
    .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.M })
  }

  build() {
    Column() {
      PageHeader({
        title: T('ag_group_progress'),
        subtitle: this.group !== null ? this.group.goal : '',
        onBack: () => {
          router.back();
        }
      })
      if (this.phase !== 'ready') {
        CompanionGate({
          phase: this.phase, error: this.gateError, feature: T('ag_group_progress'), modules: AGENTS_INSTALL_MODULES,
          onRetry: () => {
            void this.connect();
          }
        })
          .layoutWeight(1)
      } else if (this.group === null) {
        if (this.loadError) {
          InfoBanner({ text: T('ag_load_failed') + this.loadError, tone: 'error' })
        } else {
          LoadingProgress().width(32).height(32).color($r('app.color.text_tertiary')).margin({ top: 80 })
        }
      } else {
        Scroll() {
          Column() {
            // 概览卡
            Column() {
              Text(this.group.goal)
                .fontSize(FontSize.TITLE)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
                .width('100%')
              Row() {
                Text(this.modeText(this.group) + (this.group.cwd ? ' · ' + baseName(this.group.cwd) : ''))
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.text_tertiary'))
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                StatusChip({ text: statusLabel(this.group.status), tone: statusTone(this.group.status) })
              }
              .width('100%')
              .margin({ top: Space.S })
            }
            .width('100%')
            .padding(Space.L)
            .backgroundColor($r('app.color.surface'))
            .borderRadius(Radius.GROUP)
            .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.S })

            if (this.loadError) {
              InfoBanner({ text: T('ag_load_failed') + this.loadError, tone: 'warn' })
            }
            if (this.group.error) {
              InfoBanner({ text: this.group.error, tone: 'error' })
            }

            if (this.group.planOutput) {
              SectionTitle({ text: T('ag_plan') })
              Column() {
                Text(this.isOpen('__plan') ? this.group.planOutput : this.clipText(this.group.planOutput, FOLD_CHARS))
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.text_primary'))
                  .copyOption(CopyOptions.LocalDevice)
                  .width('100%')
                if (this.group.planOutput.length > FOLD_CHARS) {
                  Text(this.isOpen('__plan') ? T('ag_collapse') : T('ag_expand'))
                    .fontSize(FontSize.COMPACT)
                    .fontColor($r('app.color.accent'))
                    .margin({ top: Space.XS })
                    .onClick(() => {
                      this.flip('__plan');
                    })
                }
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(Space.L)
              .backgroundColor($r('app.color.surface'))
              .borderRadius(Radius.GROUP)
              .margin({ left: Space.PAGE, right: Space.PAGE })
            }

            SectionTitle({ text: T('ag_members') })
            if (this.group.members.length === 0) {
              EmptyState({ glyph: '⬡', title: T('ag_no_members'), text: '' })
            }
            ForEach(this.group.members, (m: GroupMember) => {
              this.memberCard(m, this.group as GroupInfo)
            }, (m: GroupMember) => m.agentId + ':' + m.status + ':' + m.output.length + ':' + m.approvals.length + ':' +
              (this.isOpen(m.agentId) ? '1' : '0'))

            SectionTitle({ text: T('ag_conclusion') })
            Column() {
              if (this.group.conclusion) {
                Row() {
                  AiTag()
                }
                .width('100%')
                .margin({ bottom: Space.XS })
                MarkdownView({ text: this.group.conclusion, aiMark: true })
                Row() {
                  Blank()
                  Text(T('copy'))
                    .fontSize(FontSize.COMPACT)
                    .fontColor($r('app.color.accent'))
                    .onClick(() => {
                      copyAiText(this.group !== null ? this.group.conclusion : '', T('copied'));
                    })
                }
                .width('100%')
                .margin({ top: Space.S })
              } else {
                Text(groupFinished(this.group.status) ? T('ag_no_conclusion') :
                  TF('ag_conclusion_pending', this.leadName(this.group)))
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.text_tertiary'))
                  .width('100%')
              }
            }
            .width('100%')
            .padding(Space.L)
            .backgroundColor($r('app.color.surface'))
            .borderRadius(Radius.GROUP)
            .border({ width: 1.5, color: this.group.conclusion ? $r('app.color.accent_border') : $r('app.color.card_border') })
            .margin({ left: Space.PAGE, right: Space.PAGE })

            if (!groupFinished(this.group.status)) {
              PrimaryButton({
                label: this.cancelling ? T('ag_cancelling') : T('ag_cancel_group'), tone: 'danger',
                busy: this.cancelling,
                onTap: () => {
                  void this.cancel();
                }
              })
                .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XXL })
            }
            FootNote({ text: T('ag_progress_foot') })
          }
          .width('100%')
          .padding({ bottom: Space.XXL })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
