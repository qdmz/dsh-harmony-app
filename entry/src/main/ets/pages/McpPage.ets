/**
 * MCP 服务器（1.0.6 同步安卓版 McpScreen，此前鸿蒙缺失）。
 * 配置在宿主设置命名空间 mcp-manager 的 servers 字典，读写走
 * /host-settings 与 /host-settings/mutate（按路径 set/unset，带 revision），改完即生效。
 * 本页：列表、启停、添加/编辑（stdio / streamable-http）、删除。不测连接。
 * 编辑已有服务器时保留 args/env/cwd/headers/toolLoading 等高级字段，只改本页展示项。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { API_PREFIX, ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession } from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

interface McpRow {
  id: string;
  transport: string;
  detail: string;
  enabled: boolean;
  raw: Record<string, Object>;
}

function strOf(o: Record<string, Object>, k: string): string {
  const v: Object | undefined = o[k];
  return typeof v === 'string' ? v : '';
}

@Entry
@Component
struct McpPage {
  @State showDrawer: boolean = false;
  @State rows: McpRow[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  @State editing: boolean = false;
  @State editId: string = '';
  @State editHttp: boolean = false;
  @State editCommand: string = '';
  @State editUrl: string = '';
  @State editEnabled: boolean = true;
  private revision: number = 0;
  private editOriginalId: string = '';
  private editRaw: Record<string, Object> = {};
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
    await this.load();
  }

  async load(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.loading = true;
    try {
      const r: Record<string, Object> = await this.client.request<Record<string, Object>>('GET', API_PREFIX + '/host-settings');
      this.rows = [];
      const nss: Object | undefined = r['namespaces'] ? r['namespaces'] : r['items'];
      if (Array.isArray(nss)) {
        for (const it of nss as Object[]) {
          const ns: Record<string, Object> = it as Record<string, Object>;
          if (strOf(ns, 'ns') !== 'mcp-manager' && strOf(ns, 'id') !== 'mcp-manager' &&
            strOf(ns, 'name') !== 'mcp-manager') {
            continue;
          }
          const rev: Object | undefined = ns['revision'];
          this.revision = typeof rev === 'number' ? rev : 0;
          const val: Object | undefined = ns['value'];
          if (val && typeof val === 'object') {
            const servers: Object | undefined = (val as Record<string, Object>)['servers'];
            if (servers && typeof servers === 'object') {
              const dict: Record<string, Object> = servers as Record<string, Object>;
              for (const id of Object.keys(dict)) {
                const sv: Record<string, Object> = dict[id] as Record<string, Object>;
                const transport: string = strOf(sv, 'transport') || 'stdio';
                this.rows.push({
                  id: id,
                  transport: transport,
                  detail: transport === 'streamable-http' ? strOf(sv, 'url') : strOf(sv, 'command'),
                  enabled: sv['enabled'] !== false,
                  raw: sv
                });
              }
            }
          }
        }
      }
      this.errorText = '';
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : TF('mcp_load_failed', (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  private opSet(path: string[], value: Object): Record<string, Object> {
    return { 'op': 'set', 'path': path, 'value': value };
  }

  private opUnset(path: string[]): Record<string, Object> {
    return { 'op': 'unset', 'path': path };
  }

  async mutate(ops: Record<string, Object>[], okText: string): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      const body: Record<string, Object> = { 'ns': 'mcp-manager', 'ops': ops };
      if (this.revision > 0) {
        body['expectedRevision'] = this.revision;
      }
      await this.client.request<Record<string, Object>>('POST', API_PREFIX + '/host-settings/mutate', { body: body });
      promptAction.showToast({ message: okText });
      this.editing = false;
      await this.load();
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('save_failed') });
    }
  }

  async saveEdit(): Promise<void> {
    const id: string = this.editId.trim();
    if (!id) {
      promptAction.showToast({ message: T('mcp_enter_server_id') });
      return;
    }
    const entry: Record<string, Object> = {};
    for (const k of Object.keys(this.editRaw)) {
      entry[k] = this.editRaw[k];
    }
    entry['transport'] = this.editHttp ? 'streamable-http' : 'stdio';
    entry['enabled'] = this.editEnabled;
    if (!entry['toolLoading']) {
      entry['toolLoading'] = 'eager';
    }
    if (this.editHttp) {
      entry['url'] = this.editUrl.trim();
    } else {
      entry['command'] = this.editCommand.trim();
    }
    const ops: Record<string, Object>[] = [];
    if (this.editOriginalId && this.editOriginalId !== id) {
      ops.push(this.opUnset(['servers', this.editOriginalId]));
    }
    ops.push(this.opSet(['servers', id], entry));
    await this.mutate(ops, T('mcp_saved_applies'));
  }

  build() {
    Stack() {
    Column() {
      Row() {
        NavMenuButton({ onTap: () => { this.showDrawer = true; } })
        Text('‹').fontSize(28).fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT).height(Size.ICON_HIT).textAlign(TextAlign.Center)
          .onClick(() => { router.back(); })
        Text(T('mcp_title')).fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).layoutWeight(1)
        Text(T('add')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
          .onClick(() => {
            this.editing = true;
            this.editId = '';
            this.editHttp = false;
            this.editCommand = '';
            this.editUrl = '';
            this.editEnabled = true;
            this.editOriginalId = '';
            this.editRaw = {};
          })
      }
      .width('100%').height(Size.HEADER).padding({ left: Space.XS, right: Space.S })

      Text(T('mcp_intro'))
        .fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
        .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })

      if (this.errorText) {
        Text(this.errorText).fontSize(FontSize.COMPACT).fontColor($r('app.color.danger'))
          .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.editing) {
        Scroll() {
          Column() {
            TextInput({ placeholder: T('mcp_server_id_hint'), text: this.editId })
              .height(Size.ROW_STD).backgroundColor($r('app.color.field')).borderRadius(Radius.CONTROL)
              .onChange((v: string) => { this.editId = v; })
            Row() {
              Text(this.editHttp ? T('mcp_type_http') : T('mcp_type_stdio'))
                .fontSize(FontSize.COMPACT).fontColor($r('app.color.text_primary'))
                .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                .onClick(() => { this.editHttp = !this.editHttp; })
              Blank()
              Text(T('enable')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_primary'))
              Toggle({ type: ToggleType.Switch, isOn: this.editEnabled })
                .onChange((on: boolean) => { this.editEnabled = on; })
            }
            .width('100%').margin({ top: Space.S, bottom: Space.S })
            if (this.editHttp) {
              TextInput({ placeholder: T('mcp_url_hint'), text: this.editUrl })
                .height(Size.ROW_STD).backgroundColor($r('app.color.field')).borderRadius(Radius.CONTROL)
                .onChange((v: string) => { this.editUrl = v; })
            } else {
              TextInput({ placeholder: T('mcp_command_hint'), text: this.editCommand })
                .height(Size.ROW_STD).backgroundColor($r('app.color.field')).borderRadius(Radius.CONTROL)
                .onChange((v: string) => { this.editCommand = v; })
            }
            Text(T('mcp_secret_warning'))
              .fontSize(FontSize.SECTION).fontColor($r('app.color.warning'))
              .width('100%').margin({ top: Space.S })
            Row() {
              Blank()
              Text(T('cancel')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary')).padding(Space.S)
                .onClick(() => { this.editing = false; })
              Text(T('save')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
                .onClick(() => { void this.saveEdit(); })
            }
            .width('100%').margin({ top: Space.S })
          }
          .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XL })
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1).width('100%')
      } else if (this.loading && this.rows.length === 0) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
      } else if (this.rows.length === 0 && !this.errorText) {
        Text(T('mcp_empty'))
          .fontSize(FontSize.ROW).fontColor($r('app.color.text_secondary')).textAlign(TextAlign.Center)
          .padding({ left: Space.XXL, right: Space.XXL }).margin({ top: 48 })
      } else {
        List() {
          ForEach(this.rows, (row: McpRow) => {
            ListItem() {
              Column() {
                Row() {
                  Text(row.id).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary')).layoutWeight(1)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(row.enabled ? T('enabled') : T('disabled_2')).fontSize(FontSize.MICRO)
                    .fontColor(row.enabled ? $r('app.color.success') : $r('app.color.text_tertiary'))
                    .backgroundColor(row.enabled ? $r('app.color.success_surface') : $r('app.color.field'))
                    .borderRadius(Radius.BADGE).padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  Toggle({ type: ToggleType.Switch, isOn: row.enabled })
                    .margin({ left: Space.S })
                    .onChange((on: boolean) => {
                      if (on !== row.enabled) {
                        void this.mutate([this.opSet(['servers', row.id, 'enabled'], on)],
                          on ? T('enabled') : T('disabled_2'));
                      }
                    })
                }
                .width('100%')
                Text(row.transport + (row.detail ? ' · ' + row.detail : ''))
                  .fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
                  .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: Space.XS })
                Row() {
                  Text(T('edit_2')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_primary'))
                    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                    .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                    .margin({ right: Space.S })
                    .onClick(() => {
                      this.editing = true;
                      this.editId = row.id;
                      this.editHttp = row.transport === 'streamable-http';
                      this.editCommand = strOf(row.raw, 'command');
                      this.editUrl = strOf(row.raw, 'url');
                      this.editEnabled = row.enabled;
                      this.editOriginalId = row.id;
                      this.editRaw = row.raw;
                    })
                  Text(T('delete')).fontSize(FontSize.SECTION).fontColor($r('app.color.danger'))
                    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                    .backgroundColor($r('app.color.field')).borderRadius(Radius.CHIP)
                    .onClick(() => {
                      void this.mutate([this.opUnset(['servers', row.id])], T('deleted'));
                    })
                }
                .margin({ top: Space.S })
              }
              .width('100%').alignItems(HorizontalAlign.Start).padding(Space.M)
              .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
              .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
            }
          }, (row: McpRow) => row.id + ':' + (row.enabled ? '1' : '0'))
        }
        .layoutWeight(1).width('100%')
      }
    }
    .width('100%').height('100%').backgroundColor($r('app.color.bg_subtle'))
      NavDrawerOverlay({ current: 'pages/McpPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
