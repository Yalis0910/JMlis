export interface AlbumSummary {
  album_id: string;
  title: string;
  author?: string;
  tags: string[];
  category?: string;
  cover_url: string;
}

export interface AlbumEpisode {
  photo_id: string;
  index: number;
  name: string;
}

export interface AlbumDetail extends AlbumSummary {
  authors: string[];
  actors: string[];
  works: string[];
  description: string;
  page_count: number;
  views: string;
  likes: string;
  comment_count: number;
  pub_date: string;
  update_date: string;
  episodes: AlbumEpisode[];
  related: AlbumSummary[];
  is_favorite: boolean;
  liked?: boolean;
}

export interface PhotoImage {
  index: number;
  filename: string;
  raw_url: string;
  proxy_url: string;
  scramble_id: string;
}

export interface PhotoDetail {
  photo_id: string;
  album_id: string;
  name: string;
  sort: number | string;
  scramble_id: string;
  image_count: number;
  images: PhotoImage[];
}

export interface CommentReply {
  cid: string;
  username: string;
  content: string;
  addtime: string;
  photo?: string;
}

export interface CommentItem {
  cid: string;
  album_id?: string;
  username: string;
  level?: number | null;
  level_name?: string;
  content: string;
  likes: string;
  addtime: string;
  spoiler: boolean;
  replies: CommentReply[];
}

export interface CategoryBlock {
  title?: string;
  content?: unknown[];
  tags?: string[];
}

export interface CategoriesMeta {
  categories: Array<Record<string, unknown>>;
  blocks: CategoryBlock[];
  sub_categories?: Record<string, { cid?: string; slug: string; name: string }[]>;
}

export interface DailyDayCell {
  day: number;
  label: string;
  signed: boolean | null;
  bonus: boolean;
}

export interface DailyCheckinInfo {
  daily_id: string;
  event_name: string;
  progress_text: string;
  streak_days: number;
  checked_in_today: boolean;
  rewards: {
    three_days_coin: string;
    three_days_exp: string;
    seven_days_coin: string;
    seven_days_exp: string;
  };
  days: DailyDayCell[];
}

export interface PageResult {
  albums: AlbumSummary[];
  total: number;
  page_count: number;
  page_size: number;
  folders?: { folder_id: string; name: string }[];
}

export interface DownloadTask {
  task_id: string;
  album_id: string;
  photo_id?: string | null;
  title: string;
  status: 'pending' | 'running' | 'completed' | 'failed' | 'cancelled';
  download_type: 'folder' | 'zip' | 'cbz' | 'pdf' | 'long_img';
  package_mode?: 'album' | 'chapter';
  progress: number;
  completed_count: number;
  total_count: number;
  current_chapter_index: number;
  total_chapters: number;
  output_path: string;
  error?: string | null;
  created_at: number;
  updated_at: number;
}

export interface LocalComic {
  album_id: string;
  title: string;
  author: string;
  tags: string[];
  path: string;
  format: 'folder' | 'zip' | 'pdf';
  chapter_count: number;
  page_count: number;
  size_bytes: number;
  from_jmlis?: boolean;
  scanned_at: number;
}

export interface HistoryItem {
  album_id: string;
  photo_id: string;
  source?: 'online' | 'local' | 'offline';
  title: string;
  chapter_title: string;
  cover_url: string;
  page_index: number;
  total_pages: number;
  scroll_ratio?: number;
  updated_at: number;
  deleted?: number | boolean;
  from_jmlis?: boolean | null;
  local_format?: 'folder' | 'zip' | 'pdf' | null;
}

export interface BookmarkItem {
  bookmark_id: string;
  album_id: string;
  photo_id: string;
  source: 'online' | 'local';
  title: string;
  chapter_title: string;
  cover_url: string;
  page_index: number;
  note: string;
  created_at: number;
  updated_at: number;
  deleted?: number | boolean;
}

export interface LocalShelf {
  shelf_id: string;
  name: string;
  description: string;
  item_count: number;
  created_at: number;
  updated_at: number;
}

