/**
 * 用量统计（1.0.9 补齐，对齐安卓 StatsScreen）：时间范围切换、指标卡、每日堆叠柱、
 * token 构成、模型 / 会话排行、上下文构成、年度热力图、原始数据切换。
 *
 * 接口：GET /stats/overview?range=7d（安卓 Endpoints.statsOverview）。
 * 新插件一次回包 ranges 带齐各档，切换范围不用再请求；老插件没有 ranges 时按档单独取并缓存。
 * 与安卓的差异：环形图用等比横条 + 图例替代（ArkUI 无现成环形图组件），口径与排序一致；
 * 时间显示到分钟（安卓到秒）。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { ApiClient, API_PREFIX } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { ApiError } from '../common/Models';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { formatTime } from '../common/Util';
import { EmptyState, InfoBanner, PageHeader } from '../components/Ui';
import { T, TF } from '../common/I18n';
import { NavDrawerOverlay } from '../components/NavDrawer';

interface RangeItem {
  key: string;
  label: string;
}

interface DayRow {
  day: string;
  uncached: number;
  cacheRead: number;
  cacheWrite: number;
  output: number;
  requests: number;
  turns: number;
}

interface RankRow {
  name: string;
  value: number;
  sub: string;
}

interface SegRow {
  label: string;
  value: number;
  colorIndex: number;
}

interface HeatCell {
  day: string;
  tokens: number;
  level: number; // 0..4
}

interface OverviewData {
  uncached: number;
  cacheRead: number;
  cacheWrite: number;
  output: number;
  sessions: number;
  turns: number;
  steps: number;
  daysActive: number;
  llmMs: number;
  toolMs: number;
  activeMs: number;
  days: DayRow[];
  models: RankRow[];
  modelCount: number;
  topSessions: RankRow[];
  composition: SegRow[];
  compositionAt: number;
  heat: HeatCell[];
  untracked: number;
  history: number;
  generatedAt: number;
}

function ranges(): RangeItem[] {
  return [
    { key: 'today', label: T('st_today') },
    { key: 'yesterday', label: T('st_yesterday') },
    { key: '3d', label: T('st_3d') },
    { key: '7d', label: T('st_7d') },
    { key: '30d', label: T('st_30d') },
    { key: 'all', label: T('all') }
  ];
}

function numOf(o: Record<string, Object> | null, key: string): number {
  if (!o) {
    return 0;
  }
  const v: Object | undefined = o[key];
  return typeof v === 'number' ? v as number : 0;
}

function strOf(o: Record<string, Object> | null, key: string): string {
  if (!o) {
    return '';
  }
  const v: Object | undefined = o[key];
  return typeof v === 'string' ? v as string : '';
}

function objOf(o: Record<string, Object> | null, key: string): Record<string, Object> | null {
  if (!o) {
    return null;
  }
  const v: Object | undefined = o[key];
  return v !== undefined && v !== null && typeof v === 'object' && !Array.isArray(v) ?
    v as Record<string, Object> : null;
}

function arrOf(o: Record<string, Object> | null, key: string): Record<string, Object>[] {
  const out: Record<string, Object>[] = [];
  if (!o) {
    return out;
  }
  const v: Object | undefined = o[key];
  if (Array.isArray(v)) {
    for (const it of v as Object[]) {
      if (it !== null && typeof it === 'object' && !Array.isArray(it)) {
        out.push(it as Record<string, Object>);
      }
    }
  }
  return out;
}

/** 千分位分组（安卓 formatNumber）。 */
function formatNumber(n: number): string {
  const neg: boolean = n < 0;
  let s: string = String(Math.round(Math.abs(n)));
  let out: string = '';
  while (s.length > 3) {
    out = ',' + s.substring(s.length - 3) + out;
    s = s.substring(0, s.length - 3);
  }
  return (neg ? '-' : '') + s + out;
}

/** token 等大数：1,234 / 12.3K / 4.56M / 1.2B（安卓 formatCompact）。 */
function formatCompact(n: number): string {
  const a: number = Math.abs(n);
  if (a < 10000) {
    return formatNumber(n);
  }
  if (a < 1000000) {
    return (n / 1000).toFixed(1) + 'K';
  }
  if (a < 1000000000) {
    return (n / 1000000).toFixed(2) + 'M';
  }
  return (n / 1000000000).toFixed(2) + 'B';
}

