/**
 * 工作区管理：列表、切换（本机「当前工作区」）、新建、重命名、移除，进入 Git 页。
 *
 * 契约（宿主 lib/mobile/workspaces.js）：
 *  - 列表   GET  /workspaces（?fresh=1 写后刷新）→ items[{ workspaceId, path, title, git:{ isRepo, root, branch } }]
 *  - 浏览   GET  /directory/list（path 走 X-Dsh-Params）→ listing{ path, crumbs, entries }
 *  - 新建   POST /directory/create { path, name }；POST /workspace/create { path }（采纳目录为工作区）
 *  - 改名   POST /workspace/rename { workspaceId, title }
 *  - 移除   POST /workspace/delete { workspaceId }（只删登记，目录与会话日志保留）
 * 契约没有「宿主侧当前工作区」这个概念：「切换」只记在本机，新建会话时把它的目录作为 cwd 传给 /session/new。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { ApiError, DirCrumb, DirEntry, DirListing, WorkspaceItem, WorkspaceRef } from '../common/Models';
import { getCurrentWorkspace, setCurrentWorkspace } from '../common/Store';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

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

@Entry
@Component
struct WorkspacesPage {
  @State showDrawer: boolean = false;
  @State items: WorkspaceItem[] = [];
  @State currentId: string = '';
  @State loading: boolean = true;
  @State errorText: string = '';
  @State busy: boolean = false;
  // 重命名
  @State renamingId: string = '';
  @State renameText: string = '';
  // 新建：目录浏览
  @State picking: boolean = false;
  @State listing: DirListing = { path: '', home: '', crumbs: [], entries: [], truncated: false };
  @State hasListing: boolean = false;
  @State pickError: string = '';
  @State newFolder: string = '';
  private client: ApiClient | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const cur: WorkspaceRef | null = await getCurrentWorkspace(this.ctx());
    this.currentId = cur ? cur.workspaceId : '';
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    await this.load(false);
  }

  async load(fresh: boolean): Promise<void> {
    if (!this.client) {
      return;
    }
    this.loading = true;
    try {
      this.items = await this.client.getWorkspaces(fresh);
      this.errorText = '';
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : (T('failed_to_read_2') + (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  async select(w: WorkspaceItem): Promise<void> {
    const ref: WorkspaceRef = { workspaceId: w.workspaceId, path: w.path ? w.path : '', title: wsTitle(w) };
    await setCurrentWorkspace(this.ctx(), ref);
    this.currentId = w.workspaceId;
    promptAction.showToast({ message: TF('switched_to_new_sessions_open_here', wsTitle(w)) });
  }

  openGit(w: WorkspaceItem): void {
    if (!w.git || !w.git.isRepo) {
      promptAction.showToast({ message: T('this_workspace_isn_t_a_git') });
      return;
    }
    router.pushUrl({ url: 'pages/GitPage', params: { 'workspaceId': w.workspaceId, 'title': wsTitle(w) } });
  }

  async rename(w: WorkspaceItem): Promise<void> {
    const t: string = this.renameText.trim();
    if (!this.client || !t || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await this.client.renameWorkspace(w.workspaceId, t);
      this.renamingId = '';
      if (this.currentId === w.workspaceId) {
        const ref: WorkspaceRef = { workspaceId: w.workspaceId, path: w.path ? w.path : '', title: t };
        await setCurrentWorkspace(this.ctx(), ref);
      }
      await this.load(true);
    } catch (e) {
      promptAction.showToast({
        message: e instanceof ApiError ? (e.code === 'workspace/name-conflict' ? T('a_workspace_with_that_name_already') : e.userText()) : T('rename_failed')
      });
    } finally {
      this.busy = false;
    }
  }

  async remove(w: WorkspaceItem): Promise<void> {
    if (!this.client || this.busy) {
      return;
    }
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('remove_workspace'),
        message: TF('remove_from_the_workspace_list_the', wsTitle(w)),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('remove'), color: '#B3261E' }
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
      await this.client.deleteWorkspace(w.workspaceId);
      if (this.currentId === w.workspaceId) {
        await setCurrentWorkspace(this.ctx(), null);
        this.currentId = '';
      }
      promptAction.showToast({ message: T('removed') });
      await this.load(true);
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('remove_failed') });
    } finally {
      this.busy = false;
    }
  }

  async browse(path: string): Promise<void> {
    if (!this.client) {
      return;
    }
    try {
      this.listing = await this.client.listDirs(path);
      this.hasListing = true;
      this.pickError = '';
    } catch (e) {
      this.pickError = e instanceof ApiError ? e.userText() : T('couldn_t_read_folder');
    }
  }

  async makeFolder(): Promise<void> {
    const name: string = this.newFolder.trim();
    if (!this.client || !this.hasListing || !name || this.busy) {
      return;
    }
    if (name.indexOf('/') >= 0 || name.indexOf('\\') >= 0) {
      promptAction.showToast({ message: T('folder_name_can_t_contain_or') });
      return;
    }
    this.busy = true;
    try {
      const created: string = await this.client.createDirectory(this.listing.path, name);
      this.newFolder = '';
      await this.browse(created ? created : this.listing.path);
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('couldn_t_create_folder') });
    } finally {
      this.busy = false;
    }
  }

  async adopt(): Promise<void> {
    if (!this.client || !this.hasListing || this.busy) {
      return;
    }
    const path: string = this.listing.path;
    this.busy = true;
    try {
      const w: WorkspaceItem | null = await this.client.createWorkspace(path);
      this.picking = false;
      await this.load(true);
      if (w !== null) {
        const hit: WorkspaceItem | undefined = this.items.find((x: WorkspaceItem) => x.workspaceId === w.workspaceId);
        await this.select(hit !== undefined ? hit : w);
      }
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('couldn_t_add_workspace') });
    } finally {
      this.busy = false;
    }
  }

  private folders(): DirEntry[] {
    return this.listing.entries.filter((e: DirEntry) => e.kind !== 'file' && !e.hidden); // /directory/list 只列目录、不带 kind
  }

  @Builder
  smallChip(label: string, danger: boolean, action: () => void) {
    Text(label)
      .fontSize(FontSize.SECTION)
      .fontColor(danger ? $r('app.color.danger') : $r('app.color.text_primary'))
      .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CHIP)
      .margin({ right: Space.S })
      .onClick(() => {
        action();
      })
  }

  @Builder
  picker() {
    Column() {
      if (this.hasListing) {
        Scroll() {
          Row() {
            ForEach(this.listing.crumbs, (c: DirCrumb) => {
              Text(c.name ? c.name + ' ›' : '/ ›')
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.accent'))
                .margin({ right: Space.XS })
                .onClick(() => {
                  void this.browse(c.path);
                })
            }, (c: DirCrumb) => c.path)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })

        Text(this.listing.path)
          .fontSize(FontSize.CAPTION)
          .fontFamily(MONO_FONT)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE })
      }
      if (this.pickError) {
        Text(this.pickError)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
      }
      Row() {
        TextInput({ placeholder: T('new_folder_here'), text: this.newFolder })
          .layoutWeight(1)
          .height(Size.INLINE)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .onChange((v: string) => {
            this.newFolder = v;
          })
        Text(T('new_2'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            void this.makeFolder();
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })

      List() {
        if (this.hasListing) {
          ForEach(this.folders(), (e: DirEntry) => {
            ListItem() {
              Text('📁 ' + e.name)
                .fontSize(FontSize.ROW)
                .fontColor($r('app.color.text_primary'))
                .width('100%')
                .height(Size.ROW)
                .padding({ left: Space.PAGE, right: Space.PAGE })
                .onClick(() => {
                  void this.browse(e.path);
                })
            }
          }, (e: DirEntry) => e.path)
        }
      }
      .layoutWeight(1)
      .width('100%')
      .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })

      Row() {
        Button(T('cancel'), { type: ButtonType.Normal })
          .layoutWeight(1)
          .height(Size.INLINE)
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.field'))
          .fontColor($r('app.color.text_primary'))
          .borderRadius(Radius.CONTROL)
          .onClick(() => {
            this.picking = false;
          })
        Button(this.busy ? T('adding') : T('make_this_folder_a_workspace'), { type: ButtonType.Normal })
          .layoutWeight(2)
          .height(Size.INLINE)
          .fontSize(FontSize.ROW)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.text_on_accent'))
          .borderRadius(Radius.CONTROL)
          .margin({ left: Space.S })
          .enabled(this.hasListing && !this.busy)
          .onClick(() => {
            void this.adopt();
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.M })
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
            if (this.picking) {
              this.picking = false;
            } else {
              router.back();
            }
          })
        Text(this.picking ? T('choose_folder') : T('workspace'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        if (!this.picking) {
          Text(T('refresh'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding(Space.S)
            .onClick(() => {
              void this.load(true);
            })
          Text(T('add'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding(Space.S)
            .onClick(() => {
              this.picking = true;
              this.hasListing = false;
              void this.browse('');
            })
        }
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      if (this.picking) {
        this.picker()
      } else {
        if (this.errorText) {
          Text(this.errorText)
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.danger'))
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
        }
        Text(T('tap_a_workspace_to_make_it_current'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
        if (this.loading && this.items.length === 0) {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
        } else {
          List() {
            ForEach(this.items, (w: WorkspaceItem) => {
              ListItem() {
                Column() {
                  Row() {
                    Text(this.currentId === w.workspaceId ? '◉' : '○')
                      .fontSize(FontSize.ROW)
                      .fontColor(this.currentId === w.workspaceId ? $r('app.color.accent') : $r('app.color.text_tertiary'))
                      .width(24)
                    Column() {
                      Text(wsTitle(w))
                        .fontSize(FontSize.ROW)
                        .fontColor($r('app.color.text_primary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text(w.path ? w.path : T('no_folder'))
                        .fontSize(FontSize.CAPTION)
                        .fontFamily(MONO_FONT)
                        .fontColor($r('app.color.text_tertiary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)
                    if (w.git && w.git.isRepo) {
                      Text(w.git.branch ? '⎇ ' + w.git.branch : 'Git')
                        .fontSize(FontSize.MICRO)
                        .fontColor($r('app.color.accent'))
                        .backgroundColor($r('app.color.field'))
                        .borderRadius(Radius.BADGE)
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                        .maxLines(1)
                    }
                  }
                  .width('100%')
                  .onClick(() => {
                    void this.select(w);
                  })
                  if (this.renamingId === w.workspaceId) {
                    Row() {
                      TextInput({ placeholder: T('new_name'), text: this.renameText })
                        .layoutWeight(1)
                        .height(Size.INLINE)
                        .backgroundColor($r('app.color.field'))
                        .borderRadius(Radius.CONTROL)
                        .onChange((v: string) => {
                          this.renameText = v;
                        })
                      Text(T('save'))
                        .fontSize(FontSize.COMPACT)
                        .fontColor($r('app.color.accent'))
                        .padding(Space.S)
                        .onClick(() => {
                          void this.rename(w);
                        })
                      Text(T('cancel'))
                        .fontSize(FontSize.COMPACT)
                        .fontColor($r('app.color.text_secondary'))
                        .padding(Space.S)
                        .onClick(() => {
                          this.renamingId = '';
                        })
                    }
                    .width('100%')
                    .margin({ top: Space.S })
                  } else {
                    Row() {
                      if (w.git && w.git.isRepo) {
                        this.smallChip('Git', false, () => {
                          this.openGit(w);
                        })
                      }
                      this.smallChip(T('rename'), false, () => {
                        this.renameText = wsTitle(w);
                        this.renamingId = w.workspaceId;
                      })
                      this.smallChip(T('remove'), true, () => {
                        void this.remove(w);
                      })
                    }
                    .width('100%')
                    .margin({ top: Space.S })
                  }
                }
                .width('100%')
                .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M, bottom: Space.M })
              }
            }, (w: WorkspaceItem) => `${w.workspaceId}:${w.title ? w.title : ''}:${w.git && w.git.branch ? w.git.branch : ''}`)
          }
          .layoutWeight(1)
          .width('100%')
          .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })
        }
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/WorkspacesPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
