/**
 * 消息图片的取回与内存缓存。
 *
 * 宿主下发图片有两种形状（history-derive imageEntryOf）：内联 data，或只带 attachmentId 的引用。
 * 引用要按 /session/attachment 单张取回；取回后转成 data URI 交给 Image 组件，内存里留最近
 * MAX_ENTRIES 张，翻页回来不重复下载。取数函数由聊天页注入（它持有 ApiClient）。
 */
import { AttachmentData, MessageImage } from './Models';
import { T } from './I18n';

export type AttachmentFetcher = (sessionId: string, attachmentId: string) => Promise<AttachmentData>;

const MAX_ENTRIES: number = 48;

let fetcher: AttachmentFetcher | null = null;
const cache: Map<string, string> = new Map<string, string>();
const inflight: Map<string, Promise<string>> = new Map<string, Promise<string>>();

export function setAttachmentFetcher(f: AttachmentFetcher | null): void {
  fetcher = f;
}

export function dataUri(mediaType: string, base64: string): string {
  return `data:${mediaType ? mediaType : 'image/png'};base64,${base64}`;
}

function remember(key: string, uri: string): void {
  if (cache.has(key)) {
    cache.delete(key);
  }
  cache.set(key, uri);
  if (cache.size > MAX_ENTRIES) {
    const keys: string[] = Array.from(cache.keys());
    for (let i = 0; i < keys.length - MAX_ENTRIES; i++) {
      cache.delete(keys[i]);
    }
  }
}

/** 取一张图的可显示 URI（data:）。内联图直接拼，引用图走缓存/网络。 */
export async function loadImageUri(sessionId: string, img: MessageImage): Promise<string> {
  if (img.data) {
    return dataUri(img.mediaType ? img.mediaType : 'image/png', img.data);
  }
  const attachmentId: string = img.attachmentId ? img.attachmentId : '';
  if (!attachmentId) {
    throw new Error(T('image_has_no_data'));
  }
  const key: string = `${sessionId}:${attachmentId}`;
  const hit: string | undefined = cache.get(key);
  if (hit !== undefined) {
    return hit;
  }
  const pending: Promise<string> | undefined = inflight.get(key);
  if (pending !== undefined) {
    return await pending;
  }
  const f: AttachmentFetcher | null = fetcher;
  if (f === null) {
    throw new Error(T('image_unavailable_for_now'));
  }
  const p: Promise<string> = f(sessionId, attachmentId).then((a: AttachmentData) => {
    const uri: string = dataUri(a.mediaType ? a.mediaType : (img.mediaType ? img.mediaType : 'image/png'), a.data);
    remember(key, uri);
    return uri;
  });
  inflight.set(key, p);
  try {
    return await p;
  } finally {
    inflight.delete(key);
  }
}
