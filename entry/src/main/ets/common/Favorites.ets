/**
 * 本地离线收藏库（1.0.6 同步安卓版 Favorites）。
 * 存 preferences 的 setting_favorites_v1（JSON 数组），不经宿主、不含凭据。
 * 全文搜索为本地子串匹配（标题/正文/标签/备注），与安卓 FTS4 语义对齐到可用级。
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

export function searchFavorites(items: FavoriteItem[], query: string, tag: string): FavoriteItem[] {
  const q: string = query.trim().toLowerCase();
  const t: string = tag.trim().toLowerCase();
  return items.filter((it: FavoriteItem) => {
    if (t.length > 0 && it.tags.toLowerCase().indexOf(t) < 0) {
      return false;
    }
    if (q.length === 0) {
      return true;
    }
    const hay: string = (it.title + '\n' + it.body + '\n' + it.tags + '\n' + it.note + '\n' + it.path).toLowerCase();
    return hay.indexOf(q) >= 0;
  });
}