export interface LocalShelfItem {
  shelf_id: string;
  album_id: string;
  title: string;
  author: string;
  cover_url: string;
  tags: string[];
  added_at: number;
  updated_at: number;
}

export interface TrackedComic {
  album_id: string;
  title: string;
  cover_url: string;
  known_chapter_count: number;
  latest_photo_id: string;
  has_update: number | boolean;
  last_checked_at: number;
  updated_at: number;
  remote_chapter_count?: number;
}

export interface UserStatus {
  is_logged_in: boolean;
  username: string;
  impl: string;
  login_time: number;
  profile: Record<string, unknown>;
}

export interface FavoriteTagItem {
  tag: string;
  updated_at: string;
}

export interface CloudTrackingItem {
  album_id: string;
  title: string;
  cover_url: string;
  update_at: string;
}

export interface CloudTrackingPage {
  items: CloudTrackingItem[];
  total: number;
  page: number;
}

export interface NovelSummary {
  id: string;
  name: string;
  author: string;
  cover_url: string;
  raw_image?: string;
  liked?: boolean;
  is_favorite?: boolean | null;
  update_at?: string;
  likes?: string;
  last_chapter_index?: string;
  last_chapter_title?: string;
}

export interface NovelChapterMeta {
  ncid: string;
  title: string;
  sort: string;
  created_at?: string;
  status?: string;
  on_at?: string;
  buy_nc?: string;
  is_need_buy_nc?: boolean;
  is_need_login?: boolean;
  is_new?: boolean;
  purchased?: boolean;
}

export interface NovelDetail {
  id: string;
  series_id?: string;
  name: string;
  cover_url: string;
  addtime?: string;
  description: string;
  total_views: string;
  likes: string;
  is_end: boolean;
  serial_status?: string;
  author: string;
  tags: string[];
  liked: boolean;
  is_favorite: boolean | null;
  chapters: NovelChapterMeta[];
  related: NovelSummary[];
  comments: CommentItem[];
}

export interface NovelChapterContent {
  ncid: string;
  nid: string;
  name: string;
  title: string;
  content_text: string;
  paragraphs: string[];
  last_chapter_title?: string;
  total_favorites?: string;
  total_views?: string;
  total_likes?: string;
  addtime?: string;
  adddt?: string;
  liked?: boolean;
  is_favorite?: boolean | null;
  related: NovelSummary[];
}

export interface NovelFavoritesPage {
  novels: NovelSummary[];
  folders: Array<{ folder_id: string; name: string }>;
  count: number;
  total: number;
  page: number;
}

export interface CreatorAuthorMeta {
  id: string;
  name: string;
  avatar_url: string;
  background_url: string;
  update_date?: string;
}

export interface CreatorWorkMeta {
  id: string;
  name: string;
  cover_url: string;
  platform_name?: string;
  work_date?: string;
  author_name?: string;
  author_id?: string;
}

export interface CreatorSponsor {
  platform_url: string;
  platform_name: string;
}

export interface CreatorAuthorWorksPage {
  creator_id: string;
  work_title: string;
  author_name: string;
  work_date: string;
  avatar_url: string;
  background_url: string;
  sponsors: CreatorSponsor[];
  works: CreatorWorkMeta[];
  filters: Record<string, unknown>;
  error?: string;
}

export interface CreatorWorkDetail {
  id: string;
  name: string;
  total_page: number;
  images: Array<{ page: number; raw_url: string; proxy_url: string }>;
  content: string;
  addtime?: string;
  adddt?: string;
}

export interface SyncPreferencesData {
  blocked_tags: string[];
  updated_at: number;
  blocked_tags_updated_at?: number;
  local_favorite_tags: string[];
  local_favorite_tags_updated_at: number;
}

const TOKEN_KEY = 'jm_panel_token';

export function getPanelToken(): string {
  return localStorage.getItem(TOKEN_KEY) || '';
}

export function setPanelToken(token: string) {
  if (token) localStorage.setItem(TOKEN_KEY, token);
  else localStorage.removeItem(TOKEN_KEY);
}

