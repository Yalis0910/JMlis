import React, { useEffect, useMemo, useState } from 'react';
import { useNavigate, useParams } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import {
  ArrowLeft,
  ArrowUpDown,
  Bell,
  BellRing,
  Bookmark,
  BookOpen,
  Check,
  Download,
  FolderHeart,
  Heart,
  LayoutGrid,
  List,
  ListPlus,
  MessageCircle,
  Plus,
  Send,
  Trash2,
  X,
} from 'lucide-react';
import { api, withPanelToken, type CommentItem, type DownloadTask } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { BottomSheet, InsetGroup, InsetRow, PaginationBar } from '../../components/liquid/LiquidControls';
import { ComicCard } from '../../components/liquid/ComicCard';
import { CommentCard } from '../../components/liquid/CommentCard';
import { CoverImage } from '../../components/liquid/CoverImage';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { cleanHtmlText } from '../../utils/text';
import { filterBlockedAlbums } from '../../utils/filter';
import { useComicGrid } from '../../utils/grid';
import { useI18n } from '../../i18n/useI18n';

export function AlbumDetailPage() {
  const { id = '' } = useParams();
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const { t, td } = useI18n();
  const { gridClass } = useComicGrid();
  const { showToast, showCovers, coverPrivacyMode, blockedTags } = useAppStore();
  const canShowBackdrop = coverPrivacyMode ? coverPrivacyMode === 'show' : showCovers;

  const [dlSheetOpen, setDlSheetOpen] = useState(false);
  const [dlTargetPhotoId, setDlTargetPhotoId] = useState<string | null>(null);
  const [dlTargetLabel, setDlTargetLabel] = useState<string>('');
  const [dlScope, setDlScope] = useState<'all' | 'selected'>('all');
  const [selectedPhotoIds, setSelectedPhotoIds] = useState<string[]>([]);
  const [favSheetOpen, setFavSheetOpen] = useState(false);
  const [shelfSheetOpen, setShelfSheetOpen] = useState(false);
  const [newShelfName, setNewShelfName] = useState('');
  const [commentOpen, setCommentOpen] = useState(false);
  const [commentPage, setCommentPage] = useState(1);
  const [commentText, setCommentText] = useState('');
  const [replyTarget, setReplyTarget] = useState<CommentItem | null>(null);
  const [spoiler, setSpoiler] = useState(false);
  const [epLayout, setEpLayout] = useState<'grid' | 'list'>('grid');
  const [epReverse, setEpReverse] = useState(false);
  const [descExpanded, setDescExpanded] = useState(false);

  useEffect(() => {
    setCommentPage(1);
    setDescExpanded(false);
  }, [id]);

  const { data: album, isLoading, error } = useQuery({
    queryKey: ['album', id],
    queryFn: () => api.getAlbum(id),
    enabled: !!id,
  });

  const { data: userStatus } = useQuery({
    queryKey: ['userStatus'],
    queryFn: api.getUserStatus,
  });

  const { data: favFoldersMeta } = useQuery({
    queryKey: ['favoritesFolders'],
    queryFn: () => api.getFavorites(1, '0', 'mr'),
    enabled: !!userStatus?.is_logged_in,
    staleTime: 5 * 60 * 1000,
  });

  const { data: history = [] } = useQuery({
    queryKey: ['history'],
    queryFn: api.listHistory,
  });

  const { data: albumBookmarks = [] } = useQuery({
    queryKey: ['bookmarks', id],
    queryFn: () => api.listBookmarks(id),
    enabled: !!id,
  });

  const { data: shelves = [] } = useQuery({
    queryKey: ['shelves'],
    queryFn: api.listShelves,
    enabled: shelfSheetOpen,
  });

  const { data: albumShelfIds = [] } = useQuery({
    queryKey: ['albumShelves', id],
    queryFn: () => api.listAlbumShelves(id),
    enabled: !!id,
  });

  const { data: trackedList = [] } = useQuery({
    queryKey: ['tracked'],
    queryFn: api.listTracked,
  });

  const { data: localLibrary = [] } = useQuery({
    queryKey: ['library'],
    queryFn: api.listLibrary,
    staleTime: 30_000,
  });

  const localComic = useMemo(
    () => localLibrary.find((it) => String(it.album_id) === String(id)),
    [localLibrary, id]
  );

  const { data: localDetail } = useQuery({
    queryKey: ['libraryDetail', id],
    queryFn: () => api.getLibraryDetail(id),
    enabled: !!localComic && localComic.format !== 'pdf',
    staleTime: 30_000,
  });

  const isTracked = useMemo(
    () => trackedList.some((item) => String(item.album_id) === String(id)),
    [trackedList, id]
  );

  const trackMutation = useMutation({
    mutationFn: async () => {
      if (isTracked) {
        await api.untrackComic(id);
        return false;
      }
      const eps = album?.episodes || [];
      await api.trackComic({
        album_id: id,
        title: album?.title || '',
        cover_url: album?.cover_url || '',
        known_chapter_count: Math.max(1, eps.length),
        latest_photo_id: eps.length > 0 ? eps[eps.length - 1].photo_id : id,
      });
      return true;
    },
    onSuccess: (added) => {
      showToast(added ? t('album.toastTrackAdded') : t('album.toastTrackRemoved'), 'success');
      queryClient.invalidateQueries({ queryKey: ['tracked'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const { data: commentsData, isLoading: commentsLoading } = useQuery({
    queryKey: ['comments', id, commentPage],
    queryFn: () => api.getComments(id, commentPage),
    enabled: !!id,
  });

  const favMutation = useMutation({
    mutationFn: ({ isFav, folderId = '0' }: { isFav: boolean; folderId?: string }) =>
      isFav ? api.removeFavorite(id) : api.addFavorite(id, folderId),
    onSuccess: (_, vars) => {
      setFavSheetOpen(false);
      showToast(vars.isFav ? t('album.toastFavRemoved') : t('album.toastFavAdded'), 'success');
      queryClient.invalidateQueries({ queryKey: ['album', id] });
      queryClient.invalidateQueries({ queryKey: ['favorites'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const dlMutation = useMutation({
    mutationFn: async (fmt: DownloadTask['download_type']) => {
      if (dlTargetPhotoId) {
        const task = await api.createDownload(id, fmt, dlTargetPhotoId);
        return { count: 1, taskId: task.task_id };
      }
      if (dlScope === 'selected' && album && album.episodes.length > 1) {
        if (selectedPhotoIds.length === 0) {
          throw new Error(t('album.toastSelectChapter'));
        }
        const tasks = await api.createBatchDownload(
          selectedPhotoIds.map((pid) => ({ album_id: id, photo_id: pid, download_type: fmt })),
          fmt
        );
        return { count: tasks.length, taskId: tasks[0]?.task_id || '' };
      }
      const task = await api.createDownload(id, fmt);
      return { count: 1, taskId: task.task_id };
    },
    onSuccess: (res) => {
      setDlSheetOpen(false);
      setDlTargetPhotoId(null);
      setDlTargetLabel('');
      setDlScope('all');
      showToast(
        res.count > 1
          ? t('album.toastBatchQueued', { count: res.count })
          : t('album.toastTaskCreated', { id: res.taskId }),
        'success'
      );
      queryClient.invalidateQueries({ queryKey: ['downloads'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const toggleShelfMutation = useMutation({
    mutationFn: async ({ shelfId, inShelf }: { shelfId: string; inShelf: boolean }) => {
      if (inShelf) {
        await api.removeShelfItem(shelfId, id);
      } else if (album) {
        await api.addShelfItem(shelfId, {
          album_id: album.album_id,
          title: album.title,
          author: album.authors.join(', '),
          cover_url: album.cover_url,
          tags: album.tags,
        });
      }
    },
    onSuccess: (_, vars) => {
      showToast(vars.inShelf ? t('album.toastShelfRemoved') : t('album.toastShelfAdded'), 'success');
      queryClient.invalidateQueries({ queryKey: ['albumShelves', id] });
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const createShelfMutation = useMutation({
    mutationFn: async () => {
      const created = await api.saveShelf({ name: newShelfName.trim() });
      if (album) {
        await api.addShelfItem(created.shelf_id, {
          album_id: album.album_id,
          title: album.title,
          author: album.authors.join(', '),
          cover_url: album.cover_url,
          tags: album.tags,
        });
      }
      return created;
    },
    onSuccess: (created) => {
      setNewShelfName('');
      showToast(t('album.toastShelfCreated', { name: created.name }), 'success');
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
      queryClient.invalidateQueries({ queryKey: ['albumShelves', id] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const commentMutation = useMutation({
    mutationFn: () => api.postComment(id, commentText.trim(), replyTarget?.cid, spoiler),
    onSuccess: () => {
      setCommentText('');
      setReplyTarget(null);
      showToast(t('album.toastCommentSent'), 'success');
      queryClient.invalidateQueries({ queryKey: ['comments', id] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const historyRecord = useMemo(() => history.find((h) => h.album_id === id), [history, id]);

  const sortedEpisodes = useMemo(() => {
    if (!album) return [];
    return epReverse ? [...album.episodes].reverse() : album.episodes;
  }, [album, epReverse]);

  if (isLoading) {
    return (
      <div className="space-y-6">
        <div className="liquid-solid-card p-6 flex flex-col sm:flex-row gap-6">
          <div className="w-40 sm:w-48 aspect-[3/4] rounded-[18px] skeleton-shimmer mx-auto sm:mx-0" />
          <div className="flex-1 space-y-3">
            <div className="h-5 w-40 rounded-full skeleton-shimmer" />
            <div className="h-8 w-4/5 rounded-xl skeleton-shimmer" />
            <div className="h-4 w-full rounded-lg skeleton-shimmer" />
            <div className="h-11 w-56 rounded-full skeleton-shimmer mt-4" />
          </div>
        </div>
      </div>
    );
  }

  if (error || !album) {
    return (
      <div className="liquid-solid-card p-8 text-center space-y-3">
        <p style={{ color: 'var(--liquid-danger)' }}>
          {t('common.loadFailed', { msg: (error as Error)?.message || t('common.unknownError') })}
        </p>
        <button
          type="button"
          onClick={() => navigate(-1)}
          className="min-h-[42px] px-5 py-2 rounded-full text-[14px] font-medium cursor-pointer liquid-tactile"
          style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
        >
          {t('common.back')}
        </button>
      </div>
    );
  }

  const firstEp = album.episodes[0];
  const cleanDesc = cleanHtmlText(album.description);
  const isSingleChapterWithPages = album.episodes.length === 1 && album.page_count > 0;

  return (
    <div className="space-y-9">
      {/* Deep Sea Scenic Hero Banner with Clear Glass Controls */}
      <section className="relative overflow-hidden rounded-[28px] liquid-scene-stage text-white shadow-[0_20px_50px_-20px_rgba(19,37,41,0.45)]">
        {canShowBackdrop && (
          <div
            aria-hidden="true"
            className="pointer-events-none absolute inset-0 opacity-30 blur-3xl scale-125 bg-cover bg-center"
            style={{ backgroundImage: `url(${withPanelToken(album.cover_url)})` }}
          />
        )}
        <div
          aria-hidden="true"
          className="pointer-events-none absolute inset-0"
          style={{
            background:
              'linear-gradient(125deg, rgba(23, 43, 50, 0.88) 16%, rgba(37, 65, 74, 0.62) 68%, rgba(23, 43, 50, 0.84) 100%)',
          }}
        />

        <div className="relative z-10 p-5 sm:p-8 space-y-6">
          <LiquidGlass variant="clear" tone="dark" radius={999} interactive className="inline-block">
            <button
              type="button"
              onClick={() => navigate(-1)}
              className="min-h-[40px] inline-flex items-center gap-1.5 px-4 py-1.5 rounded-full text-[13.5px] font-medium text-white cursor-pointer liquid-focus-ring"
            >
              <ArrowLeft className="w-4 h-4" /> {t('common.back')}
            </button>
          </LiquidGlass>

          <div className="flex flex-col sm:flex-row gap-6 sm:gap-8 items-start">
            <div
              className="w-40 sm:w-52 aspect-[3/4] rounded-[20px] overflow-hidden shrink-0 mx-auto sm:mx-0 shadow-2xl"
              style={{ border: '1px solid rgba(255,255,255,0.28)' }}
            >
              <CoverImage src={album.cover_url} alt={td(album.title)} loading="eager" allowRetry />
            </div>

            <div className="flex-1 min-w-0 flex flex-col justify-between gap-5">
              <div className="space-y-3">
                <div className="flex flex-wrap items-center gap-2 text-[12px] tabular-nums text-white/80">
                  <span
                    className="px-2.5 py-0.5 rounded-full font-semibold text-[#C7E4E5]"
                    style={{
                      backgroundColor: 'rgba(255,255,255,0.14)',
                      boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.34)',
                    }}
                  >
                    JM{album.album_id}
                  </span>
                  <span>{t('album.views', { count: album.views })}</span>
                  <span>· {t('album.likes', { count: album.likes })}</span>
                  {album.page_count > 0 && <span>· {t('album.pages', { count: album.page_count })}</span>}
                  {album.pub_date && String(album.pub_date) !== '0' && <span>· {t('album.pubDate', { date: album.pub_date })}</span>}
                  {album.update_date && String(album.update_date) !== '0' && <span>· {t('album.updateDate', { date: album.update_date })}</span>}
                </div>

                <h1 className="text-[24px] sm:text-[32px] font-semibold leading-[1.2] tracking-[-0.025em]">
                  {td(album.title)}
                </h1>

                {cleanDesc && (
                  <div className="space-y-1">
                    <p className={`text-[13.5px] leading-relaxed text-white/78 ${descExpanded ? '' : 'line-clamp-3'}`}>
                      {td(cleanDesc)}
                    </p>
                    {cleanDesc.length > 110 && (
                      <button
                        type="button"
                        onClick={() => setDescExpanded((v) => !v)}
                        className="text-[12px] font-medium text-[#C7E4E5] cursor-pointer"
                      >
                        {descExpanded ? t('album.collapseDesc') : t('album.expandDesc')}
                      </button>
                    )}
                  </div>
                )}

                <div className="flex flex-wrap gap-1.5 pt-1">
                  {album.authors.map((a) => (
                    <button
                      key={`author-${a}`}
                      type="button"
                      onClick={() => navigate(`/search?q=${encodeURIComponent(a)}&type=author`)}
                      className="min-h-[32px] px-3 py-1 rounded-full text-[12px] font-semibold cursor-pointer liquid-tactile"
                      style={{ backgroundColor: 'rgba(199, 228, 229, 0.22)', color: '#E4EFEB' }}
                    >
                      {t('album.authorPrefix', { name: td(a) })}
                    </button>
                  ))}
                  {(album.works || []).map((w) => (
                    <button
                      key={`work-${w}`}
                      type="button"
                      onClick={() => navigate(`/search?q=${encodeURIComponent(w)}&type=work`)}
                      className="min-h-[32px] px-3 py-1 rounded-full text-[12px] font-semibold cursor-pointer liquid-tactile"
                      style={{ backgroundColor: 'rgba(147, 197, 253, 0.20)', color: '#E0F2FE' }}
                    >
                      {t('album.workPrefix', { name: td(w) })}
                    </button>
                  ))}
                  {(album.actors || []).map((act) => (
                    <button
                      key={`actor-${act}`}
                      type="button"
                      onClick={() => navigate(`/search?q=${encodeURIComponent(act)}&type=actor`)}
                      className="min-h-[32px] px-3 py-1 rounded-full text-[12px] font-semibold cursor-pointer liquid-tactile"
                      style={{ backgroundColor: 'rgba(244, 162, 166, 0.20)', color: '#FCE7F3' }}
                    >
                      {t('album.actorPrefix', { name: td(act) })}
                    </button>
                  ))}
                  {album.tags.map((tag) => (
                    <button
                      key={`tag-${tag}`}
                      type="button"
                      onClick={() => navigate(`/search?q=${encodeURIComponent(tag)}&type=tag`)}
                      className="min-h-[32px] px-3 py-1 rounded-full text-[12px] text-white/85 cursor-pointer liquid-tactile"
                      style={{
                        backgroundColor: 'rgba(255, 255, 255, 0.11)',
                        boxShadow: 'inset 0 0 0 1px rgba(255,255,255,0.18)',
                      }}
                    >
                      #{td(tag)}
                    </button>
                  ))}
                </div>
              </div>

              {/* Floating Clear Glass Action Bar */}
              <div className="flex flex-wrap items-center gap-2.5 pt-1">
                {historyRecord ? (
                  <button
                    type="button"
                    onClick={() => {
                      const useLocal =
                        historyRecord.source === 'local' && localComic && localComic.format !== 'pdf';
                      navigate(
                        `/read/${useLocal ? 'local' : 'online'}/${album.album_id}/${historyRecord.photo_id}?page=${historyRecord.page_index}`
                      );
                    }}
                    className="min-h-[46px] inline-flex items-center gap-2 px-6 py-2.5 rounded-full text-[14.5px] font-semibold cursor-pointer liquid-tactile liquid-focus-ring"
                    style={{
                      backgroundColor: '#E4EFEB',
                      color: '#202929',
                      boxShadow: '0 10px 24px rgba(0, 0, 0, 0.25), inset 0 1px 0 rgba(255,255,255,0.9)',
                    }}
                  >
                    <BookOpen className="w-4 h-4" /> {t('album.continueReadingPage', { page: historyRecord.page_index + 1 })}
                  </button>
                ) : (
                  firstEp && (
                    <button
                      type="button"
                      onClick={() => navigate(`/read/online/${album.album_id}/${firstEp.photo_id}`)}
                      className="min-h-[46px] inline-flex items-center gap-2 px-6 py-2.5 rounded-full text-[14.5px] font-semibold cursor-pointer liquid-tactile liquid-focus-ring"
                      style={{
                        backgroundColor: '#E4EFEB',
                        color: '#202929',
                        boxShadow: '0 10px 24px rgba(0, 0, 0, 0.25), inset 0 1px 0 rgba(255,255,255,0.9)',
                      }}
                    >
                      <BookOpen className="w-4 h-4" /> {t('album.startReading')}{isSingleChapterWithPages ? ` (${album.page_count}P)` : ''}
                    </button>
                  )
                )}

                {localComic && (
                  <LiquidGlass variant="clear" tone="dark" radius={999} interactive>
                    <button
                      type="button"
                      onClick={() => {
                        if (localComic.format === 'pdf') {
                          window.open(api.getLibraryExportUrl(localComic.album_id, true), '_blank');
                          return;
                        }
                        const targetChap = localDetail?.chapters?.[0]?.chapter_id || '1';
                        navigate(`/read/local/${localComic.album_id}/${targetChap}`);
                      }}
                      className="min-h-[46px] inline-flex items-center gap-1.5 px-4 py-2.5 rounded-full text-[14px] font-medium text-[#C7E4E5] cursor-pointer liquid-focus-ring"
                    >
                      <Check className="w-4 h-4" /> {localComic.format === 'pdf' ? t('album.localPdf') : t('album.offlineRead')}
                    </button>
                  </LiquidGlass>
                )}

                <LiquidGlass variant="clear" tone="dark" radius={999} interactive>
                  <button
                    type="button"
                    onClick={() => {
                      const folders = favFoldersMeta?.folders || [];
                      if (folders.length > 0) {
                        setFavSheetOpen(true);
                      } else {
                        favMutation.mutate({ isFav: album.is_favorite });
                      }
                    }}
                    className="min-h-[46px] inline-flex items-center gap-1.5 px-4 py-2.5 rounded-full text-[14px] font-medium text-white cursor-pointer liquid-focus-ring"
                  >
                    <Heart
                      className="w-4 h-4"
                      color={album.is_favorite ? '#F4A2A6' : 'currentColor'}
                      fill={album.is_favorite ? '#F4A2A6' : 'none'}
                    />
                    {album.is_favorite ? t('album.favorited') : t('album.favorite')}
                  </button>
                </LiquidGlass>

                <LiquidGlass variant="clear" tone="dark" radius={999} interactive>
                  <button
                    type="button"
                    onClick={() => {
                      setDlTargetPhotoId(null);
                      setDlTargetLabel('');
                      setDlScope('all');
                      setSelectedPhotoIds(album.episodes.map((e) => e.photo_id));
                      setDlSheetOpen(true);
                    }}
                    className="min-h-[46px] inline-flex items-center gap-1.5 px-4 py-2.5 rounded-full text-[14px] font-medium text-white cursor-pointer liquid-focus-ring"
                  >
                    <Download className="w-4 h-4" /> {t('album.download')}
                  </button>
                </LiquidGlass>

                <LiquidGlass variant="clear" tone="dark" radius={999} interactive>
                  <button
                    type="button"
                    onClick={() => trackMutation.mutate()}
                    disabled={trackMutation.isPending}
                    className="min-h-[46px] inline-flex items-center gap-1.5 px-4 py-2.5 rounded-full text-[14px] font-medium text-white cursor-pointer liquid-focus-ring"
                  >
                    {isTracked ? (
                      <BellRing className="w-4 h-4 text-[#C7E4E5]" />
                    ) : (
                      <Bell className="w-4 h-4" />
                    )}
                    {isTracked ? t('album.tracking') : t('album.track')}
                  </button>
                </LiquidGlass>

                <LiquidGlass variant="clear" tone="dark" radius={999} interactive>
                  <button
                    type="button"
                    onClick={() => setShelfSheetOpen(true)}
                    className="min-h-[46px] inline-flex items-center gap-1.5 px-4 py-2.5 rounded-full text-[14px] font-medium text-white cursor-pointer liquid-focus-ring"
                  >
                    <ListPlus className="w-4 h-4" />
                    {albumShelfIds.length > 0 ? t('album.shelfCount', { count: albumShelfIds.length }) : t('album.addShelf')}
                  </button>
                </LiquidGlass>

                <LiquidGlass variant="clear" tone="dark" radius={999} interactive>
                  <button
                    type="button"
                    onClick={() => setCommentOpen(true)}
                    className="min-h-[46px] inline-flex items-center gap-1.5 px-4 py-2.5 rounded-full text-[14px] font-medium text-white cursor-pointer liquid-focus-ring"
                  >
                    <MessageCircle className="w-4 h-4" /> {t('album.commentsCount', { count: album.comment_count })}
                  </button>
                </LiquidGlass>
              </div>
            </div>
          </div>
        </div>
      </section>

      {/* 章节列表（Solid Reading Surface） */}
      <section className="space-y-4">
        <div className="flex items-center justify-between gap-3">
          <h2 className="text-[22px] font-semibold tracking-[-0.02em]">
            {isSingleChapterWithPages
              ? t('album.chaptersSingle', { pages: album.page_count })
              : t('album.chaptersMulti', { count: album.episodes.length })}
          </h2>
          <div className="flex items-center gap-2">
            <button
              type="button"
              onClick={() => setEpReverse((r) => !r)}
              className="min-h-[38px] inline-flex items-center gap-1.5 px-3.5 py-1.5 rounded-full text-[12.5px] font-medium cursor-pointer liquid-tactile liquid-focus-ring"
              style={{
                backgroundColor: 'var(--liquid-solid)',
                border: '1px solid var(--liquid-separator)',
              }}
            >
              <ArrowUpDown className="w-3.5 h-3.5" /> {epReverse ? t('album.reverse') : t('album.forward')}
            </button>
            <button
              type="button"
              onClick={() => setEpLayout((l) => (l === 'grid' ? 'list' : 'grid'))}
              className="min-h-[38px] inline-flex items-center gap-1.5 px-3.5 py-1.5 rounded-full text-[12.5px] font-medium cursor-pointer liquid-tactile liquid-focus-ring"
              style={{
                backgroundColor: 'var(--liquid-solid)',
                border: '1px solid var(--liquid-separator)',
              }}
            >
              {epLayout === 'grid' ? <List className="w-3.5 h-3.5" /> : <LayoutGrid className="w-3.5 h-3.5" />}
              {epLayout === 'grid' ? t('album.viewList') : t('album.viewGrid')}
            </button>
          </div>
        </div>

        {epLayout === 'grid' ? (
          <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 gap-3">
            {sortedEpisodes.map((ep) => {
              const isCurrent = historyRecord?.photo_id === ep.photo_id;
              const epLabel = t('common.chapterLabel', { index: ep.index, name: ep.name ? td(ep.name) : '' }).trim();
              return (
                <div
                  key={ep.photo_id}
                  role="button"
                  tabIndex={0}
                  onClick={() =>
                    navigate(
                      `/read/online/${album.album_id}/${ep.photo_id}${isCurrent ? `?page=${historyRecord.page_index}` : ''}`
                    )
                  }
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault();
                      navigate(`/read/online/${album.album_id}/${ep.photo_id}`);
                    }
                  }}
                  className="liquid-solid-card liquid-card-hover px-4 py-3.5 text-left cursor-pointer liquid-focus-ring flex items-center justify-between gap-2"
                  style={{
                    backgroundColor: isCurrent ? 'var(--liquid-focus-soft)' : 'var(--liquid-solid)',
                    borderColor: isCurrent ? 'var(--liquid-focus)' : 'var(--liquid-rim-outer)',
                  }}
                >
                  <div className="min-w-0">
                    <div
                      className="text-[13.5px] font-semibold truncate"
                      style={{ color: isCurrent ? 'var(--liquid-accent)' : 'var(--liquid-ink)' }}
                    >
                      {epLabel}
                    </div>
                    <div className="text-[11px] mt-0.5 tabular-nums" style={{ color: 'var(--liquid-muted)' }}>
                      {isCurrent
                        ? isSingleChapterWithPages
                          ? t('album.lastReadWithPages', { pages: album.page_count })
                          : t('album.lastRead')
                        : isSingleChapterWithPages
                          ? t('album.totalPWithId', { pages: album.page_count, id: ep.photo_id })
                          : `ID ${ep.photo_id}`}
                    </div>
                  </div>
                  <button
                    type="button"
                    title={t('album.downloadChapter')}
                    onClick={(e) => {
                      e.stopPropagation();
                      setDlTargetPhotoId(ep.photo_id);
                      setDlTargetLabel(epLabel);
                      setDlSheetOpen(true);
                    }}
                    className="w-8 h-8 rounded-full flex items-center justify-center shrink-0 cursor-pointer hover:bg-black/5 dark:hover:bg-white/10"
                    style={{ color: 'var(--liquid-accent)' }}
                  >
                    <Download className="w-3.5 h-3.5" />
                  </button>
                </div>
              );
            })}
          </div>
        ) : (
          <InsetGroup>
            {sortedEpisodes.map((ep, idx) => {
              const isCurrent = historyRecord?.photo_id === ep.photo_id;
              const epLabel = t('common.chapterLabel', { index: ep.index, name: ep.name ? td(ep.name) : '' }).trim();
              return (
                <InsetRow
                  key={ep.photo_id}
                  label={`${isCurrent ? '▶ ' : ''}${epLabel}`}
                  sublabel={
                    isCurrent
                      ? isSingleChapterWithPages
                        ? t('album.lastReadPageWithTotal', {
                            page: historyRecord.page_index + 1,
                            total: album.page_count,
                          })
                        : t('album.lastReadPage', { page: historyRecord.page_index + 1 })
                      : isSingleChapterWithPages
                        ? t('album.totalPWithPhotoId', { pages: album.page_count, id: ep.photo_id })
                        : `Photo ID: ${ep.photo_id}`
                  }
                  isLast={idx === sortedEpisodes.length - 1}
                  onClick={() =>
                    navigate(
                      `/read/online/${album.album_id}/${ep.photo_id}${isCurrent ? `?page=${historyRecord.page_index}` : ''}`
                    )
                  }
                  right={
                    <div className="flex items-center gap-2">
                      <button
                        type="button"
                        title={t('album.downloadChapter')}
                        onClick={(e) => {
                          e.stopPropagation();
                          setDlTargetPhotoId(ep.photo_id);
                          setDlTargetLabel(epLabel);
                          setDlSheetOpen(true);
                        }}
                        className="w-8 h-8 rounded-full flex items-center justify-center cursor-pointer hover:bg-black/5 dark:hover:bg-white/10"
                        style={{ color: 'var(--liquid-accent)' }}
                      >
                        <Download className="w-3.5 h-3.5" />
                      </button>
                      <span className="text-[13px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                        {isCurrent ? t('common.resume') : t('common.read')}
                      </span>
                    </div>
                  }
                />
              );
            })}
          </InsetGroup>
        )}
      </section>

      {albumBookmarks.length > 0 && (
        <section className="space-y-3">
          <div className="flex items-center gap-2">
            <Bookmark className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />
            <h2 className="text-[20px] font-semibold tracking-[-0.02em]">
              {t('album.myBookmarks', { count: albumBookmarks.length })}
            </h2>
          </div>
          <InsetGroup>
            {albumBookmarks.map((b, idx) => (
              <InsetRow
                key={b.bookmark_id}
                label={`${b.chapter_title ? td(b.chapter_title) : t('album.chapterFallback', { id: b.photo_id })} · ${t('common.pageOnly', { page: b.page_index + 1 })}`}
                sublabel={b.note || new Date(b.updated_at).toLocaleString()}
                isLast={idx === albumBookmarks.length - 1}
                onClick={() => navigate(`/read/${b.source || 'online'}/${b.album_id}/${b.photo_id}?page=${b.page_index}`)}
                right={
                  <button
                    type="button"
                    title={t('album.removeBookmark')}
                    onClick={async (e) => {
                      e.stopPropagation();
                      await api.deleteBookmark(b.bookmark_id);
                      queryClient.invalidateQueries({ queryKey: ['bookmarks', id] });
                    }}
                    className="p-2 cursor-pointer opacity-70 hover:opacity-100"
                    style={{ color: 'var(--liquid-danger)' }}
                  >
                    <Trash2 className="w-3.5 h-3.5" />
                  </button>
                }
              />
            ))}
          </InsetGroup>
        </section>
      )}

      {/* 内嵌精选评论预览 */}
      <section className="space-y-4">
        <div className="flex items-center justify-between">
          <h2 className="text-[22px] font-semibold tracking-[-0.02em]">
            {t('album.readerComments', { count: album.comment_count })}
          </h2>
          <button
            type="button"
            onClick={() => setCommentOpen(true)}
            className="text-[13px] font-semibold cursor-pointer liquid-focus-ring rounded-full px-2 py-1"
            style={{ color: 'var(--liquid-accent)' }}
          >
            {t('album.postOrViewComments')}
          </button>
        </div>

        {commentsLoading ? (
          <div className="liquid-solid-card p-6 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
            {t('album.loadingComments')}
          </div>
        ) : (commentsData?.comments?.length || 0) > 0 ? (
          <div className="grid gap-4 md:grid-cols-2">
            {commentsData!.comments.slice(0, 6).map((c) => (
              <CommentCard
                key={c.cid}
                item={c}
                onReply={(target) => {
                  setReplyTarget(target);
                  setCommentOpen(true);
                }}
              />
            ))}
          </div>
        ) : (
          <div className="liquid-solid-card p-6 text-center text-[13.5px]" style={{ color: 'var(--liquid-muted)' }}>
            {t('album.emptyCommentsPreview')}
          </div>
        )}
      </section>

      {/* 相关推荐 */}
      {(() => {
        const visibleRelated = filterBlockedAlbums(album.related || [], blockedTags).visible.slice(0, 10);
        if (visibleRelated.length === 0) return null;
        return (
          <section className="space-y-4">
            <h2 className="text-[22px] font-semibold tracking-[-0.02em]">{t('album.related')}</h2>
            <div className={gridClass}>
              {visibleRelated.map((rel) => (
                <ComicCard key={rel.album_id} album={rel} />
              ))}
            </div>
          </section>
        );
      })()}

      {/* 下载格式 Action Sheet */}
      <BottomSheet
        open={dlSheetOpen}
        onClose={() => {
          setDlSheetOpen(false);
          setDlTargetPhotoId(null);
          setDlTargetLabel('');
          setDlScope('all');
        }}
        title={dlTargetLabel ? t('album.dlSingleTitle', { label: dlTargetLabel }) : t('album.dlRangeTitle')}
      >
        <div className="space-y-4">
          {!dlTargetPhotoId && album.episodes.length > 1 && (
            <div className="space-y-2.5">
              <div className="flex items-center justify-between gap-2">
                <div className="inline-flex rounded-full p-1" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                  {(
                    [
                      { id: 'all', label: t('album.dlAllChapters', { count: album.episodes.length }) },
                      { id: 'selected', label: t('album.dlSelectedChapters', { count: selectedPhotoIds.length }) },
                    ] as const
                  ).map((opt) => (
                    <button
                      key={opt.id}
                      type="button"
                      onClick={() => setDlScope(opt.id)}
                      className="px-3 py-1 rounded-full text-[12.5px] font-medium cursor-pointer transition-colors"
                      style={{
                        backgroundColor: dlScope === opt.id ? 'var(--liquid-solid-elevated)' : 'transparent',
                        color: dlScope === opt.id ? 'var(--liquid-ink)' : 'var(--liquid-muted)',
                      }}
                    >
                      {opt.label}
                    </button>
                  ))}
                </div>
                {dlScope === 'selected' && (
                  <div className="flex items-center gap-2 text-[12px]">
                    <button
                      type="button"
                      onClick={() => setSelectedPhotoIds(album.episodes.map((e) => e.photo_id))}
                      className="font-medium cursor-pointer"
                      style={{ color: 'var(--liquid-accent)' }}
                    >
                      {t('album.selectAll')}
                    </button>
                    <button
                      type="button"
                      onClick={() => setSelectedPhotoIds([])}
                      className="cursor-pointer"
                      style={{ color: 'var(--liquid-muted)' }}
                    >
                      {t('common.clear')}
                    </button>
                  </div>
                )}
              </div>

              {dlScope === 'selected' && (
                <div className="max-h-44 overflow-y-auto grid grid-cols-2 gap-1.5 pr-1">
                  {album.episodes.map((ep) => {
                    const checked = selectedPhotoIds.includes(ep.photo_id);
                    return (
                      <button
                        key={ep.photo_id}
                        type="button"
                        onClick={() =>
                          setSelectedPhotoIds((prev) =>
                            prev.includes(ep.photo_id)
                              ? prev.filter((x) => x !== ep.photo_id)
                              : [...prev, ep.photo_id]
                          )
                        }
                        className="px-3 py-1.5 rounded-[12px] text-left text-[12px] truncate flex items-center gap-1.5 cursor-pointer"
                        style={{
                          backgroundColor: checked ? 'var(--liquid-focus-soft)' : 'var(--liquid-fill-soft)',
                          color: checked ? 'var(--liquid-accent)' : 'var(--liquid-ink)',
                          border: checked ? '1px solid var(--liquid-focus)' : '1px solid transparent',
                        }}
                      >
                        <Check className={`w-3.5 h-3.5 shrink-0 ${checked ? 'opacity-100' : 'opacity-20'}`} />
                        <span className="truncate">
                          {t('common.chapterLabel', { index: ep.index, name: ep.name ? td(ep.name) : '' }).trim()}
                        </span>
                      </button>
                    );
                  })}
                </div>
              )}
            </div>
          )}

          <InsetGroup>
            {(
              [
                { fmt: 'folder', label: t('album.dlFmtFolder'), desc: t('album.dlFmtFolderDesc') },
                { fmt: 'zip', label: t('album.dlFmtZip'), desc: t('album.dlFmtZipDesc') },
                { fmt: 'pdf', label: t('album.dlFmtPdf'), desc: t('album.dlFmtPdfDesc') },
                { fmt: 'long_img', label: t('album.dlFmtLong'), desc: t('album.dlFmtLongDesc') },
              ] as const
            ).map((item, idx, arr) => (
              <InsetRow
                key={item.fmt}
                label={item.label}
                sublabel={item.desc}
                isLast={idx === arr.length - 1}
                onClick={() => dlMutation.mutate(item.fmt)}
              />
            ))}
          </InsetGroup>
        </div>
      </BottomSheet>

      {/* 加入本地书单 Sheet */}
      <BottomSheet open={shelfSheetOpen} onClose={() => setShelfSheetOpen(false)} title={t('album.shelfSheetTitle')}>
        <div className="space-y-4">
          <form
            onSubmit={(e) => {
              e.preventDefault();
              if (newShelfName.trim()) createShelfMutation.mutate();
            }}
            className="flex items-center gap-2"
          >
            <input
              type="text"
              value={newShelfName}
              onChange={(e) => setNewShelfName(e.target.value)}
              placeholder={t('album.newShelfPlaceholder')}
              className="flex-1 min-h-[40px] rounded-full px-4 py-1.5 text-[14px] outline-none liquid-focus-ring"
              style={{ backgroundColor: 'var(--liquid-solid)', border: '1px solid var(--liquid-separator)' }}
            />
            <button
              type="submit"
              disabled={!newShelfName.trim() || createShelfMutation.isPending}
              className="min-h-[40px] inline-flex items-center gap-1 px-4 py-1.5 rounded-full text-[13.5px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
              style={{ backgroundColor: 'var(--liquid-scene)' }}
            >
              <Plus className="w-4 h-4" /> {t('album.createAndAdd')}
            </button>
          </form>
          {shelves.length === 0 ? (
            <div className="py-6 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
              {t('album.noShelvesYet')}
            </div>
          ) : (
            <InsetGroup>
              {shelves.map((s, idx) => {
                const inShelf = albumShelfIds.includes(s.shelf_id);
                return (
                  <InsetRow
                    key={s.shelf_id}
                    label={s.name}
                    sublabel={t('common.worksCount', { count: s.item_count })}
                    isLast={idx === shelves.length - 1}
                    onClick={() => toggleShelfMutation.mutate({ shelfId: s.shelf_id, inShelf })}
                    right={
                      inShelf ? (
                        <span
                          className="inline-flex items-center gap-1 px-2.5 py-0.5 rounded-full text-[12px] font-semibold"
                          style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                        >
                          <Check className="w-3.5 h-3.5" /> {t('album.joined')}
                        </span>
                      ) : (
                        <span className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                          {t('album.join')}
                        </span>
                      )
                    }
                  />
                );
              })}
            </InsetGroup>
          )}
        </div>
      </BottomSheet>

      {/* 选夹收藏 / 管理收藏 Sheet */}
      <BottomSheet
        open={favSheetOpen}
        onClose={() => setFavSheetOpen(false)}
        title={album.is_favorite ? t('album.manageCloudFav') : t('album.chooseCloudFav')}
      >
        <div className="space-y-3">
          <InsetGroup title={album.is_favorite ? t('album.addToCloudFolder') : undefined}>
            <InsetRow
              label={t('album.defaultFolder')}
              sublabel={t('album.defaultFolderDesc')}
              icon={<FolderHeart className="w-4 h-4" />}
              isLast={(favFoldersMeta?.folders?.length || 0) === 0}
              onClick={() => favMutation.mutate({ isFav: false, folderId: '0' })}
            />
            {(favFoldersMeta?.folders || []).map((f, idx, arr) => (
              <InsetRow
                key={f.folder_id}
                label={td(f.name)}
                sublabel={t('album.folderIdSub', { id: f.folder_id })}
                icon={<FolderHeart className="w-4 h-4" />}
                isLast={idx === arr.length - 1}
                onClick={() => favMutation.mutate({ isFav: false, folderId: f.folder_id })}
              />
            ))}
          </InsetGroup>
          {album.is_favorite && (
            <InsetGroup>
              <InsetRow
                label={t('album.removeFav')}
                sublabel={t('album.removeFavDesc')}
                destructive
                isLast
                icon={<Trash2 className="w-4 h-4" />}
                onClick={() => favMutation.mutate({ isFav: true })}
              />
            </InsetGroup>
          )}
        </div>
      </BottomSheet>

      {/* 完整评论区 Sheet */}
      <BottomSheet open={commentOpen} onClose={() => setCommentOpen(false)} title={t('album.commentsCount', { count: album.comment_count })}>
        <div className="space-y-4">
          <form
            onSubmit={(e) => {
              e.preventDefault();
              if (commentText.trim()) commentMutation.mutate();
            }}
            className="flex flex-col gap-2.5"
          >
            {replyTarget && (
              <div
                className="flex items-center justify-between gap-2 px-3.5 py-1.5 rounded-full text-[12.5px]"
                style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
              >
                <span className="truncate font-medium">
                  {t('album.replyingTo', {
                    user: replyTarget.username ? td(replyTarget.username) : t('common.anonymousReader'),
                    snippet: td(cleanHtmlText(replyTarget.content)).slice(0, 28),
                  })}
                </span>
                <button
                  type="button"
                  onClick={() => setReplyTarget(null)}
                  className="shrink-0 cursor-pointer opacity-80 hover:opacity-100"
                  aria-label={t('album.cancelReply')}
                >
                  <X className="w-3.5 h-3.5" />
                </button>
              </div>
            )}
            <textarea
              rows={2}
              value={commentText}
              onChange={(e) => setCommentText(e.target.value)}
              placeholder={
                replyTarget
                  ? t('album.replyPlaceholder', {
                      user: replyTarget.username ? td(replyTarget.username) : t('common.anonymousReader'),
                    })
                  : t('album.commentPlaceholder')
              }
              className="w-full rounded-[16px] p-3.5 text-[14px] outline-none resize-none liquid-focus-ring"
              style={{
                backgroundColor: 'var(--liquid-solid)',
                border: '1px solid var(--liquid-separator)',
              }}
            />
            <div className="flex items-center justify-between">
              <label className="inline-flex items-center gap-2 text-[12.5px] cursor-pointer" style={{ color: 'var(--liquid-muted)' }}>
                <input type="checkbox" checked={spoiler} onChange={(e) => setSpoiler(e.target.checked)} />
                {t('album.containsSpoiler')}
              </label>
              <button
                type="submit"
                disabled={commentMutation.isPending || !commentText.trim()}
                className="min-h-[38px] inline-flex items-center gap-1.5 px-4 py-1.5 rounded-full text-[13.5px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                <Send className="w-3.5 h-3.5" /> {replyTarget ? t('album.sendReply') : t('album.send')}
              </button>
            </div>
          </form>

          {commentsLoading ? (
            <div className="py-8 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
              {t('album.loadingComments')}
            </div>
          ) : (
            <div className="space-y-3">
              {(commentsData?.comments || []).map((c) => (
                <CommentCard key={c.cid} item={c} onReply={setReplyTarget} />
              ))}
              {commentsData && commentsData.comments.length === 0 && (
                <div className="py-8 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                  {t('album.emptyComments')}
                </div>
              )}
              <PaginationBar
                compact
                page={commentPage}
                hasNext={(commentsData?.comments.length || 0) > 0}
                onPageChange={setCommentPage}
              />
            </div>
          )}
        </div>
      </BottomSheet>
    </div>
  );
}
