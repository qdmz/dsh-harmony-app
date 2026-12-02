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
import fs from '@ohos.file.fs';
import image from '@ohos.multimedia.image';
import { b64Encode } from './Bytes';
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
  const file: fs.File = fs.openSync(uri, fs.OpenMode.READ_ONLY);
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
    let opts: image.PackingOption = { format: 'image/jpeg', quality: JPEG_QUALITY };
    let data: ArrayBuffer = await packer.packing(pixel, opts);
    if (data.byteLength > MAX_BYTES) {
      opts = { format: 'image/jpeg', quality: 60 };
      data = await packer.packing(pixel, opts);
    }
    await packer.release();
    const bytes: Uint8Array = new Uint8Array(data);
    const out: OutgoingImage = {
      id: localId(),
      mediaType: 'image/jpeg',
      data: b64Encode(bytes),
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
    fs.closeSync(file);
  }
}
