/**
 * 插件管理：已安装 / 市场两页。
 *
 * 契约（宿主 lib/mobile/plugin-market.js、plugin-catalog.js），全部走 ApiClient 的 v2 信封：
 *  - 已安装  GET  /plugin/market → { bundles }（宿主插件管理器 listBundles 的投影）
 *  - 市场    GET  /plugin/catalog?q=&offset=&limit=（社区精选清单，宿主收窄、缓存 10 分钟）
 *  - 安装    POST /plugin/market/inspect { spec } 先问是什么 → POST /plugin/market/install { spec, requestId }（202）
 *  - 卸载    POST /plugin/market/remove { name, requestId }（202，仅 removable 的包）
 *  - 进度    GET  /plugin/market/progress?requestId=（running / done / unknown）
 *  - 启停    POST /plugin/market/enabled { name, enabled }
 * 生效与否完全照宿主回的 application 说（applied / restart-required / failed / cancelled）。
 * 承载本 App 连接的 dsh-mobile-plugin（protectedSelf）不给停用 / 卸载入口，宿主也会 403。
 * 老宿主没有插件管理器（503）时回落到只读的 GET /plugins 清单。
 * 页顶自更新卡片（宿主 0.5.187）：GET /plugin/self 看运行 / 已装版本与自动更新开关
 * （POST /plugin/self/auto，无外壳 409）；POST /plugin/update/check 查新版，
 * 有更新时 POST /plugin/update/apply 立即更新并轮询 GET /plugin/update/status 到完成 / 失败。
 * supported=false（无自更新外壳）只读说明、不报错；老宿主无此端点（404）同样只读降级。
 * 进页 openClient 取当前宿主，多宿主切换后重进本页即跟随。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  ApiError, localizedText, PluginBundle, PluginCatalogItem, PluginCatalogPage, PluginInspect, PluginItem,
  PluginLastApply, PluginOperation, PluginProgress, PluginSelfInfo, PluginTaskResult, PluginUpdateCheckResult,
  PluginUpdateInfo, PluginUpdateStatus
} from '../common/Models';
import { formatTime } from '../common/Util';
import { b64urlEncode } from '../common/Bytes';
import { randomBytes } from '../common/E2ee';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

const TAB_INSTALLED: number = 0;
const TAB_MARKET: number = 1;
const PAGE_SIZE: number = 30;
const POLL_MS: number = 1500;
const POLL_MAX: number = 400; // 约 10 分钟
const APPLY_POLL_MS: number = 2000;
const APPLY_POLL_MAX: number = 150; // 约 5 分钟

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

function opText(op: PluginOperation | null | undefined, verb: string): string {
  if (!op) {
    return TF('done_2', verb);
  }
  if (op.application === 'applied') {
    return TF('done_now_in_effect', verb);
  }
  if (op.application === 'restart-required') {
    return TF('done_restart_dsh_on_the_computer_to', verb);
  }
  if (op.application === 'cancelled') {
    return TF('cancelled_2', verb);
  }
  if (op.application === 'failed') {
    const why: string = op.error && op.error.message ? op.error.message : (op.error ? op.error.code : '');
    return TF('failed_3', verb, why ? '：' + why : '');
  }
  return TF('submitted_the_host_didn_t_say', verb);
}

function resultText(r: PluginTaskResult | undefined, verb: string): string {
  if (!r) {
    return TF('result_unknown_refresh_the_list_to', verb);
  }
  if (!r.ok) {
    const why: string = r.error ? (r.error.message ? r.error.message : r.error.code) : '';
    return TF('failed_3', verb, why ? '：' + why : '');
  }
  return opText(r.operation, verb);
}

function bundleTitle(b: PluginBundle): string {
  const t: string = localizedText(b.title);
  return t ? t : b.name;
}

function catalogTitle(c: PluginCatalogItem): string {
  const t: string = localizedText(c.title);
  return t ? t : c.name;
}

/** 上次自更新结果一句话：成功 / 失败 + 版本 + 时间 + 宿主说明。 */
function lastApplyText(la: PluginLastApply | null | undefined): string {
  if (!la) {
    return '';
  }
  const parts: string[] = [];
  if (la.ok === true) {
    parts.push(T('last_update_succeeded'));
  } else if (la.ok === false) {
    parts.push(T('last_update_failed'));
  } else {
    parts.push(T('last_update'));
  }
  if (la.fromVersion && la.version) {
    parts.push(`${la.fromVersion} → ${la.version}`);
  } else if (la.version) {
    parts.push(la.version);
  }
  if (la.at) {
    parts.push(formatTime(la.at));
  }
  const why: string = la.error ? la.error : (la.message ? la.message : '');
  if (why) {
    parts.push(why);
  }
  return parts.join(' · ');
}

