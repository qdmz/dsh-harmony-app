/**
 * 宿主设置：读电脑上 DSH 的设置命名空间，改契约允许改的字段。
 *
 * 契约（宿主 lib/mobile/host-settings.js）：
 *  - 读  GET  /host-settings → { writable, namespaces:[{ ns, value, applies, revision, secrets, fields? }] }
 *  - 写  POST /host-settings/mutate { ns, ops:[{ op:'set', path:[key], value }], expectedRevision }
 * 能改的范围由宿主下发的 fields 决定（根层字段：boolean→开关、enum→点选、number→数字、string→文本）；
 * map（一层键值映射，如权限档 presets）、没有 fields 的命名空间、密钥槽一律只读展示——
 * 密钥值宿主从不下发，手机也不写（写密钥要走电脑端）。writable=false 时整页只读。
 * 每次只改一个字段、带 expectedRevision；别处改过时宿主回 settings-conflict，页面提示刷新。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  ApiError, HostSecretSlot, HostSettingField, HostSettingsInfo, HostSettingsNamespace
} from '../common/Models';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

const ROW_HEADER: string = 'header';
const ROW_FIELD: string = 'field';
const ROW_NOTE: string = 'note';

/** 平铺后的一行：命名空间标题 / 可编辑字段 / 只读说明。 */
interface SettingRow {
  key: string;
  kind: string;
  ns: string;
  revision: number;
  applies: string;
  field: HostSettingField;
  text: string;
}

function valueOf(n: HostSettingsNamespace, key: string): Object | undefined {
  const v: Object | null | undefined = n.value;
  if (v === null || v === undefined || typeof v !== 'object' || Array.isArray(v)) {
    return undefined;
  }
  return (v as Record<string, Object>)[key];
}

function display(v: Object | undefined): string {
  if (v === undefined || v === null) {
    return T('not_set');
  }
  if (typeof v === 'string') {
    return (v as string) === '' ? T('empty') : v as string;
  }
  if (typeof v === 'number' || typeof v === 'boolean') {
    return String(v);
  }
  const s: string = JSON.stringify(v);
  return s.length > 120 ? s.substring(0, 120) + '…' : s;
}

function secretText(slots: HostSecretSlot[]): string {
  return slots.map((s: HostSecretSlot) => `${s.path}：${s.set ? T('set') : T('not_set_2')}`).join('；');
}

