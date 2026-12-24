/**
 * 模型渠道管理：看这台宿主的渠道，增删改「本机自建」那一类，并设全局默认模型。
 *
 * 契约（宿主 lib/mobile/channels.js、host-settings.js）：
 *  - 读  GET  /channels → { channels:[{ id, source, name, active?, protocol?, baseUrl?, models, keySet? }] }
 *        source='custom' 可编辑/删除，'external' 是别的插件提供的、只读。
 *  - 取  POST /channels/discover { id?, protocol, baseUrl } → { baseUrl, models }
 *        baseUrl 是问通的那个（OpenAI 系可能被补了 /v1），保存要写它。
 *  - 写  POST /channels/save { id?, name, protocol, baseUrl, models, apiKey? }（不带 id 新建）
 *        POST /channels/delete { id }
 *        新建必须带 apiKey（缺失宿主恒 400）；编辑留空省略字段 = 沿用已存 Key。
 *        Key 经加密信封写入宿主凭据库（apiKeyEnv=OFM_<ID>_KEY），不保存在手机上。
 *  - 默认模型：当前值读 /session/models 的 defaultModel（新会话会用的那个），
 *        候选清单读 /llm/models。写入没有专用端点，只能走 /host-settings/mutate，
 *        而默认模型存在哪个命名空间由宿主决定、契约没写死：这里不猜——
 *        运行时扫 /host-settings 的命名空间，找 value 里 provider+model 与当前默认
 *        逐字一致的那一处（多处命中且分不出主次就放弃），写完再读回 defaultModel 复验，
 *        对不上就尝试恢复原值并如实报错。找不到可确认的落点时只读展示 + 说明。
 *  - settings/llm 服务缺失（503 unsupported、400 透传）时给中文修复指引并保留只读内容，不白屏。
 *
 * 多宿主：进页经 openClient 取当前宿主，切宿主后重进看到的是对应那台的渠道。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  ApiError, Channel, ChannelModel, ChannelsInfo, DiscoverResult, HostSettingsInfo, HostSettingsNamespace,
  LlmModelGroup, LlmProvider, ModelSelection
} from '../common/Models';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { copyText } from '../common/Util';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay, NavMenuButton } from '../components/NavDrawer';

interface ProtocolChoice {
  id: string;
  label: string;
}

function protocols(): ProtocolChoice[] {
  return [
    { id: 'openai-completions', label: T('openai_compatible') },
    { id: 'openai-responses', label: 'OpenAI Responses' },
    { id: 'anthropic-messages', label: 'Anthropic Messages' },
    { id: 'google-generative-ai', label: 'Google Gemini' }
  ];
}

/** 表单里的一行模型：勾选 + 可编辑的能力字段（文本形式，保存时再转数字）。 */
interface DraftModel {
  key: string;
  id: string;
  name: string;
  checked: boolean;
  contextText: string;
  maxText: string;
  vision: boolean;
  expanded: boolean;
}

/** 默认模型选择器的一行。 */
interface PickerRow {
  key: string;
  provider: string;
  providerName: string;
  modelId: string;
  modelName: string;
  isDefault: boolean;
}

/** 运行时确认到的默认模型落点：命名空间 + provider/model 所在路径。 */
interface DefaultTarget {
  ns: string;
  path: string[];
  revision: number;
}

/** 宿主生成 apiKeyEnv 的规则：OFM_ + id 大写（非字母数字换下划线）+ _KEY。 */
function keyEnvOf(channelId: string): string {
  return 'OFM_' + channelId.toUpperCase().replace(/[^A-Z0-9]+/g, '_') + '_KEY';
}

function protocolLabel(id: string): string {
  for (const p of protocols()) {
    if (p.id === id) {
      return p.label;
    }
  }
  return id;
}

function errText(e: Object): string {
  if (e instanceof ApiError) {
    const base: string = e.userText();
    if (e.code === 'unsupported' || e.httpStatus === 503) {
      return base + T('upgrade_dsh_and_the_mobile_plugin_on');
    }
    if (e.httpStatus === 400) {
      return base + T('if_this_persists_the_settings_llm');
    }
    return base;
  }
  return T('operation_failed_2') + (e as Error).message;
}

