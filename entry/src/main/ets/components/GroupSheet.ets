/**
 * 1.0.7「拉一个群」底部弹层（按参考截图布局）：
 * 目标输入 → 怎么做（分工做 / 各想各的）→ 叫上谁（已启用 Agent chip 多选）→ 各成员权限（分组卡 + pill 下拉）
 * → 在哪个文件夹（复用工作区）→ 开始 → 页底说明（随模式变）。
 * 自己连扩展包（能力探测 features: agents / groups）；没装或版本旧时显示安装 / 升级命令，不报错。
 */
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  AGENTS_INSTALL_MODULES, AgentInfo, AgentsConn, GroupInfo, GroupMemberSpec, MODE_PARALLEL, MODE_SPLIT, PERM_AUTO, PERM_READONLY,
  connectAgents, groupFootnote, permissionGlyph, permissionLabels, permissionValues
} from '../common/Agents';
import {
  COMPANION_SYSTEMD_START, COMPANION_UP_COMMAND, SILENT_NOANSWER_CODE, companionInstallCommand, requestForceWake,
  requestWakeSkip
} from '../common/Companion';
import { FontSize, Radius, Space } from '../common/Design';
import { HostSession, WorkspaceItem, WorkspaceRef } from '../common/Models';
import { getCurrentWorkspace, loadHostSession } from '../common/Store';
import { baseName } from '../common/Util';
import { T, TF } from '../common/I18n';
import { companionDeviceName, gateErrorCode, isNotRunning, isSilentAbsent } from './CompanionGate';
import { isPipeFault } from '../common/PreviewPipe';
import { AgentIcon, FootNote, MemberChip, OptionCard, PillSelect, PrimaryButton, SheetTitle } from './Kit';
import { CmdBox, InfoBanner } from './Ui';

@Component
export struct GroupCreateSheet {
  @State phase: string = 'connecting';
  @State errText: string = '';
  @StorageProp('companion_wake_step') wakeStep: string = '';
  @StorageProp('companion_wake_waking') waking: boolean = false;
  @State hasGroups: boolean = false;
  @State agents: AgentInfo[] = [];
  @State goal: string = '';
  @State mode: string = MODE_PARALLEL;
  @State pickedIds: string[] = [];
  @State pickedPerms: string[] = [];
  @State leadId: string = '';
  @State cwd: string = '';
  @State folders: WorkspaceItem[] = [];
  @State starting: boolean = false;
  onCreated: (groupId: string) => void = (groupId: string) => {
  };
  private conn: AgentsConn | null = null;
  private api: ApiClient | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  aboutToAppear(): void {
    void this.connect();
  }

  async connect(): Promise<void> {
    this.phase = 'connecting';
    const session: HostSession | null = await loadHostSession(this.ctx());
    this.api = await openClient(this.ctx());
    if (!this.api || !session) {
      this.phase = 'failed';
      this.errText = T('ag_not_paired');
      return;
    }
    const cur: WorkspaceRef | null = await getCurrentWorkspace(this.ctx());
    this.cwd = cur !== null && cur.path ? cur.path : '';
    void this.loadFolders();
    const c: AgentsConn = await connectAgents(this.api, session.instanceId, companionDeviceName());
    this.conn = c;
    this.errText = c.error;
    this.hasGroups = c.hasGroups;
    this.phase = c.phase;
    if (c.phase === 'ready' && c.hasGroups && c.client !== null) {
      try {
        const all: AgentInfo[] = await c.client.agents();
        this.agents = all.filter((a: AgentInfo) => a.enabled && a.available);
      } catch (e) {
        this.errText = (e as Error).message;
      }
    }
  }

  async loadFolders(): Promise<void> {
    if (!this.api) {
      return;
    }
    try {
      this.folders = await this.api.getWorkspaces(false);
    } catch (e) {
      this.folders = [];
    }
  }

  private typeOf(id: string): string {
    for (const a of this.agents) {
      if (a.id === id) {
        return a.type;
      }
    }
    return '';
  }

  private nameOf(id: string): string {
    for (const a of this.agents) {
      if (a.id === id) {
        return a.name;
      }
    }
    return id;
  }

  private toggle(a: AgentInfo): void {
    const i: number = this.pickedIds.indexOf(a.id);
    if (i >= 0) {
      const ids: string[] = this.pickedIds.slice();
      const perms: string[] = this.pickedPerms.slice();
      ids.splice(i, 1);
      perms.splice(i, 1);
      this.pickedIds = ids;
      this.pickedPerms = perms;
      if (this.leadId === a.id) {
        this.leadId = ids.length > 0 ? ids[0] : '';
      }
    } else {
      this.pickedIds = this.pickedIds.concat([a.id]);
      this.pickedPerms = this.pickedPerms.concat([a.type === 'openai' ? PERM_READONLY : a.defaultPermission]);
      if (!this.leadId) {
        this.leadId = a.id;
      }
    }
  }

  private setPerm(idx: number, v: string): void {
    const perms: string[] = this.pickedPerms.slice();
    perms[idx] = v;
    this.pickedPerms = perms;
  }

