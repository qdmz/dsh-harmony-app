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

function durationText(seconds: number): string {
  if (seconds % 86400 === 0) {
    return `${seconds / 86400} 天`;
  }
  if (seconds % 3600 === 0) {
    return `${seconds / 3600} 小时`;
  }
  if (seconds % 60 === 0) {
    return `${seconds / 60} 分钟`;
  }
  return `${seconds} 秒`;
}

function ruleText(r: ScheduleRecord): string {
  if (r.kind === 'every' && r.everySeconds) {
    return `每 ${durationText(r.everySeconds)}`;
  }
  if (r.kind === 'after' && r.afterSeconds) {
    return `${durationText(r.afterSeconds)}后执行一次`;
  }
  if (r.kind === 'at') {
    return '指定时间执行一次';
  }
  if (r.kind === 'rrule') {
    return `重复规则${r.timeZone ? '（' + r.timeZone + '）' : ''}`;
  }
  if (r.time) {
    return `${r.kind} ${r.time}${r.timeZone ? '（' + r.timeZone + '）' : ''}`;
  }
  return r.kind;
}

function statusText(r: ScheduleRecord): string {
  if (r.executionActive) {
    return '运行中';
  }
  if (r.status === 'paused') {
    return '已暂停';
  }
  if (r.status === 'ended' || r.status === 'inactive') {
    return '已结束';
  }
  return '启用';
}

function nextRunText(r: ScheduleRecord): string {
  if (!r.scheduledAt || r.state !== 'active') {
    return '';
  }
  const t: number = Date.parse(r.scheduledAt);
  if (isNaN(t)) {
    return '';
  }
  const d: Date = new Date(t);
  const pad = (n: number): string => (n < 10 ? '0' + n : String(n));
  return `下次 ${d.getMonth() + 1}-${d.getDate()} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

@Entry
@Component
struct AutomationPage {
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
      const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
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
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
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
        this.errorText = '这台电脑的 DSH 没有定时任务功能（或版本过旧）';
      } else {
        this.errorText = e instanceof ApiError ? e.userText() : ('读取失败：' + (e as Error).message);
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
        title: '删除定时任务',
        message: `删除「${r.title}」？删除后不会再执行。`,
        buttons: [
          { text: '取消', color: '#7A7D83' },
          { text: '删除', color: '#B3261E' }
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
        message: action === 'run' ? '已开始执行' : (action === 'pause' ? '已暂停' : (action === 'resume' ? '已恢复' : '已删除'))
      });
      await this.load();
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : '操作失败' });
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
    Column() {
      Row() {
        Text('‹')
          .fontSize(28)
          .fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT)
          .height(Size.ICON_HIT)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            router.back();
          })
        Text('自动化')
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text('刷新')
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            void this.load();
          })
        Text('新建')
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
        Text('还没有定时任务。点右上角「新建」，或在会话里让助手帮你创建（例如「每天早上 9 点总结昨天的提交」）。')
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
                  this.chip('立即运行', false, r, 'run')
                  Text('编辑')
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
                    this.chip('恢复', false, r, 'resume')
                  } else if (r.state === 'active') {
                    this.chip('暂停', false, r, 'pause')
                  }
                  this.chip('删除', true, r, 'delete')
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
              if (r.sessionId) {
                router.pushUrl({ url: 'pages/ChatPage', params: { 'sessionId': r.sessionId, 'title': r.title } });
              }
            })
          }, (r: ScheduleRecord) => `${r.id}:${r.status}:${r.state}:${r.scheduledAt ? r.scheduledAt : ''}`)
        }
        .layoutWeight(1)
        .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_subtle'))
  }
}