function asRecord(v: Object | undefined | null): Record<string, Object> | null {
  if (v === undefined || v === null || typeof v !== 'object' || Array.isArray(v)) {
    return null;
  }
  return v as Record<string, Object>;
}

/**
 * 在宿主设置命名空间里找默认模型的落点：value 根层或 defaultModel/default/modelSelection
 * 子对象里有 provider+model，且与当前默认逐字一致，才算候选。
 * 候选唯一才用；多个时只认命名空间名带 model 的那一个；分不出就回 null（只读，不猜）。
 */
function findDefaultTarget(namespaces: HostSettingsNamespace[], current: ModelSelection): DefaultTarget | null {
  const found: DefaultTarget[] = [];
  const nestedKeys: string[] = ['defaultModel', 'default', 'modelSelection'];
  for (const n of namespaces) {
    const value: Record<string, Object> | null = asRecord(n.value);
    if (value === null) {
      continue;
    }
    const spots: Array<[string[], Record<string, Object>]> = [];
    const rootPath: string[] = [];
    spots.push([rootPath, value]);
    for (const k of nestedKeys) {
      const sub: Record<string, Object> | null = asRecord(value[k]);
      if (sub !== null) {
        spots.push([[k], sub]);
      }
    }
    for (const spot of spots) {
      const rec: Record<string, Object> = spot[1];
      if (rec['provider'] === current.provider && rec['model'] === current.model) {
        found.push({ ns: n.ns, path: spot[0], revision: n.revision });
      }
    }
  }
  if (found.length === 1) {
    return found[0];
  }
  const named: DefaultTarget[] = found.filter(
    (t: DefaultTarget) => t.ns.toLowerCase().indexOf('model') >= 0);
  return named.length === 1 ? named[0] : null;
}

@Entry
@Component
struct ChannelsPage {
  @State showDrawer: boolean = false;
  @State channels: Channel[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  /** 保存后要提醒配 Key 的渠道 id；空 = 不显示。 */
  @State keyNoticeId: string = '';
  @State defaultModel: ModelSelection | null = null;
  @State defaultKnown: boolean = false;
  @State pickerOpen: boolean = false;
  @State pickerRows: PickerRow[] = [];
  @State settingDefault: boolean = false;
  /** 表单模式：'' 列表，'new' 新建，其余为编辑中的渠道 id。 */
  @State formMode: string = '';
  @State formName: string = '';
  @State formProtocol: string = 'openai-completions';
  @State formBaseUrl: string = '';
  @State formApiKey: string = '';
  @State draftModels: DraftModel[] = [];
  @State manualModelId: string = '';
  @State discovering: boolean = false;
  @State saving: boolean = false;
  @State busyId: string = '';
  @State epoch: number = 0;
  private client: ApiClient | null = null;
  private revision: string = '';
  private llmGroups: LlmModelGroup[] = [];
  private llmProviders: LlmProvider[] = [];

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
    const problems: string[] = [];
    try {
      const info: ChannelsInfo = await this.client.getChannels();
      this.channels = info.channels;
      this.revision = info.revision;
    } catch (e) {
      problems.push(T('couldn_t_read_the_channel_list') + errText(e as Object));
    }
    try {
      this.defaultModel = await this.client.getDefaultModel();
      this.defaultKnown = true;
    } catch (e) {
      this.defaultKnown = false;
      problems.push(T('couldn_t_read_the_default_model') + errText(e as Object));
    }
    try {
      this.llmGroups = await this.client.getLlmModels();
    } catch (e) {
      this.llmGroups = [];
    }
    try {
      this.llmProviders = await this.client.getLlmProviders();
    } catch (e) {
      this.llmProviders = [];
    }
    this.errorText = problems.join('\n');
    this.rebuildPicker();
    this.loading = false;
    this.epoch += 1;
  }

