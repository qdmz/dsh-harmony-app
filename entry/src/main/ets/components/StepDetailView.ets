/**
 * 一步过程的详情（/session/step）：思考全文、工具参数、输出、文件改动 diff。
 * 放在页面的半屏 Sheet 里；内容可能很长，整体纵向滚动。
 */
import { FileDiff, StepDetail } from '../common/Models';
import { FontSize, Radius, Space } from '../common/Design';
import { langOfPath } from '../common/Highlight';
import { prettyJson } from '../common/Util';
import { CodeBlock } from './CodeBlock';
import { DiffView } from './DiffView';
import { MarkdownView } from './MarkdownView';
import { stateText, toolLabel } from './ProcessView';
import { T } from '../common/I18n';

interface KeyedDiff {
  diff: FileDiff;
  key: string;
}

/** 从 bash 等命令工具的参数里取出命令原文，比整段 JSON 好读。 */
function commandOf(argsRaw: string): string {
  try {
    const v: Record<string, Object> = JSON.parse(argsRaw) as Record<string, Object>;
    const cmd: Object | undefined = v['command'] !== undefined ? v['command'] : v['cmd'];
    return typeof cmd === 'string' ? cmd as string : '';
  } catch (e) {
    return '';
  }
}

/** 从读写类工具参数里取文件路径，用来给输出挑高亮语言。 */
function pathOf(argsRaw: string): string {
  try {
    const v: Record<string, Object> = JSON.parse(argsRaw) as Record<string, Object>;
    const p: Object | undefined = v['file_path'] !== undefined ? v['file_path'] : v['path'];
    return typeof p === 'string' ? p as string : '';
  } catch (e) {
    return '';
  }
}

@Component
export struct StepDetailView {
  @Prop detail: StepDetail = { kind: 'tool' };
  @Prop loading: boolean = false;
  @Prop errorText: string = '';

  private diffs(): KeyedDiff[] {
    const out: KeyedDiff[] = [];
    const list: FileDiff[] = this.detail.diffs ? this.detail.diffs : [];
    for (let i = 0; i < list.length; i++) {
      const k: KeyedDiff = { diff: list[i], key: `${i}:${list[i].path}` };
      out.push(k);
    }
    return out;
  }

  private isCommandTool(): boolean {
    const n: string = this.detail.name ? this.detail.name : '';
    return n === 'bash' || n === 'pwsh' || n === 'terminal_send' || n === 'terminal' || n === 'powershell';
  }

  private outputLang(): string {
    if (this.isCommandTool()) {
      return 'sh';
    }
    const n: string = this.detail.name ? this.detail.name : '';
    if (n === 'read' && this.detail.argsRaw) {
      return langOfPath(pathOf(this.detail.argsRaw));
    }
    return 'text';
  }

  @Builder
  section(title: string) {
    Text(title)
      .fontSize(FontSize.SECTION)
      .fontColor($r('app.color.text_tertiary'))
      .margin({ top: Space.M, bottom: Space.XS })
  }

  build() {
    Scroll() {
      Column() {
        Row() {
          Text(this.detail.kind === 'think' ? T('thinking') : toolLabel(this.detail.name))
            .fontSize(FontSize.HEADER)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          if (!this.loading && !this.errorText) {
            Text(stateText(this.detail.state))
              .fontSize(FontSize.CAPTION)
              .fontColor(this.detail.state === 'error' ? $r('app.color.danger') : $r('app.color.text_secondary'))
              .backgroundColor(this.detail.state === 'error' ? $r('app.color.danger_surface') : $r('app.color.bg_subtle'))
              .borderRadius(Radius.BADGE)
              .padding({ left: Space.S, right: Space.S, top: 2, bottom: 2 })
          }
        }
        .width('100%')

        if (this.loading) {
          Row() {
            LoadingProgress().width(24).height(24).color($r('app.color.text_tertiary'))
            Text(T('loading_this_steps_details'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: Space.S })
          }
          .margin({ top: Space.XL })
        } else if (this.errorText) {
          Text(this.errorText)
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.danger'))
            .margin({ top: Space.L })
        } else {
          if (this.detail.kind === 'think' && this.detail.text) {
            MarkdownView({ text: this.detail.text, baseSize: FontSize.ROW })
          }
          if (this.detail.argsRaw) {
            if (this.isCommandTool() && commandOf(this.detail.argsRaw)) {
              this.section(T('command'))
              CodeBlock({ code: commandOf(this.detail.argsRaw), lang: 'sh', collapsible: true })
            } else {
              this.section(T('parameters'))
              CodeBlock({ code: prettyJson(this.detail.argsRaw), lang: 'json', collapsible: true })
            }
          }
          if (this.diffs().length > 0) {
            this.section(T('file_changes'))
            ForEach(this.diffs(), (k: KeyedDiff) => {
              DiffView({
                path: k.diff.path,
                oldText: k.diff.oldText ? k.diff.oldText : '',
                newText: k.diff.newText ? k.diff.newText : '',
                unified: ''
              })
            }, (k: KeyedDiff) => k.key)
          }
          if (this.detail.output) {
            this.section(T('output'))
            CodeBlock({ code: this.detail.output, lang: this.outputLang(), collapsible: true })
          }
          if (this.detail.truncated) {
            Text(T('content_too_long_display_truncated'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: Space.S })
          }
          if (!this.detail.argsRaw && !this.detail.output && !this.detail.text && this.diffs().length === 0) {
            Text(T('nothing_to_show_for_this_step'))
              .fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: Space.L })
          }
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.XXL })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Auto)
  }
}
