import React, { useMemo, useRef, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { BellRing, BookOpen, Bookmark, CalendarCheck, CalendarDays, Check, Download, FolderHeart, FolderInput, HardDrive, LogOut, Pencil, Plus, RefreshCw, Search, SlidersHorizontal, Sparkles, Trash2, X } from 'lucide-react';
import { api, getPanelToken, type BookmarkItem, type LocalComic } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { ComicCard } from '../../components/liquid/ComicCard';
import { CoverImage } from '../../components/liquid/CoverImage';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { NovelCard } from '../../components/liquid/NovelCard';
import {
  BottomSheet,
  ConfirmSheet,
  EditorialTabBar,
  InsetGroup,
  InsetRow,
  LiquidGlassDock,
  PaginationBar,
  PillSelect,
  SegmentedControl,
  SkeletonCardGrid,
  SlidingRail,
  SoftTag,
  SoftTagRow,
} from '../../components/liquid/LiquidControls';
import { useComicGrid } from '../../utils/grid';
import { getNovelIdFromHistory, isNovelHistoryItem, resolveHistoryCoverUrl, resolveHistoryNavigation } from '../../utils/historyRoute';
import { useI18n } from '../../i18n/useI18n';

export function FavoritesPage() {
  const [params, setParams] = useSearchParams();
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const { t, td } = useI18n();
  const { gridClass } = useComicGrid();
  const { showToast, favContentType, setFavContentType } = useAppStore();

  const activeTab = (params.get('tab') as 'fav' | 'shelves' | 'tracked' | 'bookmarks' | 'history') || 'fav';
  const shelfSubTab = (params.get('sub') as 'items' | 'downloaded') || 'items';
  const [folderId, setFolderId] = useState('0');
  const [orderBy, setOrderBy] = useState('mr');
  const [page, setPage] = useState(1);
  const [novelFolderId, setNovelFolderId] = useState('');
  const [novelOrder, setNovelOrder] = useState('mr');
  const [novelPage, setNovelPage] = useState(1);
  const [cloudTrackingPage, setCloudTrackingPage] = useState(1);
  const [togglingTrackId, setTogglingTrackId] = useState<string | null>(null);
  const [folderManagerOpen, setFolderManagerOpen] = useState(false);
  const [manageFolderType, setManageFolderType] = useState<'comic' | 'novel'>('comic');
  const [newCloudFolderName, setNewCloudFolderName] = useState('');
  const [editingCloudFolderId, setEditingCloudFolderId] = useState<string | null>(null);
  const [editingCloudFolderName, setEditingCloudFolderName] = useState('');
  const [moveCloudTarget, setMoveCloudTarget] = useState<{
    kind: 'comic' | 'novel';
    id: string;
    title: string;
  } | null>(null);
  const [shelfTypeFilter, setShelfTypeFilter] = useState<'all' | 'comic' | 'novel'>('all');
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
    | { type: 'deleteCloudFolder'; kind: 'comic' | 'novel'; folderId: string; name: string }
    | { type: 'clearHistory' }
    | { type: 'deleteLocal'; albumId: string; title: string }
    | { type: 'batchDeleteLocal'; ids: string[] }
    | null
  >(null);
  const novelPageSizeRef = useRef<number>(0);
  const cloudTrackPageSizeRef = useRef<number>(0);
  const [confirmLoading, setConfirmLoading] = useState(false);

  const [username, setUsername] = useState('');
  const [password, setPassword] = useState('');
  const [impl, setImpl] = useState<'api' | 'html'>('api');

  const { data: status } = useQuery({
    queryKey: ['userStatus'],
    queryFn: api.getUserStatus,
  });

  const { data: favData, isLoading: favLoading, error: favError } = useQuery({
    queryKey: ['favorites', page, folderId, orderBy, status?.username || ''],
    queryFn: () => api.getFavorites(page, folderId, orderBy),
    enabled: !!status?.is_logged_in && activeTab === 'fav' && (favContentType === 'comic' || folderManagerOpen),
  });

  const { data: novelFavData, isLoading: novelFavLoading, error: novelFavError } = useQuery({
    queryKey: ['novelFavorites', novelPage, novelFolderId, novelOrder, status?.username || ''],
    queryFn: () => api.getNovelFavorites(novelPage, novelFolderId, novelOrder),
    enabled: !!status?.is_logged_in && activeTab === 'fav' && (favContentType === 'novel' || folderManagerOpen),
  });

  const comicFolderMutation = useMutation({
    mutationFn: api.manageFavoriteFolder,
    onSuccess: (_, vars) => {
      showToast(
        vars.type === 'move' ? t('fav.toastMovedToFolder') : t('fav.toastCloudFolderDone'),
        'success'
      );
      if (vars.type === 'add') setNewCloudFolderName('');
      if (vars.type === 'edit') {
        setEditingCloudFolderId(null);
        setEditingCloudFolderName('');
      }
      if (vars.type === 'move') setMoveCloudTarget(null);
      queryClient.invalidateQueries({ queryKey: ['favorites'] });
      queryClient.invalidateQueries({ queryKey: ['favoritesFolders'] });
      if (vars.album_id) {
        queryClient.invalidateQueries({ queryKey: ['album', vars.album_id] });
      }
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const novelFolderMutation = useMutation({
    mutationFn: api.manageNovelFavoriteFolder,
    onSuccess: (_, vars) => {
      showToast(
        vars.type === 'move' ? t('fav.toastMovedToFolder') : t('novel.toastFolderDone'),
        'success'
      );
      if (vars.type === 'add') setNewCloudFolderName('');
      if (vars.type === 'edit') {
        setEditingCloudFolderId(null);
        setEditingCloudFolderName('');
      }
      if (vars.type === 'move') setMoveCloudTarget(null);
      queryClient.invalidateQueries({ queryKey: ['novelFavorites'] });
      if (vars.novel_id) {
        queryClient.invalidateQueries({ queryKey: ['novelDetail', vars.novel_id] });
      }
    },
    onError: (err: Error) => showToast(err.message, 'error'),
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
    enabled: activeTab === 'shelves' || activeTab === 'history',
  });

  const localLibraryMap = useMemo(() => {
    const m = new Map<string, LocalComic>();
    for (const item of localLibrary) {
      m.set(String(item.album_id), item);
    }
    return m;
  }, [localLibrary]);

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
      showToast(t('fav.toastScanDone', { count: res.count }), 'success');
      queryClient.setQueryData(['library'], res.items);
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const deleteDownloadedMutation = useMutation({
    mutationFn: ({ id, removeFiles }: { id: string; removeFiles: boolean }) =>
      api.deleteLibraryItem(id, removeFiles),
    onSuccess: () => {
      setSelectedDownloaded(null);
      showToast(t('fav.toastDeleted'), 'success');
      queryClient.invalidateQueries({ queryKey: ['library'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const batchScrapeMutation = useMutation({
    mutationFn: (ids?: string[]) => api.batchScrapeLibrary(ids),
    onSuccess: (res) => {
      showToast(
        res.failed > 0
          ? t('fav.toastBatchScrapeMixed', { ok: res.scraped, fail: res.failed })
          : t('fav.toastBatchScrapeOk', { ok: res.scraped }),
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
      showToast(t('fav.toastBatchDeleted', { count: res.deleted }), 'success');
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
      showToast(t('fav.toastScrapeOk'), 'success');
      queryClient.invalidateQueries({ queryKey: ['library'] });
      queryClient.invalidateQueries({ queryKey: ['libraryDetail', updated.album_id] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const updateDownloadedMetaMutation = useMutation({
    mutationFn: () => {
      if (!selectedDownloaded) throw new Error(t('fav.toastNoComicSelected'));
      return api.updateLibraryMeta(selectedDownloaded.album_id, {
        title: metaTitle.trim(),
        author: metaAuthor.trim(),
        tags: metaTags
          .split(/[,，\s]+/)
          .map((tag) => tag.trim())
          .filter(Boolean),
      });
    },
    onSuccess: (updated) => {
      setSelectedDownloaded(updated);
      setEditingMeta(false);
      showToast(t('fav.toastMetaSaved'), 'success');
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
          ? t('fav.toastTrackedUpdates', { count: res.updates })
          : t('fav.toastTrackedNoUpdates', { count: res.checked }),
        res.updates > 0 ? 'success' : 'default'
      );
      queryClient.invalidateQueries({ queryKey: ['tracked'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const { data: cloudTrackingData, isLoading: cloudTrackingLoading, error: cloudTrackingError } = useQuery({
    queryKey: ['cloudTrackingList', cloudTrackingPage, status?.username || ''],
    queryFn: () => api.getCloudTrackingList(cloudTrackingPage),
    enabled: Boolean(status?.is_logged_in && activeTab === 'tracked'),
    staleTime: 60_000,
  });

  const toggleCloudTrackMutation = useMutation({
    mutationFn: (albumId: string) => api.toggleCloudTracking(albumId),
    onMutate: (albumId) => setTogglingTrackId(albumId),
    onSuccess: (_, albumId) => {
      queryClient.invalidateQueries({ queryKey: ['cloudTrackingList'] });
      queryClient.invalidateQueries({ queryKey: ['cloudTracking', albumId] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
    onSettled: () => setTogglingTrackId(null),
  });

  const syncCloudTrackedMutation = useMutation({
    mutationFn: api.importCloudTracked,
    onSuccess: (res) => {
      showToast(t('fav.toastCloudSynced', { count: res.imported }), 'success');
      queryClient.invalidateQueries({ queryKey: ['tracked'] });
      queryClient.invalidateQueries({ queryKey: ['cloudTrackingList'] });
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
      showToast(t('fav.toastBookmarkNoteSaved'), 'success');
      queryClient.invalidateQueries({ queryKey: ['bookmarks'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const batchDownloadShelfMutation = useMutation({
    mutationFn: () =>
      api.createBatchDownload(
        shelfItems
          .filter((it) => !String(it.album_id).startsWith('novel:'))
          .map((it) => ({ album_id: it.album_id, download_type: 'folder' })),
        'folder'
      ),
    onSuccess: (tasks) => {
      showToast(t('fav.toastShelfBatchQueued', { count: tasks.length }), 'success');
      queryClient.invalidateQueries({ queryKey: ['downloads'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const createShelfMutation = useMutation({
    mutationFn: () => api.saveShelf({ name: newShelfName.trim() }),
    onSuccess: (created) => {
      setNewShelfName('');
      setSelectedShelfId(created.shelf_id);
      showToast(t('fav.toastShelfCreated'), 'success');
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const renameShelfMutation = useMutation({
    mutationFn: () => {
      if (!renameTarget) throw new Error(t('fav.toastNoShelfSelected'));
      return api.saveShelf({ shelf_id: renameTarget.shelf_id, name: renameValue.trim() });
    },
    onSuccess: () => {
      setRenameTarget(null);
      setRenameValue('');
      showToast(t('fav.toastShelfRenamed'), 'success');
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const loginMutation = useMutation({
    mutationFn: () => api.login(username.trim(), password, impl),
    onSuccess: () => {
      setPassword('');
      showToast(t('fav.toastLoginSuccess'), 'success');
      queryClient.invalidateQueries({ queryKey: ['userStatus'] });
      queryClient.invalidateQueries({ queryKey: ['favorites'] });
      queryClient.invalidateQueries({ queryKey: ['favoriteTags'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const logoutMutation = useMutation({
    mutationFn: api.logout,
    onSuccess: () => {
      setFolderId('0');
      setPage(1);
      setNovelFolderId('');
      setNovelPage(1);
      setCloudTrackingPage(1);
      showToast(t('fav.toastLoggedOut'));
      queryClient.invalidateQueries({ queryKey: ['userStatus'] });
      queryClient.removeQueries({ queryKey: ['favoriteTags'] });
      queryClient.removeQueries({ queryKey: ['favorites'] });
      queryClient.removeQueries({ queryKey: ['favoritesFolders'] });
      queryClient.removeQueries({ queryKey: ['novelFavorites'] });
      queryClient.removeQueries({ queryKey: ['cloudTrackingList'] });
      queryClient.removeQueries({ queryKey: ['cloudTracking'] });
    },
  });

  const checkinMutation = useMutation({
    mutationFn: api.dailyCheckin,
    onSuccess: (res) => {
      showToast(
        res.msg
          ? td(res.msg)
          : res.already_checked_in
            ? t('fav.toastCheckedInAlready')
            : t('fav.toastCheckedInSuccess'),
        'success'
      );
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

  const comicFolders = favData?.folders || [];
  const novelFolders = novelFavData?.folders || [];

  const renderCloudFolderRow = (opts: {
    defaultLabel: string;
    activeFolderId: string;
    defaultValue: string;
    folders: Array<{ folder_id: string; name: string }>;
    onSelect: (id: string) => void;
  }) => (
    <SoftTagRow>
      <SoftTag
        label={opts.defaultLabel}
        active={opts.activeFolderId === opts.defaultValue}
        onClick={() => opts.onSelect(opts.defaultValue)}
      />
      {opts.folders.map((f) => (
        <SoftTag
          key={f.folder_id}
          label={td(f.name)}
          active={opts.activeFolderId === f.folder_id}
          onClick={() => opts.onSelect(f.folder_id)}
        />
      ))}
    </SoftTagRow>
  );
  const comicShelfItemsCount = useMemo(
    () => shelfItems.filter((it) => !String(it.album_id).startsWith('novel:')).length,
    [shelfItems]
  );
  const filteredShelfItems = useMemo(() => {
    if (shelfTypeFilter === 'all') return shelfItems;
    if (shelfTypeFilter === 'novel') return shelfItems.filter((it) => String(it.album_id).startsWith('novel:'));
    return shelfItems.filter((it) => !String(it.album_id).startsWith('novel:'));
  }, [shelfItems, shelfTypeFilter]);

  const expPct = Number(status?.profile?.exp_percent ?? 0);

  return (
    <div className="space-y-7">
      <div className="flex flex-col sm:flex-row sm:items-end sm:justify-between gap-4">
        <div>
          <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
            {t('fav.eyebrow')}
          </p>
          <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
            {t('fav.title')}
          </h1>
        </div>
        <EditorialTabBar
          value={activeTab}
          onChange={(tabVal) => setParams({ tab: tabVal })}
          options={[
            { value: 'fav', label: t('fav.tab.fav') },
            { value: 'shelves', label: t('fav.tab.shelves') },
            { value: 'tracked', label: t('fav.tab.tracked') },
            { value: 'bookmarks', label: t('fav.tab.bookmarks') },
            { value: 'history', label: t('fav.tab.history') },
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
            <h2 className="text-[22px] font-semibold tracking-tight">{t('fav.loginTitle')}</h2>
            <p className="text-[13px] mt-1" style={{ color: 'var(--liquid-muted)' }}>
              {t('fav.loginDesc')}
            </p>
          </div>
          <input
            type="text"
            value={username}
            onChange={(e) => setUsername(e.target.value)}
            placeholder={t('fav.usernamePlaceholder')}
            className="w-full min-h-[44px] rounded-full px-4 py-2.5 text-[15px] outline-none liquid-focus-ring"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
          />
          <input
            type="password"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
            placeholder={t('fav.passwordPlaceholder')}
            className="w-full min-h-[44px] rounded-full px-4 py-2.5 text-[15px] outline-none liquid-focus-ring"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
          />
          <div className="flex items-center justify-between">
            <span className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
              {t('fav.loginChannel')}
            </span>
            <SegmentedControl
              value={impl}
              onChange={setImpl}
              options={[
                { value: 'api', label: t('fav.channelApp') },
                { value: 'html', label: t('fav.channelWeb') },
              ]}
            />
          </div>
          <button
            type="submit"
            disabled={loginMutation.isPending}
            className="w-full min-h-[46px] py-2.5 rounded-full text-[15px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            {loginMutation.isPending ? t('fav.loggingIn') : t('fav.loginBtn')}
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
                      Lv.{String(status.profile?.level ?? 1)} · {td(String(status.profile.level_name))}
                    </span>
                  )}
                </div>
                <div className="flex items-center gap-3 text-[12px]" style={{ color: 'var(--liquid-muted)' }}>
                  <span>{t('fav.coin', { coin: String(status.profile?.coin ?? 0) })}</span>
                  <span>{t('fav.channel', { impl: status.impl.toUpperCase() })}</span>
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
                <CalendarCheck className="w-3.5 h-3.5" /> {checkinMutation.isPending ? t('fav.checkingIn') : t('fav.dailyCheckin')}
              </button>
              <button
                type="button"
                onClick={() => setDailyOpen(true)}
                className="min-h-[40px] inline-flex items-center gap-1.5 px-4 py-2 rounded-full text-[13px] font-medium cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
              >
                <CalendarDays className="w-3.5 h-3.5" /> {t('fav.dailyCalendar')}
              </button>
              <button
                type="button"
                onClick={exportCsv}
                className="min-h-[40px] inline-flex items-center gap-1.5 px-4 py-2 rounded-full text-[13px] font-medium cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
              >
                <Download className="w-3.5 h-3.5" /> {t('fav.exportCsv')}
              </button>
              <button
                type="button"
                onClick={() => logoutMutation.mutate()}
                className="min-h-[40px] inline-flex items-center gap-1.5 px-4 py-2 rounded-full text-[13px] font-medium cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'rgba(197, 61, 67, 0.1)', color: 'var(--liquid-danger)' }}
              >
                <LogOut className="w-3.5 h-3.5" /> {t('fav.logout')}
              </button>
            </div>
          </div>

          <LiquidGlassDock
            rows={[
              <div key="fav-top-row" className="flex flex-wrap items-center justify-between gap-3">
                <div className="min-w-0 flex-1">
                  {favContentType === 'comic'
                    ? renderCloudFolderRow({
                        defaultLabel: t('fav.allFolders'),
                        activeFolderId: folderId,
                        defaultValue: '0',
                        folders: comicFolders,
                        onSelect: (id) => {
                          setFolderId(id);
                          setPage(1);
                        },
                      })
                    : renderCloudFolderRow({
                        defaultLabel: t('novel.folderDefault'),
                        activeFolderId: novelFolderId,
                        defaultValue: '',
                        folders: novelFolders,
                        onSelect: (id) => {
                          setNovelFolderId(id);
                          setNovelPage(1);
                        },
                      })}
                </div>
                <SegmentedControl<'comic' | 'novel'>
                  value={favContentType}
                  onChange={(nextType) => setFavContentType(nextType)}
                  options={[
                    { value: 'comic', label: t('fav.contentComic') },
                    { value: 'novel', label: t('fav.contentNovel') },
                  ]}
                />
              </div>,
              <div key="fav-bottom-row" className="flex flex-wrap items-center justify-between gap-3">
                {favContentType === 'comic' ? (
                  <SlidingRail
                    value={orderBy}
                    onChange={(v) => {
                      setOrderBy(v);
                      setPage(1);
                    }}
                    options={[
                      { value: 'mr', label: t('fav.orderFavTime') },
                      { value: 'mp', label: t('fav.orderUpdateTime') },
                    ]}
                  />
                ) : (
                  <SlidingRail
                    value={novelOrder}
                    onChange={(v) => {
                      setNovelOrder(v);
                      setNovelPage(1);
                    }}
                    options={[
                      { value: 'mr', label: t('novel.order.mr') },
                      { value: 'mv', label: t('novel.order.mv') },
                      { value: 'tf', label: t('novel.order.tf') },
                    ]}
                  />
                )}
                <button
                  type="button"
                  onClick={() => {
                    setManageFolderType(favContentType);
                    setEditingCloudFolderId(null);
                    setEditingCloudFolderName('');
                    setNewCloudFolderName('');
                    setFolderManagerOpen(true);
                  }}
                  className="min-h-[32px] px-3 rounded-full inline-flex items-center gap-1.5 text-[12px] font-medium cursor-pointer liquid-tactile"
                  style={{
                    backgroundColor: 'var(--liquid-solid)',
                    border: '1px solid var(--liquid-separator)',
                    color: 'var(--liquid-ink)',
                  }}
                >
                  <SlidersHorizontal className="w-3.5 h-3.5" style={{ color: 'var(--liquid-accent)' }} />
                  {t('fav.manageFolders')}
                </button>
              </div>,
            ]}
          />

          {favContentType === 'comic' ? (
            favLoading ? (
              <SkeletonCardGrid count={10} />
            ) : favError ? (
              <div className="liquid-solid-card p-8 text-center text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
                {t('common.loadFailed', { msg: (favError as Error).message })}
              </div>
            ) : (
              <>
                <div className={gridClass}>
                  {(favData?.albums || []).map((a) => (
                    <div key={a.album_id} className="relative group/cloud">
                      <ComicCard album={a} />
                      {(favData?.folders || []).length > 0 && (
                        <button
                          type="button"
                          title={t('fav.moveToCloudFolderBtn')}
                          onClick={(e) => {
                            e.preventDefault();
                            e.stopPropagation();
                            setMoveCloudTarget({ kind: 'comic', id: a.album_id, title: td(a.title) || `JM${a.album_id}` });
                          }}
                          className="absolute bottom-2.5 right-2.5 z-20 w-7 h-7 rounded-full flex items-center justify-center text-white bg-black/55 opacity-85 sm:opacity-0 sm:group-hover/cloud:opacity-100 transition-opacity cursor-pointer"
                        >
                          <FolderInput className="w-3.5 h-3.5" />
                        </button>
                      )}
                    </div>
                  ))}
                </div>
                {favData && favData.page_count > 1 && (
                  <PaginationBar page={page} pageCount={favData.page_count} onPageChange={setPage} />
                )}
              </>
            )
          ) : novelFavLoading ? (
            <SkeletonCardGrid count={10} />
          ) : novelFavError ? (
            <div className="liquid-solid-card p-8 text-center text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
              {t('common.loadFailed', { msg: (novelFavError as Error).message })}
            </div>
          ) : (
            <>
              {(novelFavData?.novels || []).length === 0 ? (
                <div className="liquid-solid-card p-10 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
                  {t('novel.emptyFav')}
                </div>
              ) : (
                <div className={gridClass}>
                  {(novelFavData?.novels || []).map((n) => (
                    <div key={n.id} className="relative group/cloud">
                      <NovelCard novel={n} />
                      {novelFolders.length > 0 && (
                        <button
                          type="button"
                          title={t('fav.moveToCloudFolderBtn')}
                          onClick={(e) => {
                            e.preventDefault();
                            e.stopPropagation();
                            setMoveCloudTarget({ kind: 'novel', id: n.id, title: td(n.name) });
                          }}
                          className="absolute bottom-2.5 right-2.5 z-20 w-7 h-7 rounded-full flex items-center justify-center text-white bg-black/55 opacity-85 sm:opacity-0 sm:group-hover/cloud:opacity-100 transition-opacity cursor-pointer"
                        >
                          <FolderInput className="w-3.5 h-3.5" />
                        </button>
                      )}
                    </div>
                  ))}
                </div>
              )}
              {(() => {
                const list = novelFavData?.novels || [];
                const total = novelFavData?.total ?? 0;
                if (novelPage === 1 && list.length > 0) {
                  novelPageSizeRef.current = list.length;
                }
                const pageSize = novelPageSizeRef.current || list.length;
                const hasNext =
                  total > 0 && pageSize > 0
                    ? (novelPage - 1) * pageSize + list.length < total
                    : list.length > 0 && pageSize > 0 && list.length >= pageSize;
                if (novelPage <= 1 && !hasNext) return null;
                return (
                  <PaginationBar
                    page={novelPage}
                    hasNext={hasNext}
                    onPageChange={setNovelPage}
                  />
                );
              })()}
            </>
          )}
        </>
      )}

      {activeTab === 'shelves' && (
        <div className="space-y-5">
          <LiquidGlassDock
            rows={[
              <div key="shelf-sub" className="flex flex-wrap items-center justify-between gap-3">
                <SlidingRail<'items' | 'downloaded'>
                  value={shelfSubTab}
                  onChange={(sub) => setParams({ tab: 'shelves', sub })}
                  options={[
                    {
                      value: 'items',
                      label: t('fav.shelfItems', { count: shelves.reduce((acc, s) => acc + s.item_count, 0) }),
                    },
                    { value: 'downloaded', label: t('fav.shelfDownloaded', { count: localLibrary.length }) },
                  ]}
                />
                <span className="text-[12px] px-1" style={{ color: 'var(--liquid-muted)' }}>
                  {shelfSubTab === 'items'
                    ? t('fav.shelfItemsHint')
                    : t('fav.shelfDownloadedHint')}
                </span>
              </div>,
              shelfSubTab === 'items' && shelves.length > 0 && (
                <SoftTagRow key="shelf-list">
                  {shelves.map((s) => {
                    const active = s.shelf_id === activeShelfId;
                    return (
                      <div
                        key={s.shelf_id}
                        className="inline-flex items-center rounded-full shrink-0 transition-colors"
                        style={{
                          backgroundColor: active ? 'var(--liquid-focus-soft)' : 'transparent',
                          border: active ? '1px solid rgba(126, 179, 176, 0.24)' : '1px solid transparent',
                        }}
                      >
                        <button
                          type="button"
                          onClick={() => setSelectedShelfId(s.shelf_id)}
                          className="pl-3 pr-1.5 py-1.5 text-[12.5px] cursor-pointer whitespace-nowrap"
                          style={{
                            color: active ? 'var(--liquid-accent)' : 'var(--liquid-muted)',
                            fontWeight: active ? 600 : 500,
                          }}
                        >
                          {s.name} ({s.item_count})
                        </button>
                        <button
                          type="button"
                          title={t('fav.renameShelf')}
                          onClick={() => {
                            setRenameTarget({ shelf_id: s.shelf_id, name: s.name });
                            setRenameValue(s.name);
                          }}
                          className="px-1 py-1.5 cursor-pointer opacity-65 hover:opacity-100"
                          style={{ color: active ? 'var(--liquid-accent)' : 'var(--liquid-muted)' }}
                        >
                          <Pencil className="w-3 h-3" />
                        </button>
                        <button
                          type="button"
                          title={t('fav.deleteShelf')}
                          onClick={() =>
                            setConfirmAction({ type: 'deleteShelf', shelfId: s.shelf_id, name: s.name })
                          }
                          className="pr-2.5 pl-0.5 py-1.5 cursor-pointer opacity-65 hover:opacity-100"
                          style={{ color: 'var(--liquid-danger)' }}
                        >
                          <Trash2 className="w-3 h-3" />
                        </button>
                      </div>
                    );
                  })}
                </SoftTagRow>
              ),
              shelfSubTab === 'items' && (
                <form
                  key="new-shelf-form"
                  onSubmit={(e) => {
                    e.preventDefault();
                    if (newShelfName.trim()) createShelfMutation.mutate();
                  }}
                  className="flex flex-wrap sm:flex-nowrap items-center gap-2 pt-0.5"
                >
                  <input
                    type="text"
                    value={newShelfName}
                    onChange={(e) => setNewShelfName(e.target.value)}
                    placeholder={t('fav.newShelfPlaceholder')}
                    className="flex-1 min-w-[180px] min-h-[38px] rounded-full px-3.5 py-1.5 text-[13.5px] outline-none liquid-focus-ring"
                    style={{ backgroundColor: 'var(--liquid-solid)', border: '1px solid var(--liquid-separator)' }}
                  />
                  <button
                    type="submit"
                    disabled={!newShelfName.trim() || createShelfMutation.isPending}
                    className="min-h-[38px] inline-flex items-center gap-1.5 px-4 py-1.5 rounded-full text-[13px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
                    style={{ backgroundColor: 'var(--liquid-scene)' }}
                  >
                    <Plus className="w-3.5 h-3.5" /> {t('fav.createShelf')}
                  </button>
                </form>
              ),
            ]}
          />

          {shelfSubTab === 'items' ? (
            <>
              {shelves.length === 0 ? (
                <div className="liquid-solid-card p-10 text-center space-y-2">
                  <FolderHeart className="w-9 h-9 mx-auto opacity-30" />
                  <p className="text-[15px] font-semibold">{t('fav.emptyShelves')}</p>
                  <p className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                    {t('fav.emptyShelvesHint')}
                  </p>
                </div>
              ) : (
                <>

                  {shelfItems.length === 0 ? (
                    <div className="liquid-solid-card p-10 text-center text-[13.5px]" style={{ color: 'var(--liquid-muted)' }}>
                      {t('fav.emptyShelfItems')}
                    </div>
                  ) : (
                    <div className="space-y-4">
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <SegmentedControl<'all' | 'comic' | 'novel'>
                          value={shelfTypeFilter}
                          onChange={setShelfTypeFilter}
                          options={[
                            { value: 'all', label: t('fav.shelfTypeAll') },
                            { value: 'comic', label: t('fav.contentComic') },
                            { value: 'novel', label: t('fav.contentNovel') },
                          ]}
                        />
                        {comicShelfItemsCount > 0 && (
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
                              ? t('fav.queueing')
                              : t('fav.batchDownloadShelf', { count: comicShelfItemsCount })}
                          </button>
                        )}
                      </div>
                      {filteredShelfItems.length === 0 ? (
                        <div className="liquid-solid-card p-10 text-center text-[13.5px]" style={{ color: 'var(--liquid-muted)' }}>
                          {t('fav.emptyShelfItems')}
                        </div>
                      ) : (
                        <div className={gridClass}>
                          {filteredShelfItems.map((item) => {
                            const isNovel = String(item.album_id).startsWith('novel:');
                            const novelId = isNovel ? String(item.album_id).slice('novel:'.length) : '';
                            const resolvedNovelCover =
                              isNovel && item.cover_url
                                ? item.cover_url.startsWith('http://') || item.cover_url.startsWith('https://')
                                  ? `/api/v2/media/asset?url=${encodeURIComponent(item.cover_url)}`
                                  : item.cover_url
                                : '';
                            return (
                              <div key={item.album_id} className="relative group/shelf">
                                {isNovel ? (
                                  <NovelCard
                                    badge={t('novel.localBadge')}
                                    novel={{
                                      id: novelId,
                                      name: item.title,
                                      author: item.author,
                                      cover_url: resolvedNovelCover,
                                    }}
                                  />
                                ) : (
                                  <ComicCard
                                    badge={downloadedIds.has(String(item.album_id)) ? t('fav.downloadedBadge') : undefined}
                                    album={{
                                      album_id: item.album_id,
                                      title: item.title,
                                      author: item.author,
                                      tags: item.tags,
                                      cover_url: item.cover_url || `/api/v2/media/cover/${item.album_id}`,
                                    }}
                                  />
                                )}
                                <button
                                  type="button"
                                  title={t('fav.removeFromShelf')}
                                  onClick={async (e) => {
                                    e.preventDefault();
                                    e.stopPropagation();
                                    try {
                                      await api.removeShelfItem(activeShelfId, item.album_id);
                                      queryClient.invalidateQueries({ queryKey: ['shelfItems', activeShelfId] });
                                      queryClient.invalidateQueries({ queryKey: ['shelves'] });
                                      queryClient.invalidateQueries({ queryKey: ['albumShelves', item.album_id] });
                                      showToast(t('album.toastShelfRemoved'));
                                    } catch (err) {
                                      showToast((err as Error).message || t('fav.toastRemoveFailed'), 'error');
                                    }
                                  }}
                                  className="absolute bottom-2.5 right-2.5 z-20 w-7 h-7 rounded-full flex items-center justify-center text-white bg-black/55 opacity-85 sm:opacity-0 sm:group-hover/shelf:opacity-100 transition-opacity cursor-pointer"
                                >
                                  <Trash2 className="w-3.5 h-3.5" />
                                </button>
                              </div>
                            );
                          })}
                        </div>
                      )}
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
                      {t('fav.dlQueueTasks', { count: activeDownloadTasks.length })}
                    </span>
                    <button
                      type="button"
                      onClick={() => navigate('/downloads')}
                      className="text-[12.5px] font-semibold cursor-pointer"
                      style={{ color: 'var(--liquid-accent)' }}
                    >
                      {t('fav.goDlQueue')}
                    </button>
                  </div>
                  <div className="space-y-2">
                    {activeDownloadTasks.slice(0, 4).map((task) => (
                      <div key={task.task_id} className="space-y-1">
                        <div className="flex items-center justify-between text-[12px] gap-2">
                          <span className="truncate font-medium">
                            {task.title ? td(task.title) : `JM${task.album_id}`}
                          </span>
                          <span className="tabular-nums shrink-0" style={{ color: task.status === 'failed' ? 'var(--liquid-danger)' : 'var(--liquid-muted)' }}>
                            {task.status === 'failed'
                              ? t('fav.failed')
                              : `${task.progress}% (${task.completed_count}/${task.total_count})`}
                          </span>
                        </div>
                        <div className="h-1.5 rounded-full overflow-hidden" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                          <div
                            className="h-full rounded-full transition-all"
                            style={{
                              width: `${Math.min(100, task.progress)}%`,
                              backgroundColor: task.status === 'failed' ? 'var(--liquid-danger)' : 'var(--liquid-focus)',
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
                        placeholder={t('fav.filterDownloadedPlaceholder')}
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
                        {batchLibMode ? t('fav.exitBatch') : t('fav.batchManage')}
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
                      {t('fav.scanLocalDir')}
                    </button>
                  </div>
                </div>
                {batchLibMode && (
                  <LiquidGlass variant="tinted" radius={20} className="p-3 flex flex-wrap items-center justify-between gap-2">
                    <span className="text-[13px] font-medium px-2" style={{ color: 'var(--liquid-ink)' }}>
                      {t('fav.selectedCount')} <strong className="tabular-nums">{selectedLibIds.length}</strong> {t('fav.unitVolumes')}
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
                        {selectedLibIds.length === filteredDownloaded.length ? t('fav.unselectAll') : t('fav.selectAllCurrent')}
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
                          ? t('fav.scraping')
                          : selectedLibIds.length > 0
                            ? t('fav.batchScrapeCount', { count: selectedLibIds.length })
                            : t('fav.scrapeMissing')}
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
                        <Trash2 className="w-3.5 h-3.5" /> {t('fav.batchDelete')}
                      </button>
                    </div>
                  </LiquidGlass>
                )}
                <LiquidGlassDock
                  rows={[
                    <div key="dl-top" className="flex flex-wrap items-center justify-between gap-2">
                      <div className="min-w-0 flex-1">
                        <SlidingRail<'all' | 'unread' | 'reading' | 'finished'>
                          value={downloadedReadFilter}
                          onChange={setDownloadedReadFilter}
                          options={[
                            { value: 'all', label: t('fav.readFilterAll') },
                            { value: 'unread', label: t('fav.readFilterUnread') },
                            { value: 'reading', label: t('fav.readFilterReading') },
                            { value: 'finished', label: t('fav.readFilterFinished') },
                          ]}
                        />
                      </div>
                      <PillSelect<'scanned_at' | 'size_bytes' | 'page_count' | 'title'>
                        value={downloadedSortBy}
                        onChange={setDownloadedSortBy}
                        options={[
                          { value: 'scanned_at', label: t('fav.sortScanned') },
                          { value: 'size_bytes', label: t('fav.sortSize') },
                          { value: 'page_count', label: t('fav.sortPages') },
                          { value: 'title', label: t('fav.sortTitle') },
                        ]}
                      />
                    </div>,
                    <SoftTagRow key="dl-format">
                      {(
                        [
                          { value: 'all', label: t('fav.formatAll') },
                          { value: 'folder', label: t('fav.formatFolder') },
                          { value: 'zip', label: t('fav.formatZip') },
                          { value: 'pdf', label: t('fav.formatPdf') },
                        ] as const
                      ).map((fmt) => (
                        <SoftTag
                          key={fmt.value}
                          compact
                          label={fmt.label}
                          active={downloadedFormat === fmt.value}
                          onClick={() => setDownloadedFormat(fmt.value)}
                        />
                      ))}
                    </SoftTagRow>,
                  ]}
                />
              </div>

              {libraryLoading ? (
                <SkeletonCardGrid count={10} />
              ) : filteredDownloaded.length === 0 ? (
                <div className="liquid-solid-card p-10 text-center space-y-2">
                  <HardDrive className="w-9 h-9 mx-auto opacity-30" />
                  <p className="text-[15px] font-semibold">{t('fav.emptyDownloaded')}</p>
                  <p className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                    {t('fav.emptyDownloadedHint')}
                  </p>
                </div>
              ) : (
                <div className={gridClass}>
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
                                ? t('fav.zipChaptersBadge', { count: item.chapter_count })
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
          <div className="flex flex-wrap items-center justify-between gap-3">
            <span className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
              {t('fav.trackedSummary', { count: tracked.length })}
            </span>
            <div className="flex flex-wrap items-center gap-2">
              {status?.is_logged_in && (
                <button
                  type="button"
                  disabled={syncCloudTrackedMutation.isPending}
                  onClick={() => syncCloudTrackedMutation.mutate()}
                  className="min-h-[38px] inline-flex items-center gap-1.5 px-4 py-1.5 rounded-full text-[13px] font-semibold cursor-pointer disabled:opacity-50 liquid-tactile"
                  style={{
                    backgroundColor: 'var(--liquid-focus-soft)',
                    color: 'var(--liquid-accent)',
                  }}
                >
                  <RefreshCw className={`w-3.5 h-3.5 ${syncCloudTrackedMutation.isPending ? 'animate-spin' : ''}`} />
                  {syncCloudTrackedMutation.isPending ? t('fav.syncingCloudTracked') : t('fav.syncCloudTracked')}
                </button>
              )}
              <button
                type="button"
                disabled={tracked.length === 0 || checkTrackedMutation.isPending}
                onClick={() => checkTrackedMutation.mutate()}
                className="min-h-[38px] inline-flex items-center gap-1.5 px-4 py-1.5 rounded-full text-[13px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                <RefreshCw className={`w-3.5 h-3.5 ${checkTrackedMutation.isPending ? 'animate-spin' : ''}`} />
                {checkTrackedMutation.isPending ? t('fav.checkingUpdates') : t('fav.checkAllUpdates')}
              </button>
            </div>
          </div>

          {tracked.length === 0 ? (
            <div className="liquid-solid-card p-10 text-center space-y-2">
              <BellRing className="w-9 h-9 mx-auto opacity-30" />
              <p className="text-[15px] font-semibold">{t('fav.emptyTracked')}</p>
              <p className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                {t('fav.emptyTrackedHint')}
              </p>
            </div>
          ) : (
            <InsetGroup title={t('fav.trackedListTitle', { count: tracked.length })}>
              {tracked.map((track, idx) => {
                const hasNew = Boolean(track.has_update);
                return (
                  <div
                    key={track.album_id}
                    role="button"
                    tabIndex={0}
                    onClick={() => navigate(`/album/${encodeURIComponent(track.album_id)}`)}
                    className={`flex items-center gap-3.5 px-5 py-3.5 cursor-pointer hover:bg-black/[0.025] dark:hover:bg-white/[0.035] ${
                      idx < tracked.length - 1 ? 'liquid-hairline-b' : ''
                    }`}
                  >
                    <div className="w-12 aspect-[3/4] rounded-[10px] overflow-hidden shrink-0">
                      <CoverImage src={track.cover_url || `/api/v2/media/cover/${track.album_id}`} alt={td(track.title)} allowPreview={false} />
                    </div>
                    <div className="min-w-0 flex-1 space-y-1">
                      <div className="flex items-center gap-2">
                        <span className="text-[14.5px] font-semibold truncate">
                          {track.title ? td(track.title) : `JM${track.album_id}`}
                        </span>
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
                        {t('fav.trackedChapters', { id: track.album_id, count: track.known_chapter_count })}
                        {track.last_checked_at
                          ? t('fav.lastChecked', { time: new Date(track.last_checked_at).toLocaleString() })
                          : ''}
                      </div>
                    </div>
                    <div className="flex items-center gap-1.5 shrink-0">
                      {hasNew && track.latest_photo_id && (
                        <button
                          type="button"
                          onClick={async (e) => {
                            e.stopPropagation();
                            try {
                              await api.createDownload(track.album_id, 'folder', track.latest_photo_id);
                              await api.ackTrackedUpdate(track.album_id, track.remote_chapter_count, track.latest_photo_id);
                              showToast(t('fav.toastTrackedAck'), 'success');
                              queryClient.invalidateQueries({ queryKey: ['tracked'] });
                              queryClient.invalidateQueries({ queryKey: ['downloads'] });
                            } catch (err: any) {
                              showToast(err.message, 'error');
                            }
                          }}
                          className="min-h-[34px] px-3 py-1 rounded-full text-[12px] font-semibold text-white cursor-pointer liquid-tactile"
                          style={{ backgroundColor: 'var(--liquid-scene)' }}
                        >
                          {t('fav.downloadLatest')}
                        </button>
                      )}
                      {hasNew && (
                        <button
                          type="button"
                          title={t('fav.markRead')}
                          onClick={async (e) => {
                            e.stopPropagation();
                            try {
                              await api.ackTrackedUpdate(track.album_id, track.remote_chapter_count, track.latest_photo_id);
                              queryClient.invalidateQueries({ queryKey: ['tracked'] });
                            } catch (err) {
                              showToast((err as Error).message || t('common.unknownError'), 'error');
                            }
                          }}
                          className="p-2 cursor-pointer"
                          style={{ color: 'var(--liquid-accent)' }}
                        >
                          <Check className="w-4 h-4" />
                        </button>
                      )}
                      <button
                        type="button"
                        title={t('fav.untrack')}
                        onClick={async (e) => {
                          e.stopPropagation();
                          try {
                            await api.untrackComic(track.album_id);
                            queryClient.invalidateQueries({ queryKey: ['tracked'] });
                          } catch (err) {
                            showToast((err as Error).message || t('common.unknownError'), 'error');
                          }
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

          {status?.is_logged_in && (
            <InsetGroup title={t('fav.cloudTrackedTitle', { count: cloudTrackingData?.total || cloudTrackingData?.items.length || 0 })}>
              {cloudTrackingLoading ? (
                <div className="px-5 py-6 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                  {t('common.loading')}
                </div>
              ) : cloudTrackingError ? (
                <div className="px-5 py-6 text-center text-[13px]" style={{ color: 'var(--liquid-danger)' }}>
                  {t('common.loadFailed', { msg: (cloudTrackingError as Error).message })}
                </div>
              ) : (cloudTrackingData?.items || []).length === 0 ? (
                <div className="px-5 py-6 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                  {t('fav.cloudTrackedEmpty')}
                </div>
              ) : (
                (cloudTrackingData?.items || []).map((item, idx, arr) => (
                  <div
                    key={item.album_id}
                    role="button"
                    tabIndex={0}
                    onClick={() => navigate(`/album/${encodeURIComponent(item.album_id)}`)}
                    onKeyDown={(e) => {
                      if (e.key === 'Enter' || e.key === ' ') {
                        e.preventDefault();
                        navigate(`/album/${encodeURIComponent(item.album_id)}`);
                      }
                    }}
                    className={`flex items-center gap-3.5 px-5 py-3.5 cursor-pointer hover:bg-black/[0.025] dark:hover:bg-white/[0.035] ${
                      idx < arr.length - 1 ? 'liquid-hairline-b' : ''
                    }`}
                  >
                    <div className="w-12 aspect-[3/4] rounded-[10px] overflow-hidden shrink-0">
                      <CoverImage src={item.cover_url || `/api/v2/media/cover/${item.album_id}`} alt={td(item.title)} allowPreview={false} />
                    </div>
                    <div className="min-w-0 flex-1 space-y-1">
                      <div className="text-[14.5px] font-semibold truncate">
                        {item.title ? td(item.title) : `JM${item.album_id}`}
                      </div>
                      <div className="text-[12px] tabular-nums" style={{ color: 'var(--liquid-muted)' }}>
                        JM{item.album_id}{item.update_at ? ` · ${item.update_at}` : ''}
                      </div>
                    </div>
                    <button
                      type="button"
                      title={t('fav.untrack')}
                      disabled={togglingTrackId === item.album_id}
                      onClick={(e) => {
                        e.stopPropagation();
                        toggleCloudTrackMutation.mutate(item.album_id);
                      }}
                      className="p-2 cursor-pointer opacity-65 hover:opacity-100 disabled:opacity-40"
                      style={{ color: 'var(--liquid-danger)' }}
                    >
                      <Trash2 className="w-4 h-4" />
                    </button>
                  </div>
                ))
              )}
              {(() => {
                const items = cloudTrackingData?.items || [];
                const total = cloudTrackingData?.total ?? 0;
                if (cloudTrackingPage === 1 && items.length > 0) {
                  cloudTrackPageSizeRef.current = items.length;
                }
                const pageSize = cloudTrackPageSizeRef.current || items.length;
                const hasNext = items.length > 0 && pageSize > 0 && (cloudTrackingPage - 1) * pageSize + items.length < total;
                if (cloudTrackingPage <= 1 && !hasNext) return null;
                return (
                  <div className="px-4 py-3 border-t" style={{ borderColor: 'var(--liquid-separator)' }}>
                    <PaginationBar
                      page={cloudTrackingPage}
                      hasNext={hasNext}
                      onPageChange={setCloudTrackingPage}
                    />
                  </div>
                );
              })()}
            </InsetGroup>
          )}
        </div>
      )}

      {activeTab === 'bookmarks' && (
        <div className="space-y-4">
          {bookmarks.length === 0 ? (
            <div className="liquid-solid-card p-10 text-center space-y-2">
              <Bookmark className="w-9 h-9 mx-auto opacity-30" />
              <p className="text-[15px] font-semibold">{t('fav.emptyBookmarks')}</p>
              <p className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                {t('fav.emptyBookmarksHint')}
              </p>
            </div>
          ) : (
            <InsetGroup title={t('fav.allBookmarks', { count: bookmarks.length })}>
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
                    <CoverImage src={b.cover_url || `/api/v2/media/cover/${b.album_id}`} alt={td(b.title)} allowPreview={false} />
                  </div>
                  <div className="min-w-0 flex-1 space-y-1">
                    <div className="flex items-center gap-2">
                      <span className="text-[14.5px] font-semibold truncate">
                        {b.title ? td(b.title) : `JM${b.album_id}`}
                      </span>
                      {b.source === 'local' && (
                        <span
                          className="px-2 py-0.5 rounded-full text-[10.5px] font-semibold shrink-0"
                          style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                        >
                          {t('common.local')}
                        </span>
                      )}
                    </div>
                    <div className="text-[12px] tabular-nums" style={{ color: 'var(--liquid-muted)' }}>
                      {b.chapter_title ? `${td(b.chapter_title)} · ` : ''}{t('common.pageOnly', { page: b.page_index + 1 })} · {new Date(b.updated_at).toLocaleString()}
                    </div>
                    {b.note && (
                      <div className="text-[12.5px] truncate" style={{ color: 'var(--liquid-ink)' }}>
                        {t('fav.notePrefix', { note: b.note })}
                      </div>
                    )}
                  </div>
                  <button
                    type="button"
                    title={t('fav.editBookmarkNote')}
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
                      try {
                        await api.deleteBookmark(b.bookmark_id);
                        queryClient.invalidateQueries({ queryKey: ['bookmarks'] });
                      } catch (err) {
                        showToast((err as Error).message || t('common.unknownError'), 'error');
                      }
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
                {t('fav.clearAllHistory')}
              </button>
            </div>
          )}

          {history.length === 0 ? (
            <div className="liquid-solid-card p-10 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
              {t('fav.emptyHistory')}
            </div>
          ) : (
            <InsetGroup title={t('fav.recentHistory', { count: history.length })}>
              {history.map((h, idx) => {
                const pct = h.total_pages
                  ? Math.min(100, Math.round(((h.page_index + 1) / h.total_pages) * 100))
                  : 0;
                const localItem = localLibraryMap.get(String(h.album_id));
                const nav = resolveHistoryNavigation(h, localItem);
                const coverSrc = resolveHistoryCoverUrl(h, localItem);
                const openHistoryItem = () => {
                  if (nav.kind === 'pdf') {
                    window.open(nav.url, '_blank');
                  } else if (nav.kind === 'phone_only') {
                    showToast(t('home.phoneOnlyOffline'));
                  } else {
                    navigate(nav.path);
                  }
                };
                const isNovel = isNovelHistoryItem(h);
                const fallbackTitle = isNovel
                  ? `${t('novel.localBadge')} #${getNovelIdFromHistory(h)}`
                  : `JM${h.album_id}`;
                return (
                  <div
                    key={h.album_id}
                    onClick={openHistoryItem}
                    role="button"
                    tabIndex={0}
                    onKeyDown={(e) => {
                      if (e.key === 'Enter' || e.key === ' ') {
                        e.preventDefault();
                        openHistoryItem();
                      }
                    }}
                    className={`flex items-center gap-3.5 px-5 py-3.5 cursor-pointer hover:bg-black/[0.025] dark:hover:bg-white/[0.035] ${
                      idx < history.length - 1 ? 'liquid-hairline-b' : ''
                    }`}
                  >
                    <div className="w-12 aspect-[3/4] rounded-[10px] overflow-hidden shrink-0">
                      <CoverImage src={coverSrc} alt={td(h.title || fallbackTitle)} allowPreview={false} />
                    </div>
                    <div className="min-w-0 flex-1 space-y-1.5">
                      <div className="flex items-center gap-2">
                        <span className="text-[14.5px] font-semibold truncate">
                          {h.title ? td(h.title) : fallbackTitle}
                        </span>
                        {isNovel && (
                          <span
                            className="px-2 py-0.5 rounded-full text-[10.5px] font-semibold shrink-0"
                            style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                          >
                            {t('novel.localBadge')}
                          </span>
                        )}
                        {(h.source === 'local' || h.source === 'offline') && (
                          <span
                            className="px-2 py-0.5 rounded-full text-[10.5px] font-semibold shrink-0"
                            style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                          >
                            {t('common.local')}
                          </span>
                        )}
                      </div>
                      <div className="text-[12px] tabular-nums" style={{ color: 'var(--liquid-muted)' }}>
                        {isNovel
                          ? t('home.historyChapterProgress', { chapter: h.page_index + 1, total: h.total_pages || '?' })
                          : t('common.pageOf', { page: h.page_index + 1, total: h.total_pages || '?' })}{' '}
                        ({pct}%) · {new Date(h.updated_at).toLocaleString()}
                      </div>
                      <div className="h-1.5 w-full max-w-xs rounded-full overflow-hidden" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                        <div className="h-full rounded-full" style={{ width: `${pct}%`, backgroundColor: 'var(--liquid-focus)' }} />
                      </div>
                    </div>
                    {nav.showResumeButton && nav.kind === 'detail' && (
                      <button
                        type="button"
                        onClick={(e) => {
                          e.stopPropagation();
                          if (nav.resumePath) {
                            navigate(nav.resumePath);
                            return;
                          }
                          navigate(`/read/${nav.resumeSource}/${encodeURIComponent(h.album_id)}/${encodeURIComponent(nav.resumePhotoId)}?page=${h.page_index}`);
                        }}
                        className="min-h-[34px] px-3.5 py-1.5 rounded-full text-[12.5px] font-semibold text-white shrink-0 cursor-pointer liquid-tactile"
                        style={{ backgroundColor: 'var(--liquid-scene)' }}
                      >
                        {t('common.resume')}
                      </button>
                    )}
                    <button
                      type="button"
                      onClick={async (e) => {
                        e.stopPropagation();
                        try {
                          await api.deleteHistory(h.album_id);
                          queryClient.invalidateQueries({ queryKey: ['history'] });
                        } catch (err) {
                          showToast((err as Error).message || t('common.unknownError'), 'error');
                        }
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
      <BottomSheet
        open={dailyOpen}
        onClose={() => setDailyOpen(false)}
        title={dailyInfo?.event_name ? td(dailyInfo.event_name) : t('fav.dailyTitleFallback')}
      >
        {dailyLoading ? (
          <div className="py-10 text-center text-[13.5px]" style={{ color: 'var(--liquid-muted)' }}>
            {t('fav.dailyLoading')}
          </div>
        ) : dailyError ? (
          <div className="py-8 text-center text-[13.5px]" style={{ color: 'var(--liquid-danger)' }}>
            {t('fav.dailyFetchFailed', { msg: (dailyError as Error).message })}
          </div>
        ) : dailyInfo ? (
          <div className="space-y-5">
            <div className="liquid-solid-card p-4 space-y-2.5">
              <div className="flex items-center justify-between gap-2">
                <span className="text-[14px] font-semibold">
                  {t('fav.dailyStreak')} <span className="tabular-nums">{dailyInfo.streak_days}</span> {t('fav.dailyDaysUnit')}
                </span>
                {dailyInfo.progress_text && (
                  <span
                    className="px-2.5 py-0.5 rounded-full text-[11.5px] font-semibold tabular-nums"
                    style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                  >
                    {t('fav.dailyProgress', { text: dailyInfo.progress_text })}
                  </span>
                )}
              </div>
              {(dailyInfo.rewards.three_days_coin || dailyInfo.rewards.seven_days_coin) && (
                <div className="flex flex-wrap gap-2 text-[12px]" style={{ color: 'var(--liquid-muted)' }}>
                  {dailyInfo.rewards.three_days_coin && (
                    <span className="inline-flex items-center gap-1 px-2.5 py-1 rounded-full" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                      <Sparkles className="w-3 h-3" style={{ color: 'var(--liquid-accent)' }} />
                      {t('fav.daily3Days', {
                        coin: dailyInfo.rewards.three_days_coin,
                        exp: dailyInfo.rewards.three_days_exp,
                      })}
                    </span>
                  )}
                  {dailyInfo.rewards.seven_days_coin && (
                    <span className="inline-flex items-center gap-1 px-2.5 py-1 rounded-full" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                      <Sparkles className="w-3 h-3" style={{ color: 'var(--liquid-accent)' }} />
                      {t('fav.daily7Days', {
                        coin: dailyInfo.rewards.seven_days_coin,
                        exp: dailyInfo.rewards.seven_days_exp,
                      })}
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
                      <span className="text-[9px]" style={{ color: 'var(--liquid-accent)' }}>{t('fav.dailyBonus')}</span>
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
              {dailyInfo.checked_in_today
                ? t('fav.dailyCheckedToday')
                : checkinMutation.isPending
                  ? t('fav.checkingIn')
                  : t('fav.dailySignNow')}
            </button>
          </div>
        ) : null}
      </BottomSheet>

      {/* 统一管理云端收藏夹 Sheet */}
      <BottomSheet
        open={folderManagerOpen}
        onClose={() => {
          setFolderManagerOpen(false);
          setEditingCloudFolderId(null);
        }}
        title={t('fav.cloudFolderManagerTitle')}
      >
        {(() => {
          const isComic = manageFolderType === 'comic';
          const list = isComic ? comicFolders : novelFolders;
          const busy = comicFolderMutation.isPending || novelFolderMutation.isPending;
          const loading = isComic ? favLoading : novelFavLoading;
          return (
            <div className="space-y-4">
              <div className="flex items-center justify-between gap-3">
                <SegmentedControl<'comic' | 'novel'>
                  value={manageFolderType}
                  onChange={(next) => {
                    setManageFolderType(next);
                    setEditingCloudFolderId(null);
                    setEditingCloudFolderName('');
                  }}
                  options={[
                    { value: 'comic', label: t('fav.contentComic') },
                    { value: 'novel', label: t('fav.contentNovel') },
                  ]}
                />
                <span className="text-[12px] tabular-nums" style={{ color: 'var(--liquid-muted)' }}>
                  {list.length}
                </span>
              </div>

              <form
                onSubmit={(e) => {
                  e.preventDefault();
                  const clean = newCloudFolderName.trim();
                  if (!clean) return;
                  if (isComic) {
                    comicFolderMutation.mutate({ type: 'add', folder_id: '0', folder_name: clean });
                  } else {
                    novelFolderMutation.mutate({ type: 'add', folder_name: clean });
                  }
                }}
                className="flex items-center gap-2"
              >
                <input
                  type="text"
                  value={newCloudFolderName}
                  onChange={(e) => setNewCloudFolderName(e.target.value)}
                  placeholder={t('fav.folderNewPlaceholder')}
                  className="flex-1 min-h-[40px] rounded-full px-3.5 py-1.5 text-[13.5px] outline-none liquid-focus-ring"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
                />
                <button
                  type="submit"
                  disabled={!newCloudFolderName.trim() || busy}
                  className="min-h-[40px] px-4 py-1.5 rounded-full text-[13px] font-semibold text-white inline-flex items-center gap-1 cursor-pointer disabled:opacity-50 liquid-tactile"
                  style={{ backgroundColor: 'var(--liquid-scene)' }}
                >
                  <Plus className="w-3.5 h-3.5" />
                  {t('fav.folderAdd')}
                </button>
              </form>

              {loading && list.length === 0 ? (
                <div className="py-8 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                  {t('common.loading')}
                </div>
              ) : list.length === 0 ? (
                <div
                  className="rounded-[18px] py-8 px-4 text-center text-[13px]"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
                >
                  {t('fav.noCustomCloudFolders')}
                </div>
              ) : (
                <InsetGroup>
                  {list.map((f, idx) => {
                    const isEditing = editingCloudFolderId === f.folder_id;
                    return (
                      <div
                        key={f.folder_id}
                        className="px-4 py-3 flex items-center justify-between gap-2.5"
                        style={{
                          borderBottom: idx < list.length - 1 ? '1px solid var(--liquid-separator)' : undefined,
                        }}
                      >
                        {isEditing ? (
                          <form
                            onSubmit={(e) => {
                              e.preventDefault();
                              const clean = editingCloudFolderName.trim();
                              if (!clean) return;
                              if (isComic) {
                                comicFolderMutation.mutate({
                                  type: 'edit',
                                  folder_id: f.folder_id,
                                  folder_name: clean,
                                });
                              } else {
                                novelFolderMutation.mutate({
                                  type: 'edit',
                                  folder_id: f.folder_id,
                                  folder_name: clean,
                                });
                              }
                            }}
                            className="flex-1 flex items-center gap-2"
                          >
                            <input
                              type="text"
                              value={editingCloudFolderName}
                              onChange={(e) => setEditingCloudFolderName(e.target.value)}
                              placeholder={t('fav.renameFolderPlaceholder')}
                              autoFocus
                              className="flex-1 min-h-[36px] rounded-full px-3 py-1 text-[13.5px] outline-none liquid-focus-ring"
                              style={{ backgroundColor: 'var(--liquid-solid)', border: '1px solid var(--liquid-separator)' }}
                            />
                            <button
                              type="submit"
                              disabled={!editingCloudFolderName.trim() || busy}
                              className="w-8 h-8 rounded-full inline-flex items-center justify-center text-white cursor-pointer disabled:opacity-50 liquid-tactile"
                              style={{ backgroundColor: 'var(--liquid-scene)' }}
                              title={t('fav.saveNewName')}
                            >
                              <Check className="w-4 h-4" />
                            </button>
                            <button
                              type="button"
                              onClick={() => {
                                setEditingCloudFolderId(null);
                                setEditingCloudFolderName('');
                              }}
                              className="w-8 h-8 rounded-full inline-flex items-center justify-center cursor-pointer"
                              style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
                              title={t('common.cancel')}
                            >
                              <X className="w-4 h-4" />
                            </button>
                          </form>
                        ) : (
                          <>
                            <div className="min-w-0 flex-1">
                              <div className="text-[14px] font-medium truncate">{td(f.name)}</div>
                              <div className="text-[11.5px] truncate" style={{ color: 'var(--liquid-muted)' }}>
                                {t('album.folderIdSub', { id: f.folder_id })}
                              </div>
                            </div>
                            <div className="flex items-center gap-1 shrink-0">
                              <button
                                type="button"
                                title={t('fav.renameFolder')}
                                onClick={() => {
                                  setEditingCloudFolderId(f.folder_id);
                                  setEditingCloudFolderName(f.name);
                                }}
                                className="w-8 h-8 rounded-full inline-flex items-center justify-center cursor-pointer liquid-tactile"
                                style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-accent)' }}
                              >
                                <Pencil className="w-3.5 h-3.5" />
                              </button>
                              <button
                                type="button"
                                title={t('fav.deleteFolder')}
                                onClick={() =>
                                  setConfirmAction({
                                    type: 'deleteCloudFolder',
                                    kind: manageFolderType,
                                    folderId: f.folder_id,
                                    name: f.name,
                                  })
                                }
                                className="w-8 h-8 rounded-full inline-flex items-center justify-center cursor-pointer liquid-tactile"
                                style={{ backgroundColor: 'rgba(197, 61, 67, 0.1)', color: 'var(--liquid-danger)' }}
                              >
                                <Trash2 className="w-3.5 h-3.5" />
                              </button>
                            </div>
                          </>
                        )}
                      </div>
                    );
                  })}
                </InsetGroup>
              )}
            </div>
          );
        })()}
      </BottomSheet>

      {/* 云端作品移动到指定收藏夹 Sheet */}
      <BottomSheet
        open={!!moveCloudTarget}
        onClose={() => setMoveCloudTarget(null)}
        title={t('fav.moveToCloudFolderTitle', { title: moveCloudTarget?.title || '' })}
      >
        {moveCloudTarget && (
          <InsetGroup>
            <InsetRow
              label={moveCloudTarget.kind === 'comic' ? t('album.defaultFolder') : t('novel.folderDefault')}
              icon={<FolderHeart className="w-4 h-4" />}
              isLast={
                moveCloudTarget.kind === 'comic'
                  ? (favData?.folders || []).length === 0
                  : novelFolders.length === 0
              }
              onClick={() => {
                if (moveCloudTarget.kind === 'comic') {
                  comicFolderMutation.mutate({ type: 'move', folder_id: '0', album_id: moveCloudTarget.id });
                } else {
                  novelFolderMutation.mutate({ type: 'move', folder_id: '0', novel_id: moveCloudTarget.id });
                }
              }}
            />
            {(moveCloudTarget.kind === 'comic' ? favData?.folders || [] : novelFolders).map((f, idx, arr) => (
              <InsetRow
                key={f.folder_id}
                label={td(f.name)}
                sublabel={t('album.folderIdSub', { id: f.folder_id })}
                icon={<FolderHeart className="w-4 h-4" />}
                isLast={idx === arr.length - 1}
                onClick={() => {
                  if (moveCloudTarget.kind === 'comic') {
                    comicFolderMutation.mutate({ type: 'move', folder_id: f.folder_id, album_id: moveCloudTarget.id });
                  } else {
                    novelFolderMutation.mutate({ type: 'move', folder_id: f.folder_id, novel_id: moveCloudTarget.id });
                  }
                }}
              />
            ))}
          </InsetGroup>
        )}
      </BottomSheet>

      {/* 重命名本地书单 Sheet */}
      <BottomSheet
        open={!!renameTarget}
        onClose={() => setRenameTarget(null)}
        title={t('fav.renameShelfTitle', { name: renameTarget?.name || '' })}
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
            placeholder={t('fav.renameShelfPlaceholder')}
            className="w-full min-h-[44px] rounded-full px-4 py-2 text-[14.5px] outline-none liquid-focus-ring"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
          />
          <button
            type="submit"
            disabled={!renameValue.trim() || renameShelfMutation.isPending}
            className="w-full min-h-[44px] rounded-full text-[14px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            {renameShelfMutation.isPending ? t('common.saving') : t('fav.saveNewName')}
          </button>
        </form>
      </BottomSheet>
      {/* 编辑书签备注 Sheet */}
      <BottomSheet
        open={!!editingBookmark}
        onClose={() => setEditingBookmark(null)}
        title={t('fav.editBookmarkNote')}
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
            placeholder={t('fav.bookmarkNotePlaceholder')}
            className="w-full min-h-[44px] rounded-full px-4 py-2 text-[14.5px] outline-none liquid-focus-ring"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
          />
          <button
            type="submit"
            disabled={saveBookmarkNoteMutation.isPending}
            className="w-full min-h-[44px] rounded-full text-[14px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            {saveBookmarkNoteMutation.isPending ? t('common.saving') : t('fav.saveNote')}
          </button>
        </form>
      </BottomSheet>

      {/* 已下载漫画快捷阅读与导出 Sheet */}
      <BottomSheet
        open={!!selectedDownloaded}
        onClose={() => setSelectedDownloaded(null)}
        title={selectedDownloaded?.title ? td(selectedDownloaded.title) : t('fav.downloadedSheetTitle')}
      >
        {selectedDownloaded && (
          <div className="space-y-4">
            <div className="text-[12.5px] break-all px-1 space-y-1" style={{ color: 'var(--liquid-muted)' }}>
              {selectedDownloaded.author && <div>{t('fav.authorLabel', { author: td(selectedDownloaded.author) })}</div>}
              <div>{t('fav.pathLabel', { path: selectedDownloaded.path })}</div>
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
                <BookOpen className="w-4 h-4" /> {t('album.continueReadingPage', { page: selectedDownloadedHistory.page_index + 1 })}
              </button>
            )}
            {selectedDownloaded.format === 'pdf' ? (
              (selectedDownloadedDetail?.chapters?.length || selectedDownloaded.chapter_count) > 1 ? (
                <InsetGroup
                  title={t('fav.chaptersGroup', {
                    count: selectedDownloadedDetail?.chapters?.length || selectedDownloaded.chapter_count,
                  })}
                >
                  {(selectedDownloadedDetail?.chapters || []).map((ch) => (
                    <InsetRow
                      key={ch.chapter_id}
                      label={td(ch.name)}
                      sublabel="PDF"
                      onClick={() =>
                        window.open(
                          api.getLibraryExportUrl(selectedDownloaded.album_id, true, 'zip', ch.chapter_id),
                          '_blank'
                        )
                      }
                      right={<BookOpen className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                    />
                  ))}
                  <InsetRow
                    label={t('fav.downloadAllPdfZip')}
                    isLast
                    onClick={() => window.open(api.getLibraryExportUrl(selectedDownloaded.album_id), '_blank')}
                    right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                </InsetGroup>
              ) : (
                <InsetGroup title={t('fav.pdfGroupTitle')}>
                  <InsetRow
                    label={t('fav.openPdfBrowser')}
                    onClick={() => window.open(api.getLibraryExportUrl(selectedDownloaded.album_id, true), '_blank')}
                    right={<BookOpen className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                  <InsetRow
                    label={t('fav.downloadPdfLocal')}
                    isLast
                    onClick={() => window.open(api.getLibraryExportUrl(selectedDownloaded.album_id), '_blank')}
                    right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                </InsetGroup>
              )
            ) : (
              <>
                <InsetGroup title={t('fav.chaptersGroup', { count: selectedDownloadedDetail?.chapters?.length || selectedDownloaded.chapter_count })}>
                  {(selectedDownloadedDetail?.chapters || [
                    { chapter_id: '1', index: 1, name: selectedDownloaded.title, page_count: selectedDownloaded.page_count },
                  ]).map((ch, idx, arr) => (
                    <InsetRow
                      key={ch.chapter_id}
                      label={td(ch.name)}
                      sublabel={t('common.pagesCount', { count: ch.page_count })}
                      isLast={idx === arr.length - 1}
                      onClick={() => {
                        setSelectedDownloaded(null);
                        navigate(`/read/local/${selectedDownloaded.album_id}/${ch.chapter_id}`);
                      }}
                      right={
                        <span className="text-[13px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                          {t('common.read')}
                        </span>
                      }
                    />
                  ))}
                </InsetGroup>
                <InsetGroup title={t('fav.exportAndMeta')}>
                  <InsetRow
                    label={t('fav.exportZip')}
                    sublabel={t('fav.exportZipDesc')}
                    onClick={() => window.open(api.getLibraryExportUrl(selectedDownloaded.album_id, false, 'zip'), '_blank')}
                    right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                  <InsetRow
                    label={t('fav.exportCbz')}
                    sublabel={t('fav.exportCbzDesc')}
                    onClick={() => window.open(api.getLibraryExportUrl(selectedDownloaded.album_id, false, 'cbz'), '_blank')}
                    right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                  <InsetRow
                    label={t('fav.editMeta')}
                    sublabel={t('fav.editMetaDesc')}
                    isLast
                    onClick={() => setEditingMeta((v) => !v)}
                    right={<Pencil className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                </InsetGroup>

                <div className="liquid-solid-card p-3.5 space-y-2.5">
                  <div className="text-[12.5px] font-semibold flex items-center gap-1.5">
                    <Sparkles className="w-3.5 h-3.5" style={{ color: 'var(--liquid-accent)' }} />
                    {t('fav.onlineScrape')}
                  </div>
                  <div className="flex items-center gap-2">
                    <input
                      type="text"
                      value={scrapeJmId}
                      onChange={(e) => setScrapeJmId(e.target.value)}
                      placeholder={
                        /^\d+$/.test(selectedDownloaded.album_id)
                          ? t('fav.scrapePlaceholderAuto', { id: selectedDownloaded.album_id })
                          : t('fav.scrapePlaceholderManual')
                      }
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
                      {scrapeDownloadedMutation.isPending ? t('fav.scraping') : t('fav.scrape')}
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
                      placeholder={t('fav.metaTitlePlaceholder')}
                      className="w-full min-h-[38px] rounded-full px-3.5 py-1 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <input
                      type="text"
                      value={metaAuthor}
                      onChange={(e) => setMetaAuthor(e.target.value)}
                      placeholder={t('fav.metaAuthorPlaceholder')}
                      className="w-full min-h-[38px] rounded-full px-3.5 py-1 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <input
                      type="text"
                      value={metaTags}
                      onChange={(e) => setMetaTags(e.target.value)}
                      placeholder={t('fav.metaTagsPlaceholder')}
                      className="w-full min-h-[38px] rounded-full px-3.5 py-1 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <button
                      type="submit"
                      disabled={updateDownloadedMetaMutation.isPending}
                      className="w-full min-h-[38px] rounded-full text-[13.5px] font-semibold text-white cursor-pointer liquid-tactile"
                      style={{ backgroundColor: 'var(--liquid-scene)' }}
                    >
                      {updateDownloadedMetaMutation.isPending ? t('common.saving') : t('fav.saveMeta')}
                    </button>
                  </form>
                )}
              </>
            )}
            <InsetGroup>
              <InsetRow
                label={t('fav.deleteLocalFile')}
                sublabel={t('fav.deleteLocalFileDesc')}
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
            ? t('fav.confirmDeleteShelfTitle')
            : confirmAction?.type === 'deleteCloudFolder'
              ? t('fav.confirmDeleteCloudFolderTitle')
              : confirmAction?.type === 'clearHistory'
                ? t('fav.confirmClearHistoryTitle')
                : t('fav.confirmDeleteLocalTitle')
        }
        message={
          confirmAction?.type === 'deleteShelf'
            ? t('fav.confirmDeleteShelfMsg', { name: confirmAction.name })
            : confirmAction?.type === 'deleteCloudFolder'
              ? t('fav.confirmDeleteCloudFolderMsg', { name: td(confirmAction.name) })
              : confirmAction?.type === 'clearHistory'
                ? t('fav.confirmClearHistoryMsg')
                : confirmAction?.type === 'batchDeleteLocal'
                  ? t('fav.confirmBatchDeleteMsg', { count: confirmAction.ids.length })
                  : confirmAction?.type === 'deleteLocal'
                    ? t('fav.confirmDeleteLocalMsg', { title: td(confirmAction.title) })
                    : ''
        }
        confirmLabel={t('common.confirmDelete')}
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
              showToast(t('fav.toastShelfDeleted'), 'success');
            } else if (confirmAction.type === 'deleteCloudFolder') {
              if (confirmAction.kind === 'comic') {
                await comicFolderMutation.mutateAsync({ type: 'del', folder_id: confirmAction.folderId });
                if (folderId === confirmAction.folderId) {
                  setFolderId('0');
                  setPage(1);
                }
              } else {
                await novelFolderMutation.mutateAsync({ type: 'del', folder_id: confirmAction.folderId });
                if (novelFolderId === confirmAction.folderId) {
                  setNovelFolderId('');
                  setNovelPage(1);
                }
              }
            } else if (confirmAction.type === 'clearHistory') {
              await api.clearHistory();
              queryClient.invalidateQueries({ queryKey: ['history'] });
              showToast(t('fav.toastHistoryCleared'), 'success');
            } else if (confirmAction.type === 'batchDeleteLocal') {
              await batchDeleteLibMutation.mutateAsync(confirmAction.ids);
            } else if (confirmAction.type === 'deleteLocal') {
              await deleteDownloadedMutation.mutateAsync({ id: confirmAction.albumId, removeFiles: true });
            }
            setConfirmAction(null);
          } catch (err) {
            showToast((err as Error).message || t('fav.toastOpFailed'), 'error');
          } finally {
            setConfirmLoading(false);
          }
        }}
      />
    </div>
  );
}
