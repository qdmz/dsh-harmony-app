/**
 * 快照页（1.1.3 一期第一版，抽屉「工作」组）：工作区快照列表、手动创建、
 * 与当前工作区对比（文件清单 + 行级 diff）、回滚（二次确认）、自动快照开关与保留数。
 *
 * 契约（宿主 lib/mobile/snapshots.js，影子 git 仓库，不碰工作区自己的 .git，
 * 工作区不是 git 仓库也能用）：
 *  - 读：GET /snapshots/list（新→旧 + config）、GET /snapshots/diff（path 走 X-Dsh-Params）
 *  - 写：POST /snapshots/create、/snapshots/restore（回滚前自动打点）、/snapshots/config
 *  - 自动快照在移动端 session/send 发出前打点（桌面端轮次不覆盖）；保留策略只删
 *    超限的 auto 快照，手动快照永不自动删。
 * 老宿主无新接口（404 且无业务 code）时整页降级提示「宿主版本过旧」，不崩溃；
 * 快照已被清理的 NOT_FOUND 与之区分，不误报版本问题。
 * 入口：抽屉直达（页内选工作区，默认本机当前工作区）；也可带 workspaceId 参数进入。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  ApiError, SnapshotConfig, SnapshotDiff, SnapshotDiffFile, SnapshotItem, SnapshotList,
  SnapshotRestoreResult, WorkspaceItem, WorkspaceRef
} from '../common/Models';
import { getCurrentWorkspace } from '../common/Store';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { DiffView } from '../components/DiffView';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';
import { T, TF } from '../common/I18n';

interface SnapshotRouteParams {
  workspaceId?: string;
  title?: string;
}

const VIEW_MAIN: string = '';
const VIEW_DIFF: string = 'diff';
const VIEW_FILE: string = 'file';

function wsTitle(w: WorkspaceItem): string {
  if (w.title) {
    return w.title;
  }
  if (w.path) {
    const parts: string[] = w.path.split('/').join('\\').split('\\').filter((p: string) => p.length > 0);
    return parts.length > 0 ? parts[parts.length - 1] : w.path;
  }
  return w.workspaceId;
}

function snapTime(iso: string): string {
  const t: number = Date.parse(iso);
  if (isNaN(t)) {
    return iso ? iso.substring(0, 16) : '';
  }
  const d: Date = new Date(t);
  const pad = (n: number): string => (n < 10 ? '0' + n : String(n));
  return `${d.getFullYear()}-${d.getMonth() + 1}-${d.getDate()} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

function statusLabel(s: string): string {
  if (s === 'added') {
    return T('snap_status_added');
  }
  if (s === 'deleted') {
    return T('snap_status_deleted');
  }
  if (s === 'renamed') {
    return T('snap_status_renamed');
  }
  return T('snap_status_modified');
}

/** 老宿主无快照接口：404 且不是业务码（NOT_FOUND 是快照已被清理，不是版本问题）。 */
function isOldHost(e: Object): boolean {
  return e instanceof ApiError && e.httpStatus === 404 && e.code !== 'NOT_FOUND' && e.code !== 'NOT_A_REPO';
}

