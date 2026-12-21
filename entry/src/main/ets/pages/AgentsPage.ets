/**
 * 1.0.7 Agent 管理页（设置 → 宿主管理 / 工具）：参考 AI-HUB 的 Agent 列表样式。
 * 列表：图标、名称、「版本 x · 本机 · 命令可用」、启用开关；点开一行：默认权限、测试、（自定义）编辑 / 删除。
 * 顶栏「扫描」重新扫描服务器 PATH（claude / codex / gemini / qwen / opencode / pi，DSH 本身始终可用）。
 * 添加自定义 Agent：CLI 命令模板（{prompt} 走参数，不写则走 stdin）或 OpenAI 兼容服务；
 * 敏感值（env 值、API Key）只发到服务器扩展包加密库，App 不留存、不回显。
 * 下方「拉一个群」打开底部弹层，「最近的群」进群进度页。
 * 扩展包没装 / 版本旧：显示安装 / 升级命令，不报错。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  AGENTS_INSTALL_MODULES, AgentDraft, AgentInfo, AgentTestResult, AgentsConn, GroupInfo, MODE_SPLIT, PERM_ASK, PERM_AUTO,
  PERM_READONLY, agentSubtitle, connectAgents, envToText, permissionGlyph, permissionLabels, permissionValues, statusLabel
} from '../common/Agents';
import { companionInstallCommand } from '../common/Companion';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { HostSession } from '../common/Models';
import { loadHostSession } from '../common/Store';
import { formatRelative } from '../common/Util';
import { T, TF } from '../common/I18n';
import { CompanionGate, companionDeviceName } from '../components/CompanionGate';
import { GroupCreateSheet } from '../components/GroupSheet';
import { AgentIcon, FootNote, PillSelect, PrimaryButton, SheetTitle } from '../components/Kit';
import { CmdBox, EmptyState, InfoBanner, PageHeader, SectionTitle } from '../components/Ui';
import { NavDrawerOverlay } from '../components/NavDrawer';

@Entry
@Component
struct AgentsPage {
  @State showDrawer: boolean = false;
  @State phase: string = 'connecting';
  @State gateError: string = '';
  @State hasAgents: boolean = false;
  @State hasGroups: boolean = false;
  @State version: string = '';
  @State agents: AgentInfo[] = [];
  @State groups: GroupInfo[] = [];
  @State openId: string = '';
  @State busyId: string = '';
  @State scanning: boolean = false;
  @State testId: string = '';
  @State testText: string = '';
  @State testOk: boolean = false;
  @State showGroup: boolean = false;
  @State showForm: boolean = false;
  // 自定义 Agent 表单
  @State fId: string = '';
  @State fName: string = '';
  @State fType: string = 'cli';
  @State fCommand: string = '';
  @State fCwd: string = '';
  @State fEnv: string = '';
  @State fTimeout: string = '600';
  @State fBase: string = '';
  @State fModel: string = '';
  @State fKey: string = '';
  @State fKeySet: boolean = false;
  @State fPerm: string = PERM_ASK;
  @State saving: boolean = false;
  private conn: AgentsConn | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    await this.connect();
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
    this.hasAgents = c.hasAgents;
    this.hasGroups = c.hasGroups;
    this.version = c.version;
    this.phase = c.phase;
    if (c.phase === 'ready' && c.hasAgents) {
      await this.reload();
    }
  }

  async reload(): Promise<void> {
    if (!this.conn || !this.conn.client) {
      return;
    }
    try {
      this.agents = await this.conn.client.agents();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
    if (this.hasGroups) {
      try {
        const gs: GroupInfo[] = await this.conn.client.groups();
        this.groups = gs.sort((a: GroupInfo, b: GroupInfo) => b.createdAt - a.createdAt).slice(0, 20);
      } catch (e) {
        this.groups = [];
      }
    }
  }

  async scan(): Promise<void> {
    if (!this.conn || !this.conn.client || this.scanning) {
      return;
    }
    this.scanning = true;
    try {
      this.agents = await this.conn.client.scan();
      promptAction.showToast({ message: TF('ag_scan_done', this.agents.filter((a: AgentInfo) => a.available).length) });
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
    this.scanning = false;
  }

  async setFlags(a: AgentInfo, enabled: boolean, perm: string): Promise<void> {
    if (!this.conn || !this.conn.client) {
      return;
    }
    this.busyId = a.id;
    try {
      await this.conn.client.setFlags(a, enabled, perm);
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
      await this.reload();
    }
    this.busyId = '';
  }

  async test(a: AgentInfo): Promise<void> {
    if (!this.conn || !this.conn.client) {
      return;
    }
    this.testId = a.id;
    this.testText = T('ag_testing');
    this.testOk = true;
    const r: AgentTestResult = await this.conn.client.test(a.id);
    if (this.testId !== a.id) {
      return;
    }
    this.testOk = r.ok;
    this.testText = r.ok ? TF('ag_test_ok', r.ms) + (r.output ? '\n' + r.output.substring(0, 400) : '') :
      T('ag_test_failed') + (r.error ? r.error : r.output);
  }

  async remove(a: AgentInfo): Promise<void> {
    if (!this.conn || !this.conn.client) {
      return;
    }
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: TF('ag_delete_x', a.name),
        message: T('ag_delete_msg'),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('delete'), color: '#B3261E' }
        ]
      });
      if (res.index !== 1) {
        return;
      }
      await this.conn.client.remove(a.id);
      this.openId = '';
      await this.reload();
    } catch (e) {
      const msg: string = (e as Error).message;
      if (msg) {
        promptAction.showToast({ message: msg });
      }
    }
  }

  private openForm(a: AgentInfo | null): void {
    this.fId = a !== null ? a.id : '';
    this.fName = a !== null ? a.name : '';
    this.fType = a !== null && a.type === 'openai' ? 'openai' : 'cli';
    this.fCommand = a !== null ? a.template : '';
    this.fCwd = a !== null ? a.cwd : '';
    this.fEnv = a !== null ? envToText(a.env) : '';
    this.fTimeout = a !== null && a.timeoutSec > 0 ? String(a.timeoutSec) : '600';
    this.fBase = a !== null ? a.baseUrl : '';
    this.fModel = a !== null ? a.model : '';
    this.fKey = '';
    this.fKeySet = a !== null && a.hasApiKey;
    this.fPerm = a !== null ? a.defaultPermission : PERM_ASK;
    this.showForm = true;
  }

  private formValid(): boolean {
    if (!this.fName.trim()) {
      return false;
    }
    if (this.fType === 'openai') {
      return this.fBase.trim().length > 0 && this.fModel.trim().length > 0 && (this.fKeySet || this.fKey.length > 0);
    }
    return this.fCommand.trim().length > 0;
  }

  async saveForm(): Promise<void> {
    if (!this.conn || !this.conn.client || !this.formValid()) {
      return;
    }
    const d: AgentDraft = new AgentDraft();
    d.id = this.fId;
    d.name = this.fName.trim();
    d.type = this.fType;
    d.command = this.fCommand.trim();
    d.cwd = this.fCwd.trim();
    // 秘密只回显键名（KEY=）；值留空的行扩展包保留原值，删掉的行扩展包一并删除
    d.envText = this.fEnv;
    const t: number = Number(this.fTimeout);
    d.timeoutSec = isNaN(t) || t <= 0 ? 600 : Math.floor(t);
    d.baseUrl = this.fBase.trim();
    d.model = this.fModel.trim();
    d.apiKey = this.fKey;
    d.defaultPermission = this.fPerm;
    this.saving = true;
    try {
      await this.conn.client.save(d);
      this.fKey = '';
      this.showForm = false;
      promptAction.showToast({ message: T('saved') });
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message });
    }
    this.saving = false;
  }

  @Builder
  field(label: string, value: string, hint: string, secret: boolean, onEdit: (v: string) => void) {
    Column() {
      Text(label)
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.section_text'))
        .width('100%')
        .padding({ left: Space.XS, bottom: Space.XS })
      TextInput({ text: value, placeholder: hint })
        .type(secret ? InputType.Password : InputType.Normal)
        .height(48)
        .fontSize(FontSize.ROW)
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.surface'))
        .borderRadius(Radius.ROW)
        .onChange((v: string) => {
          onEdit(v);
        })
    }
    .width('100%')
    .margin({ top: Space.M })
  }

  @Builder
  typeTab(value: string, label: string) {
    Text(label)
      .fontSize(FontSize.ROW)
      .fontWeight(this.fType === value ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.fType === value ? $r('app.color.accent') : $r('app.color.text_secondary'))
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .height(44)
      .borderRadius(Radius.PILL)
      .backgroundColor(this.fType === value ? $r('app.color.accent_surface') : $r('app.color.chip_bg'))
      .border({ width: this.fType === value ? 1.5 : 0, color: $r('app.color.accent_border') })
      .onClick(() => {
        this.fType = value;
      })
  }

  @Builder
  formSheet() {
    Scroll() {
      Column() {
        SheetTitle({ text: this.fId ? T('ag_edit_custom') : T('ag_add_custom') })
        Column() {
          Row({ space: Space.S }) {
            this.typeTab('cli', T('ag_type_cli'))
            this.typeTab('openai', T('ag_type_openai'))
          }
          .width('100%')
          this.field(T('ag_f_name'), this.fName, T('ag_f_name_hint'), false, (v: string) => {
            this.fName = v;
          })
          if (this.fType === 'cli') {
            this.field(T('ag_f_command'), this.fCommand, 'mycli -p {prompt}', false, (v: string) => {
              this.fCommand = v;
            })
            Text(T('ag_f_command_help'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ left: Space.XS, top: Space.XS })
            this.field(T('ag_f_cwd'), this.fCwd, T('ag_f_cwd_hint'), false, (v: string) => {
              this.fCwd = v;
            })
            this.field(T('ag_f_timeout'), this.fTimeout, '600', false, (v: string) => {
              this.fTimeout = v;
            })
            Text(T('ag_f_env'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.section_text'))
              .width('100%')
              .padding({ left: Space.XS, top: Space.M, bottom: Space.XS })
            TextArea({ text: this.fEnv, placeholder: 'API_TOKEN=xxxx\nHTTP_PROXY=http://127.0.0.1:7890' })
              .height(96)
              .fontSize(FontSize.COMPACT)
              .fontFamily(MONO_FONT)
              .placeholderColor($r('app.color.placeholder'))
              .backgroundColor($r('app.color.surface'))
              .borderRadius(Radius.ROW)
              .onChange((v: string) => {
                this.fEnv = v;
              })
            Text(T('ag_f_env_help'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ left: Space.XS, top: Space.XS })
          } else {
            this.field('Base URL', this.fBase, 'https://api.example.com/v1', false, (v: string) => {
              this.fBase = v;
            })
            this.field(T('ag_f_model'), this.fModel, 'deepseek-chat', false, (v: string) => {
              this.fModel = v;
            })
            this.field('API Key', this.fKey, this.fKeySet ? T('ag_f_key_kept') : 'sk-…', true, (v: string) => {
              this.fKey = v;
            })
            Text(T('ag_f_key_help'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ left: Space.XS, top: Space.XS })
          }
          if (this.fType === 'openai') {
            Text(T('ag_openai_readonly'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ left: Space.XS, top: Space.M })
          }
          Row() {
            Text(T('ag_default_perm'))
              .fontSize(FontSize.ROW)
              .fontColor($r('app.color.text_primary'))
              .layoutWeight(1)
            PillSelect({
              value: this.fType === 'openai' ? PERM_READONLY : this.fPerm,
              values: this.fType === 'openai' ? [PERM_READONLY] : permissionValues(),
              labels: this.fType === 'openai' ? [T('ag_perm_readonly')] : permissionLabels(),
              glyph: permissionGlyph(this.fPerm), strong: this.fPerm === PERM_AUTO,
              onPick: (v: string) => {
                this.fPerm = v;
              }
            })
          }
          .width('100%')
          .height(56)
          .margin({ top: Space.M })
          PrimaryButton({
            label: this.saving ? T('saving') : T('save'), disallowed: !this.formValid(), busy: this.saving,
            onTap: () => {
              void this.saveForm();
            }
          })
            .margin({ top: Space.XL })
        }
        .padding({ left: Space.XL, right: Space.XL })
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

  @Builder
  groupSheet() {
    GroupCreateSheet({
      onCreated: (groupId: string) => {
        this.showGroup = false;
        router.pushUrl({ url: 'pages/GroupPage', params: { 'groupId': groupId } });
      }
    })
  }

  @Builder
  agentRow(a: AgentInfo, idx: number) {
    Column() {
      if (idx > 0) {
        Divider().color($r('app.color.divider')).margin({ left: 52 })
      }
      Row() {
        AgentIcon({ agentKey: a.id, boxSide: 36 })
        Column() {
          Text(a.name)
            .fontSize(FontSize.TITLE)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(agentSubtitle(a))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: Space.M })
        Toggle({ type: ToggleType.Switch, isOn: a.enabled })
          .selectedColor($r('app.color.accent'))
          .enabled(this.busyId !== a.id && a.available)
          .onChange((on: boolean) => {
            if (on !== a.enabled) {
              void this.setFlags(a, on, a.defaultPermission);
            }
          })
      }
      .width('100%')
      .height(64)
      .onClick(() => {
        this.openId = this.openId === a.id ? '' : a.id;
        if (this.testId !== a.id) {
          this.testText = '';
        }
      })

      if (this.openId === a.id) {
        Column() {
          if (a.error) {
            Text(a.error)
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.danger'))
              .width('100%')
              .margin({ bottom: Space.S })
          }
          if (a.type === 'cli' && (a.template || a.path)) {
            Text(a.template ? a.template : a.path)
              .fontSize(FontSize.SECTION)
              .fontFamily(MONO_FONT)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .padding(Space.S)
              .backgroundColor($r('app.color.code_bg'))
              .borderRadius(Radius.COMPACT)
              .margin({ bottom: Space.S })
          }
          Row() {
            Text(T('ag_default_perm'))
              .fontSize(FontSize.ROW)
              .fontColor($r('app.color.text_primary'))
              .layoutWeight(1)
            PillSelect({
              value: a.defaultPermission,
              values: a.type === 'openai' ? [PERM_READONLY] : permissionValues(),
              labels: a.type === 'openai' ? [T('ag_perm_readonly')] : permissionLabels(),
              glyph: permissionGlyph(a.defaultPermission), strong: a.defaultPermission === PERM_AUTO,
              onPick: (v: string) => {
                if (v !== a.defaultPermission) {
                  void this.setFlags(a, a.enabled, v);
                }
              }
            })
          }
          .width('100%')
          .height(48)
          Row({ space: Space.S }) {
            Button(this.testId === a.id && this.testText === T('ag_testing') ? T('ag_testing') : T('ag_test'),
              { type: ButtonType.Capsule })
              .height(36)
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.accent'))
              .backgroundColor($r('app.color.accent_surface'))
              .enabled(a.available)
              .onClick(() => {
                void this.test(a);
              })
            if (a.kind === 'custom') {
              Button(T('edit'), { type: ButtonType.Capsule })
                .height(36)
                .fontSize(FontSize.COMPACT)
                .fontColor($r('app.color.text_primary'))
                .backgroundColor($r('app.color.field'))
                .onClick(() => {
                  this.openForm(a);
                })
              Button(T('delete'), { type: ButtonType.Capsule })
                .height(36)
                .fontSize(FontSize.COMPACT)
                .fontColor($r('app.color.danger'))
                .backgroundColor($r('app.color.danger_surface'))
                .onClick(() => {
                  void this.remove(a);
                })
            }
          }
          .width('100%')
          .margin({ top: Space.XS })
          if (this.testId === a.id && this.testText) {
            Text(this.testText)
              .fontSize(FontSize.SECTION)
              .fontFamily(MONO_FONT)
              .fontColor(this.testOk ? $r('app.color.text_secondary') : $r('app.color.danger'))
              .copyOption(CopyOptions.LocalDevice)
              .width('100%')
              .padding(Space.S)
              .margin({ top: Space.S })
              .backgroundColor($r('app.color.code_bg'))
              .borderRadius(Radius.COMPACT)
          }
        }
        .width('100%')
        .padding({ left: 48, bottom: Space.M })
      }
    }
    .width('100%')
  }

  @Builder
  content() {
    Scroll() {
      Column() {
        if (!this.hasAgents) {
          InfoBanner({ text: TF('ag_needs_upgrade', this.version), tone: 'warn' })
          CmdBox({ cmd: companionInstallCommand(AGENTS_INSTALL_MODULES, false, true) })
          PrimaryButton({
            label: T('installed_check_again'), tone: 'soft', onTap: () => {
              void this.connect();
            }
          })
            .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
        } else {
          SectionTitle({ text: T('ag_agent_list') })
          if (this.agents.length === 0) {
            EmptyState({ glyph: '⬡', title: T('ag_no_agents'), text: T('ag_no_agents_hint') })
          } else {
            Column() {
              ForEach(this.agents, (a: AgentInfo, i: number) => {
                this.agentRow(a, i)
              }, (a: AgentInfo, i: number) => a.id + ':' + a.enabled + ':' + a.defaultPermission + ':' + a.available + ':' +
                a.version + ':' + i)
            }
            .padding({ left: Space.L, right: Space.L })
            .backgroundColor($r('app.color.surface'))
            .borderRadius(Radius.GROUP)
            .border({ width: 1, color: $r('app.color.card_border') })
            .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
            .margin({ left: Space.PAGE, right: Space.PAGE })
          }
          Text(T('ag_list_foot'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S })

          Column({ space: Space.M }) {
            if (this.hasGroups) {
              PrimaryButton({
                label: T('ag_pull_a_group'), onTap: () => {
                  this.showGroup = true;
                }
              })
            }
            PrimaryButton({
              label: T('ag_add_custom'), tone: 'soft', onTap: () => {
                this.openForm(null);
              }
            })
          }
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.XL })

          if (this.hasGroups && this.groups.length > 0) {
            SectionTitle({ text: T('ag_recent_groups') })
            Column() {
              ForEach(this.groups, (g: GroupInfo, i: number) => {
                Column() {
                  if (i > 0) {
                    Divider().color($r('app.color.divider'))
                  }
                  Row() {
                    Column() {
                      Text(g.goal ? g.goal : g.id)
                        .fontSize(FontSize.ROW)
                        .fontColor($r('app.color.text_primary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text((g.mode === MODE_SPLIT ? T('ag_mode_split') : T('ag_mode_parallel')) + ' · ' +
                        statusLabel(g.status) + (g.createdAt > 0 ? ' · ' + formatRelative(g.createdAt) : ''))
                        .fontSize(FontSize.CAPTION)
                        .fontColor($r('app.color.text_tertiary'))
                        .margin({ top: 2 })
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    Text('›').fontSize(20).fontColor($r('app.color.text_tertiary'))
                  }
                  .width('100%')
                  .height(60)
                  .onClick(() => {
                    router.pushUrl({ url: 'pages/GroupPage', params: { 'groupId': g.id } });
                  })
                }
              }, (g: GroupInfo) => g.id + ':' + g.status)
            }
            .padding({ left: Space.L, right: Space.L })
            .backgroundColor($r('app.color.surface'))
            .borderRadius(Radius.GROUP)
            .margin({ left: Space.PAGE, right: Space.PAGE })
          }
          FootNote({ text: T('ag_page_foot') })
        }
      }
      .width('100%')
      .padding({ bottom: Space.XXL })
    }
    .layoutWeight(1)
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  build() {
    Stack() {
    Column() {
      PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
        title: T('ag_agent_management'),
        subtitle: this.version ? TF('ag_companion_v', this.version) : '',
        actionText: this.phase === 'ready' && this.hasAgents ? (this.scanning ? T('ag_scanning') : T('ag_scan')) : '',
        onBack: () => {
          router.back();
        },
        onAction: () => {
          void this.scan();
        }
      })
      if (this.phase !== 'ready') {
        CompanionGate({
          phase: this.phase, error: this.gateError, feature: T('ag_agent_management'), modules: AGENTS_INSTALL_MODULES,
          onRetry: () => {
            void this.connect();
          }
        })
          .layoutWeight(1)
      } else {
        Column() {
          this.content()
        }
        .width('100%')
        .layoutWeight(1)
        .bindSheet(this.showForm, this.formSheet(), {
          height: SheetSize.LARGE,
          dragBar: true,
          backgroundColor: $r('app.color.sheet_bg'),
          onDisappear: () => {
            this.showForm = false;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
    .bindSheet(this.showGroup, this.groupSheet(), {
      height: SheetSize.LARGE,
      dragBar: true,
      backgroundColor: $r('app.color.sheet_bg'),
      onDisappear: () => {
        this.showGroup = false;
      }
    })
      NavDrawerOverlay({ current: 'pages/AgentsPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }

  aboutToDisappear(): void {
    this.showForm = false;
  }

  onPageShow(): void {
    if (this.phase === 'ready' && this.hasAgents) {
      void this.reload();
    }
  }
}