/** 为受 PIN 锁保护的图片或文件 URL（/api/v2/library 与 /api/v2/media）自动附加 token 查询参数。 */
export function withPanelToken(url: string): string {
  if (!url) return url;
  const token = getPanelToken();
  if (!token || (!url.startsWith('/api/v2/library') && !url.startsWith('/api/v2/media'))) {
    return url;
  }
  if (url.includes('token=')) return url;
  const sep = url.includes('?') ? '&' : '?';
  return `${url}${sep}token=${encodeURIComponent(token)}`;
}

import { useAppStore } from '../stores/useAppStore';

export class ApiError extends Error {
  status: number;
  constructor(message: string, status: number) {
    super(message);
    this.status = status;
  }
}

function formatApiErrorDetail(detail: unknown, status: number): string {
  if (typeof detail === 'string' && detail.trim()) return detail;
  if (Array.isArray(detail) && detail.length > 0) {
    const msgs = detail
      .map((item) => {
        if (typeof item === 'string') return item;
        if (item && typeof item === 'object') {
          const obj = item as { loc?: unknown[]; msg?: string };
          const loc = Array.isArray(obj.loc) ? obj.loc.filter((x) => x !== 'body').join('.') : '';
          const msg = obj.msg || JSON.stringify(item);
          return loc ? `${loc}: ${msg}` : msg;
        }
        return String(item);
      })
      .filter(Boolean);
    if (msgs.length > 0) return msgs.slice(0, 3).join('；');
  }
  if (detail && typeof detail === 'object') {
    try {
      return JSON.stringify(detail);
    } catch {
      return `HTTP ${status}`;
    }
  }
  return `HTTP ${status}`;
}

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  const token = getPanelToken();
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    ...(init?.headers as Record<string, string> | undefined),
  };
  if (token) headers['X-Panel-Token'] = token;

  const res = await fetch(`/api/v2${path}`, { ...init, headers });
  const body = await res.json().catch(() => null);
  if (!res.ok) {
    if (
      res.status === 401 &&
      path !== '/system/unlock' &&
      res.headers.get('X-Pin-Required') === '1'
    ) {
      try {
        localStorage.removeItem('jm_panel_token');
      } catch {
        // ignore storage errors
      }
      useAppStore.getState().setPinRequired(true);
    }
    throw new ApiError(formatApiErrorDetail(body?.detail, res.status), res.status);
  }
  if (!body || body.code !== 0) {
    throw new ApiError(body?.message || '请求失败', res.status);
  }
  return body.data as T;
}

