/**
 * 接口控制台：对当前宿主的移动端 API（/api/mobile/v1/*）发请求看回包，联调排查用。
 *
 *  - 内置常用只读端点目录（状态 / 连接 / 中转诊断 / 渠道 / 模型 / 插件自更新等），点选即发送。
 *  - 也可自定义 method / path / body：path 可写 /status、status 或完整 /api/mobile/v1/status，
 *    带 ?a=b 的查询串会被拆进 publicQuery 按签名口径发出；body 须是 JSON 对象（信封口径）。
 *  - 发送走当前宿主的 ApiClient.request（v2 信封 + 签名，和业务请求同一条路），
 *    进页时 openClient 取当前宿主，多宿主切换后重进本页即跟随。
 *  - 写操作（POST / PUT / DELETE）明确标注并二次确认；回包 JSON 格式化 + 高亮展示，
 *    带成功 / 失败状态与耗时，错误给中文说明与 HTTP 状态码。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient, ApiRequestOptions, API_PREFIX } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { ApiError } from '../common/Models';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { CodeBlock } from '../components/CodeBlock';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

interface CatalogEntry {
  label: string;
  method: string;
  path: string;
  desc: string;
}

/** 内置只读目录：全部 GET，点选即发，不改宿主状态。 */
function catalog(): CatalogEntry[] {
  return [
    { label: T('status_snapshot'), method: 'GET', path: '/status', desc: T('credential_relay_p2p_status') },
    { label: T('connection_candidates'), method: 'GET', path: '/connection-info', desc: T('lan_direct_relay_addresses') },
    { label: T('relay_diagnostics'), method: 'GET', path: '/relay/diagnostics', desc: T('relay_connectivity_diagnostics') },
    { label: T('model_channels'), method: 'GET', path: '/channels', desc: T('custom_external_channel_list') },
    { label: T('model_catalog'), method: 'GET', path: '/llm/models', desc: T('models_available_per_provider') },
    { label: T('model_providers'), method: 'GET', path: '/llm/providers', desc: T('provider_list_and_active_entry') },
    { label: T('plugin_self_update'), method: 'GET', path: '/plugin/self', desc: T('running_installed_versions_and_auto') },
    { label: T('update_task_status'), method: 'GET', path: '/plugin/update/status', desc: T('self_update_apply_progress') },
    { label: T('sessions_2'), method: 'GET', path: '/sessions', desc: T('summary_of_all_sessions') },
    { label: T('host_plugins'), method: 'GET', path: '/plugins', desc: T('loaded_plugin_list_read_only') },
    { label: T('workspace'), method: 'GET', path: '/workspaces', desc: T('workspace_list') },
    { label: T('agent_preset'), method: 'GET', path: '/agent-presets', desc: T('preset_catalog') },
    { label: T('host_settings'), method: 'GET', path: '/host-settings', desc: T('settings_view_of_dsh_on_the_computer') }
  ];
}

const METHODS: string[] = ['GET', 'POST', 'PUT', 'DELETE'];

interface NormalizedPath {
  path: string;
  query: Array<[string, string]>;
}

