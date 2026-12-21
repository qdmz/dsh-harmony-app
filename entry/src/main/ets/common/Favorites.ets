/**
 * 本地离线收藏库（1.0.6 同步安卓版 Favorites）。
 * 存 preferences 的 setting_favorites_v1（JSON 数组），不经宿主、不含凭据。
 * 全文搜索（1.0.9 改进）：查询按空白/标点分词、多关键词 AND（每个词都要在
 * 标题/正文/标签/备注/路径里命中），结果按字段加权排序（标题 > 标签 > 备注 >
 * 路径 > 正文，整句命中再加分），同分按收藏时间倒序。无空格的中文整句仍按
 * 子串匹配，与旧版行为兼容；存储格式不变，已有收藏不丢。
 */
import common from '@ohos.app.ability.common';
import { getSetting, putSetting } from './Store';

export interface FavoriteItem {
  id: string;
  title: string;
  body: string;
  tags: string;
  note: string;
  sessionId: string;
  path: string;
  createdAt: number;
}

const KEY: string = 'favorites_v1';

export async function loadFavorites(ctx: common.Context): Promise<FavoriteItem[]> {
  const raw: string = await getSetting(ctx, KEY, '[]');
  try {
    const arr: Object = JSON.parse(raw) as Object;
    if (Array.isArray(arr)) {
      return arr as FavoriteItem[];
    }
  } catch (e) {
    // 损坏则按空库处理，不崩页
  }
  return [];
}

export async function saveFavorites(ctx: common.Context, items: FavoriteItem[]): Promise<void> {
  await putSetting(ctx, KEY, JSON.stringify(items));
}

export async function addFavorite(ctx: common.Context, item: FavoriteItem): Promise<void> {
  const items: FavoriteItem[] = await loadFavorites(ctx);
  items.unshift(item);
  await saveFavorites(ctx, items);
}

/** 查询分词：空白与中英文标点作分隔，去重、小写。中文无空格整句保持一个词（子串匹配）。 */
export function favoriteQueryTokens(query: string): string[] {
  const parts: string[] = query.toLowerCase().split(/[\s,，;；:：、|/\\()（）[\]【】{}<>《》"'`]+/);
  const out: string[] = [];
  for (const p of parts) {
    if (p.length > 0 && out.indexOf(p) < 0) {
      out.push(p);
    }
  }
  return out;
}

function fieldOf(v: string): string {
  return (v ? v : '').toLowerCase();
}

/** 词在字段里出现次数（封顶 3，避免长正文刷分）。 */
function hitsOf(hay: string, token: string): number {
  let count: number = 0;
  let at: number = hay.indexOf(token);
  while (at >= 0 && count < 3) {
    count++;
    at = hay.indexOf(token, at + token.length);
  }
  return count;
}

interface ScoredFavorite {
  item: FavoriteItem;
  score: number;
  index: number;
}

export function searchFavorites(items: FavoriteItem[], query: string, tag: string): FavoriteItem[] {
  const t: string = tag.trim().toLowerCase();
  const tokens: string[] = favoriteQueryTokens(query);
  const phrase: string = query.trim().toLowerCase();
  const scored: ScoredFavorite[] = [];
  for (let i: number = 0; i < items.length; i++) {
    const it: FavoriteItem = items[i];
    const tags: string = fieldOf(it.tags);
    if (t.length > 0 && tags.indexOf(t) < 0) {
      continue;
    }
    if (tokens.length === 0) {
      scored.push({ item: it, score: 0, index: i });
      continue;
    }
    const title: string = fieldOf(it.title);
    const body: string = fieldOf(it.body);
    const note: string = fieldOf(it.note);
    const path: string = fieldOf(it.path);
    let score: number = 0;
    let allHit: boolean = true;
    for (const token of tokens) {
      const inTitle: number = hitsOf(title, token);
      const inTags: number = hitsOf(tags, token);
      const inNote: number = hitsOf(note, token);
      const inPath: number = hitsOf(path, token);
      const inBody: number = hitsOf(body, token);
      if (inTitle + inTags + inNote + inPath + inBody === 0) {
        allHit = false;
        break;
      }
      // 标题加权最高；标题开头命中再加一点（更像在找这一条）。
      score += inTitle * 10 + inTags * 6 + inNote * 3 + inPath * 2 + inBody;
      if (title.indexOf(token) === 0) {
        score += 4;
      }
    }
    if (!allHit) {
      continue;
    }
    if (tokens.length > 1 && phrase.length > 0) {
      if (title.indexOf(phrase) >= 0) {
        score += 15;
      } else if (body.indexOf(phrase) >= 0) {
        score += 5;
      }
    }
    scored.push({ item: it, score: score, index: i });
  }
  if (tokens.length === 0) {
    return scored.map((s: ScoredFavorite) => s.item);
  }
  scored.sort((a: ScoredFavorite, b: ScoredFavorite) => {
    if (b.score !== a.score) {
      return b.score - a.score;
    }
    const byTime: number = (b.item.createdAt ? b.item.createdAt : 0) -
      (a.item.createdAt ? a.item.createdAt : 0);
    return byTime !== 0 ? byTime : a.index - b.index;
  });
  return scored.map((s: ScoredFavorite) => s.item);
}