  private rebuildPicker(): void {
    const rows: PickerRow[] = [];
    const seen: string[] = [];
    const push = (provider: string, providerName: string, modelId: string, modelName: string): void => {
      const key: string = provider + '\n' + modelId;
      if (seen.indexOf(key) >= 0) {
        return;
      }
      seen.push(key);
      rows.push({
        key: key, provider: provider, providerName: providerName, modelId: modelId, modelName: modelName,
        isDefault: this.defaultModel !== null && this.defaultModel.provider === provider &&
          this.defaultModel.model === modelId
      });
    };
    for (const g of this.llmGroups) {
      for (const m of g.models) {
        push(g.provider, g.displayName, m.id, m.name);
      }
    }
    if (rows.length === 0) {
      // /llm/models 读不到时用渠道清单兜底，至少能看到各渠道的模型。
      for (const ch of this.channels) {
        for (const m of ch.models) {
          push(ch.id, ch.name, m.id, m.name);
        }
      }
    }
    this.pickerRows = rows;
  }

  private defaultText(): string {
    if (!this.defaultKnown) {
      return T('failed_to_read_see_the_message_above');
    }
    if (this.defaultModel === null) {
      return T('the_host_has_no_global_default_new');
    }
    const providerName: string = this.providerNameOf(this.defaultModel.provider);
    return `${providerName} · ${this.defaultModel.model}`;
  }

  private providerNameOf(provider: string): string {
    for (const p of this.llmProviders) {
      if (p.provider === provider) {
        return p.displayName;
      }
    }
    for (const g of this.llmGroups) {
      if (g.provider === provider) {
        return g.displayName;
      }
    }
    for (const ch of this.channels) {
      if (ch.id === provider) {
        return ch.name;
      }
    }
    return provider;
  }

  /* ── 默认模型写入 ─────────────────────────────────────────────────────── */

