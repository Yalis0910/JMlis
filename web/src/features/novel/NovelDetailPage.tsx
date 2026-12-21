import React, { useEffect, useMemo, useState } from 'react';
import { useNavigate, useParams } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import {
  ArrowLeft,
  ArrowUpDown,
  BookOpen,
  FolderHeart,
  Heart,
  MessageCircle,
  Send,
  Star,
  ThumbsUp,
  Trash2,
  X,
} from 'lucide-react';
import { api, type CommentItem } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { useI18n } from '../../i18n/useI18n';
import { useComicGrid } from '../../utils/grid';
import { toggleDefaultLocalFavorite } from '../../utils/localFav';
import { CoverImage } from '../../components/liquid/CoverImage';
import { CommentCard } from '../../components/liquid/CommentCard';
import { LocalShelfSheet } from '../../components/liquid/LocalShelfSheet';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { BottomSheet, InsetGroup, InsetRow, PaginationBar } from '../../components/liquid/LiquidControls';

export function NovelDetailPage() {
  const { id = '' } = useParams();
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const { t, td } = useI18n();
  const { gridClass } = useComicGrid();
  const { showToast } = useAppStore();

  const [reverseChapters, setReverseChapters] = useState(false);
  const [folderSheetOpen, setFolderSheetOpen] = useState(false);
  const [localShelfSheetOpen, setLocalShelfSheetOpen] = useState(false);
  const [commentPage, setCommentPage] = useState(1);
  const [commentText, setCommentText] = useState('');
  const [replyTarget, setReplyTarget] = useState<CommentItem | null>(null);

  useEffect(() => {
    setCommentPage(1);
    setCommentText('');
    setReplyTarget(null);
    setFolderSheetOpen(false);
    setLocalShelfSheetOpen(false);
    window.scrollTo({ top: 0 });
  }, [id]);

  const { data: userStatus } = useQuery({
    queryKey: ['userStatus'],
    queryFn: api.getUserStatus,
  });

  const { data: novel, isLoading, error } = useQuery({
    queryKey: ['novelDetail', id, userStatus?.username || ''],
    queryFn: () => api.getNovelDetail(id),
    enabled: Boolean(id),
  });

  const localShelfKey = `novel:${id}`;

  const { data: albumShelfIds = [] } = useQuery({
    queryKey: ['albumShelves', localShelfKey],
    queryFn: () => api.listAlbumShelves(localShelfKey),
    enabled: Boolean(id),
  });

  const { data: history = [] } = useQuery({
    queryKey: ['history'],
    queryFn: api.listHistory,
    enabled: Boolean(id),
  });

  const historyRecord = useMemo(
    () => history.find((h) => String(h.album_id) === localShelfKey),
    [history, localShelfKey]
  );

  const { data: novelFavFolders } = useQuery({
    queryKey: ['novelFavorites', 1, '', 'mr', userStatus?.username || ''],
    queryFn: () => api.getNovelFavorites(1, '', 'mr'),
    enabled: Boolean(userStatus?.is_logged_in),
    staleTime: 60_000,
  });

  const commentsQuery = useQuery({
    queryKey: ['novelComments', id, commentPage],
    queryFn: () => api.getNovelComments(id, commentPage),
    enabled: Boolean(id),
  });

  const likeMutation = useMutation({
    mutationFn: () => api.toggleNovelLike(id),
    onSuccess: () => {
      showToast(t('novel.toastLiked'), 'success');
      queryClient.invalidateQueries({ queryKey: ['novelDetail', id] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const favMutation = useMutation({
    mutationFn: (vars: { folderId?: string; remove?: boolean } = {}) =>
      vars.remove || vars.folderId === undefined
        ? api.toggleNovelFavorite(id)
        : api.toggleNovelFavorite(id, vars.folderId),
    onSuccess: (_, vars) => {
      setFolderSheetOpen(false);
      const wasFav = Boolean(novel?.is_favorite);
      if (vars.folderId !== undefined && !vars.remove) {
        showToast(wasFav ? t('novel.toastFolderDone') : t('novel.toastFavAdded'), 'success');
      } else {
        showToast(wasFav ? t('novel.toastFavRemoved') : t('novel.toastFavAdded'), 'success');
      }
      queryClient.invalidateQueries({ queryKey: ['novelDetail', id] });
      queryClient.invalidateQueries({ queryKey: ['novelFavorites'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const quickLocalFavMutation = useMutation({
    mutationFn: () => {
      if (!novel) throw new Error(t('common.unknownError'));
      return toggleDefaultLocalFavorite({
        albumId: localShelfKey,
        title: novel.name,
        author: novel.author,
        coverUrl: novel.cover_url,
        tags: novel.tags,
        defaultShelfName: t('album.defaultLocalShelf'),
      });
    },
    onSuccess: (res) => {
      queryClient.setQueryData(['albumShelves', localShelfKey], res.shelfIds);
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
      queryClient.invalidateQueries({ queryKey: ['shelfItems'] });
      showToast(res.added ? t('album.toastLocalAdded') : t('album.toastShelfRemoved'), 'success');
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const commentMutation = useMutation({
    mutationFn: () => api.postNovelComment(id, commentText.trim(), replyTarget?.cid),
    onSuccess: () => {
      setCommentText('');
      setReplyTarget(null);
      showToast(t('album.toastCommentSent'), 'success');
      queryClient.invalidateQueries({ queryKey: ['novelComments', id] });
      queryClient.invalidateQueries({ queryKey: ['novelDetail', id] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const resumeChapterIdx = useMemo(() => {
    const chaps = novel?.chapters;
    if (!chaps || !historyRecord?.photo_id) return -1;
    return chaps.findIndex((c) => String(c.ncid) === String(historyRecord.photo_id));
  }, [historyRecord?.photo_id, novel?.chapters]);

  if (isLoading) {
    return (
      <div className="liquid-solid-card p-10 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
        {t('common.loading')}
      </div>
    );
  }

  if (error || !novel) {
    return (
      <div className="liquid-solid-card p-10 text-center space-y-3">
        <p className="text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
          {t('common.loadFailed', { msg: (error as Error)?.message || t('common.unknownError') })}
        </p>
        <button
          type="button"
          onClick={() => navigate('/novels')}
          className="px-5 py-2 rounded-full text-[13.5px] font-semibold text-white cursor-pointer"
          style={{ backgroundColor: 'var(--liquid-scene)' }}
        >
          {t('common.back')}
        </button>
      </div>
    );
  }

  const orderedChapters = reverseChapters ? [...novel.chapters].reverse() : novel.chapters;
  const firstChapter = novel.chapters[0];
  const resumeChapter = resumeChapterIdx >= 0 ? novel.chapters[resumeChapterIdx] : null;
  const primaryChapter = resumeChapter || firstChapter;
  const activeComments = commentsQuery.data
    ? commentsQuery.data.comments
    : commentPage === 1
      ? novel.comments
      : [];

  return (
    <div className="space-y-7">
      <div className="flex items-center gap-3">
        <button
          type="button"
          onClick={() => navigate(-1)}
          className="min-h-[38px] px-4 py-1.5 rounded-full inline-flex items-center gap-1.5 text-[13px] font-semibold cursor-pointer liquid-tactile"
          style={{
            backgroundColor: 'var(--liquid-solid)',
            border: '1px solid var(--liquid-separator)',
            color: 'var(--liquid-ink)',
          }}
        >
          <ArrowLeft className="w-4 h-4" />
          {t('common.back')}
        </button>
      </div>

      <section className="liquid-solid-card p-5 sm:p-7 flex flex-col sm:flex-row gap-6">
        <div className="w-40 sm:w-48 aspect-[3/4] rounded-[18px] overflow-hidden shrink-0 mx-auto sm:mx-0">
          <CoverImage src={novel.cover_url} alt={td(novel.name)} fallbackTitle={novel.name} />
        </div>

        <div className="min-w-0 flex-1 space-y-4">
          <div className="space-y-2">
            <div className="flex flex-wrap items-center gap-2">
              <span
                className="px-2.5 py-0.5 rounded-full text-[11.5px] font-semibold"
                style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
              >
                {novel.serial_status ? td(novel.serial_status) : novel.is_end ? t('novel.statusEnded') : t('novel.statusOngoing')}
              </span>
              <span className="text-[12px] tabular-nums" style={{ color: 'var(--liquid-muted)' }}>
                #{novel.id}
              </span>
            </div>
            <h1 className="text-[24px] sm:text-[30px] font-semibold leading-tight tracking-tight">
              {td(novel.name)}
            </h1>
            {novel.author && (
              <p className="text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
                {td(novel.author)}
              </p>
            )}
          </div>

          <div className="flex flex-wrap items-center gap-4 text-[12.5px] tabular-nums" style={{ color: 'var(--liquid-muted)' }}>
            <span>{t('album.views', { count: novel.total_views })}</span>
            <span>{t('album.likes', { count: novel.likes })}</span>
          </div>

          {novel.tags.length > 0 && (
            <div className="flex flex-wrap gap-1.5">
              {novel.tags.map((tag) => (
                <button
                  key={tag}
                  type="button"
                  onClick={() => navigate(`/novels?q=${encodeURIComponent(tag)}`)}
                  className="px-3 py-1 rounded-full text-[12px] font-medium cursor-pointer liquid-tactile"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
                >
                  #{td(tag)}
                </button>
              ))}
            </div>
          )}

          {novel.description && (
            <p className="text-[13.5px] leading-relaxed whitespace-pre-line" style={{ color: 'var(--liquid-ink)' }}>
              {td(novel.description)}
            </p>
          )}

          <div className="flex flex-wrap items-center gap-2.5 pt-1">
            {primaryChapter && (
              <button
                type="button"
                onClick={() => navigate(`/novel/${novel.id}/chapter/${primaryChapter.ncid}`)}
                className="min-h-[42px] px-5 py-2 rounded-full inline-flex items-center gap-2 text-[14px] font-semibold text-white cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                <BookOpen className="w-4 h-4" />
                {resumeChapter
                  ? t('novel.continueReadingChapter', { chapter: resumeChapterIdx + 1 })
                  : t('novel.startReading')}
              </button>
            )}

            {userStatus?.is_logged_in && (
              <>
                <button
                  type="button"
                  disabled={likeMutation.isPending}
                  onClick={() => likeMutation.mutate()}
                  className="min-h-[42px] px-4 py-2 rounded-full inline-flex items-center gap-1.5 text-[13.5px] font-medium cursor-pointer liquid-tactile"
                  style={{
                    backgroundColor: novel.liked ? 'var(--liquid-focus-soft)' : 'var(--liquid-fill-soft)',
                    color: novel.liked ? 'var(--liquid-accent)' : 'var(--liquid-ink)',
                  }}
                >
                  <ThumbsUp className="w-4 h-4" />
                  {novel.likes}
                </button>

                <button
                  type="button"
                  disabled={favMutation.isPending}
                  onClick={() => {
                    const folders = novelFavFolders?.folders || [];
                    if (folders.length > 0) {
                      setFolderSheetOpen(true);
                    } else {
                      favMutation.mutate({});
                    }
                  }}
                  className="min-h-[42px] px-4 py-2 rounded-full inline-flex items-center gap-1.5 text-[13.5px] font-medium cursor-pointer liquid-tactile"
                  style={{
                    backgroundColor: novel.is_favorite ? 'var(--liquid-focus-soft)' : 'var(--liquid-fill-soft)',
                    color: novel.is_favorite ? 'var(--liquid-accent)' : 'var(--liquid-ink)',
                  }}
                >
                  <Heart className={`w-4 h-4 ${novel.is_favorite ? 'fill-current' : ''}`} />
                  {novel.is_favorite ? t('album.favorited') : t('album.favorite')}
                </button>
              </>
            )}

            <button
              type="button"
              disabled={quickLocalFavMutation.isPending}
              onClick={() => {
                if (albumShelfIds.length === 0) {
                  quickLocalFavMutation.mutate();
                } else {
                  setLocalShelfSheetOpen(true);
                }
              }}
              onContextMenu={(e) => {
                e.preventDefault();
                setLocalShelfSheetOpen(true);
              }}
              className="min-h-[42px] px-4 py-2 rounded-full inline-flex items-center gap-1.5 text-[13.5px] font-medium cursor-pointer liquid-tactile"
              style={{
                backgroundColor: albumShelfIds.length > 0 ? 'rgba(245, 158, 11, 0.14)' : 'var(--liquid-fill-soft)',
                color: albumShelfIds.length > 0 ? '#D97706' : 'var(--liquid-ink)',
              }}
            >
              <Star
                className="w-4 h-4"
                color={albumShelfIds.length > 0 ? '#FBBF24' : 'currentColor'}
                fill={albumShelfIds.length > 0 ? '#FBBF24' : 'none'}
              />
              {albumShelfIds.length > 0 ? t('album.shelfCount', { count: albumShelfIds.length }) : t('album.addShelf')}
            </button>
          </div>
        </div>
      </section>

      <section className="space-y-3">
        <div className="flex items-center justify-between gap-3">
          <h2 className="text-[19px] font-semibold">
            {t('novel.chaptersCount', { count: novel.chapters.length })}
          </h2>
          <button
            type="button"
            onClick={() => setReverseChapters((v) => !v)}
            className="min-h-[34px] px-3 py-1 rounded-full inline-flex items-center gap-1.5 text-[12.5px] font-medium cursor-pointer"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
          >
            <ArrowUpDown className="w-3.5 h-3.5" />
            {reverseChapters ? t('album.forward') : t('album.reverse')}
          </button>
        </div>

        <div className="grid gap-2.5 sm:grid-cols-2 lg:grid-cols-3">
          {orderedChapters.map((ch) => {
            const isCurrent = Boolean(resumeChapter && String(resumeChapter.ncid) === String(ch.ncid));
            return (
              <button
                key={ch.ncid}
                type="button"
                onClick={() => navigate(`/novel/${novel.id}/chapter/${ch.ncid}`)}
                className="liquid-solid-card p-3.5 text-left flex items-center justify-between gap-2 cursor-pointer liquid-card-hover"
                style={
                  isCurrent
                    ? {
                        backgroundColor: 'var(--liquid-focus-soft)',
                        borderColor: 'var(--liquid-accent)',
                      }
                    : undefined
                }
              >
                <span
                  className="text-[13.5px] font-medium truncate"
                  style={isCurrent ? { color: 'var(--liquid-accent)', fontWeight: 600 } : undefined}
                >
                  {isCurrent ? '▶ ' : ''}
                  {td(ch.title)}
                </span>
                <span className="flex items-center gap-1.5 shrink-0">
                  {isCurrent && (
                    <span
                      className="text-[10.5px] px-2 py-0.5 rounded-full font-semibold"
                      style={{ backgroundColor: 'var(--liquid-accent)', color: '#fff' }}
                    >
                      {t('novel.lastRead')}
                    </span>
                  )}
                  {ch.is_need_login && (
                    <span className="text-[10.5px] px-2 py-0.5 rounded-full bg-black/5 dark:bg-white/10">
                      {t('novel.needLoginHint')}
                    </span>
                  )}
                  {ch.is_need_buy_nc && !ch.purchased && (
                    <span className="text-[10.5px] px-2 py-0.5 rounded-full bg-amber-500/15 text-amber-600 dark:text-amber-300">
                      {t('novel.needCoinHint')}
                    </span>
                  )}
                </span>
              </button>
            );
          })}
        </div>
      </section>

      {novel.related.length > 0 && (
        <section className="space-y-3">
          <h2 className="text-[19px] font-semibold">{t('novel.related')}</h2>
          <div className={gridClass}>
            {novel.related.map((item) => (
              <div
                key={item.id}
                role="button"
                tabIndex={0}
                onClick={() => navigate(`/novel/${item.id}`)}
                onKeyDown={(e) => {
                  if (e.key === 'Enter' || e.key === ' ') {
                    e.preventDefault();
                    navigate(`/novel/${item.id}`);
                  }
                }}
                className="liquid-solid-card liquid-card-hover p-2.5 space-y-2 cursor-pointer"
              >
                <div className="aspect-[3/4] rounded-[15px] overflow-hidden">
                  <CoverImage src={item.cover_url} alt={td(item.name)} fallbackTitle={item.name} />
                </div>
                <div className="px-1 text-[13px] font-semibold line-clamp-2">{td(item.name)}</div>
              </div>
            ))}
          </div>
        </section>
      )}

      <section className="space-y-4">
        <div className="flex items-center gap-2">
          <MessageCircle className="w-5 h-5" style={{ color: 'var(--liquid-accent)' }} />
          <h2 className="text-[19px] font-semibold">{t('novel.commentsTitle')}</h2>
        </div>

        {userStatus?.is_logged_in && (
          <LiquidGlass variant="tinted" radius={20} className="p-4 space-y-3">
            {replyTarget && (
              <div className="flex items-center justify-between text-[12px]" style={{ color: 'var(--liquid-accent)' }}>
                <span>{t('album.replyingTo', { user: replyTarget.username, snippet: replyTarget.content.slice(0, 24) })}</span>
                <button type="button" onClick={() => setReplyTarget(null)} className="cursor-pointer">
                  <X className="w-3.5 h-3.5" />
                </button>
              </div>
            )}
            <div className="flex items-center gap-2">
              <input
                type="text"
                value={commentText}
                onChange={(e) => setCommentText(e.target.value)}
                placeholder={t('album.commentPlaceholder')}
                className="flex-1 min-h-[40px] px-4 rounded-full text-[13.5px] outline-none"
                style={{
                  backgroundColor: 'var(--liquid-solid)',
                  border: '1px solid var(--liquid-separator)',
                  color: 'var(--liquid-ink)',
                }}
              />
              <button
                type="button"
                disabled={!commentText.trim() || commentMutation.isPending}
                onClick={() => commentMutation.mutate()}
                className="min-h-[40px] px-4 rounded-full text-[13px] font-semibold text-white inline-flex items-center gap-1.5 cursor-pointer disabled:opacity-50 liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                <Send className="w-3.5 h-3.5" />
                {t('album.send')}
              </button>
            </div>
          </LiquidGlass>
        )}

        <div className="grid gap-3 md:grid-cols-2">
          {activeComments.map((c) => (
            <CommentCard
              key={c.cid}
              item={c}
              onReply={userStatus?.is_logged_in ? () => setReplyTarget(c) : undefined}
            />
          ))}
        </div>
        {(commentPage > 1 || (commentsQuery.data?.comments?.length || 0) >= 10) && (
          <PaginationBar
            page={commentPage}
            hasNext={(commentsQuery.data?.comments?.length || 0) >= 10}
            onPageChange={setCommentPage}
          />
        )}
      </section>

      <LocalShelfSheet
        open={localShelfSheetOpen}
        onClose={() => setLocalShelfSheetOpen(false)}
        albumId={localShelfKey}
        title={novel.name}
        author={novel.author}
        coverUrl={novel.cover_url}
        tags={novel.tags}
        albumShelfIds={albumShelfIds}
        showToast={showToast}
      />

      <BottomSheet
        open={Boolean(userStatus?.is_logged_in) && folderSheetOpen}
        onClose={() => setFolderSheetOpen(false)}
        title={novel.is_favorite ? t('album.manageCloudFav') : t('album.chooseCloudFav')}
      >
        <div className="space-y-3">
          <InsetGroup title={novel.is_favorite ? t('album.addToCloudFolder') : undefined}>
            <InsetRow
              label={t('novel.folderDefault')}
              icon={<FolderHeart className="w-4 h-4" />}
              isLast={(novelFavFolders?.folders?.length || 0) === 0}
              onClick={() => favMutation.mutate({ folderId: '0' })}
            />
            {(novelFavFolders?.folders || []).map((f, idx, arr) => (
              <InsetRow
                key={f.folder_id}
                label={td(f.name)}
                sublabel={t('album.folderIdSub', { id: f.folder_id })}
                icon={<FolderHeart className="w-4 h-4" />}
                isLast={idx === arr.length - 1}
                onClick={() => favMutation.mutate({ folderId: f.folder_id })}
              />
            ))}
          </InsetGroup>
          {novel.is_favorite && (
            <InsetGroup>
              <InsetRow
                label={t('album.removeFav')}
                sublabel={t('album.removeFavDesc')}
                destructive
                isLast
                icon={<Trash2 className="w-4 h-4" />}
                onClick={() => favMutation.mutate({ remove: true })}
              />
            </InsetGroup>
          )}
        </div>
      </BottomSheet>
    </div>
  );
}