/** 毫秒时长：850 ms / 12.3 秒 / 4 分 12 秒 / 3 小时 5 分（安卓 formatDuration）。 */
function formatDuration(ms: number): string {
  if (ms < 1000) {
    return Math.round(ms) + ' ms';
  }
  if (ms < 60000) {
    return TF('st_dur_sec', (ms / 1000).toFixed(1));
  }
  if (ms < 3600000) {
    return TF('st_dur_min', Math.floor(ms / 60000), Math.floor(ms / 1000) % 60);
  }
  return TF('st_dur_hour', Math.floor(ms / 3600000), Math.floor(ms / 60000) % 60);
}

function parseOverview(ov: Record<string, Object>): OverviewData {
  const kpi: Record<string, Object> | null = objOf(ov, 'kpi');
  const dayRows: DayRow[] = [];
  const rawDays: Record<string, Object>[] = arrOf(ov, 'days');
  const start: number = rawDays.length > 31 ? rawDays.length - 31 : 0;
  for (let i = start; i < rawDays.length; i++) {
    const d: Record<string, Object> = rawDays[i];
    const row: DayRow = {
      day: strOf(d, 'day'),
      uncached: numOf(d, 'uncachedInputTokens'),
      cacheRead: numOf(d, 'cacheReadTokens'),
      cacheWrite: numOf(d, 'cacheWriteTokens'),
      output: numOf(d, 'outputTokens'),
      requests: numOf(d, 'requests'),
      turns: numOf(d, 'turns')
    };
    dayRows.push(row);
  }
  const rawModels: Record<string, Object>[] = arrOf(ov, 'models');
  const models: RankRow[] = [];
  for (let i = 0; i < rawModels.length && i < 12; i++) {
    const m: Record<string, Object> = rawModels[i];
    let name: string = strOf(m, 'modelName');
    if (!name) {
      name = strOf(m, 'model');
    }
    if (!name) {
      name = T('st_unknown_model');
    }
    const parts: string[] = [];
    let provider: string = strOf(m, 'providerName');
    if (!provider) {
      provider = strOf(m, 'provider');
    }
    if (provider) {
      parts.push(provider);
    }
    parts.push(TF('st_req_count', formatNumber(numOf(m, 'requests'))));
    parts.push(TF('st_turns_count', formatNumber(numOf(m, 'turns'))));
    const lastAt: number = numOf(m, 'lastAt');
    if (lastAt > 0) {
      parts.push(TF('st_last', formatTime(lastAt)));
    }
    const row: RankRow = { name: name, value: numOf(m, 'billedTokens'), sub: parts.join(' · ') };
    models.push(row);
  }
  const rawSessions: Record<string, Object>[] = arrOf(ov, 'sessions');
  rawSessions.sort((a: Record<string, Object>, b: Record<string, Object>) =>
    numOf(b, 'billedTokens') - numOf(a, 'billedTokens'));
  const topSessions: RankRow[] = [];
  for (let i = 0; i < rawSessions.length && i < 10; i++) {
    const s: Record<string, Object> = rawSessions[i];
    let title: string = strOf(s, 'title');
    if (!title) {
      title = strOf(s, 'sessionId').substring(0, 16);
    }
    const parts: string[] = [TF('st_turns_count', formatNumber(numOf(s, 'turns')))];
    const lastAt: number = numOf(s, 'lastAt');
    if (lastAt > 0) {
      parts.push(formatTime(lastAt));
    }
    const cwd: string = strOf(s, 'cwd');
    if (cwd) {
      const at: number = cwd.lastIndexOf('/');
      parts.push(at >= 0 ? cwd.substring(at + 1) : cwd);
    }
    const row: RankRow = { name: title, value: numOf(s, 'billedTokens'), sub: parts.join(' · ') };
    topSessions.push(row);
  }
  const comp: Record<string, Object> | null = objOf(ov, 'composition');
  const composition: SegRow[] = [];
  if (comp) {
    const sys: SegRow = { label: T('st_ctx_system'), value: numOf(comp, 'systemTokens'), colorIndex: 4 };
    const tools: SegRow = { label: T('st_ctx_tools'), value: numOf(comp, 'toolsTokens'), colorIndex: 5 };
    const msg: SegRow = { label: T('st_ctx_messages'), value: numOf(comp, 'messageTokens'), colorIndex: 0 };
    if (sys.value + tools.value + msg.value > 0) {
      composition.push(sys);
      composition.push(tools);
      composition.push(msg);
    }
  }
  const rawHeat: Record<string, Object>[] = arrOf(ov, 'heatmap');
  let heatMax: number = 0;
  for (const h of rawHeat) {
    if (numOf(h, 'tokens') > heatMax) {
      heatMax = numOf(h, 'tokens');
    }
  }
  const heat: HeatCell[] = [];
  for (const h of rawHeat) {
    const tokens: number = numOf(h, 'tokens');
    let level: number = 0;
    if (tokens > 0 && heatMax > 0) {
      level = 1 + Math.min(3, Math.floor(tokens / heatMax * 4));
    }
    const cell: HeatCell = { day: strOf(h, 'day'), tokens: tokens, level: level };
    heat.push(cell);
  }
  const data: OverviewData = {
    uncached: numOf(kpi, 'uncachedInputTokens'),
    cacheRead: numOf(kpi, 'cacheReadTokens'),
    cacheWrite: numOf(kpi, 'cacheWriteTokens'),
    output: numOf(kpi, 'outputTokens'),
    sessions: numOf(kpi, 'sessions'),
    turns: numOf(kpi, 'turns'),
    steps: numOf(kpi, 'steps'),
    daysActive: numOf(kpi, 'days'),
    llmMs: numOf(kpi, 'llmMs'),
    toolMs: numOf(kpi, 'toolMs'),
    activeMs: numOf(kpi, 'activeMs'),
    days: dayRows,
    models: models,
    modelCount: rawModels.length,
    topSessions: topSessions,
    composition: composition,
    compositionAt: numOf(ov, 'compositionAt'),
    heat: heat,
    untracked: numOf(ov, 'untrackedBilled'),
    history: numOf(ov, 'historyBilled'),
    generatedAt: numOf(ov, 'generatedAt')
  };
  return data;
}