@Entry
@Component
struct HostSettingsPage {
  @State showDrawer: boolean = false;
  @State rows: SettingRow[] = [];
  @State writable: boolean = false;
  @State loading: boolean = true;
  @State errorText: string = '';
  @State busyKey: string = '';
  @State editingKey: string = '';
  @State draft: string = '';
  @State filter: string = '';
  /** 每次重建 +1，让列表项（尤其被拒后的开关）按最新值重画。 */
  @State epoch: number = 0;
  private client: ApiClient | null = null;
  private namespaces: HostSettingsNamespace[] = [];

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    await this.load();
  }

  async load(): Promise<void> {
    if (!this.client) {
      return;
    }
    this.loading = true;
    try {
      const info: HostSettingsInfo = await this.client.getHostSettings();
      this.writable = info.writable;
      this.namespaces = info.namespaces;
      this.rebuild();
      this.errorText = '';
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : (T('failed_to_read_2') + (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  private rebuild(): void {
    const out: SettingRow[] = [];
    const q: string = this.filter.trim().toLowerCase();
    const empty: HostSettingField = { key: '', type: '' };
    for (const n of this.namespaces) {
      const fields: HostSettingField[] = n.fields ? n.fields : [];
      const matched: HostSettingField[] = q ? fields.filter((f: HostSettingField) =>
        f.key.toLowerCase().indexOf(q) >= 0 || n.ns.toLowerCase().indexOf(q) >= 0) : fields;
      if (q && matched.length === 0 && n.ns.toLowerCase().indexOf(q) < 0) {
        continue;
      }
      out.push({
        key: 'h:' + n.ns + ':' + n.revision, kind: ROW_HEADER, ns: n.ns, revision: n.revision, applies: n.applies,
        field: empty, text: n.applies === 'restart' ? T('changes_take_effect_after_restarting') : T('changes_take_effect_immediately')
      });
      for (const f of matched) {
        if (f.type === 'map') {
          out.push({
            key: 'm:' + n.ns + ':' + f.key, kind: ROW_NOTE, ns: n.ns, revision: n.revision, applies: n.applies, field: f,
            text: TF('key_value_map_read_only_on_the_phone', f.key, display(valueOf(n, f.key)))
          });
          continue;
        }
        out.push({
          key: 'f:' + n.ns + ':' + f.key + ':' + n.revision, kind: ROW_FIELD, ns: n.ns, revision: n.revision,
          applies: n.applies, field: f, text: display(valueOf(n, f.key))
        });
      }
      if (fields.length === 0) {
        out.push({
          key: 'v:' + n.ns + ':' + n.revision, kind: ROW_NOTE, ns: n.ns, revision: n.revision, applies: n.applies,
          field: empty, text: TF('the_host_offered_no_editable_fields', display(n.value === null ? undefined : n.value))
        });
      }
      if (n.secrets.length > 0) {
        out.push({
          key: 's:' + n.ns, kind: ROW_NOTE, ns: n.ns, revision: n.revision, applies: n.applies, field: empty,
          text: TF('secret_read_only_change_it_on_the', secretText(n.secrets))
        });
      }
    }
    this.rows = out;
    this.epoch += 1;
  }

  private nsOf(name: string): HostSettingsNamespace | undefined {
    return this.namespaces.find((n: HostSettingsNamespace) => n.ns === name);
  }

  private currentBool(r: SettingRow): boolean {
    const n: HostSettingsNamespace | undefined = this.nsOf(r.ns);
    return n !== undefined && valueOf(n, r.field.key) === true;
  }

  private isSelected(r: SettingRow, o: Object): boolean {
    const n: HostSettingsNamespace | undefined = this.nsOf(r.ns);
    if (n === undefined) {
      return false;
    }
    const v: Object | undefined = valueOf(n, r.field.key);
    return v !== undefined && String(v) === String(o);
  }

  async apply(r: SettingRow, value: Object): Promise<void> {
    if (!this.client || !this.writable || this.busyKey) {
      return;
    }
    if (r.applies === 'restart') {
      let ok: boolean = false;
      try {
        const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
          title: T('change_host_setting'),
          message: TF('change_to_this_takes_effect_after', r.ns, r.field.key, display(value)),
          buttons: [
            { text: T('cancel'), color: '#7A7D83' },
            { text: T('edit'), color: '#2F6FEB' }
          ]
        });
        ok = res.index === 1;
      } catch (e) {
        ok = false;
      }
      if (!ok) {
        this.rebuild(); // 开关拨回去
        return;
      }
    }
    this.busyKey = r.key;
    try {
      const fresh: HostSettingsNamespace = await this.client.setHostSetting(r.ns, [r.field.key], value, r.revision);
      this.namespaces = this.namespaces.map((n: HostSettingsNamespace) => n.ns === fresh.ns ? fresh : n);
      this.editingKey = '';
      this.rebuild();
      promptAction.showToast({ message: r.applies === 'restart' ? T('saved_takes_effect_after_restarting') : T('saved') });
    } catch (e) {
      if (e instanceof ApiError && e.code === 'settings-conflict') {
        promptAction.showToast({ message: T('this_item_was_just_changed_elsewhere') });
        await this.load();
      } else {
        promptAction.showToast({ message: e instanceof ApiError ? e.userText() : T('save_failed') });
        this.rebuild();
      }
    } finally {
      this.busyKey = '';
    }
  }

  async saveDraft(r: SettingRow): Promise<void> {
    if (r.field.type === 'number') {
      const n: number = Number(this.draft.trim());
      if (this.draft.trim() === '' || isNaN(n)) {
        promptAction.showToast({ message: T('enter_a_number') });
        return;
      }
      if (r.field.min !== undefined && n < r.field.min) {
        promptAction.showToast({ message: TF('must_be_at_least', r.field.min) });
        return;
      }
      if (r.field.max !== undefined && n > r.field.max) {
        promptAction.showToast({ message: TF('must_not_exceed', r.field.max) });
        return;
      }
      await this.apply(r, n);
      return;
    }
    if (r.field.required === true && !this.draft.trim()) {
      promptAction.showToast({ message: T('this_field_is_required') });
      return;
    }
    await this.apply(r, this.draft);
  }

  private optionsOf(r: SettingRow): Object[] {
    const list: Object[] = [];
    if (r.field.options) {
      for (const o of r.field.options) {
        list.push(o);
      }
    }
    return list;
  }

  @Builder
  fieldRow(r: SettingRow) {
    Column() {
      Row() {
        Text(r.field.key)
          .fontSize(FontSize.ROW)
          .fontFamily(MONO_FONT)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (r.field.type === 'boolean') {
          Toggle({ type: ToggleType.Switch, isOn: this.currentBool(r) })
            .selectedColor($r('app.color.accent'))
            .enabled(this.writable && this.busyKey === '')
            .onChange((on: boolean) => {
              if (on !== this.currentBool(r)) {
                void this.apply(r, on);
              }
            })
        } else if ((r.field.type === 'string' || r.field.type === 'number') && this.writable &&
          this.editingKey !== r.key) {
          Text(T('edit'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.accent'))
            .padding(Space.XS)
            .onClick(() => {
              const n: HostSettingsNamespace | undefined = this.nsOf(r.ns);
              const v: Object | undefined = n !== undefined ? valueOf(n, r.field.key) : undefined;
              this.draft = v === undefined || v === null ? '' : String(v);
              this.editingKey = r.key;
            })
        }
      }
      .width('100%')
      if (r.field.type === 'enum') {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.optionsOf(r), (o: Object) => {
            Text(String(o))
              .fontSize(FontSize.SECTION)
              .fontColor(this.isSelected(r, o) ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
              .backgroundColor(this.isSelected(r, o) ? $r('app.color.accent') : $r('app.color.field'))
              .borderRadius(Radius.CHIP)
              .padding({ left: Space.M, right: Space.M, top: 4, bottom: 4 })
              .margin({ right: Space.S, top: Space.XS })
              .opacity(this.writable ? 1 : 0.5)
              .onClick(() => {
                if (!this.isSelected(r, o)) {
                  void this.apply(r, o);
                }
              })
          }, (o: Object) => String(o))
        }
        .width('100%')
      } else if (r.field.type !== 'boolean') {
        if (this.editingKey === r.key) {
          Row() {
            TextInput({ text: this.draft })
              .type(r.field.type === 'number' ? InputType.NUMBER_DECIMAL : InputType.Normal)
              .layoutWeight(1)
              .height(Size.INLINE)
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .onChange((v: string) => {
                this.draft = v;
              })
            Text(this.busyKey === r.key ? '…' : T('save'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.accent'))
              .padding(Space.S)
              .onClick(() => {
                void this.saveDraft(r);
              })
            Text(T('cancel'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_secondary'))
              .padding(Space.S)
              .onClick(() => {
                this.editingKey = '';
              })
          }
          .width('100%')
          .margin({ top: Space.XS })
        } else {
          Text(r.text)
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      if (r.field.type === 'number' && (r.field.min !== undefined || r.field.max !== undefined)) {
        Text(TF('range', r.field.min !== undefined ? r.field.min : '-∞', r.field.max !== undefined ? r.field.max : '∞'))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      }
    }
    .width('100%')
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
    .opacity(this.busyKey === r.key ? 0.5 : 1)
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
        Text(T('host_settings'))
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
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      Search({ placeholder: T('filter_settings'), value: this.filter })
        .height(Size.INLINE)
        .backgroundColor($r('app.color.field'))
        .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
        .onChange((v: string) => {
          this.filter = v;
          this.rebuild();
        })

      if (!this.writable && !this.loading && !this.errorText) {
        Text(T('dsh_settings_on_this_computer_aren_t'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.warning'))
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

      if (this.loading && this.rows.length === 0) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 48 })
      } else {
        List() {
          ForEach(this.rows, (r: SettingRow) => {
            ListItem() {
              if (r.kind === ROW_HEADER) {
                Row() {
                  Text(r.ns)
                    .fontSize(FontSize.TITLE)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary'))
                    .layoutWeight(1)
                  Text(r.text)
                    .fontSize(FontSize.CAPTION)
                    .fontColor(r.applies === 'restart' ? $r('app.color.warning') : $r('app.color.text_tertiary'))
                }
                .width('100%')
                .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.L, bottom: Space.XS })
                .backgroundColor($r('app.color.bg_subtle'))
              } else if (r.kind === ROW_FIELD) {
                this.fieldRow(r)
              } else {
                Text(r.text)
                  .fontSize(FontSize.SECTION)
                  .fontColor($r('app.color.text_tertiary'))
                  .width('100%')
                  .maxLines(4)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
              }
            }
          }, (r: SettingRow) => `${r.key}:${r.text}:${this.editingKey === r.key}:${this.epoch}`)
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
      NavDrawerOverlay({ current: 'pages/HostSettingsPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
