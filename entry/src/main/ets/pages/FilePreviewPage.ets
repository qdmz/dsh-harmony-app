/**
 * 文件只读预览（POST /api/mobile/v1/file/read，分块信封解密）。
 *
 *  - 图片（png/jpg/gif/webp/bmp/heic）：取前 IMAGE_MAX_BYTES，按 data URI 显示，可双指缩放。
 *  - Markdown：渲染视图 / 源码切换。
 *  - 代码与纯文本：高亮显示，可复制；只取前 TEXT_MAX_BYTES，超出提示「只显示了前一部分」。
 *  - 二进制：给出大小与类型，不尝试显示。
 *
 * 1.1.1：从会话打开（带 sessionId：对话交付文件、产物、子代理）的文件视为 AI 生成内容——标题下显示「AI 生成」，
 * 「复制」与 Markdown 选择复制附「（内容由 AI 生成）」；从文件浏览器打开的工作区文件不加。
 *
 * 宿主只放行「已登记工作区 ∪ 当前会话项目目录」里的文件（403 outside-allowed），
 * 主目录下工作区之外的文件会被拒，页面如实显示宿主给的原因。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import { ApiClient } from '../common/ApiClient';
import { ApiError, DeviceIdentity, FileBytes, HostSession } from '../common/Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from '../common/Store';
import { b64Encode, utf8Decode } from '../common/Bytes';
import { langOfPath } from '../common/Highlight';
import { FontSize, Radius, Size, Space } from '../common/Design';
import { baseName, copyAiText, copyText, formatSize } from '../common/Util';
import { AiTag } from '../components/Ui';
import { CodeBlock } from '../components/CodeBlock';
import { MarkdownView } from '../components/MarkdownView';
import { T, TF } from '../common/I18n';

interface PreviewParams {
  path: string;
  sessionId?: string;
}

const TEXT_MAX_BYTES: number = 1024 * 1024;
/** 渲染上限：超大文本只画前 200KB，避免一次性布局卡住。 */
const TEXT_RENDER_CHARS: number = 200 * 1024;
const IMAGE_MAX_BYTES: number = 12 * 1024 * 1024;

const KIND_TEXT: string = 'text';
const KIND_MARKDOWN: string = 'markdown';
const KIND_IMAGE: string = 'image';
const KIND_BINARY: string = 'binary';

const IMAGE_EXTS: string[] = ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic', 'heif'];
const MARKDOWN_EXTS: string[] = ['md', 'markdown', 'mdx'];

function extOf(path: string): string {
  const name: string = baseName(path).toLowerCase();
  const dot: number = name.lastIndexOf('.');
  return dot > 0 ? name.substring(dot + 1) : '';
}

function mediaTypeOfExt(ext: string): string {
  if (ext === 'jpg' || ext === 'jpeg') {
    return 'image/jpeg';
  }
  if (ext === 'heic' || ext === 'heif') {
    return 'image/heic';
  }
  return 'image/' + ext;
}

/** 前 8KB 里有 NUL 字节就按二进制处理。 */
function looksBinary(bytes: Uint8Array): boolean {
  const n: number = Math.min(bytes.length, 8192);
  for (let i = 0; i < n; i++) {
    if (bytes[i] === 0) {
      return true;
    }
  }
  return false;
}

/** 截断到完整 UTF-8 字符边界，避免末尾半个汉字解码成乱码。 */
function utf8Boundary(bytes: Uint8Array): Uint8Array {
  let end: number = bytes.length;
  let back: number = 0;
  while (end > 0 && back < 4 && (bytes[end - 1] & 0xc0) === 0x80) {
    end--;
    back++;
  }
  if (end > 0 && (bytes[end - 1] & 0xc0) === 0xc0) {
    const lead: number = bytes[end - 1];
    const need: number = (lead & 0xe0) === 0xc0 ? 1 : ((lead & 0xf0) === 0xe0 ? 2 : 3);
    if (back < need) {
      return bytes.subarray(0, end - 1);
    }
  }
  return bytes;
}

