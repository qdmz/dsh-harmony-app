/**
 * 产物识别（1.0.6 同步安卓版 ArtifactScreen 的本地识别口径）：
 * 从消息文本里抓文件路径与 http(s) 链接，按扩展名分类。
 * presentedFiles 由宿主直接给出，优先于文本识别（见 ArtifactsPage）。
 */

export interface ArtifactRef {
  path: string;
  name: string;
  kind: string; // html | video | audio | image | doc | archive | text | other
}

const EXT_KIND: Record<string, string> = {
  'html': 'html', 'htm': 'html',
  'mp4': 'video', 'mov': 'video', 'webm': 'video', 'mkv': 'video',
  'mp3': 'audio', 'wav': 'audio', 'm4a': 'audio', 'ogg': 'audio',
  'png': 'image', 'jpg': 'image', 'jpeg': 'image', 'gif': 'image', 'webp': 'image', 'svg': 'image',
  'pdf': 'doc', 'doc': 'doc', 'docx': 'doc', 'xls': 'doc', 'xlsx': 'doc', 'ppt': 'doc', 'pptx': 'doc',
  'zip': 'archive', 'tar': 'archive', 'gz': 'archive', 'tgz': 'archive', '7z': 'archive', 'rar': 'archive',
  'md': 'text', 'txt': 'text', 'json': 'text', 'log': 'text', 'csv': 'text'
};

export function artifactKind(path: string): string {
  const clean: string = path.split('?')[0].split('#')[0];
  const dot: number = clean.lastIndexOf('.');
  if (dot < 0) {
    return 'other';
  }
  const ext: string = clean.substring(dot + 1).toLowerCase();
  const k: string | undefined = EXT_KIND[ext];
  return k ? k : 'other';
}

export function artifactName(path: string): string {
  const clean: string = path.split('?')[0].split('#')[0];
  const slash: number = clean.lastIndexOf('/');
  return slash >= 0 ? clean.substring(slash + 1) : clean;
}

export function detectArtifacts(text: string): ArtifactRef[] {
  const out: ArtifactRef[] = [];
  const seen: Record<string, boolean> = {};
  const push = (p: string): void => {
    let v: string = p.trim();
    // 去掉 markdown/中文标点尾巴
    v = v.replace(/[，。；：、）】》」』"'`]+$/g, '');
    if (v.length < 4 || seen[v]) {
      return;
    }
    if (artifactKind(v) === 'other') {
      return;
    }
    seen[v] = true;
    out.push({ path: v, name: artifactName(v), kind: artifactKind(v) });
  };
  const urlRe: RegExp = /https?:\/\/[^\s<>"'()\[\]]+/g;
  let m: RegExpExecArray | null = urlRe.exec(text);
  while (m !== null) {
    push(m[0]);
    m = urlRe.exec(text);
  }
  const pathRe: RegExp = /(?:~\/|\/)[A-Za-z0-9._\-\/]+\.[A-Za-z0-9]{2,5}/g;
  m = pathRe.exec(text);
  while (m !== null) {
    push(m[0]);
    m = pathRe.exec(text);
  }
  return out;
}