  async pickDefault(row: PickerRow): Promise<void> {
    if (!this.client || this.settingDefault || row.isDefault) {
      return;
    }
    if (this.defaultModel === null) {
      promptAction.showToast({ message: T('the_host_has_no_global_default_so') });
      return;
    }
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('set_as_default_model'),
        message: TF('change_the_global_default_model_to', row.providerName, row.modelId),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('set_as_default'), color: '#2F6FEB' }
        ]
      });
      ok = res.index === 1;
    } catch (e) {
      ok = false;
    }
    if (!ok) {
      return;
    }
    const previous: ModelSelection = this.defaultModel;
    this.settingDefault = true;
    try {
      const settings: HostSettingsInfo = await this.client.getHostSettings();
      if (!settings.writable) {
        promptAction.showToast({ message: T('this_hosts_settings_aren_t_writable') });
        return;
      }
      const target: DefaultTarget | null = findDefaultTarget(settings.namespaces, previous);
      if (target === null) {
        promptAction.showToast({
          message: T('couldn_t_confirm_where_the_host')
        });
        return;
      }
      const written: HostSettingsNamespace = await this.client.setHostSettings(target.ns, [
        [target.path.concat(['provider']), row.provider],
        [target.path.concat(['model']), row.modelId]
      ], target.revision);
      const after: ModelSelection | null = await this.client.getDefaultModel();
      if (after !== null && after.provider === row.provider && after.model === row.modelId) {
        this.defaultModel = after;
        this.rebuildPicker();
        this.epoch += 1;
        promptAction.showToast({ message: T('default_model_updated_applies_to_new') });
        return;
      }
      // 写进去了但宿主读回的默认没变：说明那一处不是真落点，恢复原值并如实报错。
      try {
        await this.client.setHostSettings(target.ns, [
          [target.path.concat(['provider']), previous.provider],
          [target.path.concat(['model']), previous.model]
        ], written.revision);
      } catch (e) {
        // 恢复也失败时不掩盖主结论，下面的提示会让用户去电脑上核对。
      }
      this.defaultModel = after;
      this.rebuildPicker();
      this.epoch += 1;
      promptAction.showToast({ message: T('the_default_model_read_back_by_the') });
    } catch (e) {
      if (e instanceof ApiError && e.code === 'settings-conflict') {
        promptAction.showToast({ message: T('the_default_model_was_just_changed') });
        await this.load();
      } else {
        promptAction.showToast({ message: errText(e as Object) });
      }
    } finally {
      this.settingDefault = false;
    }
  }

  /* ── 渠道表单 ─────────────────────────────────────────────────────────── */

  private openNew(): void {
    this.formMode = 'new';
    this.formName = '';
    this.formProtocol = 'openai-completions';
    this.formBaseUrl = '';
    this.formApiKey = '';
    this.draftModels = [];
    this.manualModelId = '';
    this.keyNoticeId = '';
  }

  private openEdit(ch: Channel): void {
    this.formMode = ch.id;
    this.formName = ch.name;
    this.formProtocol = ch.protocol ? ch.protocol : 'openai-completions';
    this.formBaseUrl = ch.baseUrl ? ch.baseUrl : '';
    this.formApiKey = '';
    this.draftModels = ch.models.map((m: ChannelModel) => this.draftOf(m, true));
    this.manualModelId = '';
    this.keyNoticeId = '';
  }

  private draftOf(m: ChannelModel, checked: boolean): DraftModel {
    return {
      key: m.id, id: m.id, name: m.name, checked: checked,
      contextText: m.contextWindow !== undefined ? String(m.contextWindow) : '',
      maxText: m.maxTokens !== undefined ? String(m.maxTokens) : '',
      vision: m.vision === true, expanded: false
    };
  }

  private touchDrafts(): void {
    this.draftModels = this.draftModels.slice();
    this.epoch += 1;
  }

  private formProblem(): string {
    if (!this.formName.trim()) {
      return T('enter_a_channel_name');
    }
    if (this.formName.trim().length > 60) {
      return T('channel_name_can_be_at_most_60');
    }
    const url: string = this.formBaseUrl.trim();
    if (!url) {
      return T('enter_the_channel_url_baseurl');
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return T('channel_url_must_start_with_http_or');
    }
    if (this.formMode === 'new' && !this.formApiKey.trim()) {
      return T('api_key_required_for_a_new_channel');
    }
    return '';
  }

  async discover(): Promise<void> {
    if (!this.client || this.discovering) {
      return;
    }
    // 拉取清单不需要名称，但地址必须先对。
    const url: string = this.formBaseUrl.trim();
    if (!url) {
      promptAction.showToast({ message: T('fill_in_the_channel_url_baseurl') });
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      promptAction.showToast({ message: T('channel_url_must_start_with_http_or') });
      return;
    }
    this.discovering = true;
    try {
      const editingId: string = this.formMode === 'new' ? '' : this.formMode;
      const found: DiscoverResult = await this.client.discoverChannel(
        editingId, this.formProtocol, this.formBaseUrl.trim());
      if (found.baseUrl && found.baseUrl !== this.formBaseUrl.trim()) {
        this.formBaseUrl = found.baseUrl;
        promptAction.showToast({ message: T('url_updated_to_the_one_that_worked') });
      }
      const byId: Record<string, DraftModel> = {};
      for (const d of this.draftModels) {
        byId[d.id] = d;
      }
      let added: number = 0;
      for (const m of found.models) {
        const old: DraftModel | undefined = byId[m.id];
        if (old !== undefined) {
          if (!old.contextText && m.contextWindow !== undefined) {
            old.contextText = String(m.contextWindow);
          }
          if (!old.maxText && m.maxTokens !== undefined) {
            old.maxText = String(m.maxTokens);
          }
          if (m.vision === true) {
            old.vision = true;
          }
        } else {
          const draft: DraftModel = this.draftOf(m, this.formMode === 'new');
          this.draftModels.push(draft);
          byId[m.id] = draft;
          added += 1;
        }
      }
      this.touchDrafts();
      promptAction.showToast({
        message: found.models.length === 0 ? T('this_url_returned_no_model_list_you') :
          TF('fetched_models_tick_the_ones_to_keep', found.models.length, added > 0 ? TF('new', added) : '')
      });
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
    } finally {
      this.discovering = false;
    }
  }

  private addManualModel(): void {
    const id: string = this.manualModelId.trim();
    if (!id) {
      promptAction.showToast({ message: T('enter_a_model_id') });
      return;
    }
    if (this.draftModels.some((d: DraftModel) => d.id === id)) {
      promptAction.showToast({ message: T('this_model_is_already_in_the_list') });
      return;
    }
    this.draftModels.push(this.draftOf({ id: id, name: id }, true));
    this.manualModelId = '';
    this.touchDrafts();
  }

  async save(): Promise<void> {
    if (!this.client || this.saving) {
      return;
    }
    const problem: string = this.formProblem();
    if (problem) {
      promptAction.showToast({ message: problem });
      return;
    }
    // 手输了模型 ID 还没点「添加」就直接保存时自动并入，避免保存成功却没带上新模型。
    const manualId: string = this.manualModelId.trim();
    if (manualId && !this.draftModels.some((d: DraftModel) => d.id === manualId)) {
      this.draftModels.push(this.draftOf({ id: manualId, name: manualId }, true));
      this.manualModelId = '';
      this.touchDrafts();
    }
    const checked: DraftModel[] = this.draftModels.filter((d: DraftModel) => d.checked);
    if (checked.length === 0) {
      promptAction.showToast({ message: T('tick_at_least_1_model_fetch_the') });
      return;
    }
    if (checked.length > 200) {
      promptAction.showToast({ message: T('at_most_200_models_untick_some') });
      return;
    }
    const models: ChannelModel[] = [];
    for (const d of checked) {
      const model: ChannelModel = { id: d.id, name: d.name };
      const ctxText: string = d.contextText.trim();
      if (ctxText) {
        const n: number = Number(ctxText);
        if (isNaN(n) || n <= 0) {
          promptAction.showToast({ message: TF('context_length_of_model_must_be_a', d.id) });
          return;
        }
        model.contextWindow = Math.trunc(n);
      }
      const maxText: string = d.maxText.trim();
      if (maxText) {
        const n: number = Number(maxText);
        if (isNaN(n) || n <= 0) {
          promptAction.showToast({ message: TF('max_output_of_model_must_be_a', d.id) });
          return;
        }
        model.maxTokens = Math.trunc(n);
      }
      if (d.vision) {
        model.vision = true;
      }
      models.push(model);
    }
    this.saving = true;
    try {
      const apiKey: string = this.formApiKey.trim();
      const saved: Channel = await this.client.saveChannel({
        id: this.formMode === 'new' ? undefined : this.formMode,
        name: this.formName.trim(),
        protocol: this.formProtocol,
        baseUrl: this.formBaseUrl.trim(),
        models: models,
        apiKey: apiKey ? apiKey : undefined
      });
      this.formMode = '';
      this.formApiKey = '';
      // 带了 Key 就已写入宿主凭据库，不再提示去电脑配；只有宿主回 keySet=false 才提示。
      this.keyNoticeId = saved.keySet === false ? saved.id : '';
      await this.load();
      promptAction.showToast({
        message: this.keyNoticeId ? T('channel_saved_one_more_step_set_the') : T('channel_saved')
      });
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
    } finally {
      this.saving = false;
    }
  }

  async remove(ch: Channel): Promise<void> {
    if (!this.client || this.busyId) {
      return;
    }
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('delete_channel_2'),
        message: TF('delete_custom_channel_its_models', ch.name, ch.id, ch.models.length),
        buttons: [
          { text: T('cancel'), color: '#7A7D83' },
          { text: T('delete'), color: '#D64545' }
        ]
      });
      ok = res.index === 1;
    } catch (e) {
      ok = false;
    }
    if (!ok) {
      return;
    }
    this.busyId = ch.id;
    try {
      await this.client.deleteChannel(ch.id);
      if (this.keyNoticeId === ch.id) {
        this.keyNoticeId = '';
      }
      await this.load();
      promptAction.showToast({ message: T('channel_deleted') });
    } catch (e) {
      promptAction.showToast({ message: errText(e as Object) });
    } finally {
      this.busyId = '';
    }
  }

  /* ── 界面 ─────────────────────────────────────────────────────────────── */

  @Builder
  header(title: string) {
    Row() {
      NavMenuButton({ onTap: () => { this.showDrawer = true; } })
      Text('‹')
        .fontSize(28)
        .fontColor($r('app.color.text_primary'))
        .width(Size.ICON_HIT)
        .height(Size.ICON_HIT)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          if (this.formMode) {
            this.formMode = '';
          } else {
            router.back();
          }
        })
      Text(title)
        .fontSize(FontSize.HEADER)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
      if (!this.formMode) {
        Text(T('refresh'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            void this.load();
          })
      }
    }
    .width('100%')
    .height(Size.HEADER)
    .padding({ left: Space.XS, right: Space.S })
  }

  @Builder
  keyNotice(channelId: string) {
    Column() {
      Text(T('one_more_step_set_an_api_key_for'))
        .fontSize(FontSize.ROW)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.warning'))
        .width('100%')
      Text(TF('saving_doesn_t_take_a_key_the_host', keyEnvOf(channelId)) +
        T('set_this_name_to_your_api_key_in'))
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: Space.XS })
      Row() {
        Text(keyEnvOf(channelId))
          .fontSize(FontSize.COMPACT)
          .fontFamily(MONO_FONT)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(T('copy_variable_name'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            copyText(keyEnvOf(channelId), T('env_variable_name_copied'));
          })
        Text(T('copy_command'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            copyText(TF('export_yourapikey', keyEnvOf(channelId)), T('command_copied_replace_yourapikey'));
          })
      }
      .width('100%')
      .margin({ top: Space.XS })
    }
    .width('100%')
    .padding(Space.M)
    .backgroundColor($r('app.color.warning_surface'))
    .borderRadius(Radius.GROUP)
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
  }

  @Builder
  channelRow(ch: Channel) {
    Column() {
      Row() {
        Column() {
          Text(ch.name)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.channelSub(ch))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: Space.XXS })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Text(ch.source === 'custom' ? T('custom') : T('external_read_only'))
          .fontSize(FontSize.CAPTION)
          .fontColor(ch.source === 'custom' ? $r('app.color.accent') : $r('app.color.text_tertiary'))
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CHIP)
          .padding({ left: Space.S, right: Space.S, top: 2, bottom: 2 })
      }
      .width('100%')
      if (ch.source === 'custom' && ch.keySet === false) {
        Text(TF('this_channel_has_no_key_yet_set_on', keyEnvOf(ch.id)))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.warning'))
          .width('100%')
          .margin({ top: Space.XS })
      }
      if (ch.source === 'custom') {
        Row() {
          Text(T('edit_2'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding({ right: Space.L, top: Space.S, bottom: Space.XS })
            .onClick(() => {
              this.openEdit(ch);
            })
          Text(T('copy_key_variable_name'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding({ right: Space.L, top: Space.S, bottom: Space.XS })
            .onClick(() => {
              copyText(keyEnvOf(ch.id), T('env_variable_name_copied'));
            })
          Text(this.busyId === ch.id ? T('deleting') : T('delete'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.danger'))
            .padding({ top: Space.S, bottom: Space.XS })
            .onClick(() => {
              void this.remove(ch);
            })
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
    .opacity(this.busyId === ch.id ? 0.5 : 1)
  }

  private channelSub(ch: Channel): string {
    const parts: string[] = [ch.id, TF('models', ch.models.length)];
    if (ch.protocol) {
      parts.push(protocolLabel(ch.protocol));
    }
    if (ch.baseUrl) {
      parts.push(ch.baseUrl);
    }
    if (ch.source !== 'custom' && ch.active === false) {
      parts.push(T('not_applied'));
    }
    if (ch.source === 'custom' && ch.keySet === true) {
      parts.push(T('key_set'));
    }
    return parts.join(' · ');
  }

  @Builder
  listBody() {
    Column() {
      if (this.errorText) {
        Text(this.errorText)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.danger'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
      }
      if (this.keyNoticeId) {
        this.keyNotice(this.keyNoticeId)
      }

      // 默认模型
      Text(T('default_model'))
        .fontSize(FontSize.TITLE)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.L, bottom: Space.XS })
      Row() {
        Column() {
          Text(this.defaultText())
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(T('new_sessions_use_this_model_switch'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: Space.XXS })
          // 1.1.1 合规：建议在宿主上使用已通过国家生成式 AI 服务备案的大模型
          Text(T('model_filed_hint'))
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: Space.XXS })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Text(this.pickerOpen ? T('collapse') : T('change'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.pickerOpen = !this.pickerOpen;
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
      if (this.pickerOpen) {
        if (this.pickerRows.length === 0) {
          Text(T('no_models_to_choose_from_make_sure'))
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
        }
        ForEach(this.pickerRows, (row: PickerRow) => {
          Row() {
            Column() {
              Text(row.modelName === row.modelId ? row.modelId : `${row.modelName}（${row.modelId}）`)
                .fontSize(FontSize.ROW)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(row.providerName)
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_tertiary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            if (row.isDefault) {
              Text(T('current_default'))
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.accent'))
            }
          }
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
          .opacity(this.settingDefault ? 0.5 : 1)
          .onClick(() => {
            void this.pickDefault(row);
          })
        }, (row: PickerRow) => `${row.key}:${row.isDefault}:${this.epoch}`)
      }

      // 渠道清单
      Row() {
        Text(T('channel'))
          .fontSize(FontSize.TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text(T('new_channel_2'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.openNew();
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.L, bottom: Space.XS })
      if (this.loading && this.channels.length === 0) {
        LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary')).margin({ top: 32 })
      } else if (this.channels.length === 0) {
        Text(T('this_host_has_no_channels_yet_tap'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      }
      ForEach(this.channels, (ch: Channel) => {
        Column() {
          this.channelRow(ch)
          Divider().color($r('app.color.divider')).margin({ left: Space.PAGE })
        }
        .width('100%')
      }, (ch: Channel) => `${ch.id}:${ch.source}:${ch.models.length}:${ch.keySet === true}:${this.epoch}`)
      Text(T('external_channels_come_from_other'))
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.XXL })
    }
    .width('100%')
  }

  @Builder
  draftRow(d: DraftModel) {
    Column() {
      Row() {
        Text(d.checked ? '✓' : '')
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_on_accent'))
          .width(22)
          .height(22)
          .textAlign(TextAlign.Center)
          .backgroundColor(d.checked ? $r('app.color.accent') : $r('app.color.field'))
          .borderRadius(Radius.BADGE)
          .onClick(() => {
            d.checked = !d.checked;
            this.touchDrafts();
          })
        Column() {
          Text(d.name === d.id ? d.id : `${d.name}（${d.id}）`)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (d.contextText || d.maxText || d.vision) {
            Text(this.draftSub(d))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .margin({ left: Space.S })
        Text(d.expanded ? T('collapse') : T('capabilities'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            d.expanded = !d.expanded;
            this.touchDrafts();
          })
      }
      .width('100%')
      if (d.expanded) {
        Column() {
          Row() {
            Text(T('context_length'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary'))
              .width(84)
            TextInput({ placeholder: T('empty_host_default'), text: d.contextText })
              .type(InputType.Number)
              .layoutWeight(1)
              .height(Size.INLINE)
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .onChange((v: string) => {
                d.contextText = v;
              })
          }
          .width('100%')
          .margin({ top: Space.S })
          Row() {
            Text(T('max_output'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary'))
              .width(84)
            TextInput({ placeholder: T('empty_host_default'), text: d.maxText })
              .type(InputType.Number)
              .layoutWeight(1)
              .height(Size.INLINE)
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .onChange((v: string) => {
                d.maxText = v;
              })
          }
          .width('100%')
          .margin({ top: Space.S })
          Row() {
            Text(T('supports_image_input_vision'))
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary'))
              .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: d.vision })
              .selectedColor($r('app.color.accent'))
              .onChange((on: boolean) => {
                d.vision = on;
                this.touchDrafts();
              })
          }
          .width('100%')
          .margin({ top: Space.S })
        }
        .width('100%')
        .padding({ left: 30 })
      }
    }
    .width('100%')
    .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
  }

  private draftSub(d: DraftModel): string {
    const parts: string[] = [];
    if (d.contextText) {
      parts.push(TF('context', d.contextText));
    }
    if (d.maxText) {
      parts.push(TF('max_output_2', d.maxText));
    }
    if (d.vision) {
      parts.push(T('images'));
    }
    return parts.join(' · ');
  }

  @Builder
  formBody() {
    Column() {
      Text(T('channel_name'))
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
      TextInput({ placeholder: T('e_g_my_relay'), text: this.formName })
        .height(Size.INLINE)
        .backgroundColor($r('app.color.field'))
        .borderRadius(Radius.CONTROL)
        .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS })
        .onChange((v: string) => {
          this.formName = v;
        })
      if (this.formMode !== 'new') {
        Text(TF('channel_id_editing_doesn_t_change', this.formMode, keyEnvOf(this.formMode)))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.XS })
      }

      Text(T('protocol'))
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(protocols(), (p: ProtocolChoice) => {
          Text(p.label)
            .fontSize(FontSize.SECTION)
            .fontColor(this.formProtocol === p.id ? $r('app.color.text_on_accent') :
              $r('app.color.text_primary'))
            .backgroundColor(this.formProtocol === p.id ? $r('app.color.accent') : $r('app.color.field'))
            .borderRadius(Radius.CHIP)
            .padding({ left: Space.M, right: Space.M, top: 4, bottom: 4 })
            .margin({ right: Space.S, top: Space.XS })
            .onClick(() => {
              this.formProtocol = p.id;
            })
        }, (p: ProtocolChoice) => `${p.id}:${this.formProtocol}`)
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE })

      Text(T('channel_url_baseurl'))
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
      TextInput({ placeholder: 'https://api.example.com', text: this.formBaseUrl })
        .type(InputType.URL)
        .height(Size.INLINE)
        .backgroundColor($r('app.color.field'))
        .borderRadius(Radius.CONTROL)
        .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS })
        .onChange((v: string) => {
          this.formBaseUrl = v;
        })
      Text(T('no_need_to_add_v1_to_openai_style'))
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.XS })

      Text('API Key')
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
      TextInput({
        placeholder: this.formMode === 'new' ? T('api_key_required_placeholder') :
          T('api_key_leave_empty_to_keep'),
        text: this.formApiKey
      })
        .type(InputType.Password)
        .height(Size.INLINE)
        .backgroundColor($r('app.color.field'))
        .borderRadius(Radius.CONTROL)
        .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS })
        .onChange((v: string) => {
          this.formApiKey = v;
        })
      Text(T('api_key_written_to_host_vault'))
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.XS })

      Row() {
        Text(this.discovering ? T('fetching') : T('fetch_model_list'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_on_accent'))
          .backgroundColor($r('app.color.accent'))
          .borderRadius(Radius.CONTROL)
          .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
          .opacity(this.discovering ? 0.5 : 1)
          .onClick(() => {
            void this.discover();
          })
        Text(TF('models_selected', this.draftModels.filter((d: DraftModel) => d.checked).length, this.draftModels.length))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: Space.M })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })

      ForEach(this.draftModels, (d: DraftModel) => {
        Column() {
          this.draftRow(d)
          Divider().color($r('app.color.divider')).margin({ left: Space.PAGE })
        }
        .width('100%')
      }, (d: DraftModel) => `${d.key}:${d.checked}:${d.expanded}:${d.vision}:${this.epoch}`)

      Row() {
        TextInput({ placeholder: T('add_model_id_manually'), text: this.manualModelId })
          .layoutWeight(1)
          .height(Size.INLINE)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .onChange((v: string) => {
            this.manualModelId = v;
          })
        Text(T('add'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.addManualModel();
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })

      Text(T('api_key_written_to_host_vault'))
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })

      Row() {
        Text(T('cancel'))
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .textAlign(TextAlign.Center)
          .layoutWeight(1)
          .padding({ top: Space.M, bottom: Space.M })
          .onClick(() => {
            this.formMode = '';
          })
        Text(this.saving ? T('saving_2') : T('save_channel'))
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.text_on_accent'))
          .backgroundColor($r('app.color.accent'))
          .borderRadius(Radius.CONTROL)
          .textAlign(TextAlign.Center)
          .layoutWeight(1)
          .margin({ left: Space.M })
          .padding({ top: Space.M, bottom: Space.M })
          .opacity(this.saving ? 0.5 : 1)
          .onClick(() => {
            void this.save();
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.L, bottom: Space.XXL })
    }
    .width('100%')
  }

  build() {
    Stack() {
    Column() {
      this.header(this.formMode === '' ? T('model_channels') : (this.formMode === 'new' ? T('new_channel') : T('edit_channel')))
      Scroll() {
        if (this.formMode) {
          this.formBody()
        } else {
          this.listBody()
        }
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/ChannelsPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