@Entry
@Component
struct StatsPage {
  @State showDrawer: boolean = false;
  @State range: string = '7d';
  @State showRaw: boolean = false;
  @State loading: boolean = true;
  @State errorText: string = '';
  @State ov: OverviewData | null = null;
  @State rawText: string = '';
  private client: ApiClient | null = null;
  private cache: Map<string, Record<string, Object>> = new Map<string, Record<string, Object>>();

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    this.client = await openClient(this.ctx());
    if (!this.client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    await this.loadInitial();
  }

  /** 图表色（token 色循环，安卓 chartColors 的等价物）。 */
  private colorAt(i: number): ResourceColor {
    const idx: number = ((i % 6) + 6) % 6;
    if (idx === 0) {
      return $r('app.color.accent');
    }
    if (idx === 1) {
      return $r('app.color.info');
    }
    if (idx === 2) {
      return $r('app.color.success');
    }
    if (idx === 3) {
      return $r('app.color.warning');
    }
    if (idx === 4) {
      return $r('app.color.amber');
    }
    return $r('app.color.danger');
  }

  private async fetchRange(range: string): Promise<Record<string, Object>> {
    const client: ApiClient = this.client as ApiClient;
    const root: Record<string, Object> = await client.request<Record<string, Object>>(
      'GET', API_PREFIX + '/stats/overview', { publicQuery: [['range', range]] });
    // 新插件 ranges 带齐各档：全部入缓存，切换不用再请求
    const all: Record<string, Object> | null = objOf(root, 'ranges');
    if (all) {
      for (const r of ranges()) {
        const one: Record<string, Object> | null = objOf(all, r.key);
        if (one) {
          this.cache.set(r.key, one);
        }
      }
    }
    const inner: Record<string, Object> | null = objOf(root, 'overview');
    const self: Record<string, Object> = inner ? inner : root;
    if (!this.cache.has(range)) {
      this.cache.set(range, self);
    }
    return self;
  }

  private apply(range: string, raw: Record<string, Object>): void {
    this.range = range;
    this.ov = parseOverview(raw);
    this.rawText = JSON.stringify(raw, null, 2);
    this.errorText = '';
  }

