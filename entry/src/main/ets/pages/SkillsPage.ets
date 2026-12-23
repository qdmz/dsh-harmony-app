/**
 * 技能与 Agent 预设（1.0.6 同步安卓版 PresetsSkillsScreen，此前鸿蒙缺失）。
 * 技能：GET /skill/list、GET /skill/content、POST /skill/create|save|delete、
 *       GET /skill/trash、POST /skill/trash/restore。
 * 预设：GET /agent-presets、POST /agent-presets/read|copy|remove|default。
 * 与会话内 /skills?sessionId=（可用命令清单）是两回事，这里是管理面。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { API_PREFIX, ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession } from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { T, TF } from '../common/I18n';
import { copyText } from '../common/Util';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

interface RowItem {
  id: string;
  title: string;
  sub: string;
  scope: string;
  raw: Record<string, Object>;
}

function strOf(o: Record<string, Object>, k: string): string {
  const v: Object | undefined = o[k];
  return typeof v === 'string' ? v : '';
}

function rowsOf(resp: Record<string, Object>, keys: string[]): RowItem[] {
  let arr: Object[] = [];
  for (const k of keys) {
    const v: Object | undefined = resp[k];
    if (Array.isArray(v)) {
      arr = v as Object[];
      break;
    }
  }
  const out: RowItem[] = [];
  for (const it of arr) {
    if (typeof it !== 'object' || it === null) {
      continue;
    }
    const o: Record<string, Object> = it as Record<string, Object>;
    const id: string = strOf(o, 'id') || strOf(o, 'name') || strOf(o, 'entry');
    out.push({
      id: id,
      title: strOf(o, 'name') || id,
      sub: strOf(o, 'description') || strOf(o, 'desc') || strOf(o, 'trust'),
      scope: strOf(o, 'scope'),
      raw: o
    });
  }
  return out;
}

@Entry
@Component
struct SkillsPage {
  @State showDrawer: boolean = false;
  @State tab: string = 'skills'; // skills | presets | trash
  @State rows: RowItem[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  @State detailTitle: string = '';
  @State detailBody: string = '';
  @State editing: boolean = false;
  @State editName: string = '';
  @State editScope: string = 'user';
  @State editBody: string = '';
  private editRevision: string = '';
  private editBase: string = '';
  private client: ApiClient | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const ctx = this.ctx();
    const session: HostSession | null = await loadHostSession(ctx);
    if (!session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, T('device_name_harmonyos_phone'));
    this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    // 抽屉「技能 / Agent 预设」两项同页不同 tab，靠路由参数区分。
    const params = router.getParams() as Record<string, Object>;
    const tab: string = params && typeof params['tab'] === 'string' ? params['tab'] as string : '';
    if (tab === 'skills' || tab === 'presets' || tab === 'trash') {
      this.tab = tab;
    }
    await this.load();
  }

  async load(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.loading = true;
    try {
      if (this.tab === 'skills') {
        const r: Record<string, Object> = await this.client.request<Record<string, Object>>('GET', API_PREFIX + '/skill/list');
        this.rows = rowsOf(r, ['items', 'skills', 'list']);
      } else if (this.tab === 'presets') {
        const r: Record<string, Object> = await this.client.request<Record<string, Object>>('GET', API_PREFIX + '/agent-presets');
        this.rows = rowsOf(r, ['items', 'presets', 'list']);
      } else {
        const r: Record<string, Object> = await this.client.request<Record<string, Object>>('GET', API_PREFIX + '/skill/trash');
        this.rows = rowsOf(r, ['entries', 'items', 'trash', 'list']);
      }
      this.errorText = '';
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : TF('sk_load_failed', (e as Error).message);
      this.rows = [];
    } finally {
      this.loading = false;
    }
  }

  async openRow(row: RowItem): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      if (this.tab === 'skills') {
        const q: Array<[string, string]> = [['name', row.title]];
        if (row.scope) {
          q.push(['scope', row.scope]);
        }
        const r: Record<string, Object> = await this.client.request<Record<string, Object>>(
          'GET', API_PREFIX + '/skill/content', { publicQuery: q });
        this.detailTitle = row.title;
        this.detailBody = strOf(r, 'content') || strOf(r, 'body') || JSON.stringify(r, null, 2);
        this.editRevision = strOf(r, 'revision');
        this.editBase = this.detailBody;
      } else if (this.tab === 'presets') {
        const r: Record<string, Object> = await this.client.request<Record<string, Object>>(
          'POST', API_PREFIX + '/agent-presets/read', { body: { 'agentPreset': row.id } });
        this.detailTitle = row.title;
        this.detailBody = strOf(r, 'content') || strOf(r, 'body') || JSON.stringify(r, null, 2);
      }
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('failed_to_read') });
    }
  }

  async act(row: RowItem, action: string): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      if (action === 'delete-skill') {
        await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/skill/delete',
          { body: { 'name': row.title, 'scope': row.scope, 'baseRevision': strOf(row.raw, 'revision') } });
        promptAction.showToast({ message: T('sk_disabled_trash') });
      } else if (action === 'restore') {
        await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/skill/trash/restore',
          { body: { 'entry': row.id } });
        promptAction.showToast({ message: T('sk_reenabled') });
      } else if (action === 'default') {
        await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/agent-presets/default',
          { body: { 'agentPreset': row.id } });
        promptAction.showToast({ message: T('sk_set_default_preset') });
      } else if (action === 'copy') {
        await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/agent-presets/copy',
          { body: { 'from': row.id, 'agentPreset': row.id + '-copy' } });
        promptAction.showToast({ message: TF('sk_copied_as', row.id + '-copy') });
      } else if (action === 'remove-preset') {
        await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/agent-presets/remove',
          { body: { 'agentPreset': row.id } });
        promptAction.showToast({ message: T('sk_preset_deleted') });
      }
      this.detailTitle = '';
      await this.load();
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('operation_failed') });
    }
  }

  async saveEdit(): Promise<void> {
    if (!this.client || !this.editName.trim()) {
      promptAction.showToast({ message: T('sk_enter_skill_name') });
      return;
    }
    try {
      if (this.editRevision) {
        await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/skill/save', {
          body: {
            'name': this.editName.trim(), 'scope': this.editScope, 'content': this.editBody,
            'baseRevision': this.editRevision, 'baseContent': this.editBase
          }
        });
      } else {
        await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/skill/create', {
          body: { 'name': this.editName.trim(), 'scope': this.editScope, 'content': this.editBody }
        });
      }
      promptAction.showToast({ message: T('sk_skill_saved') });
      this.editing = false;
      this.tab = 'skills';
      await this.load();
    } catch (e) {
      promptAction.showToast({
        message: e instanceof ApiError ? e.userText() : T('sk_save_conflict')
      });
    }
  }

  @Builder
  tabChip(label: string, key: string) {
    Text(label)
      .fontSize(FontSize.COMPACT)
      .fontColor(this.tab === key ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .backgroundColor(this.tab === key ? $r('app.color.accent') : $r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.S })
      .onClick(() => {
        this.tab = key;
        this.detailTitle = '';
        void this.load();
      })
  }

  @Builder
  actChip(label: string, row: RowItem, action: string) {
    Text(label)
      .fontSize(FontSize.SECTION)
      .fontColor($r('app.color.text_primary'))
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.S })
      .onClick(() => {
        void this.act(row, action);
      })
  }

  build() {
    Stack() {
    Column() {
      Row() {
        NavMenuButton({ onTap: () => { this.showDrawer = true; } })
        Text('‹').fontSize(28).fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT).height(Size.ICON_HIT).textAlign(TextAlign.Center)
          .onClick(() => { router.back(); })
        Text(T('sk_title')).fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).layoutWeight(1)
        Text(T('sk_new_skill')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
          .onClick(() => {
            this.editing = true;
            this.editName = '';
            this.editScope = 'user';
            this.editRevision = '';
            this.editBase = '';
            this.editBody = T('sk_skill_template');
          })
      }
      .width('100%').height(Size.HEADER).padding({ left: Space.XS, right: Space.S })

      Row() {
        this.tabChip(T('sk_tab_skills'), 'skills')
        this.tabChip(T('sk_tab_presets'), 'presets')
        this.tabChip(T('sk_tab_trash'), 'trash')
      }
      .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })

      if (this.errorText) {
        Text(this.errorText).fontSize(FontSize.COMPACT).fontColor($r('app.color.danger'))
          .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.editing) {
        Scroll() {
          Column() {
            TextInput({ placeholder: T('sk_skill_name_hint'), text: this.editName })
              .height(Size.ROW_STD).backgroundColor($r('app.color.field')).borderRadius(Radius.CONTROL)
              .onChange((v: string) => { this.editName = v; })
            Row() {
              Text(this.editScope === 'user' ? T('sk_scope_user') : T('sk_scope_workspace'))
                .fontSize(FontSize.COMPACT).fontColor($r('app.color.text_primary'))
                .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                .onClick(() => { this.editScope = this.editScope === 'user' ? 'workspace' : 'user'; })
              Blank()
              Text(T('cancel')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary')).padding(Space.S)
                .onClick(() => { this.editing = false; })
              Text(T('save')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
                .onClick(() => { void this.saveEdit(); })
            }
            .width('100%').margin({ top: Space.S, bottom: Space.S })
            TextArea({ placeholder: T('sk_skill_md_hint'), text: this.editBody })
              .height(420).backgroundColor($r('app.color.field')).borderRadius(Radius.CONTROL)
              .fontSize(FontSize.CODE)
              .onChange((v: string) => { this.editBody = v; })
          }
          .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XL })
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1).width('100%')
      } else if (this.detailTitle) {
        Column() {
          Row() {
            Text(this.detailTitle).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary')).layoutWeight(1)
            Text(T('copy')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
              .onClick(() => { copyText(this.detailBody, T('copied')); })
            if (this.tab === 'skills') {
              Text(T('edit_2')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
                .onClick(() => {
                  this.editing = true;
                  this.editName = this.detailTitle;
                  this.editBody = this.detailBody;
                })
            }
            Text(T('close')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary')).padding(Space.S)
              .onClick(() => { this.detailTitle = ''; })
          }
          .width('100%')
          Scroll() {
            Text(this.detailBody).fontSize(FontSize.CODE).fontColor($r('app.color.text_primary'))
              .width('100%').padding(Space.M)
          }
          .layoutWeight(1).width('100%')
            .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
        }
        .layoutWeight(1).width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.L })
        .alignItems(HorizontalAlign.Start)
      } else if (this.loading && this.rows.length === 0) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
      } else if (this.rows.length === 0 && !this.errorText) {
        Text(this.tab === 'skills' ? T('sk_empty_skills') :
          (this.tab === 'presets' ? T('sk_empty_presets') : T('sk_empty_trash')))
          .fontSize(FontSize.ROW).fontColor($r('app.color.text_secondary')).textAlign(TextAlign.Center)
          .padding({ left: Space.XXL, right: Space.XXL }).margin({ top: 48 })
      } else {
        List() {
          ForEach(this.rows, (row: RowItem) => {
            ListItem() {
              Column() {
                Row() {
                  Text(row.title).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary')).layoutWeight(1)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (row.scope) {
                    Text(row.scope).fontSize(FontSize.MICRO).fontColor($r('app.color.text_secondary'))
                      .backgroundColor($r('app.color.field')).borderRadius(Radius.BADGE)
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  }
                }
                .width('100%')
                if (row.sub) {
                  Text(row.sub).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
                    .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ top: Space.XS })
                }
                Row() {
                  if (this.tab === 'skills') {
                    this.actChip(T('disable'), row, 'delete-skill')
                  } else if (this.tab === 'presets') {
                    this.actChip(T('sk_set_default'), row, 'default')
                    this.actChip(T('copy'), row, 'copy')
                    this.actChip(T('delete'), row, 'remove-preset')
                  } else {
                    this.actChip(T('sk_reenable'), row, 'restore')
                  }
                }
                .margin({ top: Space.S })
              }
              .width('100%').alignItems(HorizontalAlign.Start).padding(Space.M)
              .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
              .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
            }
            .onClick(() => {
              if (this.tab !== 'trash') {
                void this.openRow(row);
              }
            })
          }, (row: RowItem) => this.tab + ':' + row.id + ':' + row.scope)
        }
        .layoutWeight(1).width('100%')
      }
    }
    .width('100%').height('100%').backgroundColor($r('app.color.bg_subtle'))
      NavDrawerOverlay({ current: 'pages/SkillsPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