@Entry
@Component
struct ApiConsolePage {
  @State showDrawer: boolean = false;
  @State hostName: string = '';
  @State method: string = 'GET';
  @State pathText: string = '/status';
  @State bodyText: string = '';
  @State sending: boolean = false;
  @State resultText: string = '';
  @State resultMeta: string = '';
  @State resultOk: boolean = true;
  @State errorText: string = '';
  private client: ApiClient | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.hostName = this.client.host.hostName ? this.client.host.hostName : T('unnamed_computer');
  }

  private isWrite(): boolean {
    return this.method !== 'GET';
  }

  /** path 归一：补 API 前缀，拆出 ?a=b 查询串（签名口径要求查询参数单独走 publicQuery）。 */
  private normalizePath(raw: string): NormalizedPath {
    let p: string = raw.trim();
    const query: Array<[string, string]> = [];
    const qAt: number = p.indexOf('?');
    if (qAt >= 0) {
      const qs: string = p.substring(qAt + 1);
      p = p.substring(0, qAt);
      for (const pair of qs.split('&')) {
        if (!pair) {
          continue;
        }
        const eq: number = pair.indexOf('=');
        if (eq >= 0) {
          query.push([this.safeDecode(pair.substring(0, eq)), this.safeDecode(pair.substring(eq + 1))]);
        } else {
          query.push([this.safeDecode(pair), '']);
        }
      }
    }
    if (!p.startsWith('/')) {
      p = '/' + p;
    }
    if (p !== API_PREFIX && !p.startsWith(API_PREFIX + '/')) {
      p = API_PREFIX + p;
    }
    return { path: p, query: query };
  }

  private safeDecode(s: string): string {
    try {
      return decodeURIComponent(s);
    } catch (e) {
      return s;
    }
  }

  /** body 校验：空 = 无 body；非空须是合法 JSON 对象。出错返回中文原因并把 errorText 设好。 */
  private parseBody(): Record<string, Object> | null {
    const raw: string = this.bodyText.trim();
    if (!raw) {
      return null;
    }
    if (this.method === 'GET') {
      this.errorText = T('get_requests_carry_no_body_clear_the');
      return null;
    }
    let v: Object;
    try {
      v = JSON.parse(raw) as Object;
    } catch (e) {
      this.errorText = T('body_is_not_valid_json') + (e as Error).message;
      return null;
    }
    if (v === null || typeof v !== 'object' || Array.isArray(v)) {
      this.errorText = T('body_must_be_a_json_object_like_key');
      return null;
    }
    return v as Record<string, Object>;
  }

  private formatBody(): void {
    const raw: string = this.bodyText.trim();
    if (!raw) {
      return;
    }
    try {
      const v: Object = JSON.parse(raw) as Object;
      this.bodyText = JSON.stringify(v, null, 2);
      this.errorText = '';
    } catch (e) {
      this.errorText = T('body_is_not_valid_json') + (e as Error).message;
    }
  }

  private async confirmWrite(path: string): Promise<boolean> {
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('confirm_write_operation'),
        message: TF('this_is_a_write_operation_that', this.method, path),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('confirm_send'), color: '#B3261E' }
        ]
      });
      return res.index === 1;
    } catch (e) {
      return false;
    }
  }

  async send(): Promise<void> {
    if (!this.client || this.sending) {
      return;
    }
    this.errorText = '';
    if (!this.pathText.trim()) {
      this.errorText = T('fill_in_path_first_e_g_status');
      return;
    }
    const body: Record<string, Object> | null = this.parseBody();
    if (this.errorText) {
      return;
    }
    const target: NormalizedPath = this.normalizePath(this.pathText);
    if (this.isWrite()) {
      const ok: boolean = await this.confirmWrite(target.path);
      if (!ok) {
        return;
      }
    }
    this.sending = true;
    this.resultMeta = '';
    const startedAt: number = Date.now();
    try {
      const opts: ApiRequestOptions = {};
      if (target.query.length > 0) {
        opts.publicQuery = target.query;
      }
      if (body !== null) {
        opts.body = body;
      }
      const json: Record<string, Object> = await this.client.request<Record<string, Object>>(
        this.method, target.path, opts);
      const ms: number = Date.now() - startedAt;
      this.resultOk = true;
      this.resultMeta = TF('success_ms', this.method, target.path, ms);
      this.resultText = JSON.stringify(json, null, 2);
    } catch (e) {
      const ms: number = Date.now() - startedAt;
      this.resultOk = false;
      if (e instanceof ApiError) {
        const statusText: string = e.httpStatus > 0 ? `HTTP ${e.httpStatus}` : T('network_error');
        this.resultMeta = TF('failed_ms_2', this.method, target.path, statusText, ms);
        this.errorText = e.userText() + (e.code ? TF('error_code', e.code) : '');
        const shown: Record<string, Object> = {
          'httpStatus': e.httpStatus,
          'code': e.code,
          'message': e.message
        };
        this.resultText = JSON.stringify(shown, null, 2);
      } else {
        this.resultMeta = TF('failed_ms', this.method, target.path, ms);
        this.errorText = T('request_failed') + (e as Error).message;
        this.resultText = '';
      }
    } finally {
      this.sending = false;
    }
  }

  private pickCatalog(entry: CatalogEntry): void {
    if (this.sending) {
      return;
    }
    this.method = entry.method;
    this.pathText = entry.path;
    this.bodyText = '';
    this.errorText = '';
    void this.send(); // 目录里全是只读 GET，点选即发
  }

  @Builder
  catalogChip(entry: CatalogEntry) {
    Column() {
      Text(entry.label)
        .fontSize(FontSize.COMPACT)
        .fontColor($r('app.color.text_primary'))
      Text(entry.desc)
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_secondary'))
      Text(`${entry.method} ${entry.path}`)
        .fontSize(FontSize.MICRO)
        .fontFamily(MONO_FONT)
        .fontColor($r('app.color.text_tertiary'))
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
    .backgroundColor(this.pathText === entry.path && this.method === entry.method ?
      $r('app.color.accent_surface') : $r('app.color.field'))
    .borderRadius(Radius.ROW)
    .margin({ right: Space.S, bottom: Space.S })
    .onClick(() => {
      this.pickCatalog(entry);
    })
  }

  @Builder
  methodChip(m: string) {
    Text(m)
      .fontSize(FontSize.COMPACT)
      .fontFamily(MONO_FONT)
      .fontColor(this.method === m ? $r('app.color.text_on_accent') :
        (m === 'GET' ? $r('app.color.text_secondary') : $r('app.color.danger')))
      .padding({ left: Space.L, right: Space.L, top: 6, bottom: 6 })
      .backgroundColor(this.method === m ? (m === 'GET' ? $r('app.color.accent') : $r('app.color.danger')) :
        $r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.S })
      .onClick(() => {
        this.method = m;
      })
  }

  build() {
    Stack() {
    Column() {
      Row() {
        NavMenuButton({ onTap: () => { this.showDrawer = true; } })
        Text('‹')
          .fontSize(28)
          .fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT)
          .height(Size.ICON_HIT)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            router.back();
          })
        Column() {
          Text(T('api_console'))
            .fontSize(FontSize.HEADER)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Text(TF('current_host_requests_use_v2', this.hostName))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      Scroll() {
        Column() {
          Text(T('common_endpoints_read_only_tap_to'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ bottom: Space.S })
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(catalog(), (entry: CatalogEntry) => {
              this.catalogChip(entry)
            }, (entry: CatalogEntry) => entry.method + ' ' + entry.path)
          }
          .width('100%')

          Text(T('custom_request'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: Space.M, bottom: Space.S })
          Row() {
            ForEach(METHODS, (m: string) => {
              this.methodChip(m)
            }, (m: string) => m)
          }
          .width('100%')
          if (this.isWrite()) {
            Text(T('write_operation_changes_dsh_state_on'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.danger'))
              .width('100%')
              .padding(Space.M)
              .backgroundColor($r('app.color.danger_surface'))
              .borderRadius(Radius.ROW)
              .margin({ top: Space.S })
          }
          TextInput({ placeholder: T('path_e_g_status_or_sessions_limit_5'), text: this.pathText })
            .width('100%')
            .height(Size.INLINE)
            .fontSize(FontSize.COMPACT)
            .fontFamily(MONO_FONT)
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .margin({ top: Space.S })
            .onChange((v: string) => {
              this.pathText = v;
            })
          Text(T('path_may_omit_the_api_mobile_v1'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: Space.XS })
          Row() {
            Text(T('body_json_object_leave_empty_for_get'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_tertiary'))
              .layoutWeight(1)
            Text(T('format'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.accent'))
              .padding({ left: Space.S, right: Space.S, top: 4, bottom: 4 })
              .onClick(() => {
                this.formatBody();
              })
            Text(T('clear'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary'))
              .padding({ left: Space.S, top: 4, bottom: 4 })
              .onClick(() => {
                this.bodyText = '';
              })
          }
          .width('100%')
          .margin({ top: Space.M })
          TextArea({ placeholder: '{\n  "key": "value"\n}', text: this.bodyText })
            .width('100%')
            .constraintSize({ minHeight: 72, maxHeight: 180 })
            .fontSize(FontSize.CODE)
            .fontFamily(MONO_FONT)
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .onChange((v: string) => {
              this.bodyText = v;
            })

          Button(this.sending ? T('sending') : (this.isWrite() ? TF('send_write_operation', this.method) : T('send_request')))
            .width('100%')
            .height(Size.ROW)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_on_accent'))
            .backgroundColor(this.isWrite() ? $r('app.color.danger') : $r('app.color.accent'))
            .borderRadius(Radius.CONTROL)
            .margin({ top: Space.M })
            .enabled(!this.sending)
            .opacity(this.sending ? 0.5 : 1)
            .onClick(() => {
              void this.send();
            })

          if (this.errorText) {
            Text(this.errorText)
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.danger'))
              .width('100%')
              .padding(Space.M)
              .backgroundColor($r('app.color.danger_surface'))
              .borderRadius(Radius.ROW)
              .margin({ top: Space.M })
          }
          if (this.resultMeta) {
            Text(this.resultMeta)
              .fontSize(FontSize.SECTION)
              .fontFamily(MONO_FONT)
              .fontColor(this.resultOk ? $r('app.color.success') : $r('app.color.danger'))
              .width('100%')
              .margin({ top: Space.M, bottom: Space.S })
          }
          if (this.resultText) {
            Column() {
              CodeBlock({ code: this.resultText, lang: 'json', collapsible: true })
            }
            .width('100%')
            .backgroundColor($r('app.color.code_bg'))
            .border({ width: 0.5, color: $r('app.color.code_border') })
            .borderRadius(Radius.ROW)
          }
          Column().height(Space.XXL)
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/ApiConsolePage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