  private async loadInitial(): Promise<void> {
    this.loading = true;
    this.cache = new Map<string, Record<string, Object>>();
    try {
      const raw: Record<string, Object> = await this.fetchRange('7d');
      const cached: Record<string, Object> | undefined = this.cache.get(this.range);
      this.apply(this.range, cached ? cached : raw);
    } catch (e) {
      this.errorText = e instanceof ApiError ? e.userText() : (e as Error).message;
      this.ov = null;
    } finally {
      this.loading = false;
    }
  }

  private async pickRange(range: string): Promise<void> {
    if (range === this.range && this.ov) {
      return;
    }
    const cached: Record<string, Object> | undefined = this.cache.get(range);
    if (cached) {
      this.apply(range, cached);
      return;
    }
    this.loading = true;
    try {
      const raw: Record<string, Object> = await this.fetchRange(range);
      const now: Record<string, Object> | undefined = this.cache.get(range);
      this.apply(range, now ? now : raw);
    } catch (e) {
      this.range = range;
      this.errorText = e instanceof ApiError ? e.userText() : (e as Error).message;
      this.ov = null;
    } finally {
      this.loading = false;
    }
  }

  private total(): number {
    if (!this.ov) {
      return 0;
    }
    return this.ov.uncached + this.ov.cacheRead + this.ov.cacheWrite + this.ov.output;
  }

  private isEmpty(): boolean {
    return this.ov !== null && this.total() === 0 && this.ov.sessions === 0 &&
      this.ov.models.length === 0 && this.ov.days.length === 0;
  }

  private rangeLabel(): string {
    for (const r of ranges()) {
      if (r.key === this.range) {
        return r.label;
      }
    }
    return this.range;
  }

  private breakdownSegs(): SegRow[] {
    if (!this.ov) {
      return [];
    }
    return [
      { label: T('st_uncached'), value: this.ov.uncached, colorIndex: 0 },
      { label: T('st_cache_read'), value: this.ov.cacheRead, colorIndex: 2 },
      { label: T('st_cache_write'), value: this.ov.cacheWrite, colorIndex: 3 },
      { label: T('st_output'), value: this.ov.output, colorIndex: 1 }
    ];
  }

  private dayMax(): number {
    let max: number = 0;
    if (this.ov) {
      for (const d of this.ov.days) {
        const t: number = d.uncached + d.cacheRead + d.cacheWrite + d.output;
        if (t > max) {
          max = t;
        }
      }
    }
    return max;
  }

  private segHeight(v: number, max: number): number {
    if (v <= 0 || max <= 0) {
      return 0;
    }
    const h: number = v / max * 116;
    return h < 2 ? 2 : h;
  }

  private dayLabel(day: string): string {
    return day.length >= 10 ? day.substring(5) : day;
  }