@Entry
@Component
struct SnapshotPage {
  @State showDrawer: boolean = false;
  @State view: string = VIEW_MAIN;
  @State workspaces: WorkspaceItem[] = [];
  @State workspaceId: string = '';
  @State snapshots: SnapshotItem[] = [];
  @State autoSnapshot: boolean = true;
  @State retentionText: string = '20';
  @State configLoaded: boolean = false;
  @State label: string = '';
  @State loading: boolean = true;
  @State busy: boolean = false;
  @State errorText: string = '';
  @State hostTooOld: boolean = false;
  // 对比
  @State diffSnap: SnapshotItem | null = null;
  @State diffFiles: SnapshotDiffFile[] = [];
  @State diffLoading: boolean = false;
  @State diffError: string = '';
  @State filePath: string = '';
  @State fileDiff: string = '';
  @State fileTruncated: boolean = false;
  @State fileLoading: boolean = false;
  @State fileError: string = '';
  private client: ApiClient | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as SnapshotRouteParams;
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    try {
      this.workspaces = await this.client.getWorkspaces(false);
    } catch (e) {
      this.errorText = this.errText(e as Object);
      this.loading = false;
      return;
    }
    let pick: string = params && params.workspaceId ? params.workspaceId : '';
    if (!pick) {
      const cur: WorkspaceRef | null = await getCurrentWorkspace(this.ctx());
      pick = cur ? cur.workspaceId : '';
    }
    const hit: WorkspaceItem | undefined =
      this.workspaces.find((w: WorkspaceItem) => w.workspaceId === pick);
    if (hit !== undefined) {
      this.workspaceId = hit.workspaceId;
    } else if (this.workspaces.length > 0) {
      this.workspaceId = this.workspaces[0].workspaceId;
    }
    await this.loadSnapshots();
  }

  private errText(e: Object): string {
    if (isOldHost(e)) {
      return T('snap_host_too_old');
    }
    if (e instanceof ApiError) {
      if (e.code === 'NOT_FOUND') {
        return T('snap_not_found');
      }
      return e.userText();
    }
    return (e as Error).message ? (e as Error).message : T('operation_failed');
  }

  private workspaceTitle(): string {
    const hit: WorkspaceItem | undefined =
      this.workspaces.find((w: WorkspaceItem) => w.workspaceId === this.workspaceId);
    return hit !== undefined ? wsTitle(hit) : this.workspaceId;
  }

  async loadSnapshots(): Promise<void> {
    if (!this.client || !this.workspaceId) {
      this.loading = false;
      return;
    }
    const forWs: string = this.workspaceId;
    this.loading = true;
    try {
      const list: SnapshotList = await this.client.snapshotList(forWs);
      if (forWs !== this.workspaceId) {
        return;
      }
      this.snapshots = list.snapshots;
      this.autoSnapshot = list.config.autoSnapshot;
      this.retentionText = String(list.config.retention);
      this.configLoaded = true;
      this.hostTooOld = false;
      this.errorText = '';
    } catch (e) {
      if (forWs === this.workspaceId) {
        this.hostTooOld = isOldHost(e as Object);
        this.errorText = this.errText(e as Object);
        if (this.hostTooOld) {
          this.snapshots = [];
          this.configLoaded = false;
        }
      }
    } finally {
      if (forWs === this.workspaceId) {
        this.loading = false;
      }
    }
  }

  async pickWorkspace(w: WorkspaceItem): Promise<void> {
    if (w.workspaceId === this.workspaceId || this.busy) {
      return;
    }
    this.workspaceId = w.workspaceId;
    this.view = VIEW_MAIN;
    this.diffSnap = null;
    this.snapshots = [];
    this.configLoaded = false;
    this.errorText = '';
    this.hostTooOld = false;
    await this.loadSnapshots();
  }

  async create(): Promise<void> {
    if (!this.client || this.busy || this.hostTooOld || !this.workspaceId) {
      return;
    }
    this.busy = true;
    try {
      const snap: SnapshotItem = await this.client.snapshotCreate(this.workspaceId, this.label);
      this.label = '';
      promptAction.showToast({ message: TF('snap_created', snap.id) });
      await this.loadSnapshots();
    } catch (e) {
      this.hostTooOld = isOldHost(e as Object);
      promptAction.showToast({ message: this.errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  async setAuto(on: boolean): Promise<void> {
    if (!this.client || this.busy || this.hostTooOld || !this.workspaceId) {
      return;
    }
    const before: boolean = this.autoSnapshot;
    this.autoSnapshot = on;
    this.busy = true;
    try {
      const cfg: SnapshotConfig = await this.client.snapshotConfig(this.workspaceId, on, null);
      this.autoSnapshot = cfg.autoSnapshot;
      this.retentionText = String(cfg.retention);
      promptAction.showToast({ message: T('snap_config_saved') });
    } catch (e) {
      this.autoSnapshot = before;
      this.hostTooOld = isOldHost(e as Object);
      promptAction.showToast({ message: this.errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  async saveRetention(): Promise<void> {
    if (!this.client || this.busy || this.hostTooOld || !this.workspaceId) {
      return;
    }
    const n: number = Number(this.retentionText.trim());
    if (isNaN(n) || Math.floor(n) !== n || n < 1 || n > 200) {
      promptAction.showToast({ message: T('snap_retention_invalid') });
      return;
    }
    this.busy = true;
    try {
      const cfg: SnapshotConfig = await this.client.snapshotConfig(this.workspaceId, null, n);
      this.autoSnapshot = cfg.autoSnapshot;
      this.retentionText = String(cfg.retention);
      promptAction.showToast({ message: T('snap_config_saved') });
      await this.loadSnapshots();
    } catch (e) {
      this.hostTooOld = isOldHost(e as Object);
      promptAction.showToast({ message: this.errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  async restore(snap: SnapshotItem): Promise<void> {
    if (!this.client || this.busy || this.hostTooOld || !this.workspaceId) {
      return;
    }
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('snap_restore_title'),
        message: TF('snap_restore_msg', this.workspaceTitle(), snap.id,
          snap.label ? snap.label : snapTime(snap.createdAt)),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('snap_restore'), color: '#B3261E' }
        ]
      });
      ok = res.index === 1;
    } catch (e) {
      ok = false;
    }
    if (!ok) {
      return;
    }
    this.busy = true;
    try {
      const r: SnapshotRestoreResult = await this.client.snapshotRestore(this.workspaceId, snap.id);
      promptAction.showToast({
        message: TF('snap_restored', r.restored.id, r.preRestore.id)
      });
      this.view = VIEW_MAIN;
      this.diffSnap = null;
      await this.loadSnapshots();
    } catch (e) {
      this.hostTooOld = isOldHost(e as Object);
      promptAction.showToast({ message: this.errText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  async openDiff(snap: SnapshotItem): Promise<void> {
    if (!this.client || !this.workspaceId) {
      return;
    }
    this.diffSnap = snap;
    this.diffFiles = [];
    this.diffError = '';
    this.view = VIEW_DIFF;
    this.diffLoading = true;
    try {
      const d: SnapshotDiff = await this.client.snapshotDiff(this.workspaceId, snap.id, '');
      if (this.diffSnap !== null && this.diffSnap.id === snap.id) {
        this.diffFiles = d.files;
      }
    } catch (e) {
      this.hostTooOld = isOldHost(e as Object);
      this.diffError = this.errText(e as Object);
    } finally {
      this.diffLoading = false;
    }
  }

  async openFile(f: SnapshotDiffFile): Promise<void> {
    if (!this.client || !this.workspaceId || this.diffSnap === null) {
      return;
    }
    const snapId: string = this.diffSnap.id;
    this.filePath = f.path;
    this.fileDiff = '';
    this.fileTruncated = false;
    this.fileError = '';
    this.view = VIEW_FILE;
    this.fileLoading = true;
    try {
      const d: SnapshotDiff = await this.client.snapshotDiff(this.workspaceId, snapId, f.path);
      if (this.filePath === f.path) {
        this.fileDiff = d.diff;
        this.fileTruncated = d.truncated;
        if (!d.diff) {
          this.fileError = T('snap_diff_empty');
        }
      }
    } catch (e) {
      this.hostTooOld = isOldHost(e as Object);
      this.fileError = this.errText(e as Object);
    } finally {
      this.fileLoading = false;
    }
  }

  @Builder
  smallChip(label: string, danger: boolean, action: () => void) {
    Text(label)
      .fontSize(FontSize.SECTION)
      .fontColor(danger ? $r('app.color.danger') : $r('app.color.accent'))
      .padding({ left: Space.S, right: Space.S, top: 4, bottom: 4 })
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ left: Space.XS })
      .opacity(this.busy || this.hostTooOld ? 0.4 : 1)
      .onClick(() => {
        if (!this.busy && !this.hostTooOld) {
          action();
        }
      })
  }

  @Builder
  workspacePicker() {
    Scroll() {
      Row() {
        ForEach(this.workspaces, (w: WorkspaceItem) => {
          Text(wsTitle(w))
            .fontSize(FontSize.SECTION)
            .fontColor(w.workspaceId === this.workspaceId ?
              $r('app.color.text_on_accent') : $r('app.color.text_primary'))
            .backgroundColor(w.workspaceId === this.workspaceId ?
              $r('app.color.accent') : $r('app.color.field'))
            .borderRadius(Radius.CHIP)
            .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
            .margin({ right: Space.S })
            .onClick(() => {
              void this.pickWorkspace(w);
            })
        }, (w: WorkspaceItem) => w.workspaceId)
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
  }

  @Builder
  settingsCard() {
    Column() {
      Row() {
        Column() {
          Text(T('snap_auto'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
          Text(T('snap_auto_desc'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.autoSnapshot })
          .selectedColor($r('app.color.accent'))
          .enabled(!this.busy && !this.hostTooOld && this.configLoaded)
          .onChange((on: boolean) => {
            if (on !== this.autoSnapshot) {
              void this.setAuto(on);
            }
          })
      }
      .width('100%')
      Row() {
        Column() {
          Text(T('snap_retention'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
          Text(T('snap_retention_hint'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        TextInput({ text: this.retentionText })
          .type(InputType.Number)
          .width(72)
          .height(Size.INLINE)
          .textAlign(TextAlign.Center)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .enabled(!this.busy && !this.hostTooOld && this.configLoaded)
          .onChange((v: string) => {
            this.retentionText = v;
          })
        Text(T('save'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .opacity(this.busy || this.hostTooOld || !this.configLoaded ? 0.4 : 1)
          .onClick(() => {
            void this.saveRetention();
          })
      }
      .width('100%')
      .margin({ top: Space.M })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(Space.M)
    .backgroundColor($r('app.color.surface'))
    .borderRadius(Radius.ROW)
  }

  @Builder
  createRow() {
    Row() {
      TextInput({ placeholder: T('snap_label_placeholder'), text: this.label })
        .layoutWeight(1)
        .height(Size.INLINE)
        .backgroundColor($r('app.color.field'))
        .borderRadius(Radius.CONTROL)
        .enabled(!this.busy && !this.hostTooOld)
        .onChange((v: string) => {
          this.label = v;
        })
      Button(this.busy ? T('working') : T('snap_create'), { type: ButtonType.Normal })
        .height(Size.INLINE)
        .fontSize(FontSize.ROW)
        .backgroundColor($r('app.color.accent'))
        .fontColor($r('app.color.text_on_accent'))
        .borderRadius(Radius.CONTROL)
        .margin({ left: Space.S })
        .enabled(!this.busy && !this.hostTooOld && this.workspaceId.length > 0)
        .onClick(() => {
          void this.create();
        })
    }
    .width('100%')
    .margin({ top: Space.M })
  }

  @Builder
  snapshotRow(snap: SnapshotItem) {
    Row() {
      Column() {
        Row() {
          Text(snap.label ? snap.label : snap.id)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(snap.auto ? T('snap_auto') : T('snap_manual'))
            .fontSize(FontSize.MICRO)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.BADGE)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .margin({ left: Space.S })
        }
        .width('100%')
        Text(`${snapTime(snap.createdAt)} · ${snap.id} · ${TF('snap_files', snap.fileCount)}`)
          .fontSize(FontSize.CAPTION)
          .fontFamily(MONO_FONT)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      this.smallChip(T('snap_diff'), false, () => {
        void this.openDiff(snap);
      })
      this.smallChip(T('snap_restore'), true, () => {
        void this.restore(snap);
      })
    }
    .width('100%')
    .padding({ top: Space.S, bottom: Space.S })
  }

  @Builder
  mainPanel() {
    Scroll() {
      Column() {
        Text(T('snap_subtitle'))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
        if (this.workspaces.length === 0 && !this.loading) {
          Text(T('snap_no_workspace'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 32 })
        }
        if (this.hostTooOld) {
          Text(T('snap_host_too_old'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding(Space.M)
            .backgroundColor($r('app.color.bg_subtle'))
            .borderRadius(Radius.ROW)
            .margin({ top: Space.M })
        } else if (this.workspaceId) {
          this.settingsCard()
          this.createRow()
        }
        if (this.loading && this.snapshots.length === 0) {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
        } else if (!this.hostTooOld && this.workspaceId && this.snapshots.length === 0 && !this.errorText) {
          Text(T('snap_empty'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 32 })
        }
        ForEach(this.snapshots, (snap: SnapshotItem) => {
          this.snapshotRow(snap)
        }, (snap: SnapshotItem) => snap.id + ':' + snap.createdAt)
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XXL })
    }
    .layoutWeight(1)
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  @Builder
  diffPanel() {
    Scroll() {
      Column() {
        if (this.diffSnap !== null) {
          Text(TF('snap_diff_of', this.diffSnap.id))
            .fontSize(FontSize.TITLE)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
          Text(T('snap_diff_hint'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: Space.XS, bottom: Space.S })
          Row() {
            this.smallChip(T('snap_restore'), true, () => {
              if (this.diffSnap !== null) {
                void this.restore(this.diffSnap);
              }
            })
          }
          .width('100%')
          .margin({ bottom: Space.S })
        }
        if (this.diffLoading) {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
        }
        if (this.diffError) {
          Text(this.diffError)
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.danger'))
            .width('100%')
        }
        if (!this.diffLoading && !this.diffError && this.diffFiles.length === 0) {
          Text(T('snap_diff_empty'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 32 })
        }
        ForEach(this.diffFiles, (f: SnapshotDiffFile) => {
          Row() {
            Text(statusLabel(f.status))
              .fontSize(FontSize.MICRO)
              .fontColor($r('app.color.text_secondary'))
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.BADGE)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            Column() {
              Text(f.path)
                .fontSize(FontSize.COMPACT)
                .fontFamily(MONO_FONT)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (f.additions > 0 || f.deletions > 0) {
                Text(`+${f.additions} −${f.deletions}`)
                  .fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.text_tertiary'))
              }
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            .margin({ left: Space.S })
          }
          .width('100%')
          .height(Size.ROW_STD)
          .onClick(() => {
            void this.openFile(f);
          })
        }, (f: SnapshotDiffFile) => f.status + ':' + f.path)
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XXL })
    }
    .layoutWeight(1)
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  @Builder
  filePanel() {
    Scroll() {
      Column() {
        if (this.fileLoading) {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
        }
        if (this.fileError) {
          Text(this.fileError)
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding(Space.PAGE)
        }
        if (this.fileDiff) {
          DiffView({ path: this.filePath, unified: this.fileDiff })
            .margin({ left: Space.S, right: Space.S })
          if (this.fileTruncated) {
            Text(T('snap_diff_truncated'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding(Space.PAGE)
          }
        }
      }
      .width('100%')
    }
    .layoutWeight(1)
    .align(Alignment.Top)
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
              if (this.view === VIEW_FILE) {
                this.view = VIEW_DIFF;
              } else if (this.view === VIEW_DIFF) {
                this.view = VIEW_MAIN;
              } else {
                router.back();
              }
            })
          Column() {
            Text(this.view === VIEW_FILE ? this.filePath :
              (this.view === VIEW_DIFF ? T('snap_diff') : T('nav_snapshots')))
              .fontSize(FontSize.TITLE)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.view === VIEW_MAIN && this.workspaceId) {
              Text(this.workspaceTitle())
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_tertiary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          if (this.view === VIEW_MAIN) {
            Text(T('refresh'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.accent'))
              .padding(Space.S)
              .onClick(() => {
                void this.loadSnapshots();
              })
          }
        }
        .width('100%')
        .height(Size.HEADER)
        .padding({ left: Space.XS, right: Space.S })

        if (this.view === VIEW_MAIN && this.workspaces.length > 1) {
          this.workspacePicker()
        }
        if (this.view === VIEW_MAIN && this.errorText && !this.hostTooOld) {
          Text(this.errorText)
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.danger'))
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
        }
        if (this.view === VIEW_FILE) {
          this.filePanel()
        } else if (this.view === VIEW_DIFF) {
          this.diffPanel()
        } else {
          this.mainPanel()
        }
      }
      .width('100%')
      .height('100%')
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
      })

      NavDrawerOverlay({
        current: 'pages/SnapshotPage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
