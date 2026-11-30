/**
 * 宿主插件清单（只读）：GET /plugins → { items:[{ entryId, moduleName, enabled, fiberPhase }] }。
 * 契约还提供插件市场与安装/更新/启停（/plugin/market/*），这些会改动电脑上的运行环境，
 * 移动端暂只做查看，管理请在电脑端进行（见 README「契约支持但移动端未实现」）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, HostSession, PluginItem } from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';

function phaseText(p: PluginItem): string {
  const ph: string = p.fiberPhase ? p.fiberPhase : '';
  if (ph === 'active') {
    return '运行中';
  }
  if (ph === 'failed') {
    return '失败';
  }
  if (ph === 'loading') {
    return '加载中';
  }
  if (ph === 'unloading') {
    return '卸载中';
  }
  if (ph === 'pending') {
    return '等待中';
  }
  return p.enabled ? '已启用' : '已停用';
}

@Entry
@Component
struct PluginsPage {
  @State items: PluginItem[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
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
      this.items = await this.client.getPlugins();
      this.errorText = '';
    } catch (e) {
      if (e instanceof ApiError && e.httpStatus === 503) {
        this.errorText = '这台电脑的 DSH 没有插件清单能力（或版本过旧）';
      } else {
        this.errorText = e instanceof ApiError ? e.userText() : ('读取失败：' + (e as Error).message);
      }
    } finally {
      this.loading = false;
    }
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
        Text('插件')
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
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      Text('只读清单；安装、更新与启停请在电脑端操作')
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })

      if (this.errorText) {
        Text(this.errorText)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }

      if (this.loading && this.items.length === 0) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
      } else {
        List() {
          ForEach(this.items, (p: PluginItem) => {
            ListItem() {
              Row() {
                Column() {
                  Text(p.moduleName)
                    .fontSize(FontSize.ROW)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(p.entryId)
                    .fontSize(FontSize.CAPTION)
                    .fontFamily(MONO_FONT)
                    .fontColor($r('app.color.text_tertiary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Text(phaseText(p))
                  .fontSize(FontSize.MICRO)
                  .fontColor(p.fiberPhase === 'failed' ? $r('app.color.danger') :
                    (p.enabled ? $r('app.color.success') : $r('app.color.text_tertiary')))
                  .backgroundColor(p.fiberPhase === 'failed' ? $r('app.color.danger_surface') :
                    (p.enabled ? $r('app.color.success_surface') : $r('app.color.field')))
                  .borderRadius(Radius.BADGE)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              }
              .width('100%')
              .height(Size.ROW_DOUBLE)
              .padding({ left: Space.PAGE, right: Space.PAGE })
            }
          }, (p: PluginItem) => `${p.entryId}:${p.enabled}:${p.fiberPhase ? p.fiberPhase : ''}`)
        }
        .layoutWeight(1)
        .width('100%')
        .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg'))
  }
}