  @Builder
  statCard(label: string, value: string, sub: string, glyph: string, colorIndex: number) {
    Column() {
      Row() {
        Text(glyph)
          .fontSize(FontSize.COMPACT)
          .fontColor(this.colorAt(colorIndex))
          .width(28)
          .height(28)
          .textAlign(TextAlign.Center)
          .borderRadius(Radius.COMPACT)
          .backgroundColor($r('app.color.field'))
        Text(label)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: Space.S })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      Text(value)
        .fontSize(FontSize.H1)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .margin({ top: Space.S })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (sub) {
        Text(sub)
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: Space.XS })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
    .padding(Space.M)
    .backgroundColor($r('app.color.surface_raised'))
    .borderRadius(Radius.GROUP)
    .border({ width: 1, color: $r('app.color.card_border') })
    .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
  }

  @Builder
  cardTitle(title: string, sub: string) {
    Column() {
      Text(title)
        .fontSize(FontSize.TITLE)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
      if (sub) {
        Text(sub)
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: Space.XS })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .margin({ bottom: Space.M })
  }

  /** 等比横条 + 图例（安卓环形图的等价物）。 */
  @Builder
  proportion(segs: SegRow[]) {
    Column() {
      Row() {
        ForEach(segs, (s: SegRow) => {
          if (s.value > 0) {
            Column()
              // 归一化到千分比，避免 layoutWeight 拿到百万级原始 token 数。
              .layoutWeight(Math.max(1, Math.round(s.value * 1000 /
                Math.max(1, segs.reduce((a: number, x: SegRow) => a + x.value, 0)))))
              .height(14)
              .backgroundColor(this.colorAt(s.colorIndex))
          }
        }, (s: SegRow) => s.label)
      }
      .width('100%')
      .borderRadius(Radius.BADGE)
      .clip(true)
      ForEach(segs, (s: SegRow) => {
        Row() {
          Circle({ width: 8, height: 8 }).fill(this.colorAt(s.colorIndex)).margin({ right: Space.S })
          Text(s.label)
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Text(formatCompact(s.value))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .margin({ top: Space.S })
      }, (s: SegRow) => 'legend-' + s.label)
    }
    .width('100%')
  }

  @Builder
  rankList(rows: RankRow[], colorBase: number) {
    Column() {
      ForEach(rows, (r: RankRow, i: number) => {
        Column() {
          Row() {
            Text(r.name)
              .fontSize(FontSize.ROW)
              .fontColor($r('app.color.text_primary'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(formatCompact(r.value))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: Space.S })
          }
          .width('100%')
          Row() {
            Column()
              .width(rows.length > 0 && rows[0].value > 0 ?
                Math.max(2, Math.round(r.value / this.rankMax(rows) * 100)) + '%' : '2%')
              .height(6)
              .borderRadius(3)
              .backgroundColor(this.colorAt(colorBase + i))
          }
          .width('100%')
          .margin({ top: Space.XS })
          if (r.sub) {
            Text(r.sub)
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ top: Space.XS })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .width('100%')
        .margin({ top: i > 0 ? Space.M : 0 })
      }, (r: RankRow, i: number) => 'rank-' + i + '-' + r.name)
    }
    .width('100%')
  }

  private rankMax(rows: RankRow[]): number {
    let max: number = 1;
    for (const r of rows) {
      if (r.value > max) {
        max = r.value;
      }
    }
    return max;
  }

  build() {
    Stack() {
    Column() {
      PageHeader({
        showMenu: true, onMenu: () => { this.showDrawer = true; },
        title: T('st_title'), subtitle: '',
        actionText: this.showRaw ? T('st_charts') : T('st_raw'),
        onBack: () => {
          router.back();
        },
        onAction: () => {
          this.showRaw = !this.showRaw;
        }
      })
      // 时间范围 + 刷新
      Row() {
        Scroll() {
          Row() {
            ForEach(ranges(), (r: RangeItem) => {
              Text(r.label)
                .fontSize(FontSize.COMPACT)
                .fontColor(this.range === r.key ?
                  $r('app.color.text_on_accent') : $r('app.color.text_primary'))
                .backgroundColor(this.range === r.key ?
                  $r('app.color.accent') : $r('app.color.field'))
                .borderRadius(Radius.CHIP)
                .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                .margin({ right: Space.S })
                .onClick(() => {
                  void this.pickRange(r.key);
                })
            }, (r: RangeItem) => r.key)
          }
        }
        .layoutWeight(1)
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        Text(T('refresh'))
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.accent'))
          .padding(Space.S)
          .onClick(() => {
            void this.loadInitial();
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.S, top: Space.XS, bottom: Space.S })

      if (this.loading && !this.ov) {
        Column() {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary'))
          Text(T('loading_3'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: Space.M })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.errorText && !this.ov) {
        Column() {
          InfoBanner({
            text: this.errorText, tone: 'error', actionText: T('retry'),
            onAction: () => {
              void this.loadInitial();
            }
          })
          Blank().layoutWeight(1)
        }
        .width('100%')
        .layoutWeight(1)
      } else if (this.showRaw) {
        Scroll() {
          Text(this.rawText)
            .fontSize(FontSize.SECTION)
            .fontFamily(MONO_FONT)
            .fontColor($r('app.color.text_primary'))
            .copyOption(CopyOptions.LocalDevice)
            .width('100%')
            .padding(Space.M)
            .backgroundColor($r('app.color.code_bg'))
            .border({ width: 1, color: $r('app.color.code_border') })
            .borderRadius(Radius.CONTROL)
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
        .margin({ left: Space.PAGE, right: Space.PAGE, bottom: Space.L })
      } else if (this.ov) {
        Scroll() {
          Column() {
            if (this.errorText) {
              InfoBanner({
                text: this.errorText, tone: 'error', actionText: T('retry'),
                onAction: () => {
                  void this.loadInitial();
                }
              })
            }
            if (this.isEmpty()) {
              EmptyState({ glyph: '◔', title: T('st_empty_title'), text: T('st_empty_text') })
            }
            // 指标卡（安卓 6 卡口径）
            Row() {
              this.statCard(T('st_total_tokens'), formatCompact(this.total()),
                TF('st_input_output',
                  formatCompact(this.ov.uncached + this.ov.cacheRead + this.ov.cacheWrite),
                  formatCompact(this.ov.output)), '◔', 0)
              Blank().width(Space.S)
              this.statCard(T('st_cache_hit'),
                this.ov.uncached + this.ov.cacheRead + this.ov.cacheWrite > 0 ?
                  (this.ov.cacheRead * 100 /
                    (this.ov.uncached + this.ov.cacheRead + this.ov.cacheWrite)).toFixed(1) + '%' : '—',
                TF('st_cache_hit_sub', formatCompact(this.ov.cacheRead)), '⚡', 2)
            }
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE })
            Row() {
              this.statCard(T('st_sessions'), formatNumber(this.ov.sessions),
                TF('st_turns', formatNumber(this.ov.turns)), '✎', 1)
              Blank().width(Space.S)
              this.statCard(T('st_requests'), formatNumber(this.ov.steps),
                TF('st_active_days', Math.round(this.ov.daysActive)), '⇅', 3)
            }
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE })
            .margin({ top: Space.S })
            Row() {
              this.statCard(T('st_llm_time'), formatDuration(this.ov.llmMs), '', '◈', 4)
              Blank().width(Space.S)
              this.statCard(T('st_tool_time'), formatDuration(this.ov.toolMs),
                TF('st_active_total', formatDuration(this.ov.activeMs)), '⚙', 5)
            }
            .width('100%')
            .padding({ left: Space.PAGE, right: Space.PAGE })
            .margin({ top: Space.S })

            // 每日堆叠柱（最近 31 天）
            if (this.ov.days.length > 0) {
              Column() {
                this.cardTitle(T('st_daily'), T('st_daily_sub'))
                Row() {
                  ForEach(this.ov.days, (d: DayRow) => {
                    Column() {
                      Column().width(6).height(this.segHeight(d.output, this.dayMax()))
                        .backgroundColor(this.colorAt(1))
                      Column().width(6).height(this.segHeight(d.cacheWrite, this.dayMax()))
                        .backgroundColor(this.colorAt(3))
                      Column().width(6).height(this.segHeight(d.cacheRead, this.dayMax()))
                        .backgroundColor(this.colorAt(2))
                      Column().width(6).height(this.segHeight(d.uncached, this.dayMax()))
                        .backgroundColor(this.colorAt(0))
                    }
                    .layoutWeight(1)
                    .height(120)
                    .justifyContent(FlexAlign.End)
                    .alignItems(HorizontalAlign.Center)
                  }, (d: DayRow) => 'day-' + d.day)
                }
                .width('100%')
                .alignItems(VerticalAlign.Bottom)
                Row() {
                  Text(this.dayLabel(this.ov.days[0].day))
                    .fontSize(FontSize.CAPTION)
                    .fontColor($r('app.color.text_tertiary'))
                  Blank().layoutWeight(1)
                  Text(this.dayLabel(this.ov.days[this.ov.days.length - 1].day))
                    .fontSize(FontSize.CAPTION)
                    .fontColor($r('app.color.text_tertiary'))
                }
                .width('100%')
                .margin({ top: Space.XS })
                Text(TF('st_range_req',
                  formatNumber(this.ov.days.reduce(
                    (a: number, d: DayRow) => a + d.requests, 0)),
                  formatNumber(this.ov.days.reduce(
                    (a: number, d: DayRow) => a + d.turns, 0))))
                  .fontSize(FontSize.CAPTION)
                  .fontColor($r('app.color.text_secondary'))
                  .width('100%')
                  .margin({ top: Space.S })
              }
              .width('100%')
              .padding(Space.L)
              .backgroundColor($r('app.color.surface_raised'))
              .borderRadius(Radius.GROUP)
              .border({ width: 1, color: $r('app.color.card_border') })
              .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
              .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
            }

            // Token 构成
            if (this.total() > 0) {
              Column() {
                this.cardTitle(T('st_breakdown'), this.rangeLabel())
                this.proportion(this.breakdownSegs())
              }
              .width('100%')
              .padding(Space.L)
              .backgroundColor($r('app.color.surface_raised'))
              .borderRadius(Radius.GROUP)
              .border({ width: 1, color: $r('app.color.card_border') })
              .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
              .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
            }

            // 按模型
            Column() {
              this.cardTitle(T('st_by_model'),
                this.ov.models.length > 0 ? TF('st_by_model_sub', this.ov.modelCount) : '')
              if (this.ov.models.length > 0) {
                this.rankList(this.ov.models, 0)
              } else {
                Text(T('st_no_model_data'))
                  .fontSize(FontSize.COMPACT)
                  .fontColor($r('app.color.text_secondary'))
                  .width('100%')
              }
            }
            .width('100%')
            .padding(Space.L)
            .backgroundColor($r('app.color.surface_raised'))
            .borderRadius(Radius.GROUP)
            .border({ width: 1, color: $r('app.color.card_border') })
            .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
            .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })

            // 用量最多的会话
            if (this.ov.topSessions.length > 0) {
              Column() {
                this.cardTitle(T('st_top_sessions'), '')
                this.rankList(this.ov.topSessions, 1)
              }
              .width('100%')
              .padding(Space.L)
              .backgroundColor($r('app.color.surface_raised'))
              .borderRadius(Radius.GROUP)
              .border({ width: 1, color: $r('app.color.card_border') })
              .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
              .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
            }

            // 最近一次请求的上下文构成
            if (this.ov.composition.length > 0) {
              Column() {
                this.cardTitle(T('st_composition'),
                  this.ov.compositionAt > 0 ? formatTime(this.ov.compositionAt) : '')
                this.proportion(this.ov.composition)
              }
              .width('100%')
              .padding(Space.L)
              .backgroundColor($r('app.color.surface_raised'))
              .borderRadius(Radius.GROUP)
              .border({ width: 1, color: $r('app.color.card_border') })
              .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
              .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
            }

            // 活跃热力图
            if (this.ov.heat.length > 0) {
              Column() {
                this.cardTitle(T('st_heatmap'), T('st_heatmap_sub'))
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.ov.heat, (c: HeatCell) => {
                    Column()
                      .width(11)
                      .height(11)
                      .borderRadius(3)
                      .margin(1.5)
                      .backgroundColor(c.level === 0 ?
                        $r('app.color.field') : $r('app.color.accent'))
                      .opacity(c.level === 0 ? 1 : 0.25 + c.level * 0.18)
                  }, (c: HeatCell) => 'heat-' + c.day)
                }
                .width('100%')
              }
              .width('100%')
              .padding(Space.L)
              .backgroundColor($r('app.color.surface_raised'))
              .borderRadius(Radius.GROUP)
              .border({ width: 1, color: $r('app.color.card_border') })
              .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 2 })
              .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.M })
            }

            if (this.ov.untracked > 0 || this.ov.history > 0) {
              Text((this.ov.untracked > 0 ?
                TF('st_untracked', formatCompact(this.ov.untracked)) : '') +
                (this.ov.untracked > 0 && this.ov.history > 0 ? ' · ' : '') +
                (this.ov.history > 0 ? TF('st_history', formatCompact(this.ov.history)) : ''))
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_secondary'))
                .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.M })
            }
            if (this.ov.generatedAt > 0) {
              Text(TF('st_generated_at', formatTime(this.ov.generatedAt)))
                .fontSize(FontSize.CAPTION)
                .fontColor($r('app.color.text_tertiary'))
                .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S, bottom: Space.XXL })
            } else {
              Blank().height(Space.XXL)
            }
          }
          .width('100%')
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
      NavDrawerOverlay({ current: 'pages/StatsPage', show: this.showDrawer, onClose: () => { this.showDrawer = false; } })
    }
    .width('100%')
    .height('100%')
  }
}