export const api = {
  health: () => request<{ status: string; version: string; pin_enabled: boolean }>('/system/health'),
  unlock: (pin: string) => request<{ token: string }>('/system/unlock', { method: 'POST', body: JSON.stringify({ pin }) }),
  getSettings: () => request<{ panel: Record<string, any>; cache: Record<string, any>; option: Record<string, any> }>('/system/settings'),
  updateSettings: (patch: Record<string, any>) => request<{ panel: Record<string, any>; cache: Record<string, any> }>('/system/settings', { method: 'PUT', body: JSON.stringify(patch) }),
  getOption: () => request<Record<string, any>>('/system/option'),
  updateOption: (patch: Record<string, any>) => request('/system/option', { method: 'PUT', body: JSON.stringify(patch) }),
  testProxy: (payload: { proxy_url: string; proxy_username?: string; proxy_password?: string }) =>
    request<{
      reachable: boolean;
      jm_reachable: boolean;
      latency_ms: number;
      status_code?: number | null;
      target?: string;
      message: string;
    }>('/system/proxy/test', { method: 'POST', body: JSON.stringify(payload) }),
  configurePin: (enabled: boolean, pin?: string) =>
    request<{ pin_enabled: boolean; token?: string }>('/system/pin', {
      method: 'POST',
      body: JSON.stringify({ enabled, pin }),
    }),
  clearCache: () => request('/system/cache/clear', { method: 'POST' }),
  getDomains: () => request<{ api_domains: string[]; html_domains: string[]; image_domains?: string[] }>('/system/domains'),
  probeDomains: () =>
    request<{
      api: Array<{ domain: string; reachable: boolean; latency_ms: number | null; status_code: number | null; error: string }>;
      html: Array<{ domain: string; reachable: boolean; latency_ms: number | null; status_code: number | null; error: string }>;
      image: Array<{ domain: string; reachable: boolean; latency_ms: number | null; status_code: number | null; error: string }>;
    }>('/system/domains/probe', { method: 'POST' }),
  pinDomain: (payload: { kind: 'api' | 'html' | 'image'; domain?: string; order?: string[] }) =>
    request<{ api_domains: string[]; html_domains: string[]; image_domains?: string[] }>('/system/domains/pin', {
      method: 'POST',
      body: JSON.stringify(payload),
    }),

  getPromote: (page = 1) =>
    request<{
      sections: {
        id: string;
        title: string;
        slug: string;
        type: string;
        filter_val?: string;
        albums: AlbumSummary[];
      }[];
    }>(`/discovery/promote?page=${page}`),
  getPromoteList: (promoteId: string, page = 1) =>
    request<PageResult & { page?: number }>(`/discovery/promote/${encodeURIComponent(promoteId)}?page=${page}`),
  getLatest: (page = 1) =>
    request<{ albums: AlbumSummary[]; page: number; page_size?: number; has_next?: boolean }>(
      `/discovery/latest?page=${page}`
    ),
  getCategoriesMeta: () => request<CategoriesMeta>('/discovery/categories'),
  getHotTags: () => request<{ tags: string[]; total?: number }>('/discovery/hot-tags'),
  getWeekMeta: () => request<{ categories: { id: string; title: string; time?: string }[]; types: { id: string; title: string }[] }>('/discovery/week'),
  getWeekFilter: (categoryId: string, typeId = 'manga') => request<{ albums: AlbumSummary[]; total: number }>(`/discovery/week/filter?category_id=${encodeURIComponent(categoryId)}&type_id=${encodeURIComponent(typeId)}`),
  getRanking: (type: 'day' | 'week' | 'month' | 'all' | 'likes' | 'latest', page = 1, category = '0') => request<PageResult>(`/discovery/ranking/${type}?page=${page}&category=${encodeURIComponent(category)}`),
  getForum: (page = 1) => request<{ comments: CommentItem[]; total: number; page: number; page_count: number }>(`/discovery/forum?page=${page}`),
  getCategoryFilter: (params: { page?: number; time?: string; order_by?: string; category?: string; sub_category?: string }) => {
    const qs = new URLSearchParams({
      page: String(params.page ?? 1),
      time: params.time ?? 'a',
      order_by: params.order_by ?? 'mv',
      category: params.category ?? '0',
    });
    if (params.sub_category) qs.set('sub_category', params.sub_category);
    return request<PageResult>(`/discovery/filter?${qs.toString()}`);
  },

  search: (params: { q: string; type?: string; page?: number; order_by?: string; time?: string; category?: string; sub_category?: string }) => {
    const qs = new URLSearchParams({
      q: params.q,
      type: params.type ?? 'all',
      page: String(params.page ?? 1),
      order_by: params.order_by ?? 'mr',
      time: params.time ?? 'a',
      category: params.category ?? '0',
    });
    if (params.sub_category) qs.set('sub_category', params.sub_category);
    return request<PageResult>(`/search?${qs.toString()}`);
  },

  getAlbum: (albumId: string) => request<AlbumDetail>(`/album/${albumId}`),
  getPhoto: (photoId: string) => request<PhotoDetail>(`/photo/${photoId}`),
  getComments: (albumId: string, page = 1) => request<{ comments: CommentItem[]; total: number; page: number }>(`/album/${albumId}/comments?page=${page}`),
  postComment: (albumId: string, comment: string, commentId?: string, spoiler = false) =>
    request(`/album/${albumId}/comments`, { method: 'POST', body: JSON.stringify({ comment, comment_id: commentId, spoiler }) }),

  getUserStatus: () => request<UserStatus>('/user/status'),
  login: (username: string, password: string, impl = 'api') =>
    request<UserStatus>('/user/login', { method: 'POST', body: JSON.stringify({ username, password, impl }) }),
  logout: () => request('/user/logout', { method: 'POST' }),
  getFavorites: (page = 1, folderId = '0', orderBy = 'mr') =>
    request<PageResult>(`/user/favorites?page=${page}&folder_id=${encodeURIComponent(folderId)}&order_by=${orderBy}`),
  addFavorite: (albumId: string, folderId = '0') =>
    request(`/user/favorites/${albumId}`, { method: 'POST', body: JSON.stringify({ folder_id: folderId }) }),
  removeFavorite: (albumId: string) => request(`/user/favorites/${albumId}`, { method: 'DELETE' }),
  manageFavoriteFolder: (payload: {
    type: 'add' | 'edit' | 'del' | 'move';
    folder_id?: string;
    folder_name?: string;
    album_id?: string;
  }) =>
    request<{ status?: string; msg?: string }>('/user/favorites/folder', {
      method: 'POST',
      body: JSON.stringify(payload),
    }),
  getFavoriteTags: () =>
    request<{ tags: FavoriteTagItem[]; total: number }>('/user/favorite-tags'),
  addFavoriteTags: (tags: string[]) =>
    request<{ tags: FavoriteTagItem[]; total: number }>('/user/favorite-tags', {
      method: 'POST',
      body: JSON.stringify({ tags }),
    }),
  removeFavoriteTags: (tags: string[]) =>
    request<{ tags: FavoriteTagItem[]; total: number }>('/user/favorite-tags', {
      method: 'DELETE',
      body: JSON.stringify({ tags }),
    }),
  getDailyInfo: () => request<DailyCheckinInfo>('/user/daily'),
  dailyCheckin: () => request<{ code: number; msg: string; already_checked_in: boolean }>('/user/checkin', { method: 'POST' }),
  getCloudTrackingList: (page = 1) => request<CloudTrackingPage>(`/user/tracking?page=${page}`),
  getCloudTrackingStatus: (albumId: string) =>
    request<{ album_id: string; is_tracking: boolean }>(`/user/tracking/${encodeURIComponent(albumId)}`),
  toggleCloudTracking: (albumId: string) =>
    request<{ album_id: string; is_tracking: boolean }>(`/user/tracking/${encodeURIComponent(albumId)}`, {
      method: 'POST',
    }),

  listDownloads: () => request<DownloadTask[]>('/download/tasks'),
  createDownload: (
    albumId: string,
    downloadType: DownloadTask['download_type'] = 'folder',
    photoId?: string,
    packageMode: 'album' | 'chapter' = 'album'
  ) =>
    request<DownloadTask>('/download/tasks', {
      method: 'POST',
      body: JSON.stringify({
        album_id: albumId,
        download_type: downloadType,
        photo_id: photoId,
        package_mode: packageMode,
      }),
    }),
  createBatchDownload: (
    items: Array<{
      album_id: string;
      photo_id?: string;
      download_type?: DownloadTask['download_type'];
      package_mode?: 'album' | 'chapter';
    }>,
    downloadType: DownloadTask['download_type'] = 'folder',
    packageMode: 'album' | 'chapter' = 'album'
  ) =>
    request<DownloadTask[]>('/download/batch', {
      method: 'POST',
      body: JSON.stringify({ items, download_type: downloadType, package_mode: packageMode }),
    }),
  cancelDownload: (taskId: string) => request(`/download/tasks/${taskId}/cancel`, { method: 'POST' }),
  retryDownload: (taskId: string) => request<DownloadTask>(`/download/tasks/${taskId}/retry`, { method: 'POST' }),
  deleteDownload: (taskId: string) => request(`/download/tasks/${taskId}`, { method: 'DELETE' }),
  clearFinishedDownloads: () => request('/download/clear-finished', { method: 'POST' }),

  listLibrary: () => request<LocalComic[]>('/library'),
  scanLibrary: () => request<{ count: number; items: LocalComic[] }>('/library/scan', { method: 'POST' }),
  getLibraryDetail: (albumId: string) =>
    request<LocalComic & { chapters: { chapter_id: string; index: number; name: string; page_count: number }[] }>(`/library/${albumId}`),
  getLibraryChapter: (albumId: string, chapterId: string) =>
    request<{ album_id: string; chapter_id: string; pages: { index: number; filename: string; url: string }[] }>(`/library/${albumId}/chapters/${chapterId}`),
  getLibraryExportUrl: (albumId: string, inline = false, format: 'zip' | 'cbz' = 'zip', chapterId?: string) => {
    const qs = new URLSearchParams();
    if (inline) qs.set('inline', 'true');
    if (format !== 'zip') qs.set('format', format);
    if (chapterId) qs.set('chapter_id', chapterId);
    const q = qs.toString();
    return withPanelToken(`/api/v2/library/${encodeURIComponent(albumId)}/export${q ? `?${q}` : ''}`);
  },
  scrapeLibraryItem: (albumId: string, jmAlbumId?: string) =>
    request<LocalComic>(`/library/${encodeURIComponent(albumId)}/scrape`, {
      method: 'POST',
      body: JSON.stringify({ jm_album_id: jmAlbumId || undefined }),
    }),
  updateLibraryMeta: (albumId: string, payload: { title?: string; author?: string; tags?: string[] }) =>
    request<LocalComic>(`/library/${encodeURIComponent(albumId)}/meta`, {
      method: 'PATCH',
      body: JSON.stringify(payload),
    }),
  deleteLibraryItem: (albumId: string, removeFiles = false) =>
    request(`/library/${albumId}?remove_files=${removeFiles}`, { method: 'DELETE' }),
  batchScrapeLibrary: (albumIds?: string[]) =>
    request<{ scraped: number; failed: number; items: LocalComic[]; errors: Array<{ album_id: string; error: string }> }>(
      '/library/batch-scrape',
      { method: 'POST', body: JSON.stringify({ album_ids: albumIds }) }
    ),
  batchDeleteLibrary: (albumIds: string[], removeFiles = false) =>
    request<{ deleted: number }>('/library/batch-delete', {
      method: 'POST',
      body: JSON.stringify({ album_ids: albumIds, remove_files: removeFiles }),
    }),

  listHistory: () => request<HistoryItem[]>('/sync/history'),
  saveHistory: (
    item: Omit<HistoryItem, 'updated_at'> & { updated_at?: number },
    init?: { keepalive?: boolean }
  ) =>
    request<HistoryItem>('/sync/history', {
      method: 'PUT',
      body: JSON.stringify(item),
      keepalive: init?.keepalive,
    }),
  deleteHistory: (albumId: string) => request(`/sync/history/${encodeURIComponent(albumId)}`, { method: 'DELETE' }),
  clearHistory: () => request('/sync/history', { method: 'DELETE' }),

  listBookmarks: (albumId?: string) =>
    request<BookmarkItem[]>(albumId ? `/sync/bookmarks?album_id=${encodeURIComponent(albumId)}` : '/sync/bookmarks'),
  saveBookmark: (item: Omit<BookmarkItem, 'bookmark_id' | 'created_at' | 'updated_at'> & { bookmark_id?: string }) =>
    request<BookmarkItem>('/sync/bookmarks', { method: 'PUT', body: JSON.stringify(item) }),
  deleteBookmark: (bookmarkId: string) =>
    request(`/sync/bookmarks/${encodeURIComponent(bookmarkId)}`, { method: 'DELETE' }),

  listShelves: () => request<LocalShelf[]>('/sync/shelves'),
  saveShelf: (payload: { shelf_id?: string; name: string; description?: string }) =>
    request<LocalShelf>('/sync/shelves', { method: 'POST', body: JSON.stringify(payload) }),
  deleteShelf: (shelfId: string) => request(`/sync/shelves/${encodeURIComponent(shelfId)}`, { method: 'DELETE' }),
  listAlbumShelves: (albumId: string) => request<string[]>(`/sync/shelves/by-album/${encodeURIComponent(albumId)}`),
  listShelfItems: (shelfId: string) => request<LocalShelfItem[]>(`/sync/shelves/${encodeURIComponent(shelfId)}/items`),
  addShelfItem: (shelfId: string, item: { album_id: string; title?: string; author?: string; cover_url?: string; tags?: string[] }) =>
    request<LocalShelfItem>(`/sync/shelves/${encodeURIComponent(shelfId)}/items`, { method: 'POST', body: JSON.stringify(item) }),
  removeShelfItem: (shelfId: string, albumId: string) =>
    request(`/sync/shelves/${encodeURIComponent(shelfId)}/items/${encodeURIComponent(albumId)}`, { method: 'DELETE' }),

  listTracked: () => request<TrackedComic[]>('/sync/tracked'),
  trackComic: (payload: { album_id: string; title?: string; cover_url?: string; known_chapter_count?: number; latest_photo_id?: string }) =>
    request<TrackedComic>('/sync/tracked', { method: 'POST', body: JSON.stringify(payload) }),
  untrackComic: (albumId: string) =>
    request(`/sync/tracked/${encodeURIComponent(albumId)}`, { method: 'DELETE' }),
  checkTrackedUpdates: (albumId?: string) =>
    request<{ checked: number; updates: number; items: TrackedComic[]; errors: Array<{ album_id: string; error: string }> }>(
      albumId ? `/sync/tracked/check?album_id=${encodeURIComponent(albumId)}` : '/sync/tracked/check',
      { method: 'POST' }
    ),
  ackTrackedUpdate: (albumId: string, knownChapterCount?: number, latestPhotoId?: string) => {
    const qs = new URLSearchParams();
    if (knownChapterCount != null) qs.set('known_chapter_count', String(knownChapterCount));
    if (latestPhotoId) qs.set('latest_photo_id', latestPhotoId);
    const q = qs.toString();
    return request<TrackedComic>(`/sync/tracked/${encodeURIComponent(albumId)}/ack${q ? `?${q}` : ''}`, { method: 'POST' });
  },
  importCloudTracked: () =>
    request<{ imported: number; total_cloud: number; items: TrackedComic[] }>('/sync/tracked/import-cloud', {
      method: 'POST',
    }),

  getNovelList: (order = 'mr', page = 1) =>
    request<{ novels: NovelSummary[]; total: number; page: number; order: string }>(
      `/novel/list?order=${encodeURIComponent(order)}&page=${page}`
    ),
  searchNovels: (q: string, page = 1) =>
    request<{ novels: NovelSummary[]; total: number; page: number }>(
      `/novel/search?q=${encodeURIComponent(q)}&page=${page}`
    ),
  getNovelDetail: (novelId: string) =>
    request<NovelDetail>(`/novel/${encodeURIComponent(novelId)}`),
  getNovelChapter: (chapterId: string, lang = '0') =>
    request<NovelChapterContent>(
      `/novel/chapter/${encodeURIComponent(chapterId)}?lang=${encodeURIComponent(lang)}`
    ),
  toggleNovelLike: (novelId: string) =>
    request(`/novel/${encodeURIComponent(novelId)}/like`, { method: 'POST' }),
  toggleNovelFavorite: (novelId: string, folderId?: string) =>
    request(`/novel/${encodeURIComponent(novelId)}/favorite`, {
      method: 'POST',
      ...(folderId !== undefined ? { body: JSON.stringify({ folder_id: folderId }) } : {}),
    }),
  getNovelFavorites: (page = 1, folderId = '', order = 'mr') => {
    const qs = new URLSearchParams({ page: String(page), order });
    if (folderId) qs.set('folder_id', folderId);
    return request<NovelFavoritesPage>(`/novel/favorites?${qs.toString()}`);
  },
  manageNovelFavoriteFolder: (payload: {
    type: 'add' | 'edit' | 'del' | 'move';
    folder_id?: string;
    folder_name?: string;
    novel_id?: string;
  }) =>
    request('/novel/favorites/folder', {
      method: 'POST',
      body: JSON.stringify(payload),
    }),
  getNovelComments: (novelId: string, page = 1, chapterId?: string) => {
    const qs = new URLSearchParams({ page: String(page) });
    if (chapterId) qs.set('chapter_id', chapterId);
    return request<{ comments: CommentItem[]; total: number; page: number }>(
      `/novel/${encodeURIComponent(novelId)}/comments?${qs.toString()}`
    );
  },
  postNovelComment: (novelId: string, comment: string, commentId?: string, chapterId?: string) =>
    request(`/novel/${encodeURIComponent(novelId)}/comments`, {
      method: 'POST',
      body: JSON.stringify({ comment, comment_id: commentId, chapter_id: chapterId }),
    }),

  getCreatorAuthors: (page = 1, q = '') => {
    const qs = new URLSearchParams({ page: String(page) });
    if (q) qs.set('q', q);
    return request<{ authors: CreatorAuthorMeta[]; total: number; page: number }>(
      `/creator/authors?${qs.toString()}`
    );
  },
  getCreatorWorks: (params: { page?: number; q?: string; lang?: string; source?: string } = {}) => {
    const qs = new URLSearchParams({ page: String(params.page ?? 1) });
    if (params.q) qs.set('q', params.q);
    if (params.lang) qs.set('lang', params.lang);
    if (params.source) qs.set('source', params.source);
    return request<{ works: CreatorWorkMeta[]; total: number; page: number; filters: Record<string, unknown> }>(
      `/creator/works?${qs.toString()}`
    );
  },
  getCreatorAuthorWorks: (creatorId: string, params: { page?: number; lang?: string; source?: string } = {}) => {
    const qs = new URLSearchParams({ page: String(params.page ?? 1) });
    if (params.lang) qs.set('lang', params.lang);
    if (params.source) qs.set('source', params.source);
    return request<CreatorAuthorWorksPage>(
      `/creator/author/${encodeURIComponent(creatorId)}?${qs.toString()}`
    );
  },
  getCreatorWorkInfo: (workId: string) =>
    request<{ work_id: string; work_date: string; author_name: string; work_title: string; related_works: CreatorWorkMeta[] }>(
      `/creator/work/${encodeURIComponent(workId)}/info`
    ),
  getCreatorWorkDetail: (workId: string) =>
    request<CreatorWorkDetail>(`/creator/work/${encodeURIComponent(workId)}`),

  getNetworkInfo: () =>
    request<{ port: number; urls: string[]; pin_enabled: boolean; pairing_uri: string }>('/system/network-info'),
  fetchAlbumTagsBatch: (
    albumIds: string[],
    options?: {
      fetchMissing?: boolean;
      htmlHint?: Record<string, unknown>;
    }
  ) =>
    request<{
      tags_map: Record<string, string[]>;
      attempted_ids?: string[];
      truncated?: boolean;
      cached: number;
      fetched: number;
      circuit_open: boolean;
    }>('/albums/tags', {
      method: 'POST',
      body: JSON.stringify({
        album_ids: albumIds,
        fetch_missing: options?.fetchMissing ?? true,
        html_hint: options?.htmlHint ?? null,
      }),
    }),
  getPreferences: () => request<SyncPreferencesData>('/sync/preferences'),
  updatePreferences: (payload: {
    blocked_tags?: string[];
    updated_at?: number;
    blocked_tags_updated_at?: number;
    local_favorite_tags?: string[];
    local_favorite_tags_updated_at?: number;
    merge?: boolean;
  }) =>
    request<SyncPreferencesData>('/sync/preferences', {
      method: 'PUT',
      body: JSON.stringify(payload),
    }),
  exportBackup: () => request<Record<string, unknown>>('/sync/backup'),
  restoreBackup: (payload: Record<string, unknown>) =>
    request<{ imported_history: number; imported_bookmarks: number; imported_shelves: number; imported_tracked: number }>(
      '/sync/restore',
      { method: 'POST', body: JSON.stringify(payload) }
    ),
};