@Entry
@Component
struct FilePreviewPage {
  @State path: string = '';
  @State loading: boolean = true;
  @State errorText: string = '';
  @State kind: string = KIND_TEXT;
  @State text: string = '';
  @State imageUri: string = '';
  @State fileSize: number = -1;
  @State mediaType: string = '';
  @State truncated: boolean = false;
  @State showSource: boolean = false;
  @State imageScale: number = 1;
  private lastScale: number = 1;
  private sessionId: string = '';
  private client: ApiClient | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const params = router.getParams() as PreviewParams;
    this.path = params.path;
    this.sessionId = params.sessionId ? params.sessionId : '';
    const ctx = this.ctx();
    const session: HostSession | null = await loadHostSession(ctx);
    if (!session) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, T('device_name_harmonyos_phone'));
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
    this.errorText = '';
    const ext: string = extOf(this.path);
    const isImage: boolean = IMAGE_EXTS.indexOf(ext) >= 0;
    try {
      const file: FileBytes = await this.client.readFile(this.path, this.sessionId,
        isImage ? IMAGE_MAX_BYTES : TEXT_MAX_BYTES);
      this.fileSize = file.fileSize;
      this.mediaType = file.mediaType;
      this.truncated = file.truncated;
      if (isImage) {
        if (file.truncated) {
          this.kind = KIND_BINARY;
          this.errorText = TF('image_larger_than_not_previewed_on', formatSize(IMAGE_MAX_BYTES));
        } else {
          this.kind = KIND_IMAGE;
          this.imageUri = `data:${mediaTypeOfExt(ext)};base64,${b64Encode(file.bytes)}`;
        }
      } else if (looksBinary(file.bytes)) {
        this.kind = KIND_BINARY;
      } else {
        const decoded: string = utf8Decode(utf8Boundary(file.bytes));
        this.text = decoded.length > TEXT_RENDER_CHARS ? decoded.substring(0, TEXT_RENDER_CHARS) : decoded;
        if (decoded.length > TEXT_RENDER_CHARS) {
          this.truncated = true;
        }
        this.kind = MARKDOWN_EXTS.indexOf(ext) >= 0 ? KIND_MARKDOWN : KIND_TEXT;
      }
    } catch (e) {
      if (e instanceof ApiError) {
        if (e.httpStatus === 401) {
          router.replaceUrl({ url: 'pages/PairPage' });
          return;
        }
        this.errorText = e.userText();
      } else {
        this.errorText = T('failed_to_read_2') + (e as Error).message;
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
        Column() {
          Text(baseName(this.path))
            .fontSize(FontSize.TITLE)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Row({ space: Space.S }) {
            Text(this.fileSize >= 0 ? formatSize(this.fileSize) : '')
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
            if (this.sessionId) {
              AiTag()
            }
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        if (this.kind === KIND_MARKDOWN && !this.loading) {
          Text(this.showSource ? T('rendered') : T('source_2'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding(Space.S)
            .onClick(() => {
              this.showSource = !this.showSource;
            })
        }
        if ((this.kind === KIND_TEXT || this.kind === KIND_MARKDOWN) && !this.loading && this.text) {
          Text(T('copy'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.accent'))
            .padding(Space.S)
            .onClick(() => {
              if (this.sessionId) {
                copyAiText(this.text, T('content_copied'));
              } else {
                copyText(this.text, T('content_copied'));
              }
            })
        }
      }
      .width('100%')
      .height(Size.HEADER)
      .padding({ left: Space.XS, right: Space.S })

      Text(this.path)
        .fontSize(FontSize.CAPTION)
        .fontColor($r('app.color.text_tertiary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .ellipsisMode(EllipsisMode.START)
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })

      if (this.loading) {
        Column() {
          LoadingProgress().width(28).height(28).color($r('app.color.text_tertiary'))
          Text(T('loading_2'))
            .fontSize(FontSize.COMPACT)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: Space.S })
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.errorText && this.kind !== KIND_BINARY) {
        Column() {
          Text(this.errorText)
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.danger'))
            .textAlign(TextAlign.Center)
          Button(T('retry'), { type: ButtonType.Normal })
            .height(Size.INLINE)
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .borderRadius(Radius.CONTROL)
            .margin({ top: Space.M })
            .onClick(() => {
              void this.load();
            })
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding(Space.XL)
      } else if (this.kind === KIND_IMAGE) {
        Stack() {
          Image(this.imageUri)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .scale({ x: this.imageScale, y: this.imageScale })
        }
        .layoutWeight(1)
        .width('100%')
        .backgroundColor($r('app.color.bg_subtle'))
        .clip(true)
        .gesture(
          PinchGesture()
            .onActionUpdate((event: GestureEvent) => {
              this.imageScale = Math.max(1, Math.min(6, this.lastScale * event.scale));
            })
            .onActionEnd(() => {
              this.lastScale = this.imageScale;
            })
        )
        .onClick(() => {
          this.imageScale = 1;
          this.lastScale = 1;
        })
      } else if (this.kind === KIND_BINARY) {
        Column() {
          Text(T('binary_file_preview_not_supported_on'))
            .fontSize(FontSize.ROW)
            .fontColor($r('app.color.text_secondary'))
          Text(`${this.mediaType ? this.mediaType : T('unknown_type')} · ${formatSize(this.fileSize)}`)
            .fontSize(FontSize.SECTION)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: Space.S })
          if (this.errorText) {
            Text(this.errorText)
              .fontSize(FontSize.SECTION)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: Space.S })
          }
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Scroll() {
          Column() {
            if (this.truncated) {
              Text(T('large_file_only_the_first_part_is'))
                .fontSize(FontSize.SECTION)
                .fontColor($r('app.color.warning'))
                .margin({ bottom: Space.S })
            }
            if (this.kind === KIND_MARKDOWN && !this.showSource) {
              MarkdownView({ text: this.text, baseSize: FontSize.BODY, aiMark: this.sessionId.length > 0 })
            } else {
              CodeBlock({ code: this.text, lang: this.kind === KIND_MARKDOWN ? 'md' : langOfPath(this.path), collapsible: false })
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.XXL })
        }
        .layoutWeight(1)
        .width('100%')
        .align(Alignment.Top)
      }
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      direction: GradientDirection.Bottom,
      colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
    })
  }
}