  private canStart(): boolean {
    return this.goal.trim().length > 0 && this.pickedIds.length > 0 && !this.starting;
  }

  async start(): Promise<void> {
    if (!this.conn || !this.conn.client || !this.canStart()) {
      return;
    }
    this.starting = true;
    try {
      const members: GroupMemberSpec[] = this.pickedIds.map((id: string, i: number) =>
        new GroupMemberSpec(id, this.pickedPerms[i]));
      const g: GroupInfo = await this.conn.client.createGroup(this.goal.trim(), this.mode, members, this.cwd,
        this.leadId ? this.leadId : this.pickedIds[0]);
      if (!g.id) {
        promptAction.showToast({ message: T('ag_create_no_id') });
      } else {
        this.goal = '';
        this.onCreated(g.id);
      }
    } catch (e) {
      promptAction.showToast({ message: T('ag_create_failed') + (e as Error).message });
    } finally {
      this.starting = false;
    }
  }

  private folderLabel(): string {
    return this.cwd ? baseName(this.cwd) : T('ag_host_default_folder');
  }

  @Builder
  section(text: string) {
    Text(text)
      .fontSize(FontSize.COMPACT)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.section_text'))
      .width('100%')
      .padding({ left: Space.XL + Space.XS, right: Space.XL, top: Space.SECTION, bottom: Space.S })
  }

  @Builder
  folderMenu() {
    Menu() {
      MenuItem({ content: T('ag_host_default_folder') })
        .onClick(() => {
          this.cwd = '';
        })
      ForEach(this.folders, (w: WorkspaceItem) => {
        MenuItem({ content: w.title ? w.title : baseName(w.path ? w.path : w.workspaceId) })
          .onClick(() => {
            this.cwd = w.path ? w.path : '';
          })
      }, (w: WorkspaceItem) => w.workspaceId)
    }
  }

  @Builder
  gate() {
    Column() {
      if (this.phase === 'connecting') {
        LoadingProgress().width(32).height(32).color($r('app.color.text_tertiary')).margin({ top: 60 })
        Text(this.wakeStep ? this.wakeStep : T('ag_connecting')).fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_tertiary')).textAlign(TextAlign.Center)
          .margin({ top: Space.M })
        if (this.waking) {
          PrimaryButton({
            label: T('cw_stop_waiting'), tone: 'soft', onTap: () => {
              requestWakeSkip();
            }
          })
            .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
        }
      } else if (this.phase === 'ready') {
        InfoBanner({ text: TF('ag_needs_upgrade', this.conn !== null ? this.conn.version : ''), tone: 'warn' })
        CmdBox({ cmd: companionInstallCommand(AGENTS_INSTALL_MODULES, false, true) })
        PrimaryButton({
          label: T('installed_check_again'), tone: 'soft', onTap: () => {
            void this.connect();
          }
        })
          .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
      } else {
        InfoBanner({
          text: this.phase === 'not-installed' ? T('ag_needs_companion') :
            this.phase === 'failed' && isSilentAbsent(this.errText) ? T('cg_silent_title') + '。' + T('ag_needs_companion') :
            this.phase === 'failed' && isNotRunning(this.errText) ? T('cw_notrunning_title') + '。' + T('cw_notrunning_short') :
            (this.phase === 'needs-pairing' ? T('this_servers_extension_is_already') :
              (isPipeFault(gateErrorCode(this.errText)) ? T('cg_pipe_down_title') + '：' + this.errText :
                T('can_t_reach_the_hosts_extension') + this.errText)),
          tone: this.phase === 'failed' && !isSilentAbsent(this.errText) && !isNotRunning(this.errText) ?
            (isPipeFault(gateErrorCode(this.errText)) ? 'warn' : 'error') : 'info'
        })
        if (this.phase === 'needs-pairing') {
          CmdBox({ cmd: 'sudo dsh-companion reset-pairing' })
        } else if (this.phase === 'failed' && isNotRunning(this.errText)) {
          CmdBox({ cmd: COMPANION_UP_COMMAND })
          CmdBox({ cmd: COMPANION_SYSTEMD_START })
        } else if (this.phase === 'not-installed' || (this.phase === 'failed' && isSilentAbsent(this.errText))) {
          CmdBox({ cmd: companionInstallCommand(AGENTS_INSTALL_MODULES, false, true) })
        }
        if (this.phase === 'failed' && (isNotRunning(this.errText) || isSilentAbsent(this.errText) ||
          gateErrorCode(this.errText) === SILENT_NOANSWER_CODE)) {
          PrimaryButton({
            label: T('cw_try_start'), tone: 'soft', onTap: () => {
              requestForceWake();
              void this.connect();
            }
          })
            .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
        }
        PrimaryButton({
          label: this.phase === 'failed' ? T('retry') : T('installed_check_again'), tone: 'soft', onTap: () => {
            void this.connect();
          }
        })
          .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
      }
    }
    .width('100%')
  }

