/**
 * 输入栏附件：从系统图库选图（PhotoViewPicker，无需存储权限），按长边 MAX_EDGE 等比缩放后
 * 重新编码为 JPEG，再转 base64 交给 /session/send 的 image 块。
 *
 * 为什么压缩：宿主 /session/send 明文上限约 8MB（线上信封再 ×4/3），且一次发送有时延预算；
 * 手机原图动辄 5–10MB，直接内联在弱网下必超时。
 * 契约另有 v3 分片上传（/upload/begin|chunk|finish），其分片 AAD 口径契约 §5 标注「待补」，
 * 本工程暂不实现，见 README。
 */
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { picker } from '@kit.CoreFileKit';
import common from '@ohos.app.ability.common';
import fs from '@ohos.file.fs';
import image from '@ohos.multimedia.image';
import { util } from '@kit.ArkTS';
import { OutgoingImage } from './Models';
import { localId } from './Util';

const MAX_EDGE: number = 2048;
const JPEG_QUALITY: number = 82;
/** 单张压缩后上限（字节）；超过就再降一次质量。 */
const MAX_BYTES: number = 3 * 1024 * 1024;

/** 打开系统图片选择器，返回选中图片的 uri 列表（用户取消时为空数组）。 */
export async function pickImageUris(maxCount: number): Promise<string[]> {
  const options: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
  options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
  options.maxSelectNumber = maxCount;
  const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
  const result: photoAccessHelper.PhotoSelectResult = await picker.select(options);
  return result.photoUris ? result.photoUris : [];
}

function nameOf(uri: string): string {
  const at: number = uri.lastIndexOf('/');
  const raw: string = at >= 0 ? uri.substring(at + 1) : uri;
  const dot: number = raw.lastIndexOf('.');
  const stem: string = dot > 0 ? raw.substring(0, dot) : raw;
  return (stem ? stem : 'image') + '.jpg';
}

/** 读一张图并压缩为 JPEG base64。 */
export async function loadImageForSend(uri: string): Promise<OutgoingImage> {
  const file: fs.File = await fs.open(uri, fs.OpenMode.READ_ONLY);
  let source: image.ImageSource | null = null;
  let pixel: image.PixelMap | null = null;
  try {
    source = image.createImageSource(file.fd);
    const info: image.ImageInfo = await source.getImageInfo();
    const w: number = info.size.width;
    const h: number = info.size.height;
    const scale: number = Math.min(1, MAX_EDGE / Math.max(1, Math.max(w, h)));
    const size: image.Size = { width: Math.max(1, Math.round(w * scale)), height: Math.max(1, Math.round(h * scale)) };
    const decoding: image.DecodingOptions = { desiredSize: size };
    pixel = await source.createPixelMap(decoding);
    const packer: image.ImagePacker = image.createImagePacker();
    let data: ArrayBuffer;
    try {
      let opts: image.PackingOption = { format: 'image/jpeg', quality: JPEG_QUALITY };
      data = await packer.packing(pixel, opts);
      if (data.byteLength > MAX_BYTES) {
        opts = { format: 'image/jpeg', quality: 60 };
        data = await packer.packing(pixel, opts);
      }
    } finally {
      await packer.release();
    }
    const bytes: Uint8Array = new Uint8Array(data);
    const encoder: util.Base64Helper = new util.Base64Helper();
    const out: OutgoingImage = {
      id: localId(),
      mediaType: 'image/jpeg',
      data: await encoder.encodeToString(bytes, util.Type.BASIC),
      name: nameOf(uri),
      bytes: bytes.length
    };
    return out;
  } finally {
    if (pixel !== null) {
      void pixel.release();
    }
    if (source !== null) {
      void source.release();
    }
    await fs.close(file);
  }
}

/* ── 任意文件选择（工作区上传用） ─────────────────────────────────── */

/** 文件选择器选中的一个文件（字节已全量读入内存，调用方按大小把关）。 */
export interface PickedFile {
  name: string;
  bytes: Uint8Array;
}

/**
 * 打开系统文件选择器选一个任意文件，读出字节与文件名；用户取消返回 null。
 * DocumentViewPicker 不需要存储权限，选中文件经 uri 只读打开。
 */
export async function pickDocumentFile(context: common.UIAbilityContext): Promise<PickedFile | null> {
  const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
  const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
  options.maxSelectNumber = 1;
  const uris: string[] = await documentPicker.select(options);
  if (!uris || uris.length === 0) {
    return null;
  }
  const uri: string = uris[0];
  const file: fs.File = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  try {
    const stat: fs.Stat = fs.statSync(file.fd);
    const size: number = stat.size;
    const bytes: Uint8Array = new Uint8Array(size);
    let offset: number = 0;
    while (offset < size) {
      const read: number = fs.readSync(file.fd, bytes.buffer, { offset: offset, length: size - offset });
      if (read <= 0) {
        break;
      }
      offset += read;
    }
    const picked: PickedFile = {
      name: documentNameOf(uri),
      bytes: offset === size ? bytes : bytes.subarray(0, offset)
    };
    return picked;
  } finally {
    fs.closeSync(file);
  }
}

/** 从文件 uri 取显示名（解码百分号编码；取不到给兜底名）。 */
function documentNameOf(uri: string): string {
  const at: number = uri.lastIndexOf('/');
  const raw: string = at >= 0 ? uri.substring(at + 1) : uri;
  let name: string = raw;
  try {
    name = decodeURIComponent(raw);
  } catch (e) {
    name = raw;
  }
  return name ? name : 'upload.bin';
}
