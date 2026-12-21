import { api, type HistoryItem, type LocalComic } from '../api/client';

export type HistoryNavAction =
  | {
      kind: 'detail';
      path: string;
      resumeSource: 'online' | 'local';
      resumePhotoId: string;
      resumePath?: string;
      isNovel?: boolean;
      showResumeButton: boolean;
    }
  | { kind: 'reader'; path: string; isNovel?: boolean; showResumeButton: false }
  | { kind: 'pdf'; url: string; isNovel?: boolean; showResumeButton: false }
  | { kind: 'phone_only'; isNovel?: boolean; showResumeButton: false };

export function isNovelHistoryItem(item: Pick<HistoryItem, 'album_id'>): boolean {
  return String(item.album_id).startsWith('novel:');
}

export function getNovelIdFromHistory(item: Pick<HistoryItem, 'album_id'>): string {
  const aid = String(item.album_id);
  return aid.startsWith('novel:') ? aid.slice('novel:'.length) : aid;
}

function resolveLocalPhotoId(item: HistoryItem): string {
  if (item.source === 'offline' && item.photo_id.startsWith('local_') && item.photo_id.includes('__')) {
    const parts = item.photo_id.split('__');
    return parts.slice(1).join('__') || item.photo_id;
  }
  return item.photo_id;
}

/**
 * 根据历史记录封面与本地书库条目，解析 Web 端可用的封面地址。
 * 避免手机同步过来的 `file://` 本地路径在浏览器中触发无效请求。
 */
export function resolveHistoryCoverUrl(item: HistoryItem, localItem?: LocalComic): string {
  const raw = item.cover_url || '';
  if (raw && !raw.startsWith('file://')) {
    if (isNovelHistoryItem(item) && (raw.startsWith('http://') || raw.startsWith('https://'))) {
      return `/api/v2/media/asset?url=${encodeURIComponent(raw)}`;
    }
    return raw;
  }
  if (localItem) {
    return localItem.format === 'pdf' ? '' : `/api/v2/library/${encodeURIComponent(item.album_id)}/cover`;
  }
  if (item.source === 'offline' || item.source === 'local' || item.local_format === 'pdf') {
    return '';
  }
  if (/^\d+$/.test(item.album_id)) {
    return `/api/v2/media/cover/${item.album_id}`;
  }
  return '';
}

/**
 * 判定阅读历史条目的跳转目标：
 * - 轻小说（`novel:<id>`）：卡片进小说详情页，续读按钮直达上次阅读章节；
 * - 线上漫画与 JMLis 下载（或已绑定同名 JM 车号）的本地漫画：保持原逻辑，卡片进详情页并显示「续读」按钮；
 * - 外部导入的非 JM 本地漫画：点击卡片直接进阅读器（或 PDF 预览），并隐藏「续读」按钮，避免请求 JM 服务端报错。
 */
export function resolveHistoryNavigation(item: HistoryItem, localItem?: LocalComic): HistoryNavAction {
  if (isNovelHistoryItem(item)) {
    const novelId = getNovelIdFromHistory(item);
    const hasChapter = Boolean(item.photo_id);
    const encNovelId = encodeURIComponent(novelId);
    const encPhotoId = encodeURIComponent(item.photo_id);
    return {
      kind: 'detail',
      path: `/novel/${encNovelId}`,
      resumeSource: 'online',
      resumePhotoId: item.photo_id,
      resumePath: hasChapter ? `/novel/${encNovelId}/chapter/${encPhotoId}` : `/novel/${encNovelId}`,
      isNovel: true,
      showResumeButton: hasChapter,
    };
  }
  const source = item.source || 'online';
  const isNumericId = /^\d+$/.test(item.album_id);

  if (source === 'offline' && !localItem) {
    if (isNumericId && item.from_jmlis !== false) {
      return {
        kind: 'detail',
        path: `/album/${item.album_id}`,
        resumeSource: 'online',
        resumePhotoId: item.photo_id,
        showResumeButton: /^\d+$/.test(item.photo_id),
      };
    }
    return { kind: 'phone_only', showResumeButton: false };
  }

  if (source === 'local' || (source === 'offline' && localItem)) {
    const isJmlis = localItem
      ? Boolean(localItem.from_jmlis)
      : item.from_jmlis ?? isNumericId;
    const localPhotoId = resolveLocalPhotoId(item);

    if (isJmlis) {
      return {
        kind: 'detail',
        path: `/album/${item.album_id}`,
        resumeSource: 'local',
        resumePhotoId: localPhotoId,
        showResumeButton: true,
      };
    }

    const fmt = localItem?.format ?? item.local_format;
    if (fmt === 'pdf') {
      return {
        kind: 'pdf',
        url: api.getLibraryExportUrl(item.album_id, true),
        showResumeButton: false,
      };
    }

    return {
      kind: 'reader',
      path: `/read/local/${encodeURIComponent(item.album_id)}/${encodeURIComponent(localPhotoId)}?page=${item.page_index}`,
      showResumeButton: false,
    };
  }

  return {
    kind: 'detail',
    path: `/album/${item.album_id}`,
    resumeSource: 'online',
    resumePhotoId: item.photo_id,
    showResumeButton: true,
  };
}
