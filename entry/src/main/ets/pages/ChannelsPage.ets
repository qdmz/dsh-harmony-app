/**
 * 模型渠道管理：看这台宿主的渠道，增删改「本机自建」那一类，并设全局默认模型。
 *
 * 契约（宿主 lib/mobile/channels.js、host-settings.js）：
 *  - 读  GET  /channels → { channels:[{ id, source, name, active?, protocol?, baseUrl?, models, keySet? }] }
 *        source='custom' 可编辑/删除，'external' 是别的插件提供的、只读。
 *  - 取  POST /channels/discover { id?, protocol, baseUrl } → { baseUrl, models }
 *        baseUrl 是问通的那个（OpenAI 系可能被补了 /v1），保存要写它。
 *  - 写  POST /channels/save { id?, name, protocol, baseUrl, models }（不带 id 新建）
 *        POST /channels/delete { id }
 *        保存不收 API Key：宿主把 profile 的 apiKeyEnv 写成 OFM_<ID>_KEY，
 *        Key 须在电脑上按这个名字另设，没设之前这条渠道对话会鉴权失败——保存后明确提示并给复制。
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

interface ProtocolChoice {
  id: string;
  label: string;
}

function protocols(): ProtocolChoice[] {
  return [
    { id: 'openai-completions', label: 'OpenAI 兼容' },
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
      return base + '。请在电脑上把 DSH 与移动端插件升级到最新后重试；升级前这里只能查看。';
    }
    if (e.httpStatus === 400) {
      return base + '。若一直如此，可能是这台宿主的 settings / llm 服务未启用，请在电脑上确认 DSH 已完整启动。';
    }
    return base;
  }
  return '操作失败：' + (e as Error).message;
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
      problems.push('渠道清单读取失败：' + errText(e as Object));
    }
    try {
      this.defaultModel = await this.client.getDefaultModel();
      this.defaultKnown = true;
    } catch (e) {
      this.defaultKnown = false;
      problems.push('默认模型读取失败：' + errText(e as Object));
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
      return '读取失败（见上方提示）';
    }
    if (this.defaultModel === null) {
      return '宿主未设置全局默认（新会话用宿主自己的落点）';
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
      promptAction.showToast({ message: '宿主当前没有全局默认，手机上无法确认写入落点，请先在电脑上设一次默认模型' });
      return;
    }
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: '设为默认模型',
        message: `把全局默认模型改为 ${row.providerName} · ${row.modelId}？\n之后新建的会话会用它，已有会话不受影响。`,
        buttons: [
          { text: '取消', color: '#7A7D83' },
          { text: '设为默认', color: '#2F6FEB' }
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
        promptAction.showToast({ message: '这台宿主的设置当前不可写，只能查看默认模型' });
        return;
      }
      const target: DefaultTarget | null = findDefaultTarget(settings.namespaces, previous);
      if (target === null) {
        promptAction.showToast({
          message: '没能在宿主设置里确认默认模型的存放位置，为避免写错配置，这里只读；请在电脑上改默认模型'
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
        promptAction.showToast({ message: '默认模型已更新，新会话生效' });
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
      promptAction.showToast({ message: '写入后宿主读回的默认模型没有变化，已尝试恢复原值，请在电脑上核对默认模型' });
    } catch (e) {
      if (e instanceof ApiError && e.code === 'settings-conflict') {
        promptAction.showToast({ message: '默认模型刚在别处被改过，已刷新，请再选一次' });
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
    this.draftModels = [];
    this.manualModelId = '';
    this.keyNoticeId = '';
  }

  private openEdit(ch: Channel): void {
    this.formMode = ch.id;
    this.formName = ch.name;
    this.formProtocol = ch.protocol ? ch.protocol : 'openai-completions';
    this.formBaseUrl = ch.baseUrl ? ch.baseUrl : '';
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
      return '请填写渠道名称';
    }
    if (this.formName.trim().length > 60) {
      return '渠道名称最多 60 字';
    }
    const url: string = this.formBaseUrl.trim();
    if (!url) {
      return '请填写渠道地址（baseUrl）';
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return '渠道地址需要以 http:// 或 https:// 开头';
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
      promptAction.showToast({ message: '请先填写渠道地址（baseUrl）' });
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      promptAction.showToast({ message: '渠道地址需要以 http:// 或 https:// 开头' });
      return;
    }
    this.discovering = true;
    try {
      const editingId: string = this.formMode === 'new' ? '' : this.formMode;
      const found: DiscoverResult = await this.client.discoverChannel(
        editingId, this.formProtocol, this.formBaseUrl.trim());
      if (found.baseUrl && found.baseUrl !== this.formBaseUrl.trim()) {
        this.formBaseUrl = found.baseUrl;
        promptAction.showToast({ message: '地址已按问通的那个更新（含 /v1）' });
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
        message: found.models.length === 0 ? '这个地址没有返回模型清单，可以手动添加模型 id' :
          `拉到 ${found.models.length} 个模型${added > 0 ? `，新增 ${added} 个` : ''}，勾选要保留的`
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
      promptAction.showToast({ message: '请填写模型 id' });
      return;
    }
    if (this.draftModels.some((d: DraftModel) => d.id === id)) {
      promptAction.showToast({ message: '这个模型已经在清单里了' });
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
    const checked: DraftModel[] = this.draftModels.filter((d: DraftModel) => d.checked);
    if (checked.length === 0) {
      promptAction.showToast({ message: '至少勾选 1 个模型（可先拉取模型清单或手动添加）' });
      return;
    }
    if (checked.length > 200) {
      promptAction.showToast({ message: '模型最多 200 个，请取消勾选一些' });
      return;
    }
    const models: ChannelModel[] = [];
    for (const d of checked) {
      const model: ChannelModel = { id: d.id, name: d.name };
      const ctxText: string = d.contextText.trim();
      if (ctxText) {
        const n: number = Number(ctxText);
        if (isNaN(n) || n <= 0) {
          promptAction.showToast({ message: `模型 ${d.id} 的上下文长度要填正整数，或留空` });
          return;
        }
        model.contextWindow = Math.trunc(n);
      }
      const maxText: string = d.maxText.trim();
      if (maxText) {
        const n: number = Number(maxText);
        if (isNaN(n) || n <= 0) {
          promptAction.showToast({ message: `模型 ${d.id} 的最大输出要填正整数，或留空` });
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
      const saved: Channel = await this.client.saveChannel({
        id: this.formMode === 'new' ? undefined : this.formMode,
        name: this.formName.trim(),
        protocol: this.formProtocol,
        baseUrl: this.formBaseUrl.trim(),
        models: models
      });
      this.formMode = '';
      this.keyNoticeId = saved.id;
      await this.load();
      promptAction.showToast({ message: '渠道已保存，还差一步：在电脑上配 Key（见页面提示）' });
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
        title: '删除渠道',
        message: `删除自建渠道「${ch.name}」（${ch.id}）？\n这条渠道下的 ${ch.models.length} 个模型将从模型清单里消失，正在用它的会话会受影响。`,
        buttons: [
          { text: '取消', color: '#7A7D83' },
          { text: '删除', color: '#D64545' }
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
      promptAction.showToast({ message: '渠道已删除' });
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
        Text('刷新')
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
      Text('还差一步：在电脑上给这条渠道配 API Key')
        .fontSize(FontSize.ROW)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.warning'))
        .width('100%')
      Text(`保存不收 Key。宿主会按环境变量 ${keyEnvOf(channelId)} 取这条渠道的 Key，` +
        '请在电脑上 DSH 的凭据 / 环境变量里把这个名字设成你的 API Key。不配的话，用这条渠道对话会鉴权失败。')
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
        Text('复制变量名')
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            copyText(keyEnvOf(channelId), '环境变量名已复制');
          })
        Text('复制命令')
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            copyText(`export ${keyEnvOf(channelId)}=你的APIKey`, '命令已复制，把「你的APIKey」换成真 Key');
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
        Text(ch.source === 'custom' ? '自建' : '外部只读')
          .fontSize(FontSize.CAPTION)
          .fontColor(ch.source === 'custom' ? $r('app.color.accent') : $r('app.color.text_tertiary'))
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CHIP)
          .padding({ left: Space.S, right: Space.S, top: 2, bottom: 2 })
      }
      .width('100%')
      if (ch.source === 'custom' && ch.keySet === false) {
        Text(`这条渠道还没配 Key：在电脑上设置 ${keyEnvOf(ch.id)}，否则对话会鉴权失败`)
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.warning'))
          .width('100%')
          .margin({ top: Space.XS })
      }
      if (ch.source === 'custom') {
        Row() {
          Text('编辑')
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding({ right: Space.L, top: Space.S, bottom: Space.XS })
            .onClick(() => {
              this.openEdit(ch);
            })
          Text('复制 Key 变量名')
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding({ right: Space.L, top: Space.S, bottom: Space.XS })
            .onClick(() => {
              copyText(keyEnvOf(ch.id), '环境变量名已复制');
            })
          Text(this.busyId === ch.id ? '删除中…' : '删除')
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
    const parts: string[] = [ch.id, `${ch.models.length} 个模型`];
    if (ch.protocol) {
      parts.push(protocolLabel(ch.protocol));
    }
    if (ch.baseUrl) {
      parts.push(ch.baseUrl);
    }
    if (ch.source !== 'custom' && ch.active === false) {
      parts.push('未生效');
    }
    if (ch.source === 'custom' && ch.keySet === true) {
      parts.push('Key 已配');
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
      Text('默认模型')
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
          Text('新会话会用这个模型；已有会话在对话页里单独切换')
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: Space.XXS })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Text(this.pickerOpen ? '收起' : '更换')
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
          Text('没有可选择的模型：先确认这台宿主已配好渠道，或在电脑上检查模型目录')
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
              Text('当前默认')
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
        Text('渠道')
          .fontSize(FontSize.TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
        Text('＋ 新建渠道')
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
        Text('这台宿主还没有渠道。点「新建渠道」加一条，或在电脑上先配好。')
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
      Text('外部渠道由别的插件或宿主提供，这里只读；要改请去电脑上对应的插件里改。')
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
        Text(d.expanded ? '收起' : '能力')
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
            Text('上下文长度')
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary'))
              .width(84)
            TextInput({ placeholder: '留空用宿主默认', text: d.contextText })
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
            Text('最大输出')
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_secondary'))
              .width(84)
            TextInput({ placeholder: '留空用宿主默认', text: d.maxText })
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
            Text('支持图片输入（vision）')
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
      parts.push(`上下文 ${d.contextText}`);
    }
    if (d.maxText) {
      parts.push(`最大输出 ${d.maxText}`);
    }
    if (d.vision) {
      parts.push('支持图片');
    }
    return parts.join(' · ');
  }

  @Builder
  formBody() {
    Column() {
      Text('渠道名称')
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S })
      TextInput({ placeholder: '例如：我的中转站', text: this.formName })
        .height(Size.INLINE)
        .backgroundColor($r('app.color.field'))
        .borderRadius(Radius.CONTROL)
        .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS })
        .onChange((v: string) => {
          this.formName = v;
        })
      if (this.formMode !== 'new') {
        Text(`渠道 id：${this.formMode}（编辑不改 id，Key 变量名 ${keyEnvOf(this.formMode)} 不变）`)
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.XS })
      }

      Text('协议')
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

      Text('渠道地址（baseUrl）')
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
      Text('OpenAI 系地址不用自己补 /v1，拉取清单时宿主会自动试；问通后地址会更新成实际用的那个。')
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.XS })

      Row() {
        Text(this.discovering ? '拉取中…' : '拉取模型清单')
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_on_accent'))
          .backgroundColor($r('app.color.accent'))
          .borderRadius(Radius.CONTROL)
          .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
          .opacity(this.discovering ? 0.5 : 1)
          .onClick(() => {
            void this.discover();
          })
        Text(`已勾选 ${this.draftModels.filter((d: DraftModel) => d.checked).length} / ${this.draftModels.length} 个模型`)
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
        TextInput({ placeholder: '手动添加模型 id', text: this.manualModelId })
          .layoutWeight(1)
          .height(Size.INLINE)
          .backgroundColor($r('app.color.field'))
          .borderRadius(Radius.CONTROL)
          .onChange((v: string) => {
            this.manualModelId = v;
          })
        Text('添加')
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            this.addManualModel();
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })

      Text('保存不收 API Key：保存后请在电脑上按提示的环境变量名配 Key，不配对话会鉴权失败。')
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.warning'))
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.M })

      Row() {
        Text('取消')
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
        Text(this.saving ? '保存中…' : '保存渠道')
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
    Column() {
      this.header(this.formMode === '' ? '模型渠道' : (this.formMode === 'new' ? '新建渠道' : '编辑渠道'))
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
    .backgroundColor($r('app.color.bg'))
  }
}