/** lastApply 的指纹：apply 轮询时靠它判断「这一次」的结果落没落。 */
function lastApplyKey(la: PluginLastApply | null | undefined): string {
  if (!la) {
    return '';
  }
  return `${la.ok ? '1' : '0'}|${la.version ? la.version : ''}|${la.at ? la.at : 0}|${la.error ? la.error : ''}`;
}

/** 更新任务是否还在跑：applying 标志或 state / phase 处于进行中取值。 */
function updateBusy(st: PluginUpdateStatus | null): boolean {
  if (!st) {
    return false;
  }
  if (st.applying === true) {
    return true;
  }
  const s: string = `${st.state ? st.state : ''} ${st.phase ? st.phase : ''}`.toLowerCase();
  return s.indexOf('applying') >= 0 || s.indexOf('running') >= 0 || s.indexOf('updating') >= 0 ||
    s.indexOf('installing') >= 0 || s.indexOf('downloading') >= 0 || s.indexOf('in-progress') >= 0 ||
    s.indexOf('checking') >= 0;
}

function intervalText(ms: number | undefined): string {
  if (!ms || ms <= 0) {
    return '';
  }
  if (ms >= 3600000) {
    const h: number = Math.round(ms / 360000) / 10;
    return TF('checks_about_every_hours', h);
  }
  return TF('checks_about_every_minutes', Math.max(1, Math.round(ms / 60000)));
}

