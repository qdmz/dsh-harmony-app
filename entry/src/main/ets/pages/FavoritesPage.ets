/**
 * 收藏离线库（1.0.6 同步安卓版 FavoritesScreen）：本地收藏、全文搜索、标签、
 * 复制/删除、整库 JSON 导出（复制到剪贴板）/导入（粘贴）。不经宿主。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import { FavoriteItem, loadFavorites, saveFavorites, searchFavorites } from '../common/Favorites';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { copyText } from '../common/Util';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

@Entry
@Component
struct FavoritesPage {
  @State showDrawer: boolean = false;
  @State items: FavoriteItem[] = [];
  @State query: string = '';
  @State tag: string = '';
  @State detail: FavoriteItem | null = null;
  @State adding: boolean = false;
  @State newTitle: string = '';
  @State newBody: string = '';
  @State newTags: string = '';

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    this.items = await loadFavorites(this.ctx());
  }

  private shown(): FavoriteItem[] {
    return searchFavorites(this.items, this.query, this.tag);
  }

  async remove(it: FavoriteItem): Promise<void> {
    this.items = this.items.filter((x: FavoriteItem) => x.id !== it.id);
    await saveFavorites(this.ctx(), this.items);
    this.detail = null;
    promptAction.showToast({ message: T('fav_deleted') });
  }

  async addManual(): Promise<void> {
    if (!this.newBody.trim()) {
      promptAction.showToast({ message: T('fav_fill_body_first') });
      return;
    }
    const item: FavoriteItem = {
      id: 'fav-' + Date.now().toString(),
      title: this.newTitle.trim() ? this.newTitle.trim() : this.newBody.trim().substring(0, 30),
      body: this.newBody,
      tags: this.newTags.trim(),
      note: '',
      sessionId: '',
      path: '',
      createdAt: Date.now()
    };
    this.items = [item].concat(this.items);
    await saveFavorites(this.ctx(), this.items);
    this.adding = false;
    this.newTitle = '';
    this.newBody = '';
    this.newTags = '';
    promptAction.showToast({ message: T('fav_saved') });
  }

  async importFromClipboard(): Promise<void> {
    try {
      const board: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
      const data: pasteboard.PasteData = await board.getData();
      const text: string = data.getPrimaryText();
      const arr: Object = JSON.parse(text) as Object;
      if (!Array.isArray(arr)) {
        promptAction.showToast({ message: T('fav_import_not_json') });
        return;
      }
      const incoming: FavoriteItem[] = arr as FavoriteItem[];
      const seen: Record<string, boolean> = {};
      for (const it of this.items) {
        seen[it.id] = true;
      }
      let added: number = 0;
      for (const it of incoming) {
        if (it && it.id && !seen[it.id]) {
          this.items.push(it);
          added++;
        }
      }
      await saveFavorites(this.ctx(), this.items);
      promptAction.showToast({ message: TF('fav_imported', added) });
    } catch (e) {
      promptAction.showToast({ message: T('fav_import_failed') });
    }
  }

  build() {
    Stack() {
    Column() {
      Row() {
        NavMenuButton({ onTap: () => { this.showDrawer = true; } })
        Text('‹').fontSize(28).fontColor($r('app.color.text_primary'))
          .width(Size.ICON_HIT).height(Size.ICON_HIT).textAlign(TextAlign.Center)
          .onClick(() => { router.back(); })
        Text(T('sync_favorites_short')).fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).layoutWeight(1)
        Text(T('fav_export')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
          .onClick(() => {
            copyText(JSON.stringify(this.items), '');
            promptAction.showToast({ message: T('fav_export_copied') });
          })
        Text(T('fav_import')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
          .onClick(() => { void this.importFromClipboard(); })
        Text(T('new_2')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
          .onClick(() => { this.adding = true; })
      }
      .width('100%').height(Size.HEADER).padding({ left: Space.XS, right: Space.S })

      Search({ placeholder: T('fav_search_placeholder'), value: this.query })
        .height(Size.INLINE).backgroundColor($r('app.color.field'))
        .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
        .onChange((v: string) => { this.query = v; })

      if (this.adding) {
        Scroll() {
          Column() {
            TextInput({ placeholder: T('fav_title_optional'), text: this.newTitle })
              .height(Size.ROW_STD).backgroundColor($r('app.color.field')).borderRadius(Radius.CONTROL)
              .onChange((v: string) => { this.newTitle = v; })
            TextInput({ placeholder: T('fav_tags_optional'), text: this.newTags })
              .height(Size.ROW_STD).backgroundColor($r('app.color.field')).borderRadius(Radius.CONTROL)
              .margin({ top: Space.S })
              .onChange((v: string) => { this.newTags = v; })
            TextArea({ placeholder: T('fav_body_placeholder'), text: this.newBody })
              .height(300).backgroundColor($r('app.color.field')).borderRadius(Radius.CONTROL)
              .margin({ top: Space.S })
              .onChange((v: string) => { this.newBody = v; })
            Row() {
              Blank()
              Text(T('cancel')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary')).padding(Space.S)
                .onClick(() => { this.adding = false; })
              Text(T('fav_save')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
                .onClick(() => { void this.addManual(); })
            }
            .width('100%').margin({ top: Space.S })
          }
          .width('100%').padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XL })
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1).width('100%')
      } else if (this.detail) {
        Column() {
          Row() {
            Text(this.detail.title).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary')).layoutWeight(1)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(T('copy')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent')).padding(Space.S)
              .onClick(() => {
                if (this.detail) {
                  copyText(this.detail.body, T('copied'));
                }
              })
            Text(T('delete')).fontSize(FontSize.COMPACT).fontColor($r('app.color.danger')).padding(Space.S)
              .onClick(() => {
                if (this.detail) {
                  void this.remove(this.detail);
                }
              })
            Text(T('close')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary')).padding(Space.S)
              .onClick(() => { this.detail = null; })
          }
          .width('100%')
          if (this.detail.tags) {
            Text(TF('fav_tags_label', this.detail.tags)).fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary')).width('100%').margin({ bottom: Space.S })
          }
          Scroll() {
            Text(this.detail.body).fontSize(FontSize.BODY).fontColor($r('app.color.text_primary'))
              .width('100%').padding(Space.M)
          }
          .layoutWeight(1).width('100%')
            .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
          if (this.detail.sessionId) {
            Text(T('fav_open_source')).fontSize(FontSize.COMPACT).fontColor($r('app.color.accent'))
              .padding(Space.M)
              .onClick(() => {
                if (this.detail) {
                  router.pushUrl({
                    url: 'pages/ChatPage',
                    params: { 'sessionId': this.detail.sessionId, 'title': this.detail.title }
                  });
                }
              })
          }
        }
        .layoutWeight(1).width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.L })
        .alignItems(HorizontalAlign.Start)
      } else if (this.shown().length === 0) {
        Text(this.query.trim() ? TF('fav_no_match', this.query.trim()) : T('fav_empty'))
          .fontSize(FontSize.ROW).fontColor($r('app.color.text_secondary')).textAlign(TextAlign.Center)
          .padding({ left: Space.XXL, right: Space.XXL }).margin({ top: 48 })
      } else {
        List() {
          ForEach(this.shown(), (it: FavoriteItem) => {
            ListItem() {
              Column() {
                Text(it.title).fontSize(FontSize.TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary')).width('100%')
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(it.body).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
                  .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: Space.XS })
                if (it.tags) {
                  Text(it.tags).fontSize(FontSize.MICRO).fontColor($r('app.color.accent'))
                    .margin({ top: Space.XS })
                    .onClick(() => { this.tag = it.tags.split(',')[0].trim(); })
                }
              }
              .width('100%').alignItems(HorizontalAlign.Start).padding(Space.M)
              .backgroundColor($r('app.color.surface_raised')).borderRadius(Radius.GROUP)
              .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
            }
            .onClick(() => { this.detail = it; })
          }, (it: FavoriteItem) => it.id)
        }
        .layoutWeight(1).width('100%')
      }
      if (this.tag) {
        Text(TF('fav_tag_filter', this.tag)).fontSize(FontSize.SECTION)
          .fontColor($r('app.color.accent')).padding(Space.S)
          .onClick(() => { this.tag = ''; })
      }
    }
    .width('100%').height('100%').backgroundColor($r('app.color.bg_subtle'))
      NavDrawerOverlay({ current: 'pages/FavoritesPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
