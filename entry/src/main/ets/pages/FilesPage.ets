/**
 * 文件浏览页。
 *
 * 数据：GET /api/mobile/v1/directory/listing。不带 path 时宿主回主目录
 * （home-relative 语义，见契约 §4.6：宿主侧解析，不许把 ~ / . 这类相对写法
 * 原样甩给宿主）。path 是私密参数 —— 它暴露「在哪个目录干活」，按契约封进
 * X-Dsh-Params，不进 URL（ApiClient.listDirectory 已处理）。
 *
 * 点文件 → 只读预览页（/file/read）；当前目录可「在此新建会话」（/session/new 带 cwd）。
 * 文件管理（只在宿主允许区内）：新建文件 /file/create、新建文件夹 /directory/create、
 * 上传到当前目录 /upload/*（destPath）、文件重命名 /file/rename、删除 /file/delete。
 * 宿主只改/删文件不动车目录，目录行不给改名/删除入口；同名默认 409，确认后才覆盖。
 * 目录历史：页内维护一个路径栈，系统返回先回上一级目录，回到起点再退出页面。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import {
  ApiError, DeviceIdentity, DirCrumb, DirEntry, DirListing, HostSession
} from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { PickedFile, pickDocumentFile } from '../common/MediaPick';
import { baseName, formatSize, formatTime } from '../common/Util';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

interface FilesParams {
  path?: string;
}

@Entry
@Component
struct FilesPage {
  @State showDrawer: boolean = false;
  @State listing: DirListing | null = null;
  @State loading: boolean = true;
  @State errorText: string = '';
  @State showHidden: boolean = false;
  @State creating: boolean = false;
  @State busy: boolean = false;
  @State panel: string = ''; // '' | 'newFile' | 'newFolder' | 'rename'
  @State nameText: string = '';
  @State contentText: string = '';
  @State progressText: string = '';
  private target: DirEntry | null = null;
  private client: ApiClient | null = null;
  /** 本页当前绑定的宿主 instanceId；切回本页时与 Store 的当前宿主比对。 */
  private hostId: string = '';
  private shown: boolean = false;
  private history: string[] = [];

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
    const params = router.getParams() as FilesParams;
    await this.load(params && params.path ? params.path : undefined, false);
  }

  onPageShow(): void {
    // 切回本页时若当前宿主变了（在设置里切换/配对了另一台），
    // 旧宿主的目录路径在新宿主上无意义：重绑 client 并回新宿主主目录。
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
    if (session.instanceId === this.hostId) {
      return;
    }
    this.hostId = session.instanceId;
    this.history = [];
    this.listing = null;
    this.panel = '';
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, T('device_name_harmonyos_phone'));
    this.client = new ApiClient(ctx, session, identity, (s: HostSession) => {
      void saveHostSession(ctx, s);
    });
    await this.load(undefined, false);
  }

  onBackPress(): boolean {
    if (this.history.length > 0) {
      const prev: string = this.history.pop() as string;
      void this.load(prev ? prev : undefined, false);
      return true;
    }
    return false;
  }

  async load(path: string | undefined, push: boolean): Promise<void> {
    if (!this.client) {
      return;
    }
    if (push && this.listing) {
      this.history.push(this.listing.path);
    }
    this.loading = true;
    try {
      this.listing = await this.client.listDirectory(path);
      this.errorText = '';
    } catch (e) {
      // 宿主对坏目录回明文 { error: { code, message } }，code 有
      // permission / not-found / not-directory 等，文案直接展示宿主给的 message。
      if (e instanceof ApiError && e.httpStatus === 401) {
        router.replaceUrl({ url: 'pages/PairPage' });
        return;
      }
      this.errorText = e instanceof ApiError ? e.userText() : (T('couldn_t_read_folder_2') + (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  private entries(): DirEntry[] {
    if (!this.listing) {
      return [];
    }
    if (this.showHidden) {
      return this.listing.entries;
    }
    return this.listing.entries.filter((e: DirEntry) => !e.hidden);
  }

  private crumbs(): DirCrumb[] {
    return this.listing ? this.listing.crumbs : [];
  }

  async newSessionHere(): Promise<void> {
    if (!this.client || !this.listing || this.creating) {
      return;
    }
    this.creating = true;
    try {
      const id: string = await this.client.newSession(this.listing.path);
      router.pushUrl({
        url: 'pages/ChatPage',
        params: { 'sessionId': id, 'title': baseName(this.listing.path) }
      });
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('couldn_t_create_session') });
    } finally {
      this.creating = false;
    }
  }


  private joinPath(name: string): string {
    const dir: string = this.listing ? this.listing.path : '';
    return dir.endsWith('/') ? dir + name : dir + '/' + name;
  }

  private validName(name: string): boolean {
    if (!name || name === '.' || name === '..' || name.indexOf('/') >= 0 || name.indexOf('\\') >= 0) {
      promptAction.showToast({ message: T('name_can_t_be_empty_or_contain_or') });
      return false;
    }
    return true;
  }

  private async confirmOverwrite(message: string): Promise<boolean> {
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('name_already_exists'),
        message: message,
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('overwrite'), color: '#B3261E' }
        ]
      });
      return res.index === 1;
    } catch (e) {
      return false;
    }
  }

  private async reload(): Promise<void> {
    if (this.listing) {
      await this.load(this.listing.path, false);
    }
  }

  async submitPanel(): Promise<void> {
    const name: string = this.nameText.trim();
    if (!this.client || !this.listing || this.busy || !this.validName(name)) {
      return;
    }
    this.busy = true;
    try {
      if (this.panel === 'newFolder') {
        await this.client.createDirectory(this.listing.path, name);
        promptAction.showToast({ message: T('folder_created') });
      } else if (this.panel === 'newFile') {
        try {
          await this.client.createFile(this.joinPath(name), this.contentText, false);
        } catch (e) {
          if (e instanceof ApiError && e.code === 'file-exists' &&
            await this.confirmOverwrite(TF('already_exists_overwrite_it_the', name))) {
            await this.client.createFile(this.joinPath(name), this.contentText, true);
          } else if (e instanceof ApiError) {
            throw e;
          } else {
            throw new Error(T('operation_failed'));
          }
        }
        promptAction.showToast({ message: T('file_created') });
      } else if (this.panel === 'rename' && this.target !== null) {
        try {
          await this.client.renameFile(this.target.path, name, false);
        } catch (e) {
          if (e instanceof ApiError && e.code === 'file-exists' &&
            await this.confirmOverwrite(TF('a_file_named_already_exists', name))) {
            await this.client.renameFile(this.target.path, name, true);
          } else if (e instanceof ApiError) {
            throw e;
          } else {
            throw new Error(T('operation_failed'));
          }
        }
        promptAction.showToast({ message: T('renamed') });
      }
      this.panel = '';
      this.nameText = '';
      this.contentText = '';
      this.target = null;
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('operation_failed') });
    } finally {
      this.busy = false;
    }
  }

  async deleteEntry(entry: DirEntry): Promise<void> {
    if (!this.client || this.busy) {
      return;
    }
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('delete_file'),
        message: TF('delete_on_the_computer_this_can_t_be', entry.name),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('delete'), color: '#B3261E' }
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
      await this.client.deleteFile(entry.path);
      promptAction.showToast({ message: T('deleted') });
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('delete_failed') });
    } finally {
      this.busy = false;
    }
  }

  async uploadHere(): Promise<void> {
    if (!this.client || !this.listing || this.busy) {
      return;
    }
    let picked: PickedFile | null = null;
    try {
      picked = await pickDocumentFile(this.ctx());
    } catch (e) {
      promptAction.showToast({ message: T('couldn_t_open_the_file_picker') });
      return;
    }
    if (picked === null) {
      return;
    }
    const file: PickedFile = picked;
    if (file.bytes.length > 64 * 1024 * 1024) {
      promptAction.showToast({ message: T('file_is_over_64_mb_uploads_that') });
      return;
    }
    this.busy = true;
    this.progressText = TF('uploading_2', file.name);
    try {
      const result = await this.client.uploadFileToDir(file.name, file.bytes, this.listing.path,
        (sent: number, total: number) => {
          this.progressText = TF('uploading', file.name, formatSize(sent), formatSize(total));
        });
      promptAction.showToast({ message: TF('uploaded', result.name) });
      await this.reload();
    } catch (e) {
      promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('upload_failed') });
    } finally {
      this.busy = false;
      this.progressText = '';
    }
  }

  private openPanel(panel: string, entry: DirEntry | null): void {
    this.panel = panel;
    this.target = entry;
    this.nameText = panel === 'rename' && entry !== null ? entry.name : '';
    this.contentText = '';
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
        Text(T('files_2'))
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text(this.showHidden ? T('hide_dotfiles') : T('show_dotfiles'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.showHidden = !this.showHidden;
          })
        Text(this.creating ? T('creating') : T('new_session_here'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .enabled(!this.creating && this.listing !== null)
          .onClick(() => {
            void this.newSessionHere();
          })
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })


      if (this.listing) {
        Row() {
          Text(T('new_file_2'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_primary'))
            .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CHIP)
            .margin({ right: Space.XS })
            .onClick(() => {
              this.openPanel('newFile', null);
            })
          Text(T('new_folder_2'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_primary'))
            .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CHIP)
            .margin({ right: Space.XS })
            .onClick(() => {
              this.openPanel('newFolder', null);
            })
          Text(this.busy ? T('working') : T('upload_to_this_folder'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_primary'))
            .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CHIP)
            .enabled(!this.busy)
            .onClick(() => {
              void this.uploadHere();
            })
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.progressText) {
        Text(this.progressText)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.panel) {
        Column() {
          Text(this.panel === 'newFile' ? T('new_file') : this.panel === 'newFolder' ? T('new_folder') : T('rename'))
            .fontSize(FontSize.TITLE)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
          TextInput({
            placeholder: this.panel === 'newFolder' ? T('folder_name') : T('file_name_e_g_notes_md'),
            text: this.nameText
          })
            .width('100%')
            .height(Size.INLINE)
            .backgroundColor($r('app.color.field'))
            .borderRadius(Radius.CONTROL)
            .margin({ top: Space.S })
            .onChange((v: string) => {
              this.nameText = v;
            })
          if (this.panel === 'newFile') {
            TextArea({ placeholder: T('initial_content_optional'), text: this.contentText })
              .width('100%')
              .height(80)
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .margin({ top: Space.S })
              .onChange((v: string) => {
                this.contentText = v;
              })
          }
          Row() {
            Text(T('cancel'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_tertiary'))
              .padding(Space.S)
              .onClick(() => {
                this.panel = '';
                this.target = null;
              })
            Text(this.busy ? T('working') : T('ok'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.accent'))
              .padding(Space.S)
              .enabled(!this.busy)
              .onClick(() => {
                void this.submitPanel();
              })
          }
          .width('100%')
          .justifyContent(FlexAlign.End)
        }
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.listing) {
        // 面包屑：点任意一级跳回该级目录
        Scroll() {
          Row() {
            ForEach(this.crumbs(), (c: DirCrumb, idx: number) => {
              Row() {
                if (idx > 0) {
                  Text(' / ')
                    .fontSize(FontSize.COMPACT)
                    .fontColor($r('app.color.text_tertiary'))
                }
                Text(c.name)
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.accent'))
                  .onClick(() => {
                    void this.load(c.path, true);
                  })
              }
            }, (c: DirCrumb) => c.path)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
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

      if (this.loading && !this.listing) {
        LoadingProgress()
          .width(28)
          .height(28)
          .color($r('app.color.text_tertiary'))
          .margin({ top: 40 })
      } else if (this.listing) {
        if (this.listing.truncated) {
          Text(T('too_many_items_in_the_folder_only'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.warning'))
            .width('100%')
            .padding({ left: Space.PAGE, bottom: Space.XS })
        }
        List() {
          ForEach(this.entries(), (e: DirEntry) => {
            ListItem() {
              Row() {
                Text(e.kind === 'folder' ? '📁' : '📄')
                  .fontSize(FontSize.TITLE)
                  .width(28)
                Column() {
                  Text(e.name)
                    .fontSize(FontSize.ROW)
                    .fontColor(e.hidden ? $r('app.color.text_tertiary') : $r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (e.kind === 'file') {
                    Text(`${formatSize(e.size)}  ${formatTime(e.modified)}`)
                      .fontSize(FontSize.CAPTION)
                      .fontColor($r('app.color.text_tertiary'))
                      .margin({ top: 2 })
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                if (e.kind === 'file') {
                  Text(T('rename_2'))
                    .fontSize(FontSize.SECTION)
                    .fontColor($r('app.color.accent'))
                    .padding(Space.S)
                    .onClick(() => {
                      this.openPanel('rename', e);
                    })
                  Text(T('delete'))
                    .fontSize(FontSize.SECTION)
                    .fontColor($r('app.color.danger'))
                    .padding(Space.S)
                    .onClick(() => {
                      void this.deleteEntry(e);
                    })
                } else {
                  Text('›')
                    .fontSize(FontSize.ROW)
                    .fontColor($r('app.color.text_tertiary'))
                }
              }
              .width('100%')
              .constraintSize({ minHeight: Size.ROW_STD })
              .padding({ left: Space.PAGE, right: Space.PAGE })
            }
            .onClick(() => {
              if (e.kind === 'folder') {
                void this.load(e.path, true);
              } else {
                router.pushUrl({ url: 'pages/FilePreviewPage', params: { 'path': e.path } });
              }
            })
          }, (e: DirEntry) => e.path)
        }
        .layoutWeight(1)
        .width('100%')
        .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: 56, endMargin: Space.PAGE })
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/FilesPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