@Entry
@Component
struct PluginsPage {
  @State showDrawer: boolean = false;
  @State tab: number = TAB_INSTALLED;
  @State bundles: PluginBundle[] = [];
  @State legacy: PluginItem[] = [];
  @State legacyMode: boolean = false;
  @State loading: boolean = true;
  @State errorText: string = '';
  @State catalog: PluginCatalogItem[] = [];
  @State catalogTotal: number = 0;
  @State catalogMore: boolean = false;
  @State catalogLoading: boolean = false;
  @State catalogError: string = '';
  @State searchText: string = '';
  @State specText: string = '';
  // 进行中的那一项（同一时间只跑一个管理动作）
  @State busyName: string = '';
  @State busyText: string = '';
  @State lastResult: string = '';
  // 插件自更新卡片
  @State selfInfo: PluginSelfInfo | null = null;
  @State selfLoading: boolean = true;
  @State selfError: string = '';
  @State updateInfo: PluginUpdateInfo | null = null;
  @State updateStatus: PluginUpdateStatus | null = null;
  @State autoBusy: boolean = false;
  @State checking: boolean = false;
  @State applying: boolean = false;
  @State selfResult: string = '';
  private client: ApiClient | null = null;
  private busyRequestId: string = '';
  private alive: boolean = true;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    void this.loadSelf();
    await this.load();
  }

  aboutToDisappear(): void {
    this.alive = false;
  }

  async load(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.loading = true;
    try {
      this.bundles = await this.client.getPluginBundles();
      this.legacyMode = false;
      this.errorText = '';
    } catch (e) {
      if (e instanceof ApiError && e.httpStatus === 503) {
        // 老宿主：没有插件管理器，退回只读清单
        this.legacyMode = true;
        try {
          this.legacy = await this.client.getPlugins();
          this.errorText = T('dsh_on_this_computer_is_older_and');
        } catch (e2) {
          this.errorText = e2 instanceof ApiError ? e2.userText() : T('failed_to_read');
        }
      } else {
        this.errorText = e instanceof ApiError ? e.userText() : (T('failed_to_read_2') + (e as Error).message);
      }
    } finally {
      this.loading = false;
    }
  }

  async loadCatalog(reset: boolean): Promise<void> {
    if (!this.client || this.catalogLoading) {
      return;
    }
    this.catalogLoading = true;
    try {
      const offset: number = reset ? 0 : this.catalog.length;
      const page: PluginCatalogPage = await this.client.getPluginCatalog(this.searchText, offset, PAGE_SIZE);
      this.catalog = reset ? page.items : this.catalog.concat(page.items);
      this.catalogTotal = page.total;
      this.catalogMore = page.hasMore;
      this.catalogError = '';
    } catch (e) {
      this.catalogError = e instanceof ApiError ?
        (e.code === 'catalog-unavailable' ? T('the_computer_can_t_read_the_plugin') + e.message : e.userText()) :
        T('failed_to_read');
    } finally {
      this.catalogLoading = false;
    }
  }

  private installedNames(): string[] {
    return this.bundles.filter((b: PluginBundle) => b.installed).map((b: PluginBundle) => b.name);
  }

  private newRequestId(prefix: string): string {
    return `harmony-${prefix}-${Date.now()}-${b64urlEncode(randomBytes(6))}`;
  }

  private async confirm(title: string, message: string, ok: string, danger: boolean): Promise<boolean> {
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: title,
        message: message,
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: ok, color: danger ? '#B3261E' : '#2F6FEB' }
        ]
      });
      return res.index === 1;
    } catch (e) {
      return false;
    }
  }

  /** 等一次 202 任务跑完。返回 done 时的结果；超时 / 宿主重启（unknown）返回 undefined。 */
  private async waitTask(requestId: string, verb: string): Promise<PluginTaskResult | undefined> {
    for (let i = 0; i < POLL_MAX && this.alive; i++) {
      await sleep(POLL_MS);
      if (!this.client || this.busyRequestId !== requestId) {
        return undefined;
      }
      let p: PluginProgress;
      try {
        p = await this.client.pluginProgress(requestId);
      } catch (e) {
        continue; // 网络抖动：继续等
      }
      if (p.state === 'done') {
        return p.result;
      }
      if (p.state === 'unknown') {
        return undefined;
      }
      this.busyText = TF('txt', verb, p.phase ? '（' + p.phase + '）' : '');
    }
    return undefined;
  }

  async install(spec: string, label: string): Promise<void> {
    if (!this.client || this.busyName) {
      return;
    }
    const s: string = spec.trim();
    if (!s) {
      promptAction.showToast({ message: T('enter_a_package_name_or_git_url') });
      return;
    }
    this.busyName = s;
    this.busyText = T('checking_this_package');
    this.lastResult = '';
    try {
      const info: PluginInspect = await this.client.inspectPlugin(s);
      if (!info.accepted) {
        this.lastResult = TF('host_refused_to_install', s, info.reason ? info.reason : (info.problem ? info.problem : T('unknown_reason')));
        return;
      }
      const name: string = info.name ? info.name : label;
      const ok: boolean = await this.confirm(T('install_plugin'),
        TF('install_in_dsh_on_the_computer', name, info.version ? ' ' + info.version : '') +
          TF('plugins_run_on_your_computer_install', info.description ? info.description + '\n' : ''),
        T('install'), false);
      if (!ok) {
        return;
      }
      const rid: string = this.newRequestId('install');
      this.busyRequestId = rid;
      this.busyText = T('installing_2');
      await this.client.installPlugin(s, rid);
      const r: PluginTaskResult | undefined = await this.waitTask(rid, T('install'));
      this.lastResult = `${name}：${resultText(r, T('install'))}`;
      promptAction.showToast({ message: resultText(r, T('install')) });
      await this.load();
    } catch (e) {
      this.lastResult = e instanceof ApiError ? e.userText() : (T('install_failed') + (e as Error).message);
    } finally {
      this.busyName = '';
      this.busyText = '';
      this.busyRequestId = '';
    }
  }

  async remove(b: PluginBundle): Promise<void> {
    if (!this.client || this.busyName) {
      return;
    }
    const ok: boolean = await this.confirm(T('uninstall_plugin'),
      TF('uninstall_its_fully_removed_the_next', bundleTitle(b)), T('uninstall'), true);
    if (!ok) {
      return;
    }
    this.busyName = b.name;
    this.busyText = T('uninstalling_2');
    this.lastResult = '';
    try {
      const rid: string = this.newRequestId('remove');
      this.busyRequestId = rid;
      await this.client.removePlugin(b.name, rid);
      const r: PluginTaskResult | undefined = await this.waitTask(rid, T('uninstall'));
      this.lastResult = `${bundleTitle(b)}：${resultText(r, T('uninstall'))}`;
      promptAction.showToast({ message: resultText(r, T('uninstall')) });
      await this.load();
    } catch (e) {
      this.lastResult = e instanceof ApiError ? e.userText() : (T('uninstall_failed') + (e as Error).message);
    } finally {
      this.busyName = '';
      this.busyText = '';
      this.busyRequestId = '';
    }
  }

  async toggle(b: PluginBundle, on: boolean): Promise<void> {
    if (!this.client || this.busyName) {
      return;
    }
    if (!on) {
      const ok: boolean = await this.confirm(T('disable_plugin'), TF('disable_features_that_depend_on_it', bundleTitle(b)),
        T('disable'), true);
      if (!ok) {
        await this.load(); // 把开关拨回去
        return;
      }
    }
    this.busyName = b.name;
    this.busyText = on ? T('enabling') : T('disabling');
    this.lastResult = '';
    try {
      const op: PluginOperation | null = await this.client.setPluginEnabled(b.name, on);
      const text: string = opText(op, on ? T('enable') : T('disable'));
      this.lastResult = `${bundleTitle(b)}：${text}`;
      promptAction.showToast({ message: text });
    } catch (e) {
      this.lastResult = e instanceof ApiError ? e.userText() : T('operation_failed');
    } finally {
      this.busyName = '';
      this.busyText = '';
      await this.load();
    }
  }

  async cancelBusy(): Promise<void> {
    if (!this.client || !this.busyRequestId) {
      return;
    }
    try {
      await this.client.cancelPluginTask(this.busyRequestId);
      promptAction.showToast({ message: T('cancel_requested') });
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('cancel_failed') });
    }
  }

  /* ── 插件自更新 ─────────────────────────────────────────────────── */

  async loadSelf(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.selfLoading = true;
    try {
      this.selfInfo = await this.client.getPluginSelf();
      this.selfError = '';
    } catch (e) {
      // 老宿主没有 /plugin/self：只读降级说明，不当故障刷红
      this.selfInfo = null;
      this.selfError = e instanceof ApiError && e.httpStatus === 404 ?
        T('dsh_on_this_computer_is_older_and_2') :
        (e instanceof ApiError ? e.userText() : T('couldn_t_read_self_update_status'));
    } finally {
      this.selfLoading = false;
    }
  }

  async toggleAuto(on: boolean): Promise<void> {
    if (!this.client || this.autoBusy || !this.selfInfo || !this.selfInfo.supported) {
      return;
    }
    this.autoBusy = true;
    this.selfResult = '';
    try {
      this.selfInfo = await this.client.setPluginAutoUpdate(on);
      promptAction.showToast({ message: on ? T('auto_update_on') : T('auto_update_off') });
    } catch (e) {
      // 409 plugin_auto_unavailable 等：中文透传，并重读把开关拨回宿主真值
      this.selfResult = e instanceof ApiError ? e.userText() : T('couldn_t_set_auto_update');
      await this.loadSelf();
    } finally {
      this.autoBusy = false;
    }
  }

  async checkUpdate(): Promise<void> {
    if (!this.client || this.checking || this.applying) {
      return;
    }
    this.checking = true;
    this.selfResult = '';
    try {
      const r: PluginUpdateCheckResult = await this.client.checkPluginUpdate();
      this.updateInfo = r.update;
      if (r.status !== null) {
        this.updateStatus = r.status;
      }
      if (!r.update.updateAvailable) {
        promptAction.showToast({
          message: TF('already_up_to_date', r.update.latestVersion ? '（' + r.update.latestVersion + '）' : '')
        });
      }
      await this.loadSelf();
    } catch (e) {
      this.selfResult = e instanceof ApiError ? e.userText() : (T('update_check_failed') + (e as Error).message);
    } finally {
      this.checking = false;
    }
  }

  async applyUpdate(): Promise<void> {
    if (!this.client || this.applying || this.checking || !this.updateInfo ||
      !this.updateInfo.updateAvailable) {
      return;
    }
    const target: string = this.updateInfo.latestVersion ? this.updateInfo.latestVersion : T('latest');
    const ok: boolean = await this.confirm(T('update_host_plugin_now'),
      TF('update_the_plugin_that_carries_this', target) +
        T('after_updating_you_may_need_to'), T('update_now'), false);
    if (!ok) {
      return;
    }
    this.applying = true;
    this.selfResult = T('updating_2');
    const beforeKey: string = lastApplyKey(this.selfInfo ? this.selfInfo.lastApply : null);
    try {
      const st: PluginUpdateStatus | null = await this.client.applyPluginUpdate(false);
      if (st !== null) {
        this.updateStatus = st;
      }
      await this.pollApply(beforeKey);
    } catch (e) {
      this.selfResult = e instanceof ApiError ? e.userText() : (T('update_failed') + (e as Error).message);
    } finally {
      this.applying = false;
    }
  }

  /**
   * apply 后轮询 status 直到这一次的结果落定：lastApply 指纹变化、或任务由忙转闲，
   * 都算结束；随后重读 self 展示 lastApply。超时只说「仍在更新」，不谎报成功。
   */
  private async pollApply(beforeKey: string): Promise<void> {
    if (!this.client) {
      return;
    }
    let seenBusy: boolean = updateBusy(this.updateStatus);
    for (let i = 0; i < APPLY_POLL_MAX && this.alive; i++) {
      await sleep(APPLY_POLL_MS);
      if (!this.client) {
        return;
      }
      try {
        const st: PluginUpdateStatus | null = await this.client.getPluginUpdateStatus();
        if (st !== null) {
          this.updateStatus = st;
        }
        const info: PluginSelfInfo = await this.client.getPluginSelf();
        this.selfInfo = info;
        const busy: boolean = updateBusy(st);
        if (busy) {
          seenBusy = true;
          this.selfResult = TF('updating', st && st.phase ? '（' + st.phase + '）' : '');
          continue;
        }
        const key: string = lastApplyKey(info.lastApply);
        if ((key !== '' && key !== beforeKey) || seenBusy) {
          const text: string = lastApplyText(info.lastApply);
          this.selfResult = text ? text : T('update_finished');
          if (info.lastApply && info.lastApply.ok === false) {
            promptAction.showToast({ message: T('update_failed_see_the_card_for') });
          } else {
            promptAction.showToast({ message: T('host_plugin_updated') });
            this.updateInfo = null; // 已装上，收起「立即更新」
          }
          await this.load();
          return;
        }
        // 任务还没露头（apply 刚受理）：继续等下一轮
      } catch (e) {
        // 更新中宿主可能短暂重启 / 断连：继续轮询，不判失败
        this.selfResult = T('updating_connection_briefly');
      }
    }
    if (this.alive) {
      this.selfResult = T('the_update_is_still_running_tap');
    }
  }

  @Builder
  tabButton(label: string, index: number) {
    Text(label)
      .fontSize(FontSize.ROW)
      .fontColor(this.tab === index ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
      .backgroundColor(this.tab === index ? $r('app.color.accent') : $r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .padding({ left: Space.L, right: Space.L, top: 6, bottom: 6 })
      .margin({ right: Space.S })
      .onClick(() => {
        this.tab = index;
        if (index === TAB_MARKET && this.catalog.length === 0) {
          void this.loadCatalog(true);
        }
      })
  }

  @Builder
  badge(text: string, good: boolean) {
    Text(text)
      .fontSize(FontSize.MICRO)
      .fontColor(good ? $r('app.color.success') : $r('app.color.text_tertiary'))
      .backgroundColor(good ? $r('app.color.success_surface') : $r('app.color.field'))
      .borderRadius(Radius.BADGE)
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .margin({ left: Space.XS })
  }

  @Builder
  selfChip(label: string, primary: boolean, enabled: boolean, action: () => void) {
    Text(label)
      .fontSize(FontSize.SECTION)
      .fontColor(primary ? $r('app.color.text_on_accent') : $r('app.color.accent'))
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .backgroundColor(primary ? $r('app.color.accent') : $r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.S })
      .opacity(enabled ? 1 : 0.4)
      .onClick(() => {
        if (enabled) {
          action();
        }
      })
  }

  @Builder
  selfInfoRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_tertiary'))
        .width(84)
      Text(value)
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
    }
    .width('100%')
    .margin({ top: Space.XS })
  }

  @Builder
  selfUpdateBody(info: PluginSelfInfo, update: PluginUpdateInfo | null) {
    Column() {
      this.selfInfoRow(T('running_version'), info.runningVersion ? info.runningVersion : T('unknown'))
      this.selfInfoRow(T('installed_version'), info.installedVersion ? info.installedVersion : T('unknown'))
      if (info.runningVersion && info.installedVersion &&
        info.runningVersion !== info.installedVersion) {
        Text(T('installed_and_running_versions'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.warning'))
          .width('100%')
          .margin({ top: Space.XS })
      }
      if (info.source) {
        this.selfInfoRow(T('source'), info.source)
      }
      if (info.appliedAt) {
        this.selfInfoRow(T('recently_applied'), formatTime(info.appliedAt))
      }
      if (lastApplyText(info.lastApply)) {
        Text(lastApplyText(info.lastApply))
          .fontSize(FontSize.SECTION)
          .fontColor(info.lastApply && info.lastApply.ok === false ?
            $r('app.color.danger') : $r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: Space.XS })
      }
      if (info.firstInstallPendingRestart) {
        Text(T('first_install_pending_restart'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.warning'))
          .width('100%')
          .margin({ top: Space.XS })
      }
      if (info.shellChanged) {
        Text(T('the_self_update_shell_changed'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.warning'))
          .width('100%')
          .margin({ top: Space.XS })
      }
      if (!info.supported) {
        Text(T('dsh_on_this_computer_has_no_self_2'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: Space.S })
      } else {
        Row() {
          Column() {
            Text(T('auto_update'))
              .fontSize(FontSize.ROW)
              .fontColor($r('app.color.text_primary'))
            Text(intervalText(info.autoIntervalMs) ?
              intervalText(info.autoIntervalMs) : T('the_host_checks_regularly_and'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: info.autoUpdate })
            .selectedColor($r('app.color.accent'))
            .enabled(!this.autoBusy && !this.applying)
            .margin({ left: Space.S })
            .onChange((on: boolean) => {
              if (info && on !== info.autoUpdate) {
                void this.toggleAuto(on);
              }
            })
        }
        .width('100%')
        .margin({ top: Space.M })
        if (update) {
          if (update.updateAvailable) {
            Text(TF('new_version_available', update.latestVersion ? update.latestVersion : T('unknown_version')) +
              `${update.checkedAt ? T('checked_at') + formatTime(update.checkedAt) : ''}`)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.accent'))
              .width('100%')
              .margin({ top: Space.S })
            if (update.releaseNotes) {
              Text(update.releaseNotes)
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .margin({ top: Space.XS })
            }
          } else {
            Text(TF('already_up_to_date', update.latestVersion ? '（' + update.latestVersion + '）' : '') +
              `${update.checkedAt ? T('checked_at') + formatTime(update.checkedAt) : ''}`)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.success'))
              .width('100%')
              .margin({ top: Space.S })
          }
        }
        Row() {
          this.selfChip(this.checking ? T('checking') : T('check_for_updates'), false,
            !this.checking && !this.applying, () => {
              void this.checkUpdate();
            })
          if (update && update.updateAvailable) {
            this.selfChip(this.applying ? T('updating_3') : T('update_now'), true,
              !this.applying && !this.checking, () => {
                void this.applyUpdate();
              })
          }
        }
        .width('100%')
        .margin({ top: Space.M })
      }
    }
    .width('100%')
  }

  /** 页顶自更新卡片：版本 / 自动更新开关 / 检查与立即更新；无外壳时只读说明。 */
  @Builder
  selfUpdateCard() {
    Column() {
      Row() {
        Text(T('host_plugin_self_update'))
          .fontSize(FontSize.ROW)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        if (this.selfInfo && this.selfInfo.supported) {
          this.badge(T('self_updatable'), true)
        } else if (this.selfInfo) {
          this.badge(T('read_only'), false)
        }
      }
      .width('100%')
      if (this.selfLoading && !this.selfInfo) {
        Text(T('reading_self_update_status'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: Space.S })
      } else if (!this.selfInfo) {
        Text(this.selfError ? this.selfError : T('couldn_t_read_self_update_status_2'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: Space.S })
      } else {
        this.selfUpdateBody(this.selfInfo as PluginSelfInfo, this.updateInfo)
      }
      if (this.selfResult) {
        Text(this.selfResult)
          .fontSize(FontSize.SECTION)
          .fontColor(this.applying ? $r('app.color.accent') : $r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: Space.S })
      }
    }
    .width('100%')
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
  }

  @Builder
  installedList() {
    List() {
      ForEach(this.bundles, (b: PluginBundle) => {
        ListItem() {
          Column() {
            Row() {
              Column() {
                Text(bundleTitle(b))
                  .fontSize(FontSize.ROW)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`${b.name}${b.version ? ' · ' + b.version : ''}`)
                  .fontSize(FontSize.CAPTION)
                  .fontFamily(MONO_FONT)
                  .fontColor($r('app.color.text_tertiary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              if (b.official) {
                this.badge(T('official'), false)
              }
              if (!b.installed) {
                this.badge(T('not_installed'), false)
              }
              if (b.installed && !b.protectedSelf) {
                Toggle({ type: ToggleType.Switch, isOn: b.enabled })
                  .selectedColor($r('app.color.accent'))
                  .enabled(this.busyName === '')
                  .margin({ left: Space.S })
                  .onChange((on: boolean) => {
                    if (on !== b.enabled) {
                      void this.toggle(b, on);
                    }
                  })
              } else if (b.protectedSelf) {
                this.badge(T('required_by_this_apps_connection'), true)
              }
            }
            .width('100%')
            if (localizedText(b.description)) {
              Text(localizedText(b.description))
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.text_secondary'))
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .margin({ top: Space.XS })
            }
            if (b.error && b.error.message) {
              Text(b.error.message)
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.danger'))
                .width('100%')
                .margin({ top: Space.XS })
            }
            if (this.busyName === b.name) {
              Text(this.busyText)
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.accent'))
                .width('100%')
                .margin({ top: Space.XS })
            }
            Row() {
              if (!b.installed && b.optional) {
                this.actionChip(T('install'), false, () => {
                  void this.install(b.name, bundleTitle(b));
                })
              }
              if (b.installed && b.removable && !b.protectedSelf) {
                this.actionChip(T('uninstall'), true, () => {
                  void this.remove(b);
                })
              }
            }
            .width('100%')
            .margin({ top: Space.XS })
          }
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M, bottom: Space.M })
        }
      }, (b: PluginBundle) => `${b.name}:${b.enabled}:${b.installed}:${b.version ? b.version : ''}`)
    }
    .layoutWeight(1)
    .width('100%')
    .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })
  }

  @Builder
  actionChip(label: string, danger: boolean, action: () => void) {
    Text(label)
      .fontSize(FontSize.SECTION)
      .fontColor(danger ? $r('app.color.danger') : $r('app.color.accent'))
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.S })
      .opacity(this.busyName ? 0.4 : 1)
      .onClick(() => {
        if (!this.busyName) {
          action();
        }
      })
  }

  @Builder
  marketList() {
    Column() {
      Row() {
        TextInput({ placeholder: T('search_plugins'), text: this.searchText })
          .layoutWeight(1)
          .height(Size.INLINE)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .enterKeyType(EnterKeyType.Search)
          .onChange((v: string) => {
            this.searchText = v;
          })
          .onSubmit(() => {
            void this.loadCatalog(true);
          })
        Text(T('search'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            void this.loadCatalog(true);
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE })

      Row() {
        TextInput({ placeholder: T('install_by_package_name_git_url'), text: this.specText })
          .layoutWeight(1)
          .height(Size.INLINE)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .onChange((v: string) => {
            this.specText = v;
          })
        Text(T('install'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .opacity(this.busyName ? 0.4 : 1)
          .onClick(() => {
            void this.install(this.specText, this.specText);
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })

      if (this.catalogError) {
        Text(this.catalogError)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
      }
      if (this.catalogLoading && this.catalog.length === 0) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
      } else {
        List() {
          ForEach(this.catalog, (c: PluginCatalogItem) => {
            ListItem() {
              Column() {
                Row() {
                  Column() {
                    Text(catalogTitle(c))
                      .fontSize(FontSize.ROW)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`${c.owner}/${c.name}${c.version ? ' · ' + c.version : ''}${c.stars ? ' · ★' + c.stars : ''}`)
                      .fontSize(FontSize.CAPTION)
                      .fontColor($r('app.color.text_tertiary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  if (this.installedNames().indexOf(c.npm ? c.npm : c.name) >= 0) {
                    this.badge(T('installed'), true)
                  } else {
                    this.actionChip(this.busyName === c.installSpec ? T('installing') : T('install'), false, () => {
                      void this.install(c.installSpec, catalogTitle(c));
                    })
                  }
                }
                .width('100%')
                if (localizedText(c.description)) {
                  Text(localizedText(c.description))
                    .fontSize(FontSize.SECTION)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                    .margin({ top: Space.XS })
                }
                if (this.busyName === c.installSpec) {
                  Text(this.busyText)
                    .fontSize(FontSize.SECTION)
                    .fontColor($r('app.color.accent'))
                    .width('100%')
                    .margin({ top: Space.XS })
                }
              }
              .width('100%')
              .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M, bottom: Space.M })
            }
          }, (c: PluginCatalogItem) => `${c.owner}/${c.name}`)
          if (this.catalogMore) {
            ListItem() {
              Text(this.catalogLoading ? T('loading_3') : TF('load_more_total', this.catalogTotal))
                .fontSize(FontSize.COMPACT)
                .fontColor($r('app.color.accent'))
                .width('100%')
                .textAlign(TextAlign.Center)
                .padding(Space.M)
                .onClick(() => {
                  void this.loadCatalog(false);
                })
            }
          }
        }
        .layoutWeight(1)
        .width('100%')
        .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })
      }
    }
    .layoutWeight(1)
    .width('100%')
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
        Text(T('plugins'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text(T('refresh'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            void this.loadSelf();
            if (this.tab === TAB_MARKET) {
              void this.loadCatalog(true);
            } else {
              void this.load();
            }
          })
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      this.selfUpdateCard()

      if (!this.legacyMode) {
        Row() {
          this.tabButton(T('installed'), TAB_INSTALLED)
          this.tabButton(T('marketplace'), TAB_MARKET)
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.busyRequestId) {
        Row() {
          Text(this.busyText)
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.accent'))
            .layoutWeight(1)
          Text(T('cancel'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.danger'))
            .padding(Space.XS)
            .onClick(() => {
              void this.cancelBusy();
            })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }
      if (this.lastResult) {
        Text(this.lastResult)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }
      if (this.errorText) {
        Text(this.errorText)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.legacyMode) {
        List() {
          ForEach(this.legacy, (p: PluginItem) => {
            ListItem() {
              Row() {
                Text(p.moduleName)
                  .fontSize(FontSize.ROW)
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                this.badge(p.enabled ? T('enabled') : T('disabled_2'), p.enabled)
              }
              .width('100%')
              .height(Size.ROW_STD)
              .padding({ left: Space.PAGE, right: Space.PAGE })
            }
          }, (p: PluginItem) => `${p.entryId}:${p.enabled}`)
        }
        .layoutWeight(1)
        .width('100%')
      } else if (this.tab === TAB_INSTALLED) {
        if (this.loading && this.bundles.length === 0) {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
        } else {
          this.installedList()
        }
      } else {
        this.marketList()
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/PluginsPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
