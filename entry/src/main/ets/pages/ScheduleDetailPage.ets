/**
 * 定时任务详情（1.0.6）：任务本身 + 运行记录。
 *
 * 契约：
 *  - GET /schedule/view?id=&sessionId= → { record, serverNow }（取最新状态；失败时用列表传来的那份）。
 *  - GET /schedule/history?id=&sessionId=&limit=&before= → { records[], nextBefore, earlierRecordsUnavailable,
 *    earlierRecordsPruned }，每条是一次投递（messageId / scheduledAt / deliveredAt / prompt / targetSessionId）。
 *  - 操作沿用列表页：/schedule/run、/schedule/pause、/schedule/resume；编辑走 ScheduleEditPage。
 * 宿主旧版没有 view / history 时回 404/503：只显示列表传来的任务信息，运行记录处如实说明。
 *
 * 路由参数：recordJson（整条任务 JSON）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { ApiError, ScheduleDelivery, ScheduleHistoryPage, ScheduleRecord } from '../common/Models';
import { parseScheduleHistory } from '../common/Extras';
import { fullTime, ruleText, statusText } from '../common/ScheduleText';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { T, TF } from '../common/I18n';

interface ScheduleDetailParams {
  recordJson?: string;
}

const HISTORY_PAGE: number = 20;

@Entry
@Component
struct ScheduleDetailPage {
  @State record: ScheduleRecord | null = null;
  @State history: ScheduleDelivery[] = [];
  @State nextBefore: string = '';
  @State earlierNote: string = '';
  @State loading: boolean = false;
  @State historyLoading: boolean = false;
  @State historyError: string = '';
  @State errorText: string = '';
  @State busy: boolean = false;
  private client: ApiClient | null = null;
  private shown: boolean = false;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as ScheduleDetailParams;
    if (params && params.recordJson) {
      try {
        this.record = JSON.parse(params.recordJson) as ScheduleRecord;
      } catch (e) {
        this.errorText = T('couldn_t_read_the_task_data_go_back');
      }
    }
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    await this.reload();
  }

  onPageShow(): void {
    // 从编辑页回来时刷新一次（首次进入由 aboutToAppear 负责）
    if (this.shown && this.client) {
      void this.reload();
    }
    this.shown = true;
  }

  private errText(e: Object): string {
    if (e instanceof ApiError) {
      return e.userText();
    }
    return (e as Error).message ? (e as Error).message : T('failed_to_read');
  }

  async reload(): Promise<void> {
    if (!this.client || this.record === null) {
      return;
    }
    this.loading = true;
    const id: string = this.record.id;
    const sid: string = this.record.sessionId ? this.record.sessionId : '';
    try {
      const fresh: ScheduleRecord | null = await this.client.scheduleView(id, sid);
      if (fresh !== null) {
        this.record = fresh;
      }
      this.errorText = '';
    } catch (e) {
      // 旧宿主没有 /schedule/view：沿用列表传来的那份，不当错误
      if (!(e instanceof ApiError && (e.httpStatus === 404 || e.httpStatus === 503))) {
        this.errorText = this.errText(e as Object);
      }
    } finally {
      this.loading = false;
    }
    await this.loadHistory(true);
  }

  async loadHistory(reset: boolean): Promise<void> {
    if (!this.client || this.record === null || this.historyLoading) {
      return;
    }
    this.historyLoading = true;
    this.historyError = '';
    try {
      const sid: string = this.record.sessionId ? this.record.sessionId : '';
      const page: ScheduleHistoryPage = parseScheduleHistory(
        await this.client.scheduleHistory(this.record.id, sid, reset ? '' : this.nextBefore, HISTORY_PAGE));
      this.history = reset ? page.records : this.history.concat(page.records);
      this.nextBefore = page.nextBefore;
      if (!page.nextBefore && page.earlierPruned) {
        this.earlierNote = T('earlier_runs_have_been_cleaned_up_by');
      } else if (!page.nextBefore && page.earlierUnavailable) {
        this.earlierNote = T('earlier_runs_unavailable_runs_before');
      } else {
        this.earlierNote = '';
      }
    } catch (e) {
      if (e instanceof ApiError && (e.httpStatus === 404 || e.httpStatus === 503)) {
        this.historyError = T('dsh_on_this_computer_doesn_t_provide');
      } else {
        this.historyError = this.errText(e as Object);
      }
    } finally {
      this.historyLoading = false;
    }
  }

  async act(action: string): Promise<void> {
    if (!this.client || this.record === null || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await this.client.scheduleAction(action, this.record.id);
      promptAction.showToast({ message: action === 'run' ? T('started') : (action === 'pause' ? T('paused') : T('resumed')) });
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: this.errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  openSession(sessionId: string, title: string): void {
    if (sessionId) {
      router.pushUrl({ url: 'pages/ChatPage', params: { 'sessionId': sessionId, 'title': title } });
    }
  }

  private targetText(r: ScheduleRecord): string {
    const kind: string = r.target ? r.target.kind : '';
    if (kind === 'new') {
      return T('new_session_every_time');
    }
    if (kind === 'new_once') {
      return T('new_session_reused_afterwards');
    }
    if (kind === 'session' || r.sessionId) {
      return T('fixed_session');
    }
    return '';
  }

  @Builder
  field(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_tertiary'))
        .width(88)
      Text(value)
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
        .copyOption(CopyOptions.LocalDevice)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: Space.XS })
  }

  @Builder
  actionChip(label: string, action: string) {
    Text(label)
      .fontSize(FontSize.SECTION)
      .fontColor($r('app.color.text_primary'))
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.S })
      .opacity(this.busy ? 0.4 : 1)
      .onClick(() => {
        if (action === 'edit') {
          if (this.record !== null) {
            router.pushUrl({ url: 'pages/ScheduleEditPage', params: { 'recordJson': JSON.stringify(this.record) } });
          }
        } else {
          void this.act(action);
        }
      })
  }

  @Builder
  infoCard(r: ScheduleRecord) {
    Column() {
      Row() {
        Text(r.title)
          .fontSize(FontSize.TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text(statusText(r))
          .fontSize(FontSize.MICRO)
          .fontColor(r.state === 'active' ? $r('app.color.success') : $r('app.color.text_tertiary'))
          .backgroundColor(r.state === 'active' ? $r('app.color.success_surface') : $r('app.color.field'))
          .borderRadius(Radius.BADGE)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      }
      .width('100%')
      this.field(T('rule'), ruleText(r))
      if (r.scheduledAt && r.state === 'active') {
        this.field(T('next_run'), fullTime(r.scheduledAt))
      }
      if (this.targetText(r)) {
        this.field(T('delivered_to'), this.targetText(r))
      }
      if (r.createdAt) {
        this.field(T('created'), fullTime(r.createdAt))
      }
      if (r.updatedAt) {
        this.field(T('updated_2'), fullTime(r.updatedAt))
      }
      if (r.prompt) {
        Text(r.prompt)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding(Space.S)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CHIP)
          .margin({ top: Space.S })
          .copyOption(CopyOptions.LocalDevice)
      }
      Row() {
        this.actionChip(T('run_now'), 'run')
        this.actionChip(T('edit_2'), 'edit')
        if (r.status === 'paused') {
          this.actionChip(T('resume'), 'resume')
        } else if (r.state === 'active') {
          this.actionChip(T('pause'), 'pause')
        }
      }
      .margin({ top: Space.M })
      if (r.sessionId || r.targetSessionId) {
        Text(T('open_session'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.accent'))
          .margin({ top: Space.S })
          .onClick(() => {
            this.openSession(r.targetSessionId ? r.targetSessionId : (r.sessionId ? r.sessionId : ''), r.title);
          })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
  }

  @Builder
  historyRow(d: ScheduleDelivery) {
    Column() {
      Row() {
        Text(d.deliveredAt ? fullTime(d.deliveredAt) : (d.scheduledAt ? fullTime(d.scheduledAt) : d.messageId))
          .fontSize(FontSize.SECTION)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        if (d.targetSessionId) {
          Text(T('open_2'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.accent'))
        }
      }
      .width('100%')
      if (d.scheduledAt && d.deliveredAt && d.scheduledAt !== d.deliveredAt) {
        Text(TF('plan_2', fullTime(d.scheduledAt)))
          .fontSize(FontSize.MICRO)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 2 })
      }
      if (d.prompt) {
        Text(d.prompt)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: Space.XS })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .margin({ bottom: Space.S })
    .onClick(() => {
      if (d.targetSessionId) {
        this.openSession(d.targetSessionId, this.record !== null ? this.record.title : '');
      }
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
        Text(T('task_details'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text(this.loading ? T('refreshing_2') : T('refresh'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            void this.reload();
          })
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      Scroll() {
        Column() {
          if (this.errorText) {
            Text(this.errorText)
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.danger'))
              .width('100%')
              .margin({ bottom: Space.S })
          }
          if (this.record !== null) {
            this.infoCard(this.record)
          }
          Text(T('run_history'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: Space.L, bottom: Space.S })
          if (this.historyError) {
            Text(this.historyError)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
          } else if (this.history.length === 0 && !this.historyLoading) {
            Text(T('hasn_t_run_yet'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
          }
          ForEach(this.history, (d: ScheduleDelivery) => {
            this.historyRow(d)
          }, (d: ScheduleDelivery) => d.messageId)
          if (this.historyLoading) {
            LoadingProgress().width(24).height(24).color($r('app.color.text_tertiary')).margin({ top: Space.S })
          } else if (this.nextBefore) {
            Text(T('load_earlier_runs'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.accent'))
              .padding(Space.S)
              .onClick(() => {
                void this.loadHistory(false);
              })
          } else if (this.earlierNote) {
            Text(this.earlierNote)
              .fontSize(FontSize.MICRO)
              .fontColor($r('app.color.text_tertiary'))
              .padding(Space.S)
          }
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XXL })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
