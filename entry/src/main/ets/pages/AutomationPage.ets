/**
 * 自动化（定时任务）。
 *
 * 数据：GET /schedule/catalog（全部任务，active + inactive）。操作：
 *  - 立即运行 POST /schedule/run、暂停 /schedule/pause、恢复 /schedule/resume、删除 /schedule/delete。
 *  - 新建 / 编辑走 ScheduleEditPage（/schedule/create、/schedule/update）。
 * 宿主没有定时任务能力时回 503，页面如实提示「这台电脑没有这个功能」。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession, ScheduleRecord } from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { nextRunText, ruleText, statusText } from '../common/ScheduleText';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

@Entry
@Component
struct AutomationPage {
  @State showDrawer: boolean = false;
  @State records: ScheduleRecord[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  @State busyId: string = '';
  private client: ApiClient | null = null;
  /** 本页当前绑定的宿主 instanceId；切回本页时与 Store 的当前宿主比对。 */
  private hostId: string = '';
  private shown: boolean = false;

  onPageShow(): void {
    // 从新建 / 编辑页返回时刷新（首次进入由 aboutToAppear 负责）；
    // 当前宿主变了则先重绑 client，不显示旧宿主的定时任务。
    if (this.shown && this.client) {
      void this.checkHostOnShow();
    }
    this.shown = true;
  }

  private async checkHostOnShow(): Promise<void> {
    const ctx = this.ctx();
    const session: HostSession | null = await loadHostSession(ctx);
    if (!session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    if (session.instanceId !== this.hostId) {
      this.hostId = session.instanceId;
      this.records = [];
      const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, T('device_name_harmonyos_phone'));
      this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
        void saveHostSession(ctx, s);
      });
    }
    await this.load();
  }

  openEditor(r: ScheduleRecord | null): void {
    if (r === null) {
      router.pushUrl({ url: 'pages/ScheduleEditPage' });
    } else {
      router.pushUrl({ url: 'pages/ScheduleEditPage', params: { 'recordJson': JSON.stringify(r) } });
    }
  }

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
    this.hostId = session.instanceId;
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
      this.records = await this.client.getScheduleCatalog();
      this.errorText = '';
    } catch (e) {
      if (e instanceof ApiError && e.httpStatus === 503) {
        this.errorText = T('dsh_on_this_computer_has_no');
      } else {
        this.errorText = e instanceof ApiError ? e.userText() : (T('failed_to_read_2') + (e as Error).message);
      }
    } finally {
      this.loading = false;
    }
  }

  async act(r: ScheduleRecord, action: string): Promise<void> {
    if (!this.client || this.busyId) {
      return;
    }
    if (action === 'delete') {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('delete_schedule'),
        message: TF('delete_it_won_t_run_again', r.title),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('delete'), color: '#B3261E' }
        ]
      });
      if (res.index !== 1) {
        return;
      }
    }
    this.busyId = r.id;
    try {
      if (action === 'delete') {
        await this.client.scheduleDelete(r.sessionId ? r.sessionId : '', r.id);
      } else {
        await this.client.scheduleAction(action, r.id);
      }
      promptAction.showToast({
        message: action === 'run' ? T('started') : (action === 'pause' ? T('paused') : (action === 'resume' ? T('resumed') : T('deleted')))
      });
      await this.load();
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('operation_failed') });
    } finally {
      this.busyId = '';
    }
  }

  @Builder
  chip(label: string, danger: boolean, r: ScheduleRecord, action: string) {
    Text(label)
      .fontSize(FontSize.SECTION)
      .fontColor(danger ? $r('app.color.danger') : $r('app.color.text_primary'))
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.S })
      .opacity(this.busyId === r.id ? 0.4 : 1)
      .onClick(() => {
        void this.act(r, action);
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
        Text(T('automation'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text(T('refresh'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            void this.load();
          })
        Text(T('new_2'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.openEditor(null);
          })
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      if (this.errorText) {
        Text(this.errorText)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.loading && this.records.length === 0) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
      } else if (this.records.length === 0 && !this.errorText) {
        Text(T('no_schedules_yet_tap_new_at_the_top'))
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.text_secondary'))
          .textAlign(TextAlign.Center)
          .padding({ left: Space.XXL, right: Space.XXL })
          .margin({ top: 48 })
      } else {
        List() {
          ForEach(this.records, (r: ScheduleRecord) => {
            ListItem() {
              Column() {
                Row() {
                  Text(r.title)
                    .fontSize(FontSize.TITLE)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary'))
                    .layoutWeight(1)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(statusText(r))
                    .fontSize(FontSize.MICRO)
                    .fontColor(r.state === 'active' ? $r('app.color.success') : $r('app.color.text_tertiary'))
                    .backgroundColor(r.state === 'active' ? $r('app.color.success_surface') : $r('app.color.field'))
                    .borderRadius(Radius.BADGE)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                }
                .width('100%')
                Text(`${ruleText(r)}${nextRunText(r) ? ' · ' + nextRunText(r) : ''}`)
                  .fontSize(FontSize.SECTION)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: Space.XS })
                if (r.prompt) {
                  Text(r.prompt)
                    .fontSize(FontSize.SECTION)
                    .fontColor($r('app.color.text_tertiary'))
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .margin({ top: Space.XS })
                }
                Row() {
                  this.chip(T('run_now'), false, r, 'run')
                  Text(T('edit_2'))
                    .fontSize(FontSize.SECTION)
                    .fontColor($r('app.color.text_primary'))
                    .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                    .backgroundColor($r('app.color.field'))
                    .borderRadius(Radius.CHIP)
                    .margin({ right: Space.S })
                    .onClick(() => {
                      this.openEditor(r);
                    })
                  if (r.status === 'paused') {
                    this.chip(T('resume'), false, r, 'resume')
                  } else if (r.state === 'active') {
                    this.chip(T('pause'), false, r, 'pause')
                  }
                  this.chip(T('delete'), true, r, 'delete')
                }
                .margin({ top: Space.S })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding(Space.M)
              .backgroundColor($r('app.color.surface_raised'))
              .borderRadius(Radius.GROUP)
              .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
            }
            .onClick(() => {
              router.pushUrl({ url: 'pages/ScheduleDetailPage', params: { 'recordJson': JSON.stringify(r) } });
            })
          }, (r: ScheduleRecord) => `${r.id}:${r.status}:${r.state}:${r.scheduledAt ? r.scheduledAt : ''}`)
        }
        .layoutWeight(1)
        .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/AutomationPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
