import React, { useMemo, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { BellRing, BookOpen, Bookmark, CalendarCheck, CalendarDays, Check, Download, FolderHeart, HardDrive, LogOut, Pencil, Plus, RefreshCw, Search, Sparkles, Trash2 } from 'lucide-react';
import { api, getPanelToken, type BookmarkItem, type LocalComic } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { ComicCard } from '../../components/liquid/ComicCard';
import { CoverImage } from '../../components/liquid/CoverImage';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { BottomSheet, ConfirmSheet, InsetGroup, InsetRow, PaginationBar, PillSelect, SegmentedControl, SkeletonCardGrid } from '../../components/liquid/LiquidControls';

export function FavoritesPage() {
  const [params, setParams] = useSearchParams();
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const { showToast } = useAppStore();

  const activeTab = (params.get('tab') as 'fav' | 'shelves' | 'tracked' | 'bookmarks' | 'history') || 'fav';
  const shelfSubTab = (params.get('sub') as 'items' | 'downloaded') || 'items';
  const [folderId, setFolderId] = useState('0');
  const [orderBy, setOrderBy] = useState('mr');
  const [page, setPage] = useState(1);
  const [dailyOpen, setDailyOpen] = useState(false);
  const [selectedShelfId, setSelectedShelfId] = useState<string>('');
  const [newShelfName, setNewShelfName] = useState('');
  const [renameTarget, setRenameTarget] = useState<{ shelf_id: string; name: string } | null>(null);
  const [renameValue, setRenameValue] = useState('');
  const [editingBookmark, setEditingBookmark] = useState<BookmarkItem | null>(null);
  const [bookmarkNoteDraft, setBookmarkNoteDraft] = useState('');
  const [downloadedFilter, setDownloadedFilter] = useState('');
  const [downloadedFormat, setDownloadedFormat] = useState<'all' | 'folder' | 'zip' | 'pdf'>('all');
  const [downloadedReadFilter, setDownloadedReadFilter] = useState<'all' | 'unread' | 'reading' | 'finished'>('all');
  const [downloadedSortBy, setDownloadedSortBy] = useState<'scanned_at' | 'size_bytes' | 'page_count' | 'title'>('scanned_at');
  const [selectedDownloaded, setSelectedDownloaded] = useState<LocalComic | null>(null);
  const [scrapeJmId, setScrapeJmId] = useState('');
  const [editingMeta, setEditingMeta] = useState(false);
  const [metaTitle, setMetaTitle] = useState('');
  const [metaAuthor, setMetaAuthor] = useState('');
  const [metaTags, setMetaTags] = useState('');
  const [batchLibMode, setBatchLibMode] = useState(false);
  const [selectedLibIds, setSelectedLibIds] = useState<string[]>([]);
  const [confirmAction, setConfirmAction] = useState<
    | { type: 'deleteShelf'; shelfId: string; name: string }
    | { type: 'clearHistory' }
    | { type: 'deleteLocal'; albumId: string; title: string }
    | { type: 'batchDeleteLocal'; ids: string[] }
    | null
  >(null);
  const [confirmLoading, setConfirmLoading] = useState(false);

  const [username, setUsername] = useState('');
  const [password, setPassword] = useState('');
  const [impl, setImpl] = useState<'api' | 'html'>('api');

  const { data: status } = useQuery({
    queryKey: ['userStatus'],
    queryFn: api.getUserStatus,
  });

  const { data: favData, isLoading: favLoading, error: favError } = useQuery({
    queryKey: ['favorites', page, folderId, orderBy],
    queryFn: () => api.getFavorites(page, folderId, orderBy),
    enabled: !!status?.is_logged_in && activeTab === 'fav',
  });

  const { data: history = [] } = useQuery({
    queryKey: ['history'],
    queryFn: api.listHistory,
    enabled: activeTab === 'history' || (activeTab === 'shelves' && shelfSubTab === 'downloaded'),
  });

  const { data: shelves = [] } = useQuery({
    queryKey: ['shelves'],
    queryFn: api.listShelves,
    enabled: activeTab === 'shelves',
  });

  const activeShelfId = selectedShelfId || shelves[0]?.shelf_id || '';
  const { data: shelfItems = [] } = useQuery({
    queryKey: ['shelfItems', activeShelfId],
    queryFn: () => api.listShelfItems(activeShelfId),
    enabled: activeTab === 'shelves' && shelfSubTab === 'items' && !!activeShelfId,
  });

  const { data: localLibrary = [], isLoading: libraryLoading } = useQuery({
    queryKey: ['library'],
    queryFn: api.listLibrary,
    enabled: activeTab === 'shelves',
  });

  const { data: downloadTasks = [] } = useQuery({
    queryKey: ['downloads'],
    queryFn: api.listDownloads,
    enabled: activeTab === 'shelves' && shelfSubTab === 'downloaded',
  });

  const { data: selectedDownloadedDetail } = useQuery({
    queryKey: ['libraryDetail', selectedDownloaded?.album_id],
    queryFn: () => api.getLibraryDetail(selectedDownloaded!.album_id),
    enabled: !!selectedDownloaded,
  });

  const scanLibraryMutation = useMutation({
    mutationFn: api.scanLibrary,
    onSuccess: (res) => {
      showToast(`扫描完成，共 ${res.count} 本已下载漫画`, 'success');
      queryClient.setQueryData(['library'], res.items);
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const deleteDownloadedMutation = useMutation({
    mutationFn: ({ id, removeFiles }: { id: string; removeFiles: boolean }) =>
      api.deleteLibraryItem(id, removeFiles),
    onSuccess: () => {
      setSelectedDownloaded(null);
      showToast('已删除', 'success');
      queryClient.invalidateQueries({ queryKey: ['library'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const batchScrapeMutation = useMutation({
    mutationFn: (ids?: string[]) => api.batchScrapeLibrary(ids),
    onSuccess: (res) => {
      showToast(
        res.failed > 0
          ? `批量刮削完成：成功 ${res.scraped} 本，失败 ${res.failed} 本`
          : `批量刮削成功 ${res.scraped} 本`,
        res.failed > 0 ? 'default' : 'success'
      );
      setSelectedLibIds([]);
      setBatchLibMode(false);
      queryClient.invalidateQueries({ queryKey: ['library'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const batchDeleteLibMutation = useMutation({
    mutationFn: (ids: string[]) => api.batchDeleteLibrary(ids, true),
    onSuccess: (res) => {
      showToast(`已移除 ${res.deleted} 本本地漫画`, 'success');
      setSelectedLibIds([]);
      setBatchLibMode(false);
      queryClient.invalidateQueries({ queryKey: ['library'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const scrapeDownloadedMutation = useMutation({
    mutationFn: ({ id, jmId }: { id: string; jmId?: string }) => api.scrapeLibraryItem(id, jmId),
    onSuccess: (updated) => {
      setSelectedDownloaded(updated);
      setScrapeJmId('');
      showToast('已从在线接口补全元信息', 'success');
      queryClient.invalidateQueries({ queryKey: ['library'] });
      queryClient.invalidateQueries({ queryKey: ['libraryDetail', updated.album_id] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const updateDownloadedMetaMutation = useMutation({
    mutationFn: () => {
      if (!selectedDownloaded) throw new Error('未选择漫画');
      return api.updateLibraryMeta(selectedDownloaded.album_id, {
        title: metaTitle.trim(),
        author: metaAuthor.trim(),
        tags: metaTags
          .split(/[,，\s]+/)
          .map((t) => t.trim())
          .filter(Boolean),
      });
    },
    onSuccess: (updated) => {
      setSelectedDownloaded(updated);
      setEditingMeta(false);
      showToast('本地元信息已保存', 'success');
      queryClient.invalidateQueries({ queryKey: ['library'] });
      queryClient.invalidateQueries({ queryKey: ['libraryDetail', updated.album_id] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const historyMap = useMemo(() => {
    const m = new Map<string, (typeof history)[number]>();
    for (const h of history) {
      m.set(String(h.album_id), h);
    }
    return m;
  }, [history]);

  const downloadedIds = useMemo(() => new Set(localLibrary.map((i) => String(i.album_id))), [localLibrary]);

  const filteredDownloaded = useMemo(() => {
    const q = downloadedFilter.trim().toLowerCase();
    const list = localLibrary.filter((item) => {
      if (downloadedFormat !== 'all' && item.format !== downloadedFormat) return false;
      if (downloadedReadFilter !== 'all') {
        const h = historyMap.get(String(item.album_id));
        const isFinished = Boolean(h && h.total_pages > 0 && h.page_index >= h.total_pages - 1);
        const isReading = Boolean(h && !isFinished);
        if (downloadedReadFilter === 'unread' && h) return false;
        if (downloadedReadFilter === 'reading' && !isReading) return false;
        if (downloadedReadFilter === 'finished' && !isFinished) return false;
      }
      if (!q) return true;
      return (
        item.title.toLowerCase().includes(q) ||
        item.album_id.toLowerCase().includes(q) ||
        item.author.toLowerCase().includes(q) ||
        item.tags.some((t) => t.toLowerCase().includes(q))
      );
    });
    return [...list].sort((a, b) => {
      if (downloadedSortBy === 'size_bytes') return b.size_bytes - a.size_bytes;
      if (downloadedSortBy === 'page_count') return b.page_count - a.page_count;
      if (downloadedSortBy === 'title') return a.title.localeCompare(b.title, 'zh-CN');
      return b.scanned_at - a.scanned_at || a.title.localeCompare(b.title, 'zh-CN');
    });
  }, [localLibrary, downloadedFilter, downloadedFormat, downloadedReadFilter, downloadedSortBy, historyMap]);

  const selectedDownloadedHistory = useMemo(
    () => (selectedDownloaded ? historyMap.get(String(selectedDownloaded.album_id)) : undefined),
    [historyMap, selectedDownloaded]
  );

  const activeDownloadTasks = useMemo(
    () => downloadTasks.filter((t) => t.status === 'running' || t.status === 'pending' || t.status === 'failed'),
    [downloadTasks]
  );

  const { data: bookmarks = [] } = useQuery({
    queryKey: ['bookmarks'],
    queryFn: () => api.listBookmarks(),
    enabled: activeTab === 'bookmarks',
  });

  const { data: tracked = [] } = useQuery({
    queryKey: ['tracked'],
    queryFn: api.listTracked,
    enabled: activeTab === 'tracked',
  });

  const checkTrackedMutation = useMutation({
    mutationFn: () => api.checkTrackedUpdates(),
    onSuccess: (res) => {
      showToast(
        res.updates > 0
          ? `检查完成，发现 ${res.updates} 部漫画有新章节`
          : `已检查 ${res.checked} 部漫画，暂无新章节`,
        res.updates > 0 ? 'success' : 'default'
      );
      queryClient.invalidateQueries({ queryKey: ['tracked'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const saveBookmarkNoteMutation = useMutation({
    mutationFn: async () => {
      if (!editingBookmark) return;
      return api.saveBookmark({
        bookmark_id: editingBookmark.bookmark_id,
        album_id: editingBookmark.album_id,
        photo_id: editingBookmark.photo_id,
        source: editingBookmark.source,
        title: editingBookmark.title,
        chapter_title: editingBookmark.chapter_title,
        cover_url: editingBookmark.cover_url,
        page_index: editingBookmark.page_index,
        note: bookmarkNoteDraft.trim(),
      });
    },
    onSuccess: () => {
      setEditingBookmark(null);
      setBookmarkNoteDraft('');
      showToast('书签备注已保存', 'success');
      queryClient.invalidateQueries({ queryKey: ['bookmarks'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const batchDownloadShelfMutation = useMutation({
    mutationFn: () =>
      api.createBatchDownload(
        shelfItems.map((it) => ({ album_id: it.album_id, download_type: 'folder' })),
        'folder'
      ),
    onSuccess: (tasks) => {
      showToast(`已将书单内 ${tasks.length} 部漫画加入下载队列`, 'success');
      queryClient.invalidateQueries({ queryKey: ['downloads'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const createShelfMutation = useMutation({
    mutationFn: () => api.saveShelf({ name: newShelfName.trim() }),
    onSuccess: (created) => {
      setNewShelfName('');
      setSelectedShelfId(created.shelf_id);
      showToast('书单已创建', 'success');
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const renameShelfMutation = useMutation({
    mutationFn: () => {
      if (!renameTarget) throw new Error('未选择书单');
      return api.saveShelf({ shelf_id: renameTarget.shelf_id, name: renameValue.trim() });
    },
    onSuccess: () => {
      setRenameTarget(null);
      setRenameValue('');
      showToast('书单已重命名', 'success');
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const loginMutation = useMutation({
    mutationFn: () => api.login(username.trim(), password, impl),
    onSuccess: () => {
      setPassword('');
      showToast('登录成功', 'success');
      queryClient.invalidateQueries({ queryKey: ['userStatus'] });
      queryClient.invalidateQueries({ queryKey: ['favorites'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const logoutMutation = useMutation({
    mutationFn: api.logout,
    onSuccess: () => {
      showToast('已退出登录');
      queryClient.invalidateQueries({ queryKey: ['userStatus'] });
    },
  });

  const checkinMutation = useMutation({
    mutationFn: api.dailyCheckin,
    onSuccess: (res) => {
      showToast(res.msg || (res.already_checked_in ? '今日已签到' : '签到成功'), 'success');
      queryClient.invalidateQueries({ queryKey: ['userStatus'] });
      queryClient.invalidateQueries({ queryKey: ['dailyInfo'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const { data: dailyInfo, isLoading: dailyLoading, error: dailyError } = useQuery({
    queryKey: ['dailyInfo'],
    queryFn: api.getDailyInfo,
    enabled: !!status?.is_logged_in && dailyOpen,
  });

  const exportCsv = () => {
    const token = getPanelToken();
    const qs = token ? `?token=${encodeURIComponent(token)}` : '';
    window.open(`/api/v2/user/favorites/export${qs}`, '_blank');
  };

  const folderOptions = [
    { value: '0', label: '全部收藏夹' },
    ...(favData?.folders || []).map((f) => ({ value: f.folder_id, label: f.name })),
  ];

  const expPct = Number(status?.profile?.exp_percent ?? 0);

  return (
    <div className="space-y-7">
      <div className="flex flex-col sm:flex-row sm:items-end sm:justify-between gap-4">
        <div>
          <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
            LIBRARY &amp; ACCOUNT
          </p>
          <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
            收藏与记录
          </h1>
        </div>
        <SegmentedControl
          value={activeTab}
          onChange={(t) => setParams({ tab: t })}
          options={[
            { value: 'fav', label: '云端收藏' },
            { value: 'shelves', label: '本地书单' },
            { value: 'tracked', label: '追漫' },
            { value: 'bookmarks', label: '书签' },
            { value: 'history', label: '历史' },
          ]}
        />
      </div>

      {activeTab === 'fav' && !status?.is_logged_in && (
        <form
          onSubmit={(e) => {
            e.preventDefault();
            if (username.trim() && password) loginMutation.mutate();
          }}
          className="liquid-solid-card p-7 sm:p-8 max-w-md mx-auto space-y-4"
        >
          <div>
            <h2 className="text-[22px] font-semibold tracking-tight">登录 JM 账号</h2>
            <p className="text-[13px] mt-1" style={{ color: 'var(--liquid-muted)' }}>
              凭据仅通过 AES-256-GCM 加密保存在本地服务端
            </p>
          </div>
          <input
            type="text"
            value={username}
            onChange={(e) => setUsername(e.target.value)}
            placeholder="用户名或邮箱"
            className="w-full min-h-[44px] rounded-full px-4 py-2.5 text-[15px] outline-none liquid-focus-ring"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
          />
          <input
            type="password"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
            placeholder="密码"
            className="w-full min-h-[44px] rounded-full px-4 py-2.5 text-[15px] outline-none liquid-focus-ring"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
          />
          <div className="flex items-center justify-between">
            <span className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
              登录通道
            </span>
            <SegmentedControl
              value={impl}
              onChange={setImpl}
              options={[
                { value: 'api', label: 'APP 端' },
                { value: 'html', label: '网页端' },
              ]}
            />
          </div>
          <button
            type="submit"
            disabled={loginMutation.isPending}
            className="w-full min-h-[46px] py-2.5 rounded-full text-[15px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            {loginMutation.isPending ? '登录中...' : '登录'}
          </button>
        </form>
      )}

      {activeTab === 'fav' && status?.is_logged_in && (
        <>
          <div className="liquid-solid-card p-6 flex flex-wrap items-center justify-between gap-4">
            <div className="flex items-center gap-3.5 min-w-0">
              <div
                className="w-12 h-12 rounded-full flex items-center justify-center text-[18px] font-semibold text-white shrink-0"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                {status.username.slice(0, 1).toUpperCase()}
              </div>
              <div className="min-w-0 space-y-1">
                <div className="flex items-center gap-2 flex-wrap">
                  <span className="text-[18px] font-semibold">{status.username}</span>
                  {Boolean(status.profile?.level_name) && (
                    <span
                      className="px-2.5 py-0.5 rounded-full text-[11px] font-semibold"
                      style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                    >
                      Lv.{String(status.profile?.level ?? 1)} · {String(status.profile.level_name)}
                    </span>
                  )}
                </div>
                <div className="flex items-center gap-3 text-[12px]" style={{ color: 'var(--liquid-muted)' }}>
                  <span>金币 {String(status.profile?.coin ?? 0)}</span>
                  <span>· 通道 {status.impl.toUpperCase()}</span>
                  {expPct > 0 && (
                    <span className="inline-flex items-center gap-1.5">
                      <span>EXP</span>
                      <span
                        className="inline-block w-16 h-1.5 rounded-full overflow-hidden"
                        style={{ backgroundColor: 'var(--liquid-fill-mid)' }}
                      >
                        <span
                          className="block h-full rounded-full"
                          style={{ width: `${Math.min(100, expPct)}%`, backgroundColor: 'var(--liquid-focus)' }}
                        />
                      </span>
                    </span>
                  )}
                </div>
              </div>
            </div>

            <div className="flex flex-wrap items-center gap-2">
              <button
                type="button"
                disabled={checkinMutation.isPending}
                onClick={() => checkinMutation.mutate()}
                className="min-h-[40px] inline-flex items-center gap-1.5 px-4 py-2 rounded-full text-[13px] font-semibold text-white cursor-pointer disabled:opacity-60 liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                <CalendarCheck className="w-3.5 h-3.5" /> {checkinMutation.isPending ? '签到中...' : '每日签到'}
              </button>
              <button
                type="button"
                onClick={() => setDailyOpen(true)}
                className="min-h-[40px] inline-flex items-center gap-1.5 px-4 py-2 rounded-full text-[13px] font-medium cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
              >
                <CalendarDays className="w-3.5 h-3.5" /> 签到日历
              </button>
              <button
                type="button"
                onClick={exportCsv}
                className="min-h-[40px] inline-flex items-center gap-1.5 px-4 py-2 rounded-full text-[13px] font-medium cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
              >
                <Download className="w-3.5 h-3.5" /> 导出 CSV
              </button>
              <button
                type="button"
                onClick={() => logoutMutation.mutate()}
                className="min-h-[40px] inline-flex items-center gap-1.5 px-4 py-2 rounded-full text-[13px] font-medium cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'rgba(197, 61, 67, 0.1)', color: 'var(--liquid-danger)' }}
              >
                <LogOut className="w-3.5 h-3.5" /> 登出
              </button>
            </div>
          </div>

          <LiquidGlass variant="tinted" radius={24} className="p-3.5 flex flex-wrap items-center gap-3">
            <PillSelect
              value={folderId}
              onChange={(v) => {
                setFolderId(v);
                setPage(1);
              }}
              options={folderOptions}
            />
            <SegmentedControl
              value={orderBy}
              onChange={(v) => {
                setOrderBy(v);
                setPage(1);
              }}
              options={[
                { value: 'mr', label: '收藏时间' },
                { value: 'mp', label: '更新时间' },
              ]}
            />
          </LiquidGlass>

          {favLoading ? (
            <SkeletonCardGrid count={10} />
          ) : favError ? (
            <div className="liquid-solid-card p-8 text-center text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
              加载失败：{(favError as Error).message}
            </div>
          ) : (
            <>
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-4 sm:gap-5">
                {(favData?.albums || []).map((a) => (
                  <ComicCard key={a.album_id} album={a} />
                ))}
              </div>
              {favData && favData.page_count > 1 && (
                <PaginationBar page={page} pageCount={favData.page_count} onPageChange={setPage} />
              )}
            </>
          )}
        </>
      )}

      {activeTab === 'shelves' && (
        <div className="space-y-5">
          <div className="flex flex-wrap items-center justify-between gap-3">
            <SegmentedControl<'items' | 'downloaded'>
              value={shelfSubTab}
              onChange={(sub) => setParams({ tab: 'shelves', sub })}
              options={[
                { value: 'items', label: `书单条目 (${shelves.reduce((acc, s) => acc + s.item_count, 0)})` },
                { value: 'downloaded', label: `已下载漫画 (${localLibrary.length})` },
              ]}
            />
            <span className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
              {shelfSubTab === 'items'
                ? '仅保存作品 ID、标题与封面信息，不占用本地磁盘'
                : '已在服务端本地下载完成的漫画文件，可直接离线阅读或导出'}
            </span>
          </div>

          {shelfSubTab === 'items' ? (
            <>
              <LiquidGlass variant="tinted" radius={24} className="p-3.5">
                <form
                  onSubmit={(e) => {
                    e.preventDefault();
                    if (newShelfName.trim()) createShelfMutation.mutate();
                  }}
                  className="flex flex-wrap sm:flex-nowrap items-center gap-2.5"
                >
                  <input
                    type="text"
                    value={newShelfName}
                    onChange={(e) => setNewShelfName(e.target.value)}
                    placeholder="新建本地书单 / 标签（无需登录）..."
                    className="flex-1 min-w-[180px] min-h-[42px] rounded-full px-4 py-2 text-[14.5px] outline-none liquid-focus-ring"
                    style={{ backgroundColor: 'var(--liquid-solid)', border: '1px solid var(--liquid-separator)' }}
                  />
                  <button
                    type="submit"
                    disabled={!newShelfName.trim() || createShelfMutation.isPending}
                    className="min-h-[42px] inline-flex items-center gap-1.5 px-5 py-2 rounded-full text-[13.5px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
                    style={{ backgroundColor: 'var(--liquid-scene)' }}
                  >
                    <Plus className="w-4 h-4" /> 新建书单
                  </button>
                </form>
              </LiquidGlass>

              {shelves.length === 0 ? (
                <div className="liquid-solid-card p-10 text-center space-y-2">
                  <FolderHeart className="w-9 h-9 mx-auto opacity-30" />
                  <p className="text-[15px] font-semibold">暂无书单条目文件夹</p>
                  <p className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                    可在上方新建书单，并在任意漫画详情页点击「加书单」分类收藏作品链接
                  </p>
                </div>
              ) : (
                <>
                  <div className="flex flex-wrap items-center gap-2">
                    {shelves.map((s) => {
                      const active = s.shelf_id === activeShelfId;
                      return (
                        <div
                          key={s.shelf_id}
                          className="inline-flex items-center rounded-full overflow-hidden"
                          style={{
                            backgroundColor: active ? 'var(--liquid-scene)' : 'var(--liquid-solid)',
                            border: active ? '1px solid transparent' : '1px solid var(--liquid-separator)',
                          }}
                        >
                          <button
                            type="button"
                            onClick={() => setSelectedShelfId(s.shelf_id)}
                            className="min-h-[38px] pl-4 pr-2 py-1.5 text-[13px] font-medium cursor-pointer"
                            style={{ color: active ? '#ffffff' : 'var(--liquid-ink)' }}
                          >
                            {s.name} ({s.item_count})
                          </button>
                          <button
                            type="button"
                            title="重命名书单"
                            onClick={() => {
                              setRenameTarget({ shelf_id: s.shelf_id, name: s.name });
                              setRenameValue(s.name);
                            }}
                            className="px-1.5 py-1.5 cursor-pointer opacity-75 hover:opacity-100"
                            style={{ color: active ? '#ffffff' : 'var(--liquid-muted)' }}
                          >
                            <Pencil className="w-3.5 h-3.5" />
                          </button>
                          <button
                            type="button"
                            title="删除书单"
                            onClick={() =>
                              setConfirmAction({ type: 'deleteShelf', shelfId: s.shelf_id, name: s.name })
                            }
                            className="pr-3 pl-1 py-1.5 cursor-pointer opacity-70 hover:opacity-100"
                            style={{ color: active ? '#ffffff' : 'var(--liquid-danger)' }}
                          >
                            <Trash2 className="w-3.5 h-3.5" />
                          </button>
                        </div>
                      );
                    })}
                  </div>

                  {shelfItems.length === 0 ? (
                    <div className="liquid-solid-card p-10 text-center text-[13.5px]" style={{ color: 'var(--liquid-muted)' }}>
                      该书单暂无作品，可在漫画详情页点击「加书单」添加
                    </div>
                  ) : (
                    <div className="space-y-4">
                      <div className="flex justify-end">
                        <button
                          type="button"
                          disabled={batchDownloadShelfMutation.isPending}
                          onClick={() => batchDownloadShelfMutation.mutate()}
                          className="min-h-[38px] inline-flex items-center gap-1.5 px-4 py-1.5 rounded-full text-[13px] font-semibold cursor-pointer liquid-tactile"
                          style={{
                            backgroundColor: 'var(--liquid-solid)',
                            border: '1px solid var(--liquid-separator)',
                            color: 'var(--liquid-accent)',
                          }}
                        >
                          <Download className="w-3.5 h-3.5" />
                          {batchDownloadShelfMutation.isPending
                            ? '正在入队...'
                            : `批量下载书单 (${shelfItems.length})`}
                        </button>
                      </div>
                      <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-4 sm:gap-5">
                        {shelfItems.map((item) => (
                          <div key={item.album_id} className="relative group/shelf">
                            <ComicCard
                              badge={downloadedIds.has(String(item.album_id)) ? '已下载' : undefined}
                              album={{
                                album_id: item.album_id,
                                title: item.title,
                                author: item.author,
                                tags: item.tags,
                                cover_url: item.cover_url || `/api/v2/media/cover/${item.album_id}`,
                              }}
                            />
                            <button
                              type="button"
                              title="从书单移除"
                              onClick={async (e) => {
                                e.preventDefault();
                                e.stopPropagation();
                                try {
                                  await api.removeShelfItem(activeShelfId, item.album_id);
                                  queryClient.invalidateQueries({ queryKey: ['shelfItems', activeShelfId] });
                                  queryClient.invalidateQueries({ queryKey: ['shelves'] });
                                  showToast('已从书单移除');
                                } catch (err) {
                                  showToast((err as Error).message || '移除失败', 'error');
                                }
                              }}
                              className="absolute bottom-2.5 right-2.5 z-20 w-7 h-7 rounded-full flex items-center justify-center text-white bg-black/55 opacity-85 sm:opacity-0 sm:group-hover/shelf:opacity-100 transition-opacity cursor-pointer"
                            >
                              <Trash2 className="w-3.5 h-3.5" />
                            </button>
                          </div>
                        ))}
                      </div>
                    </div>
                  )}
                </>
              )}
            </>
          ) : (
            <div className="space-y-4">
              {activeDownloadTasks.length > 0 && (
                <div className="liquid-solid-card p-4 space-y-2.5">
                  <div className="flex items-center justify-between gap-2">
                    <span className="text-[13.5px] font-semibold">
                      下载队列任务 ({activeDownloadTasks.length})
                    </span>
                    <button
                      type="button"
                      onClick={() => navigate('/downloads')}
                      className="text-[12.5px] font-semibold cursor-pointer"
                      style={{ color: 'var(--liquid-accent)' }}
                    >
                      前往下载队列 →
                    </button>
                  </div>
                  <div className="space-y-2">
                    {activeDownloadTasks.slice(0, 4).map((t) => (
                      <div key={t.task_id} className="space-y-1">
                        <div className="flex items-center justify-between text-[12px] gap-2">
                          <span className="truncate font-medium">{t.title || `JM${t.album_id}`}</span>
                          <span className="tabular-nums shrink-0" style={{ color: t.status === 'failed' ? 'var(--liquid-danger)' : 'var(--liquid-muted)' }}>
                            {t.status === 'failed'
                              ? '失败'
                              : `${t.progress}% (${t.completed_count}/${t.total_count})`}
                          </span>
                        </div>
                        <div className="h-1.5 rounded-full overflow-hidden" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                          <div
                            className="h-full rounded-full transition-all"
                            style={{
                              width: `${Math.min(100, t.progress)}%`,
                              backgroundColor: t.status === 'failed' ? 'var(--liquid-danger)' : 'var(--liquid-focus)',
                            }}
                          />
                        </div>
                      </div>
                    ))}
                  </div>
                </div>
              )}

              <div className="space-y-3">
                <div className="flex flex-wrap items-center justify-between gap-2.5">
                  <LiquidGlass variant="tinted" radius={999} className="px-3.5 py-0.5 flex-1 min-w-[220px] max-w-md">
                    <div className="flex items-center gap-2 min-h-[38px]">
                      <Search className="w-4 h-4 shrink-0" style={{ color: 'var(--liquid-muted)' }} />
                      <input
                        type="search"
                        value={downloadedFilter}
                        onChange={(e) => setDownloadedFilter(e.target.value)}
                        placeholder="筛选已下载漫画..."
                        className="flex-1 bg-transparent text-[13.5px] outline-none"
                        style={{ color: 'var(--liquid-ink)' }}
                      />
                    </div>
                  </LiquidGlass>
                  <div className="flex items-center gap-2">
                    {localLibrary.length > 0 && (
                      <button
                        type="button"
                        onClick={() => {
                          setBatchLibMode((v) => !v);
                          setSelectedLibIds([]);
                        }}
                        className="min-h-[38px] px-4 py-1.5 rounded-full text-[13px] font-semibold cursor-pointer liquid-tactile"
                        style={{
                          backgroundColor: batchLibMode ? 'var(--liquid-focus-soft)' : 'var(--liquid-solid)',
                          border: '1px solid var(--liquid-separator)',
                          color: 'var(--liquid-accent)',
                        }}
                      >
                        {batchLibMode ? '退出批量' : '批量管理'}
                      </button>
                    )}
                    <button
                      type="button"
                      disabled={scanLibraryMutation.isPending}
                      onClick={() => scanLibraryMutation.mutate()}
                      className="min-h-[38px] inline-flex items-center gap-1.5 px-4 py-1.5 rounded-full text-[13px] font-semibold text-white cursor-pointer disabled:opacity-60 liquid-tactile"
                      style={{ backgroundColor: 'var(--liquid-scene)' }}
                    >
                      <RefreshCw className={`w-3.5 h-3.5 ${scanLibraryMutation.isPending ? 'animate-spin' : ''}`} />
                      扫描本地目录
                    </button>
                  </div>
                </div>
                {batchLibMode && (
                  <LiquidGlass variant="tinted" radius={20} className="p-3 flex flex-wrap items-center justify-between gap-2">
                    <span className="text-[13px] font-medium px-2" style={{ color: 'var(--liquid-ink)' }}>
                      已选择 <strong className="tabular-nums">{selectedLibIds.length}</strong> 本
                    </span>
                    <div className="flex flex-wrap items-center gap-2">
                      <button
                        type="button"
                        onClick={() =>
                          setSelectedLibIds(
                            selectedLibIds.length === filteredDownloaded.length
                              ? []
                              : filteredDownloaded.map((i) => i.album_id)
                          )
                        }
                        className="min-h-[34px] px-3 py-1 rounded-full text-[12.5px] font-semibold cursor-pointer"
                        style={{ backgroundColor: 'var(--liquid-solid)', border: '1px solid var(--liquid-separator)' }}
                      >
                        {selectedLibIds.length === filteredDownloaded.length ? '取消全选' : '全选当前'}
                      </button>
                      <button
                        type="button"
                        disabled={batchScrapeMutation.isPending}
                        onClick={() =>
                          batchScrapeMutation.mutate(selectedLibIds.length > 0 ? selectedLibIds : undefined)
                        }
                        className="min-h-[34px] inline-flex items-center gap-1 px-3.5 py-1 rounded-full text-[12.5px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
                        style={{ backgroundColor: 'var(--liquid-scene)' }}
                      >
                        <Sparkles className="w-3.5 h-3.5" />
                        {batchScrapeMutation.isPending
                          ? '刮削中...'
                          : selectedLibIds.length > 0
                            ? `批量刮削 (${selectedLibIds.length})`
                            : '一键刮削缺信息项'}
                      </button>
                      <button
                        type="button"
                        disabled={selectedLibIds.length === 0 || batchDeleteLibMutation.isPending}
                        onClick={() =>
                          setConfirmAction({ type: 'batchDeleteLocal', ids: [...selectedLibIds] })
                        }
                        className="min-h-[34px] inline-flex items-center gap-1 px-3.5 py-1 rounded-full text-[12.5px] font-semibold cursor-pointer disabled:opacity-45"
                        style={{ backgroundColor: 'rgba(197, 61, 67, 0.14)', color: 'var(--liquid-danger)' }}
                      >
                        <Trash2 className="w-3.5 h-3.5" /> 批量删除
                      </button>
                    </div>
                  </LiquidGlass>
                )}
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <div className="flex flex-wrap items-center gap-2">
                    <SegmentedControl<'all' | 'unread' | 'reading' | 'finished'>
                      value={downloadedReadFilter}
                      onChange={setDownloadedReadFilter}
                      options={[
                        { value: 'all', label: '全部状态' },
                        { value: 'unread', label: '未读' },
                        { value: 'reading', label: '在读' },
                        { value: 'finished', label: '已读完' },
                      ]}
                    />
                    <PillSelect<'all' | 'folder' | 'zip' | 'pdf'>
                      value={downloadedFormat}
                      onChange={setDownloadedFormat}
                      options={[
                        { value: 'all', label: '全部格式' },
                        { value: 'folder', label: '文件夹' },
                        { value: 'zip', label: 'ZIP/CBZ' },
                        { value: 'pdf', label: 'PDF' },
                      ]}
                    />
                  </div>
                  <PillSelect<'scanned_at' | 'size_bytes' | 'page_count' | 'title'>
                    value={downloadedSortBy}
                    onChange={setDownloadedSortBy}
                    options={[
                      { value: 'scanned_at', label: '按最新扫描' },
                      { value: 'size_bytes', label: '按体积大小' },
                      { value: 'page_count', label: '按页数最多' },
                      { value: 'title', label: '按标题排序' },
                    ]}
                  />
                </div>
              </div>

              {libraryLoading ? (
                <SkeletonCardGrid count={10} />
              ) : filteredDownloaded.length === 0 ? (
                <div className="liquid-solid-card p-10 text-center space-y-2">
                  <HardDrive className="w-9 h-9 mx-auto opacity-30" />
                  <p className="text-[15px] font-semibold">暂无已下载漫画</p>
                  <p className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                    在作品详情页点击下载，或前往「下载队列」创建任务后，已下载漫画会自动显示在这里
                  </p>
                </div>
              ) : (
                <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-4 sm:gap-5">
                  {filteredDownloaded.map((item) => {
                    const isChecked = selectedLibIds.includes(item.album_id);
                    return (
                      <div key={item.album_id} className="relative">
                        <ComicCard
                          onClick={() => {
                            if (batchLibMode) {
                              setSelectedLibIds((prev) =>
                                prev.includes(item.album_id)
                                  ? prev.filter((x) => x !== item.album_id)
                                  : [...prev, item.album_id]
                              );
                              return;
                            }
                            setSelectedDownloaded(item);
                            setEditingMeta(false);
                            setScrapeJmId('');
                            setMetaTitle(item.title);
                            setMetaAuthor(item.author);
                            setMetaTags(item.tags.join(', '));
                          }}
                          badge={
                            item.format === 'zip'
                              ? item.chapter_count > 1
                                ? `ZIP · ${item.chapter_count}话`
                                : 'ZIP'
                              : item.format === 'pdf'
                                ? 'PDF'
                                : `${item.page_count}P`
                          }
                          album={{
                            album_id: item.album_id,
                            title: item.title,
                            author: [item.author, `${(item.size_bytes / 1024 / 1024).toFixed(1)} MB`].filter(Boolean).join(' · '),
                            tags: item.tags,
                            cover_url: item.format === 'pdf' ? '' : `/api/v2/library/${item.album_id}/cover`,
                          }}
                        />
                        {batchLibMode && (
                          <div
                            className="pointer-events-none absolute top-3 left-3 z-20 w-6 h-6 rounded-full flex items-center justify-center border"
                            style={{
                              backgroundColor: isChecked ? 'var(--liquid-scene)' : 'rgba(15, 25, 32, 0.52)',
                              borderColor: 'rgba(255,255,255,0.65)',
                              color: '#ffffff',
                            }}
                          >
                            {isChecked && <Check className="w-3.5 h-3.5" />}
                          </div>
                        )}
                      </div>
                    );
                  })}
                </div>
              )}
            </div>
          )}
        </div>
      )}

      {activeTab === 'tracked' && (
        <div className="space-y-4">
          <div className="flex items-center justify-between gap-3">
            <span className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
              共追踪 {tracked.length} 部连载作品
            </span>
            <button
              type="button"
              disabled={tracked.length === 0 || checkTrackedMutation.isPending}
              onClick={() => checkTrackedMutation.mutate()}
              className="min-h-[38px] inline-flex items-center gap-1.5 px-4 py-1.5 rounded-full text-[13px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
              style={{ backgroundColor: 'var(--liquid-scene)' }}
            >
              <RefreshCw className={`w-3.5 h-3.5 ${checkTrackedMutation.isPending ? 'animate-spin' : ''}`} />
              {checkTrackedMutation.isPending ? '检查中...' : '检查全部更新'}
            </button>
          </div>

          {tracked.length === 0 ? (
            <div className="liquid-solid-card p-10 text-center space-y-2">
              <BellRing className="w-9 h-9 mx-auto opacity-30" />
              <p className="text-[15px] font-semibold">暂无追漫追踪</p>
              <p className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                在任意漫画详情页点击「追漫」，即可在此集中检测新章节更新
              </p>
            </div>
          ) : (
            <InsetGroup title={`追漫列表 (${tracked.length})`}>
              {tracked.map((t, idx) => {
                const hasNew = Boolean(t.has_update);
                return (
                  <div
                    key={t.album_id}
                    role="button"
                    tabIndex={0}
                    onClick={() => navigate(`/album/${t.album_id}`)}
                    className={`flex items-center gap-3.5 px-5 py-3.5 cursor-pointer hover:bg-black/[0.025] dark:hover:bg-white/[0.035] ${
                      idx < tracked.length - 1 ? 'liquid-hairline-b' : ''
                    }`}
                  >
                    <div className="w-12 aspect-[3/4] rounded-[10px] overflow-hidden shrink-0">
                      <CoverImage src={t.cover_url || `/api/v2/media/cover/${t.album_id}`} alt={t.title} />
                    </div>
                    <div className="min-w-0 flex-1 space-y-1">
                      <div className="flex items-center gap-2">
                        <span className="text-[14.5px] font-semibold truncate">{t.title || `JM${t.album_id}`}</span>
                        {hasNew && (
                          <span
                            className="px-2 py-0.5 rounded-full text-[10.5px] font-semibold text-white shrink-0"
                            style={{ backgroundColor: 'var(--liquid-danger)' }}
                          >
                            NEW
                          </span>
                        )}
                      </div>
                      <div className="text-[12px] tabular-nums" style={{ color: 'var(--liquid-muted)' }}>
                        JM{t.album_id} · 已记录 {t.known_chapter_count} 话
                        {t.last_checked_at ? ` · 上次检查 ${new Date(t.last_checked_at).toLocaleString()}` : ''}
                      </div>
                    </div>
                    <div className="flex items-center gap-1.5 shrink-0">
                      {hasNew && t.latest_photo_id && (
                        <button
                          type="button"
                          onClick={async (e) => {
                            e.stopPropagation();
                            try {
                              await api.createDownload(t.album_id, 'folder', t.latest_photo_id);
                              await api.ackTrackedUpdate(t.album_id, t.remote_chapter_count, t.latest_photo_id);
                              showToast('已入队最新章节下载并消除红点', 'success');
                              queryClient.invalidateQueries({ queryKey: ['tracked'] });
                              queryClient.invalidateQueries({ queryKey: ['downloads'] });
                            } catch (err: any) {
                              showToast(err.message, 'error');
                            }
                          }}
                          className="min-h-[34px] px-3 py-1 rounded-full text-[12px] font-semibold text-white cursor-pointer liquid-tactile"
                          style={{ backgroundColor: 'var(--liquid-scene)' }}
                        >
                          下最新话
                        </button>
                      )}
                      {hasNew && (
                        <button
                          type="button"
                          title="标记已读"
                          onClick={async (e) => {
                            e.stopPropagation();
                            await api.ackTrackedUpdate(t.album_id, t.remote_chapter_count, t.latest_photo_id);
                            queryClient.invalidateQueries({ queryKey: ['tracked'] });
                          }}
                          className="p-2 cursor-pointer"
                          style={{ color: 'var(--liquid-accent)' }}
                        >
                          <Check className="w-4 h-4" />
                        </button>
                      )}
                      <button
                        type="button"
                        title="取消追踪"
                        onClick={async (e) => {
                          e.stopPropagation();
                          await api.untrackComic(t.album_id);
                          queryClient.invalidateQueries({ queryKey: ['tracked'] });
                        }}
                        className="p-2 cursor-pointer opacity-65 hover:opacity-100"
                        style={{ color: 'var(--liquid-danger)' }}
                      >
                        <Trash2 className="w-4 h-4" />
                      </button>
                    </div>
                  </div>
                );
              })}
            </InsetGroup>
          )}
        </div>
      )}

      {activeTab === 'bookmarks' && (
        <div className="space-y-4">
          {bookmarks.length === 0 ? (
            <div className="liquid-solid-card p-10 text-center space-y-2">
              <Bookmark className="w-9 h-9 mx-auto opacity-30" />
              <p className="text-[15px] font-semibold">暂无阅读书签</p>
              <p className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                阅读任意漫画时点击右上角书签按钮即可标记重要页码
              </p>
            </div>
          ) : (
            <InsetGroup title={`全部书签 (${bookmarks.length})`}>
              {bookmarks.map((b, idx) => (
                <div
                  key={b.bookmark_id}
                  role="button"
                  tabIndex={0}
                  onClick={() => navigate(`/read/${b.source || 'online'}/${b.album_id}/${b.photo_id}?page=${b.page_index}`)}
                  className={`flex items-center gap-3.5 px-5 py-3.5 cursor-pointer hover:bg-black/[0.025] dark:hover:bg-white/[0.035] ${
                    idx < bookmarks.length - 1 ? 'liquid-hairline-b' : ''
                  }`}
                >
                  <div className="w-12 aspect-[3/4] rounded-[10px] overflow-hidden shrink-0">
                    <CoverImage src={b.cover_url || `/api/v2/media/cover/${b.album_id}`} alt={b.title} />
                  </div>
                  <div className="min-w-0 flex-1 space-y-1">
                    <div className="flex items-center gap-2">
                      <span className="text-[14.5px] font-semibold truncate">{b.title || `JM${b.album_id}`}</span>
                      {b.source === 'local' && (
                        <span
                          className="px-2 py-0.5 rounded-full text-[10.5px] font-semibold shrink-0"
                          style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                        >
                          本地
                        </span>
                      )}
                    </div>
                    <div className="text-[12px] tabular-nums" style={{ color: 'var(--liquid-muted)' }}>
                      {b.chapter_title ? `${b.chapter_title} · ` : ''}第 {b.page_index + 1} 页 · {new Date(b.updated_at).toLocaleString()}
                    </div>
                    {b.note && (
                      <div className="text-[12.5px] truncate" style={{ color: 'var(--liquid-ink)' }}>
                        备注：{b.note}
                      </div>
                    )}
                  </div>
                  <button
                    type="button"
                    title="编辑书签备注"
                    onClick={(e) => {
                      e.stopPropagation();
                      setEditingBookmark(b);
                      setBookmarkNoteDraft(b.note || '');
                    }}
                    className="p-2 cursor-pointer opacity-65 hover:opacity-100"
                    style={{ color: 'var(--liquid-accent)' }}
                  >
                    <Pencil className="w-4 h-4" />
                  </button>
                  <button
                    type="button"
                    onClick={async (e) => {
                      e.stopPropagation();
                      await api.deleteBookmark(b.bookmark_id);
                      queryClient.invalidateQueries({ queryKey: ['bookmarks'] });
                    }}
                    className="p-2 cursor-pointer opacity-65 hover:opacity-100"
                    style={{ color: 'var(--liquid-danger)' }}
                  >
                    <Trash2 className="w-4 h-4" />
                  </button>
                </div>
              ))}
            </InsetGroup>
          )}
        </div>
      )}

      {activeTab === 'history' && (
        <div className="space-y-4">
          {history.length > 0 && (
            <div className="flex justify-end">
              <button
                type="button"
                onClick={() => setConfirmAction({ type: 'clearHistory' })}
                className="min-h-[38px] px-4 py-1.5 rounded-full text-[13px] font-semibold cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'rgba(197, 61, 67, 0.1)', color: 'var(--liquid-danger)' }}
              >
                清空全部记录
              </button>
            </div>
          )}

          {history.length === 0 ? (
            <div className="liquid-solid-card p-10 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
              暂无阅读记录
            </div>
          ) : (
            <InsetGroup title={`最近阅读 (${history.length})`}>
              {history.map((h, idx) => {
                const pct = h.total_pages
                  ? Math.min(100, Math.round(((h.page_index + 1) / h.total_pages) * 100))
                  : 0;
                return (
                  <div
                    key={h.album_id}
                    onClick={() => navigate(`/album/${h.album_id}`)}
                    role="button"
                    tabIndex={0}
                    onKeyDown={(e) => {
                      if (e.key === 'Enter' || e.key === ' ') {
                        e.preventDefault();
                        navigate(`/album/${h.album_id}`);
                      }
                    }}
                    className={`flex items-center gap-3.5 px-5 py-3.5 cursor-pointer hover:bg-black/[0.025] dark:hover:bg-white/[0.035] ${
                      idx < history.length - 1 ? 'liquid-hairline-b' : ''
                    }`}
                  >
                    <div className="w-12 aspect-[3/4] rounded-[10px] overflow-hidden shrink-0">
                      <CoverImage src={h.cover_url || `/api/v2/media/cover/${h.album_id}`} alt={h.title} />
                    </div>
                    <div className="min-w-0 flex-1 space-y-1.5">
                      <div className="flex items-center gap-2">
                        <span className="text-[14.5px] font-semibold truncate">{h.title || `JM${h.album_id}`}</span>
                        {h.source === 'local' && (
                          <span
                            className="px-2 py-0.5 rounded-full text-[10.5px] font-semibold shrink-0"
                            style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                          >
                            本地
                          </span>
                        )}
                      </div>
                      <div className="text-[12px] tabular-nums" style={{ color: 'var(--liquid-muted)' }}>
                        第 {h.page_index + 1} / {h.total_pages || '?'} 页 ({pct}%) · {new Date(h.updated_at).toLocaleString()}
                      </div>
                      <div className="h-1.5 w-full max-w-xs rounded-full overflow-hidden" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                        <div className="h-full rounded-full" style={{ width: `${pct}%`, backgroundColor: 'var(--liquid-focus)' }} />
                      </div>
                    </div>
                    <button
                      type="button"
                      onClick={(e) => {
                        e.stopPropagation();
                        navigate(`/read/${h.source || 'online'}/${h.album_id}/${h.photo_id}?page=${h.page_index}`);
                      }}
                      className="min-h-[34px] px-3.5 py-1.5 rounded-full text-[12.5px] font-semibold text-white shrink-0 cursor-pointer liquid-tactile"
                      style={{ backgroundColor: 'var(--liquid-scene)' }}
                    >
                      续读
                    </button>
                    <button
                      type="button"
                      onClick={async (e) => {
                        e.stopPropagation();
                        await api.deleteHistory(h.album_id);
                        queryClient.invalidateQueries({ queryKey: ['history'] });
                      }}
                      className="p-2 cursor-pointer opacity-65 hover:opacity-100"
                      style={{ color: 'var(--liquid-danger)' }}
                    >
                      <Trash2 className="w-4 h-4" />
                    </button>
                  </div>
                );
              })}
            </InsetGroup>
          )}
        </div>
      )}

      {/* 签到日历 Sheet */}
      <BottomSheet open={dailyOpen} onClose={() => setDailyOpen(false)} title={dailyInfo?.event_name || '每日签到日历'}>
        {dailyLoading ? (
          <div className="py-10 text-center text-[13.5px]" style={{ color: 'var(--liquid-muted)' }}>
            正在获取签到日历...
          </div>
        ) : dailyError ? (
          <div className="py-8 text-center text-[13.5px]" style={{ color: 'var(--liquid-danger)' }}>
            获取失败：{(dailyError as Error).message}
          </div>
        ) : dailyInfo ? (
          <div className="space-y-5">
            <div className="liquid-solid-card p-4 space-y-2.5">
              <div className="flex items-center justify-between gap-2">
                <span className="text-[14px] font-semibold">
                  本月累计打卡 <span className="tabular-nums">{dailyInfo.streak_days}</span> 天
                </span>
                {dailyInfo.progress_text && (
                  <span
                    className="px-2.5 py-0.5 rounded-full text-[11.5px] font-semibold tabular-nums"
                    style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                  >
                    进度 {dailyInfo.progress_text}
                  </span>
                )}
              </div>
              {(dailyInfo.rewards.three_days_coin || dailyInfo.rewards.seven_days_coin) && (
                <div className="flex flex-wrap gap-2 text-[12px]" style={{ color: 'var(--liquid-muted)' }}>
                  {dailyInfo.rewards.three_days_coin && (
                    <span className="inline-flex items-center gap-1 px-2.5 py-1 rounded-full" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                      <Sparkles className="w-3 h-3" style={{ color: 'var(--liquid-accent)' }} />
                      满3天：+{dailyInfo.rewards.three_days_coin} 金币 / +{dailyInfo.rewards.three_days_exp} EXP
                    </span>
                  )}
                  {dailyInfo.rewards.seven_days_coin && (
                    <span className="inline-flex items-center gap-1 px-2.5 py-1 rounded-full" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                      <Sparkles className="w-3 h-3" style={{ color: 'var(--liquid-accent)' }} />
                      满7天：+{dailyInfo.rewards.seven_days_coin} 金币 / +{dailyInfo.rewards.seven_days_exp} EXP
                    </span>
                  )}
                </div>
              )}
            </div>

            <div className="grid grid-cols-7 gap-2">
              {dailyInfo.days.map((d) => {
                const isSigned = d.signed === true;
                const isMissed = d.signed === false;
                return (
                  <div
                    key={`${d.day}-${d.label}`}
                    className="aspect-square rounded-[14px] flex flex-col items-center justify-center gap-0.5 text-[12px] font-semibold relative"
                    style={{
                      backgroundColor: isSigned
                        ? 'var(--liquid-scene)'
                        : isMissed
                          ? 'var(--liquid-fill-soft)'
                          : 'var(--liquid-solid)',
                      color: isSigned ? '#ffffff' : isMissed ? 'var(--liquid-muted)' : 'var(--liquid-ink)',
                      border: d.bonus
                        ? '1.5px solid var(--liquid-accent)'
                        : '1px solid var(--liquid-separator)',
                    }}
                  >
                    <span className="tabular-nums">{d.label || d.day}</span>
                    {isSigned ? (
                      <Check className="w-3 h-3" />
                    ) : d.bonus ? (
                      <span className="text-[9px]" style={{ color: 'var(--liquid-accent)' }}>奖励</span>
                    ) : null}
                  </div>
                );
              })}
            </div>

            <button
              type="button"
              disabled={checkinMutation.isPending || dailyInfo.checked_in_today}
              onClick={() => checkinMutation.mutate()}
              className="w-full min-h-[44px] rounded-full text-[14px] font-semibold text-white cursor-pointer disabled:opacity-55 liquid-tactile"
              style={{ backgroundColor: 'var(--liquid-scene)' }}
            >
              {dailyInfo.checked_in_today ? '今日已完成打卡' : checkinMutation.isPending ? '签到中...' : '立即打卡签到'}
            </button>
          </div>
        ) : null}
      </BottomSheet>

      {/* 重命名本地书单 Sheet */}
      <BottomSheet
        open={!!renameTarget}
        onClose={() => setRenameTarget(null)}
        title={`重命名书单：${renameTarget?.name || ''}`}
      >
        <form
          onSubmit={(e) => {
            e.preventDefault();
            if (renameValue.trim()) renameShelfMutation.mutate();
          }}
          className="space-y-4"
        >
          <input
            type="text"
            value={renameValue}
            onChange={(e) => setRenameValue(e.target.value)}
            placeholder="输入新的书单名称"
            className="w-full min-h-[44px] rounded-full px-4 py-2 text-[14.5px] outline-none liquid-focus-ring"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
          />
          <button
            type="submit"
            disabled={!renameValue.trim() || renameShelfMutation.isPending}
            className="w-full min-h-[44px] rounded-full text-[14px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            {renameShelfMutation.isPending ? '保存中...' : '保存新名称'}
          </button>
        </form>
      </BottomSheet>
      {/* 编辑书签备注 Sheet */}
      <BottomSheet
        open={!!editingBookmark}
        onClose={() => setEditingBookmark(null)}
        title="编辑书签备注"
      >
        <form
          onSubmit={(e) => {
            e.preventDefault();
            saveBookmarkNoteMutation.mutate();
          }}
          className="space-y-4"
        >
          <input
            type="text"
            value={bookmarkNoteDraft}
            onChange={(e) => setBookmarkNoteDraft(e.target.value)}
            placeholder="输入备注说明（如名场面/剧情节点）..."
            className="w-full min-h-[44px] rounded-full px-4 py-2 text-[14.5px] outline-none liquid-focus-ring"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
          />
          <button
            type="submit"
            disabled={saveBookmarkNoteMutation.isPending}
            className="w-full min-h-[44px] rounded-full text-[14px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            {saveBookmarkNoteMutation.isPending ? '保存中...' : '保存备注'}
          </button>
        </form>
      </BottomSheet>

      {/* 已下载漫画快捷阅读与导出 Sheet */}
      <BottomSheet
        open={!!selectedDownloaded}
        onClose={() => setSelectedDownloaded(null)}
        title={selectedDownloaded?.title || '已下载漫画'}
      >
        {selectedDownloaded && (
          <div className="space-y-4">
            <div className="text-[12.5px] break-all px-1 space-y-1" style={{ color: 'var(--liquid-muted)' }}>
              {selectedDownloaded.author && <div>作者：{selectedDownloaded.author}</div>}
              <div>路径：{selectedDownloaded.path}</div>
            </div>
            {selectedDownloadedHistory &&
              selectedDownloadedHistory.source === 'local' &&
              selectedDownloaded.format !== 'pdf' && (
              <button
                type="button"
                onClick={() => {
                  setSelectedDownloaded(null);
                  navigate(`/read/local/${selectedDownloaded.album_id}/${selectedDownloadedHistory.photo_id}?page=${selectedDownloadedHistory.page_index}`);
                }}
                className="w-full min-h-[42px] inline-flex items-center justify-center gap-2 px-5 py-2 rounded-full text-[13.5px] font-semibold text-white cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                <BookOpen className="w-4 h-4" /> 继续阅读（第 {selectedDownloadedHistory.page_index + 1} 页）
              </button>
            )}
            {selectedDownloaded.format === 'pdf' ? (
              <InsetGroup title="PDF 文档">
                <InsetRow
                  label="在浏览器中打开 PDF"
                  onClick={() => window.open(api.getLibraryExportUrl(selectedDownloaded.album_id, true), '_blank')}
                  right={<BookOpen className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                />
                <InsetRow
                  label="下载 PDF 到本机"
                  isLast
                  onClick={() => window.open(api.getLibraryExportUrl(selectedDownloaded.album_id), '_blank')}
                  right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                />
              </InsetGroup>
            ) : (
              <>
                <InsetGroup title={`章节 (${selectedDownloadedDetail?.chapters?.length || selectedDownloaded.chapter_count})`}>
                  {(selectedDownloadedDetail?.chapters || [
                    { chapter_id: '1', index: 1, name: selectedDownloaded.title, page_count: selectedDownloaded.page_count },
                  ]).map((ch, idx, arr) => (
                    <InsetRow
                      key={ch.chapter_id}
                      label={ch.name}
                      sublabel={`${ch.page_count} 页`}
                      isLast={idx === arr.length - 1}
                      onClick={() => {
                        setSelectedDownloaded(null);
                        navigate(`/read/local/${selectedDownloaded.album_id}/${ch.chapter_id}`);
                      }}
                      right={
                        <span className="text-[13px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                          阅读
                        </span>
                      }
                    />
                  ))}
                </InsetGroup>
                <InsetGroup title="导出与元信息">
                  <InsetRow
                    label="导出打包下载 (.zip)"
                    sublabel="标准 ZIP 压缩包"
                    onClick={() => window.open(api.getLibraryExportUrl(selectedDownloaded.album_id, false, 'zip'), '_blank')}
                    right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                  <InsetRow
                    label="导出漫画归档 (.cbz)"
                    sublabel="适用于第三方专业漫画阅读器"
                    onClick={() => window.open(api.getLibraryExportUrl(selectedDownloaded.album_id, false, 'cbz'), '_blank')}
                    right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                  <InsetRow
                    label="编辑标题 / 作者 / 标签"
                    sublabel="保存至 .jmlis-meta.json 持久化"
                    isLast
                    onClick={() => setEditingMeta((v) => !v)}
                    right={<Pencil className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                </InsetGroup>

                <div className="liquid-solid-card p-3.5 space-y-2.5">
                  <div className="text-[12.5px] font-semibold flex items-center gap-1.5">
                    <Sparkles className="w-3.5 h-3.5" style={{ color: 'var(--liquid-accent)' }} />
                    在线刮削补全信息
                  </div>
                  <div className="flex items-center gap-2">
                    <input
                      type="text"
                      value={scrapeJmId}
                      onChange={(e) => setScrapeJmId(e.target.value)}
                      placeholder={/^\d+$/.test(selectedDownloaded.album_id) ? `留空则用 JM${selectedDownloaded.album_id}` : '输入纯数字 JM ID...'}
                      className="flex-1 min-h-[38px] rounded-full px-3.5 py-1 text-[13px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
                    />
                    <button
                      type="button"
                      disabled={scrapeDownloadedMutation.isPending}
                      onClick={() =>
                        scrapeDownloadedMutation.mutate({
                          id: selectedDownloaded.album_id,
                          jmId: scrapeJmId.trim() || undefined,
                        })
                      }
                      className="min-h-[38px] px-4 py-1 rounded-full text-[13px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
                      style={{ backgroundColor: 'var(--liquid-scene)' }}
                    >
                      {scrapeDownloadedMutation.isPending ? '刮削中...' : '刮削'}
                    </button>
                  </div>
                </div>

                {editingMeta && (
                  <form
                    onSubmit={(e) => {
                      e.preventDefault();
                      updateDownloadedMetaMutation.mutate();
                    }}
                    className="liquid-solid-card p-3.5 space-y-2.5"
                  >
                    <input
                      type="text"
                      value={metaTitle}
                      onChange={(e) => setMetaTitle(e.target.value)}
                      placeholder="作品标题"
                      className="w-full min-h-[38px] rounded-full px-3.5 py-1 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <input
                      type="text"
                      value={metaAuthor}
                      onChange={(e) => setMetaAuthor(e.target.value)}
                      placeholder="作者"
                      className="w-full min-h-[38px] rounded-full px-3.5 py-1 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <input
                      type="text"
                      value={metaTags}
                      onChange={(e) => setMetaTags(e.target.value)}
                      placeholder="标签（逗号或空格分隔）"
                      className="w-full min-h-[38px] rounded-full px-3.5 py-1 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <button
                      type="submit"
                      disabled={updateDownloadedMetaMutation.isPending}
                      className="w-full min-h-[38px] rounded-full text-[13.5px] font-semibold text-white cursor-pointer liquid-tactile"
                      style={{ backgroundColor: 'var(--liquid-scene)' }}
                    >
                      {updateDownloadedMetaMutation.isPending ? '保存中...' : '保存元信息'}
                    </button>
                  </form>
                )}
              </>
            )}
            <InsetGroup>
              <InsetRow
                label="删除本地漫画文件"
                sublabel="从磁盘永久移除该目录或压缩包"
                destructive
                isLast
                onClick={() =>
                  setConfirmAction({
                    type: 'deleteLocal',
                    albumId: selectedDownloaded.album_id,
                    title: selectedDownloaded.title,
                  })
                }
                right={<Trash2 className="w-4 h-4" style={{ color: 'var(--liquid-danger)' }} />}
              />
            </InsetGroup>
          </div>
        )}
      </BottomSheet>

      <ConfirmSheet
        open={Boolean(confirmAction)}
        onClose={() => setConfirmAction(null)}
        title={
          confirmAction?.type === 'deleteShelf'
            ? '删除本地书单'
            : confirmAction?.type === 'clearHistory'
              ? '清空全部阅读历史'
              : '从磁盘永久删除本地漫画'
        }
        message={
          confirmAction?.type === 'deleteShelf'
            ? `确认删除书单「${confirmAction.name}」？书单内条目不会删除本地已下载文件。`
            : confirmAction?.type === 'clearHistory'
              ? '确认清空全部阅读历史记录？此操作不可撤销。'
              : confirmAction?.type === 'batchDeleteLocal'
                ? `确认将选中的 ${confirmAction.ids.length} 部本地漫画从磁盘永久删除？此操作不可恢复。`
                : confirmAction?.type === 'deleteLocal'
                  ? `确认从磁盘永久删除「${confirmAction.title}」？此操作不可恢复。`
                  : ''
        }
        confirmLabel="确认删除"
        destructive
        loading={confirmLoading}
        onConfirm={async () => {
          if (!confirmAction) return;
          setConfirmLoading(true);
          try {
            if (confirmAction.type === 'deleteShelf') {
              await api.deleteShelf(confirmAction.shelfId);
              if (selectedShelfId === confirmAction.shelfId) setSelectedShelfId('');
              queryClient.invalidateQueries({ queryKey: ['shelves'] });
              showToast('书单已删除', 'success');
            } else if (confirmAction.type === 'clearHistory') {
              await api.clearHistory();
              queryClient.invalidateQueries({ queryKey: ['history'] });
              showToast('阅读历史已清空', 'success');
            } else if (confirmAction.type === 'batchDeleteLocal') {
              await batchDeleteLibMutation.mutateAsync(confirmAction.ids);
            } else if (confirmAction.type === 'deleteLocal') {
              await deleteDownloadedMutation.mutateAsync({ id: confirmAction.albumId, removeFiles: true });
            }
            setConfirmAction(null);
          } catch (err) {
            showToast((err as Error).message || '操作失败', 'error');
          } finally {
            setConfirmLoading(false);
          }
        }}
      />
    </div>
  );
}