  build() {
    Scroll() {
      Column() {
        SheetTitle({ text: T('ag_pull_a_group') })
        if (this.phase !== 'ready' || !this.hasGroups) {
          this.gate()
        } else {
          TextArea({ placeholder: T('ag_goal_placeholder'), text: this.goal })
            .height(120)
            .fontSize(FontSize.BODY)
            .placeholderColor($r('app.color.placeholder'))
            .backgroundColor($r('app.color.surface'))
            .borderRadius(Radius.GROUP)
            .padding(Space.L)
            .margin({ left: Space.XL, right: Space.XL })
            .onChange((v: string) => {
              this.goal = v;
            })

          this.section(T('ag_how'))
          Row({ space: Space.M }) {
            OptionCard({
              art: 'split', heading: T('ag_mode_split'), caption: T('ag_mode_split_desc'),
              picked: this.mode === MODE_SPLIT,
              onTap: () => {
                this.mode = MODE_SPLIT;
              }
            })
              .layoutWeight(1)
            OptionCard({
              art: 'parallel', heading: T('ag_mode_parallel'), caption: T('ag_mode_parallel_desc'),
              picked: this.mode === MODE_PARALLEL,
              onTap: () => {
                this.mode = MODE_PARALLEL;
              }
            })
              .layoutWeight(1)
          }
          .width('100%')
          .padding({ left: Space.XL, right: Space.XL })

          this.section(T('ag_who'))
          if (this.agents.length === 0) {
            Text(T('ag_no_enabled_agents'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ left: Space.XL + Space.XS, right: Space.XL })
          } else {
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.agents, (a: AgentInfo) => {
                MemberChip({
                  label: a.name, agentKey: a.id, picked: this.pickedIds.indexOf(a.id) >= 0,
                  onTap: () => {
                    this.toggle(a);
                  }
                })
              }, (a: AgentInfo) => a.id)
            }
            .width('100%')
            .padding({ left: Space.XL, right: Space.XL })
          }

          if (this.pickedIds.length > 0) {
            this.section(T('ag_member_perms'))
            Column() {
              ForEach(this.pickedIds, (id: string, i: number) => {
                Column() {
                  if (i > 0) {
                    Divider().color($r('app.color.divider')).margin({ left: 44 })
                  }
                  Row() {
                    AgentIcon({ agentKey: id, boxSide: 30 })
                    Text(this.nameOf(id))
                      .fontSize(FontSize.BODY)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .margin({ left: Space.M })
                    if (this.leadId === id) {
                      Text(T('ag_lead_tag'))
                        .fontSize(FontSize.MICRO)
                        .fontColor($r('app.color.amber'))
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                        .borderRadius(Radius.BADGE)
                        .border({ width: 1, color: $r('app.color.amber') })
                        .margin({ left: Space.S })
                    }
                    Blank()
                    PillSelect({
                      value: this.pickedPerms[i],
                      values: this.typeOf(id) === 'openai' ? [PERM_READONLY] : permissionValues(),
                      labels: this.typeOf(id) === 'openai' ? [T('ag_perm_readonly')] : permissionLabels(),
                      glyph: permissionGlyph(this.pickedPerms[i]), strong: this.pickedPerms[i] === PERM_AUTO,
                      onPick: (v: string) => {
                        this.setPerm(i, v);
                      }
                    })
                  }
                  .width('100%')
                  .height(56)
                  .onClick(() => {
                    this.leadId = id;
                  })
                }
              }, (id: string, i: number) => id + ':' + i + ':' + this.pickedPerms[i])
            }
            .padding({ left: Space.L, right: Space.L, top: Space.XS, bottom: Space.XS })
            .backgroundColor($r('app.color.surface'))
            .borderRadius(Radius.GROUP)
            .margin({ left: Space.XL, right: Space.XL })
            Text(T('ag_tap_row_to_set_lead'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ left: Space.XL + Space.XS, right: Space.XL, top: Space.XS })
          }

          this.section(T('ag_which_folder'))
          Row() {
            Row() {
              Text('📁')
                .fontSize(FontSize.BODY)
                .fontColor($r('app.color.text_secondary'))
              Text(this.folderLabel())
                .fontSize(FontSize.BODY)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .margin({ left: Space.S })
            }
            .height(48)
            .padding({ left: Space.L, right: Space.L })
            .borderRadius(Radius.PILL)
            .backgroundColor($r('app.color.surface'))
            .bindMenu(this.folderMenu())
          }
          .width('100%')
          .padding({ left: Space.XL, right: Space.XL })

          PrimaryButton({
            label: this.starting ? T('ag_starting') : T('ag_start'),
            disallowed: !this.canStart(), busy: this.starting,
            onTap: () => {
              void this.start();
            }
          })
            .margin({ left: Space.XL, right: Space.XL, top: Space.XXL })

          FootNote({ text: groupFootnote(this.mode, this.leadId ? this.nameOf(this.leadId) : '') })
        }
      }
      .width('100%')
      .padding({ bottom: Space.XXL })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
    .backgroundColor($r('app.color.sheet_bg'))
  }
}
