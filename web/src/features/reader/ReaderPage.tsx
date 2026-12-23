import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useNavigate, useParams, useSearchParams } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import {
  ArrowUpDown,
  Bookmark,
  ChevronLeft,
  ChevronRight,
  Download,
  HelpCircle,
  Layers,
  List,
  Maximize2,
  Minimize2,
  Pause,
  Play,
  RotateCw,
  SlidersHorizontal,
  Star,
  Trash2,
  ZoomIn,
  ZoomOut,
} from 'lucide-react';
import { api, withPanelToken } from '../../api/client';
import { useAppStore, type ReaderBackdropMode, type ReaderMode } from '../../stores/useAppStore';
import { BottomSheet, InsetGroup, InsetRow, LiquidSwitch, SegmentedControl } from '../../components/liquid/LiquidControls';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { LocalShelfSheet } from '../../components/liquid/LocalShelfSheet';
import { toggleDefaultLocalFavorite } from '../../utils/localFav';
import { useI18n } from '../../i18n/useI18n';

interface PageItem {
  index: number;
  url: string;
}

function ComicImage({
  src,
  alt,
  className = '',
  aspectRatio,
  onDimensions,
  isPaperBg = false,
  fitWidth = false,
}: {
  src: string;
  alt: string;
  className?: string;
  aspectRatio?: number;
  onDimensions?: (ratio: number) => void;
  isPaperBg?: boolean;
  fitWidth?: boolean;
}) {
  const { t } = useI18n();
  const [status, setStatus] = useState<'loading' | 'loaded' | 'error'>('loading');
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    setStatus('loading');
    setAttempt(0);
  }, [src]);

  const effectiveSrc = attempt > 0 ? `${src}${src.includes('?') ? '&' : '?'}retry=${attempt}` : src;

  return (
    <div
      className={`relative flex items-center justify-center min-h-[260px] ${className}`}
      style={aspectRatio ? { aspectRatio: String(aspectRatio) } : undefined}
    >
      {status === 'loading' && (
        <div
          className={`absolute inset-0 flex items-center justify-center text-[13px] ${
            isPaperBg ? 'text-[#1C1E21]/60' : 'text-white/55'
          }`}
        >
          {t('reader.loadingImage')}
        </div>
      )}
      {status === 'error' ? (
        <button
          type="button"
          onClick={(e) => {
            e.stopPropagation();
            setStatus('loading');
            setAttempt((a) => a + 1);
          }}
          className={`min-h-[42px] px-4 py-2 rounded-full text-[13px] inline-flex items-center gap-1.5 cursor-pointer liquid-tactile ${
            isPaperBg ? 'bg-black/10 text-[#1C1E21]' : 'bg-white/15 text-white'
          }`}
        >
          <RotateCw className="w-3.5 h-3.5" /> {t('reader.imageError')}
        </button>
      ) : (
        <img
          src={effectiveSrc}
          alt={alt}
          loading="lazy"
          decoding="async"
          draggable={false}
          onLoad={(e) => {
            setStatus('loaded');
            const img = e.currentTarget;
            if (onDimensions && img.naturalWidth > 0 && img.naturalHeight > 0) {
              onDimensions(img.naturalWidth / img.naturalHeight);
            }
          }}
          onError={() => setStatus('error')}
          className={`select-none object-contain ${
            fitWidth ? 'w-full h-auto' : 'max-w-full max-h-full'
          }`}
        />
      )}
    </div>
  );
}

export function ReaderPage() {
  const { source = 'online', albumId = '', photoId = '' } = useParams();
  const [searchParams] = useSearchParams();
  const navigate = useNavigate();
  const queryClient = useQueryClient();

  const { t, td } = useI18n();
  const {
    readerMode,
    setReaderMode,
    preloadCount,
    setPreloadCount,
    fitWidth,
    setFitWidth,
    showThumbStrip,
    setShowThumbStrip,
    doublePageRtl,
    setDoublePageRtl,
    doublePageCoverOffset,
    setDoublePageCoverOffset,
    readerBrightness,
    setReaderBrightness,
    pageGap,
    setPageGap,
    readerDragLock,
    setReaderDragLock,
    readerSideInset,
    setReaderSideInset,
    readerBg,
    setReaderBg,
    autoScrollSpeed,
    setAutoScrollSpeed,
    showToast,
  } = useAppStore();

  const rawStartPage = Number(searchParams.get('page') || 0);
  const startPage = Number.isFinite(rawStartPage) && rawStartPage >= 0 ? Math.floor(rawStartPage) : 0;
  const [currentIndex, setCurrentIndex] = useState(startPage);
  const [hudVisible, setHudVisible] = useState(true);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [thumbsOpen, setThumbsOpen] = useState(false);
  const [chaptersOpen, setChaptersOpen] = useState(false);
  const [bookmarksOpen, setBookmarksOpen] = useState(false);
  const [shelfSheetOpen, setShelfSheetOpen] = useState(false);
  const [helpOpen, setHelpOpen] = useState(false);
  const [epReverse, setEpReverse] = useState(false);
  const [isFullscreen, setIsFullscreen] = useState(false);
  const [autoPlay, setAutoPlay] = useState(false);
  const [zoomScale, setZoomScale] = useState(1);
  const [panOffset, setPanOffset] = useState({ x: 0, y: 0 });
  const [bookmarkNote, setBookmarkNote] = useState('');
  const [jumpInput, setJumpInput] = useState(String(startPage + 1));
  const [thumbsVisibleCount, setThumbsVisibleCount] = useState(36);
  const panDragRef = useRef<{
    startX: number;
    startY: number;
    origX: number;
    origY: number;
    moved: boolean;
    lockedAxis: 'x' | 'y' | null;
  } | null>(null);
  const touchSwipeRef = useRef<{ x: number; y: number; ts: number } | null>(null);
  const clickTimerRef = useRef<number | null>(null);
  const prevModeRef = useRef<ReaderMode>(readerMode);

  const stageRef = useRef<HTMLDivElement>(null);
  const verticalRefs = useRef<Record<number, HTMLDivElement | null>>({});
  const initialScrolledPhotoRef = useRef<string>('');
  const preloadCacheRef = useRef<Map<string, HTMLImageElement>>(new Map());
  const pendingHistoryRef = useRef<Parameters<typeof api.saveHistory>[0] | null>(null);
  const [pageRatios, setPageRatios] = useState<Record<number, number>>({});

  const isPaperBg = readerBg === 'paper';
  const stageBgColor =
    readerBg === 'black' ? '#000000' : isPaperBg ? '#F3F2ED' : '#080d10';

  const resetZoom = useCallback(() => {
    setZoomScale(1);
    setPanOffset({ x: 0, y: 0 });
  }, []);

  useEffect(() => {
    setPageRatios({});
    setAutoPlay(false);
    resetZoom();
  }, [photoId, resetZoom]);

  useEffect(() => {
    setCurrentIndex(startPage);
    setJumpInput(String(startPage + 1));
    initialScrolledPhotoRef.current = '';
  }, [photoId, startPage]);

  useEffect(() => {
    setJumpInput(String(currentIndex + 1));
  }, [currentIndex]);

  useEffect(() => {
    setPanOffset({ x: 0, y: 0 });
  }, [currentIndex, readerMode]);

  useEffect(() => {
    const onFsChange = () => {
      setIsFullscreen(Boolean(document.fullscreenElement));
    };
    document.addEventListener('fullscreenchange', onFsChange);
    return () => document.removeEventListener('fullscreenchange', onFsChange);
  }, []);

  const onlineAlbumQuery = useQuery({
    queryKey: ['album', albumId],
    queryFn: () => api.getAlbum(albumId),
    enabled: source === 'online' && !!albumId,
  });

  const onlinePhotoQuery = useQuery({
    queryKey: ['photo', photoId],
    queryFn: () => api.getPhoto(photoId),
    enabled: source === 'online' && !!photoId,
  });

  const localDetailQuery = useQuery({
    queryKey: ['libraryDetail', albumId],
    queryFn: () => api.getLibraryDetail(albumId),
    enabled: source === 'local' && !!albumId,
  });

  const localChapterQuery = useQuery({
    queryKey: ['libraryChapter', albumId, photoId],
    queryFn: () => api.getLibraryChapter(albumId, photoId),
    enabled: source === 'local' && !!albumId && !!photoId,
  });

  const pages: PageItem[] = useMemo(() => {
    if (source === 'local') {
      return (localChapterQuery.data?.pages || []).map((p) => ({ index: p.index - 1, url: withPanelToken(p.url) }));
    }
    return (onlinePhotoQuery.data?.images || []).map((img, i) => ({
      index: i,
      url: withPanelToken(img.proxy_url),
    }));
  }, [source, localChapterQuery.data, onlinePhotoQuery.data]);

  const chapters = useMemo(() => {
    if (source === 'local') {
      return (localDetailQuery.data?.chapters || []).map((c) => ({
        id: c.chapter_id,
        rawName: c.name,
        name: td(c.name),
      }));
    }
    return (onlineAlbumQuery.data?.episodes || []).map((ep) => ({
      id: ep.photo_id,
      rawName: `第 ${ep.index} 话 ${ep.name}`.trim(),
      name: t('common.chapterLabel', { index: ep.index, name: ep.name ? td(ep.name) : '' }).trim(),
    }));
  }, [source, localDetailQuery.data, onlineAlbumQuery.data, t, td]);

  const rawTitle =
    source === 'local'
      ? localDetailQuery.data?.title || ''
      : onlineAlbumQuery.data?.title || onlinePhotoQuery.data?.name || '';

  const title = rawTitle
    ? td(rawTitle)
    : source === 'local'
      ? t('reader.localTitle', { id: albumId })
      : `JM${albumId}`;

  const coverUrl =
    source === 'local'
      ? `/api/v2/library/${albumId}/cover`
      : `/api/v2/media/cover/${albumId}`;

  const bookmarksQuery = useQuery({
    queryKey: ['bookmarks', albumId],
    queryFn: () => api.listBookmarks(albumId),
    enabled: !!albumId,
  });

  const { data: albumShelfIds = [] } = useQuery({
    queryKey: ['albumShelves', albumId],
    queryFn: () => api.listAlbumShelves(albumId),
    enabled: !!albumId,
  });

  const localAuthorText =
    source === 'local'
      ? localDetailQuery.data?.author || ''
      : (onlineAlbumQuery.data?.authors || []).join(', ');
  const localTagsList =
    source === 'local'
      ? localDetailQuery.data?.tags || []
      : onlineAlbumQuery.data?.tags || [];

  const quickLocalFavMutation = useMutation({
    mutationFn: () =>
      toggleDefaultLocalFavorite({
        albumId,
        title: rawTitle || title,
        author: localAuthorText,
        coverUrl,
        tags: localTagsList,
        defaultShelfName: t('album.defaultLocalShelf'),
      }),
    onSuccess: (res) => {
      queryClient.invalidateQueries({ queryKey: ['albumShelves', albumId] });
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
      if (res.added) {
        showToast(t('reader.localFavAdded'), 'success');
      } else if (res.shelfIds.length === 0) {
        showToast(t('reader.localFavRemoved'), 'success');
      } else {
        showToast(t('reader.localFavRemovedOthers', { count: res.shelfIds.length }), 'success');
      }
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const currentBookmark = useMemo(
    () =>
      (bookmarksQuery.data || []).find(
        (b) => b.photo_id === photoId && b.page_index === currentIndex && (b.source || 'online') === (source === 'local' ? 'local' : 'online')
      ),
    [bookmarksQuery.data, photoId, currentIndex, source]
  );

  const epIndex = chapters.findIndex((c) => c.id === photoId);
  const prevEp = epIndex > 0 ? chapters[epIndex - 1] : null;
  const nextEp = epIndex >= 0 && epIndex < chapters.length - 1 ? chapters[epIndex + 1] : null;

  const bookmarkToggleMutation = useMutation({
    mutationFn: async (customNote?: string) => {
      if (currentBookmark && customNote === undefined) {
        await api.deleteBookmark(currentBookmark.bookmark_id);
        return false;
      }
      await api.saveBookmark({
        bookmark_id: currentBookmark?.bookmark_id,
        album_id: albumId,
        photo_id: photoId,
        source: source === 'local' ? 'local' : 'online',
        title: rawTitle || title,
        chapter_title: chapters[epIndex]?.rawName || '',
        cover_url: coverUrl,
        page_index: currentIndex,
        note: customNote !== undefined ? customNote : currentBookmark?.note || '',
      });
      return true;
    },
    onSuccess: (added) => {
      showToast(
        added ? t('reader.bookmarkAdded', { page: currentIndex + 1 }) : t('reader.bookmarkRemoved'),
        'success'
      );
      queryClient.invalidateQueries({ queryKey: ['bookmarks', albumId] });
      queryClient.invalidateQueries({ queryKey: ['bookmarks'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  // 受控并发预加载队列（最多 3 个后台并发，防止抢占当前页连接）
  useEffect(() => {
    if (!pages.length) return;
    let cancelled = false;
    const queue: string[] = [];
    const end = Math.min(pages.length, currentIndex + preloadCount + 1);
    for (let i = currentIndex + 1; i < end; i++) {
      const url = pages[i]?.url;
      if (url && !preloadCacheRef.current.has(url)) {
        queue.push(url);
      }
    }
    if (queue.length === 0) return;

    let cursor = 0;
    const concurrency = Math.min(3, queue.length);
    const pump = () => {
      if (cancelled || cursor >= queue.length) return;
      const url = queue[cursor++];
      const img = new Image();
      const store = preloadCacheRef.current;
      store.set(url, img);
      if (store.size > 48) {
        const oldest = store.keys().next().value;
        if (oldest) store.delete(oldest);
      }
      img.onload = () => pump();
      img.onerror = () => pump();
      img.src = url;
    };
    for (let w = 0; w < concurrency; w++) {
      pump();
    }
    return () => {
      cancelled = true;
    };
  }, [currentIndex, pages, preloadCount]);

  // 接近章末时自动预取下一话清单与前 2 页图片，减少切话等待
  useEffect(() => {
    if (!nextEp || pages.length === 0 || currentIndex < Math.max(0, pages.length - 3)) return;
    if (source === 'local') {
      queryClient
        .prefetchQuery({
          queryKey: ['libraryChapter', albumId, nextEp.id],
          queryFn: () => api.getLibraryChapter(albumId, nextEp.id),
          staleTime: 60_000,
        })
        .then(() => {
          const cached = queryClient.getQueryData<{ pages?: Array<{ url: string }> }>(['libraryChapter', albumId, nextEp.id]);
          (cached?.pages || []).slice(0, 2).forEach((pg) => {
            const url = withPanelToken(pg.url);
            if (!preloadCacheRef.current.has(url)) {
              const img = new Image();
              img.src = url;
              preloadCacheRef.current.set(url, img);
            }
          });
        })
        .catch(() => {});
    } else {
      queryClient
        .prefetchQuery({
          queryKey: ['photo', nextEp.id],
          queryFn: () => api.getPhoto(nextEp.id),
          staleTime: 60_000,
        })
        .then(() => {
          const cached = queryClient.getQueryData<{ images?: Array<{ proxy_url: string }> }>(['photo', nextEp.id]);
          (cached?.images || []).slice(0, 2).forEach((im) => {
            const url = withPanelToken(im.proxy_url);
            if (!preloadCacheRef.current.has(url)) {
              const img = new Image();
              img.src = url;
              preloadCacheRef.current.set(url, img);
            }
          });
        })
        .catch(() => {});
    }
  }, [albumId, currentIndex, nextEp, pages.length, queryClient, source]);

  // 确保页码始终落在当前章节有效范围内（防止 ?page=abc 或同页数切章越界）
  useEffect(() => {
    if (pages.length === 0) return;
    setCurrentIndex((prev) => {
      const safe = Number.isFinite(prev) ? Math.floor(prev) : 0;
      const clamped = Math.max(0, Math.min(pages.length - 1, safe));
      return clamped === prev ? prev : clamped;
    });
  }, [pages.length, photoId, startPage]);

  // 条漫模式共享单一 IntersectionObserver 追踪当前页码
  useEffect(() => {
    if (readerMode !== 'vertical' || pages.length === 0) return;
    const rootEl = stageRef.current;
    if (!rootEl) return;
    const obs = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) {
            const idxAttr = (entry.target as HTMLElement).dataset.pageIndex;
            const idx = Number(idxAttr);
            if (Number.isInteger(idx)) {
              setCurrentIndex(idx);
            }
          }
        }
      },
      { root: rootEl, threshold: 0, rootMargin: '-40% 0px -40% 0px' }
    );
    for (const p of pages) {
      const el = verticalRefs.current[p.index];
      if (el) obs.observe(el);
    }
    return () => obs.disconnect();
  }, [pages, readerMode]);

  useEffect(() => {
    if (!albumId || !photoId || !pages.length) return;
    const normSource: 'local' | 'online' = source === 'local' ? 'local' : 'online';
    const payload: Parameters<typeof api.saveHistory>[0] = {
      album_id: albumId,
      photo_id: photoId,
      source: normSource,
      title: rawTitle || title,
      chapter_title: chapters[epIndex]?.rawName || '',
      cover_url: coverUrl,
      page_index: currentIndex,
      total_pages: pages.length,
    };
    pendingHistoryRef.current = payload;
    const timer = setTimeout(() => {
      pendingHistoryRef.current = null;
      api.saveHistory(payload).catch(() => {});
    }, 600);
    return () => {
      clearTimeout(timer);
    };
  }, [albumId, photoId, currentIndex, pages.length, source, rawTitle, title, coverUrl, chapters, epIndex]);

  useEffect(() => {
    const flushPendingHistory = () => {
      const pending = pendingHistoryRef.current;
      if (!pending) return;
      pendingHistoryRef.current = null;
      api.saveHistory(pending, { keepalive: true }).catch(() => {});
    };
    window.addEventListener('pagehide', flushPendingHistory);
    return () => {
      window.removeEventListener('pagehide', flushPendingHistory);
      flushPendingHistory();
    };
  }, []);

  const goToPage = useCallback(
    (idx: number) => {
      const clamped = Math.max(0, Math.min(pages.length - 1, idx));
      setCurrentIndex(clamped);
      if (readerMode === 'vertical') {
        verticalRefs.current[clamped]?.scrollIntoView({ behavior: 'smooth', block: 'start' });
      }
    },
    [pages.length, readerMode]
  );

  const doubleSpreadPages = useMemo(() => {
    if (readerMode !== 'double' || pages.length === 0) return [];
    if (doublePageCoverOffset && currentIndex === 0) {
      return [pages[0]];
    }
    const base =
      doublePageCoverOffset && currentIndex % 2 === 0
        ? Math.max(1, currentIndex - 1)
        : !doublePageCoverOffset && currentIndex % 2 === 1
          ? currentIndex - 1
          : currentIndex;
    const pair = [pages[base], pages[base + 1]].filter((p): p is PageItem => Boolean(p));
    return doublePageRtl ? [...pair].reverse() : pair;
  }, [readerMode, pages, currentIndex, doublePageCoverOffset, doublePageRtl]);

  const stepPage = useCallback(
    (delta: number) => {
      if (readerMode === 'double') {
        if (delta > 0) {
          if (doublePageCoverOffset && currentIndex === 0) {
            goToPage(1);
            return;
          }
          goToPage(currentIndex + 2);
        } else {
          if (doublePageCoverOffset && currentIndex <= 2) {
            goToPage(0);
            return;
          }
          goToPage(currentIndex - 2);
        }
        return;
      }
      goToPage(currentIndex + delta);
    },
    [currentIndex, doublePageCoverOffset, goToPage, readerMode]
  );

  const switchChapter = useCallback(
    (targetId: string) => {
      setCurrentIndex(0);
      if (stageRef.current) {
        stageRef.current.scrollTop = 0;
      }
      navigate(`/read/${source}/${albumId}/${targetId}`, { replace: true });
    },
    [albumId, navigate, source]
  );

  useEffect(() => {
    if (stageRef.current) {
      stageRef.current.scrollTop = 0;
    }
  }, [photoId]);

  useEffect(() => {
    if (readerMode !== 'vertical') {
      prevModeRef.current = readerMode;
      return;
    }
    if (pages.length === 0) return;
    const switchedToVertical = prevModeRef.current !== 'vertical';
    prevModeRef.current = readerMode;

    const clampedStart = Math.max(0, Math.min(pages.length - 1, startPage));
    const targetIndex = switchedToVertical
      ? Math.max(0, Math.min(pages.length - 1, currentIndex))
      : clampedStart;
    const initKey = `${photoId}:${clampedStart}`;
    if (switchedToVertical) {
      initialScrolledPhotoRef.current = initKey;
    } else {
      if (clampedStart <= 0 || initialScrolledPhotoRef.current === initKey) return;
      initialScrolledPhotoRef.current = initKey;
    }
    requestAnimationFrame(() => {
      verticalRefs.current[targetIndex]?.scrollIntoView({ behavior: 'auto', block: 'start' });
    });
  }, [currentIndex, pages.length, photoId, readerMode, startPage]);

  const orderedChapters = useMemo(
    () => (epReverse ? [...chapters].reverse() : chapters),
    [chapters, epReverse]
  );

  // 自动滚动（条漫）与定时自动翻页（单页/双页）
  useEffect(() => {
    if (!autoPlay || pages.length === 0) return;
    if (readerMode === 'vertical') {
      let raf = 0;
      let lastTs = performance.now();
      const tick = (now: number) => {
        const dt = Math.min(0.1, (now - lastTs) / 1000);
        lastTs = now;
        const el = stageRef.current;
        if (el) {
          const maxScroll = el.scrollHeight - el.clientHeight;
          if (el.scrollTop >= maxScroll - 2) {
            setAutoPlay(false);
            return;
          }
          el.scrollTop += autoScrollSpeed * dt;
        }
        raf = requestAnimationFrame(tick);
      };
      raf = requestAnimationFrame(tick);
      return () => cancelAnimationFrame(raf);
    }

    const intervalMs = Math.max(2000, Math.round((100 / Math.max(15, autoScrollSpeed)) * 3200));
    const timer = setInterval(() => {
      const atLast =
        readerMode === 'double'
          ? doubleSpreadPages.some((p) => p.index >= pages.length - 1)
          : currentIndex >= pages.length - 1;
      if (atLast) {
        setAutoPlay(false);
      } else {
        stepPage(1);
      }
    }, intervalMs);
    return () => clearInterval(timer);
  }, [autoPlay, autoScrollSpeed, currentIndex, doubleSpreadPages, pages.length, readerMode, stepPage]);

  useEffect(() => {
    const anySheetOpen = settingsOpen || thumbsOpen || chaptersOpen || bookmarksOpen || shelfSheetOpen || helpOpen;
    const onKey = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null;
      if (
        target &&
        (target.tagName === 'INPUT' ||
          target.tagName === 'TEXTAREA' ||
          target.tagName === 'SELECT' ||
          target.isContentEditable)
      ) {
        return;
      }
      if (e.key === 'Escape') {
        if (anySheetOpen) return;
        if (zoomScale > 1) {
          resetZoom();
        } else {
          navigate(-1);
        }
        return;
      }
      if (anySheetOpen) return;
      const rtl = readerMode === 'single-rtl' || (readerMode === 'double' && doublePageRtl);
      if (e.key === 'ArrowRight' || (e.key === ' ' && target?.tagName !== 'BUTTON')) {
        e.preventDefault();
        stepPage(rtl ? -1 : 1);
      } else if (e.key === 'ArrowLeft') {
        e.preventDefault();
        stepPage(rtl ? 1 : -1);
      } else if (e.key === 'ArrowDown' || e.key === 'PageDown') {
        if (readerMode !== 'vertical') {
          e.preventDefault();
          stepPage(1);
        }
      } else if (e.key === 'ArrowUp' || e.key === 'PageUp') {
        if (readerMode !== 'vertical') {
          e.preventDefault();
          stepPage(-1);
        }
      } else if (e.key === '[' && prevEp) switchChapter(prevEp.id);
      else if (e.key === ']' && nextEp) switchChapter(nextEp.id);
      else if (e.key.toLowerCase() === 'b') bookmarkToggleMutation.mutate(undefined);
      else if (e.key.toLowerCase() === 'p') setAutoPlay((v) => !v);
      else if (e.key === '=' || e.key === '+') setZoomScale((z) => Math.min(2.5, Number((z + 0.25).toFixed(2))));
      else if (e.key === '-') setZoomScale((z) => Math.max(1, Number((z - 0.25).toFixed(2))));
      else if (e.key === '0') resetZoom();
      else if (e.key === '?' || (e.shiftKey && e.key === '/')) setHelpOpen((v) => !v);
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [
    bookmarkToggleMutation,
    bookmarksOpen,
    chaptersOpen,
    doublePageRtl,
    helpOpen,
    navigate,
    nextEp,
    prevEp,
    readerMode,
    resetZoom,
    settingsOpen,
    stepPage,
    switchChapter,
    thumbsOpen,
    zoomScale,
  ]);

  const toggleFullscreen = () => {
    if (!document.fullscreenElement) {
      document.documentElement.requestFullscreen?.().then(() => setIsFullscreen(true)).catch(() => {});
    } else {
      document.exitFullscreen?.().then(() => setIsFullscreen(false)).catch(() => {});
    }
  };

  const handleDownloadCurrentPage = useCallback(async () => {
    const cur = pages[currentIndex];
    if (!cur?.url) return;
    try {
      const resp = await fetch(cur.url);
      if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
      const blob = await resp.blob();
      const ext = blob.type.includes('png') ? 'png' : blob.type.includes('webp') ? 'webp' : 'jpg';
      const objUrl = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = objUrl;
      a.download = `JM${albumId}_${photoId}_p${currentIndex + 1}.${ext}`;
      document.body.appendChild(a);
      a.click();
      a.remove();
      URL.revokeObjectURL(objUrl);
      showToast(t('reader.pageSaved', { page: currentIndex + 1 }), 'success');
    } catch {
      window.open(cur.url, '_blank');
    }
  }, [albumId, currentIndex, pages, photoId, showToast]);

  const handleStageClick = (e: React.MouseEvent<HTMLDivElement>) => {
    if (panDragRef.current?.moved) {
      panDragRef.current.moved = false;
      return;
    }
    if (readerMode === 'vertical' || zoomScale > 1) {
      setHudVisible((v) => !v);
      return;
    }
    const rtl = readerMode === 'single-rtl' || (readerMode === 'double' && doublePageRtl);
    const rect = e.currentTarget.getBoundingClientRect();
    const ratio = (e.clientX - rect.left) / rect.width;
    if (ratio < 0.3 || ratio > 0.7) {
      if (clickTimerRef.current !== null) {
        window.clearTimeout(clickTimerRef.current);
      }
      const delta = ratio < 0.3 ? (rtl ? 1 : -1) : (rtl ? -1 : 1);
      clickTimerRef.current = window.setTimeout(() => {
        clickTimerRef.current = null;
        stepPage(delta);
      }, 210);
    } else {
      setHudVisible((v) => !v);
    }
  };

  useEffect(() => {
    return () => {
      if (clickTimerRef.current !== null) {
        window.clearTimeout(clickTimerRef.current);
      }
    };
  }, []);

  const handleStageWheel = (e: React.WheelEvent<HTMLDivElement>) => {
    if (!e.ctrlKey && !e.metaKey) return;
    e.preventDefault();
    const delta = e.deltaY < 0 ? 0.2 : -0.2;
    setZoomScale((prev) => {
      const next = Math.max(1, Math.min(2.5, Number((prev + delta).toFixed(2))));
      if (next === 1) setPanOffset({ x: 0, y: 0 });
      return next;
    });
  };

  const isLoading = source === 'local' ? localChapterQuery.isLoading : onlinePhotoQuery.isLoading;
  const loadError = source === 'local' ? localChapterQuery.error : onlinePhotoQuery.error;
  const retryChapter = () => {
    if (source === 'local') {
      localChapterQuery.refetch();
    } else {
      onlinePhotoQuery.refetch();
    }
  };

  const pageDisplayLabel = useMemo(() => {
    if (!pages.length) return t('reader.loadingText');
    if (readerMode === 'double' && doubleSpreadPages.length === 2) {
      const a = doubleSpreadPages[0].index + 1;
      const b = doubleSpreadPages[1].index + 1;
      return `${Math.min(a, b)}-${Math.max(a, b)} / ${pages.length}`;
    }
    return `${currentIndex + 1} / ${pages.length}`;
  }, [currentIndex, doubleSpreadPages, pages.length, readerMode, t]);

  return (
    <div
      className={`fixed inset-0 z-50 flex flex-col overflow-hidden transition-colors duration-300 ${
        isPaperBg ? 'text-[#1C1E21]' : 'text-white'
      }`}
      style={{ backgroundColor: stageBgColor }}
    >
      {/* 悬浮 Liquid Glass 顶部胶囊 HUD */}
      <header
        className={`fixed top-3 inset-x-0 z-30 px-3 sm:px-6 text-white pointer-events-none transition-all duration-400 ${
          hudVisible ? 'translate-y-0 opacity-100' : '-translate-y-24 opacity-0'
        }`}
        style={{ transitionTimingFunction: 'cubic-bezier(0.26, 1.55, 0.52, 1)' }}
      >
        <div className="max-w-3xl mx-auto pointer-events-auto">
          <LiquidGlass variant="clear" tone="dark" radius={999} bezelWidth={16} refraction={14} className="px-3 py-1.5">
            <div className="flex items-center justify-between gap-2 min-h-[44px]">
              <button
                type="button"
                onClick={() => navigate(-1)}
                className="min-h-[38px] px-3 rounded-full inline-flex items-center gap-1 text-[14px] font-medium text-[#C7E4E5] cursor-pointer shrink-0 liquid-tactile liquid-focus-ring"
                style={{ backgroundColor: 'rgba(255,255,255,0.10)' }}
              >
                <ChevronLeft className="w-4 h-4" /> {t('common.back')}
              </button>

              <div className="min-w-0 text-center flex-1 px-2">
                <div className="text-[13.5px] font-semibold truncate">{title}</div>
                <div className="text-[11px] text-white/65 tabular-nums truncate">
                  {chapters[epIndex]?.name ? `${chapters[epIndex].name} · ` : ''}
                  {pageDisplayLabel}
                </div>
              </div>

              <div className="flex items-center gap-1.5 shrink-0">
                {chapters.length > 0 && (
                  <button
                    type="button"
                    onClick={() => setChaptersOpen(true)}
                    className="min-h-[36px] px-3 rounded-full bg-white/12 flex items-center gap-1.5 text-[12.5px] font-medium cursor-pointer liquid-tactile liquid-focus-ring"
                    title={t('reader.tocTitle')}
                  >
                    <List className="w-4 h-4" />
                    <span className="hidden sm:inline">{t('reader.toc')}</span>
                  </button>
                )}
                <button
                  type="button"
                  onClick={() => bookmarkToggleMutation.mutate(undefined)}
                  onContextMenu={(e) => {
                    e.preventDefault();
                    setBookmarkNote(currentBookmark?.note || '');
                    setBookmarksOpen(true);
                  }}
                  className="w-9 h-9 rounded-full flex items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                  style={{
                    backgroundColor: currentBookmark ? 'rgba(199, 228, 229, 0.28)' : 'rgba(255, 255, 255, 0.12)',
                    color: currentBookmark ? '#C7E4E5' : '#ffffff',
                  }}
                  title={t('reader.bookmarkTitle')}
                >
                  <Bookmark className="w-4 h-4" fill={currentBookmark ? '#C7E4E5' : 'none'} />
                </button>
                <button
                  type="button"
                  onClick={() => quickLocalFavMutation.mutate()}
                  onContextMenu={(e) => {
                    e.preventDefault();
                    setShelfSheetOpen(true);
                  }}
                  disabled={quickLocalFavMutation.isPending}
                  className="w-9 h-9 rounded-full flex items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                  style={{
                    backgroundColor: albumShelfIds.length > 0 ? 'rgba(251, 191, 36, 0.24)' : 'rgba(255, 255, 255, 0.12)',
                    color: albumShelfIds.length > 0 ? '#FBBF24' : '#ffffff',
                  }}
                  title={t('reader.localFavTitle')}
                >
                  <Star className="w-4 h-4" fill={albumShelfIds.length > 0 ? '#FBBF24' : 'none'} />
                </button>
                <button
                  type="button"
                  onClick={() => setAutoPlay((v) => !v)}
                  className="w-9 h-9 rounded-full flex items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                  style={{
                    backgroundColor: autoPlay ? 'rgba(199, 228, 229, 0.28)' : 'rgba(255, 255, 255, 0.12)',
                    color: autoPlay ? '#C7E4E5' : '#ffffff',
                  }}
                  title={readerMode === 'vertical' ? t('reader.autoScrollTitle') : t('reader.autoFlipTitle')}
                >
                  {autoPlay ? <Pause className="w-4 h-4" /> : <Play className="w-4 h-4" />}
                </button>
                {zoomScale > 1 && (
                  <button
                    type="button"
                    onClick={resetZoom}
                    className="inline-flex min-h-[34px] px-2.5 rounded-full bg-white/15 items-center gap-1 text-[11.5px] font-semibold tabular-nums cursor-pointer liquid-tactile"
                    title={t('reader.resetZoomTitle')}
                  >
                    <ZoomOut className="w-3.5 h-3.5" /> {Math.round(zoomScale * 100)}%
                  </button>
                )}
                {showThumbStrip && (
                  <button
                    type="button"
                    onClick={() => {
                      setThumbsVisibleCount(36);
                      setThumbsOpen(true);
                    }}
                    className="w-9 h-9 rounded-full bg-white/12 flex items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                    title={t('reader.thumbs')}
                  >
                    <Layers className="w-4 h-4" />
                  </button>
                )}
                <button
                  type="button"
                  onClick={() => setSettingsOpen(true)}
                  className="w-9 h-9 rounded-full bg-white/12 flex items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                  title={t('reader.readerSettings')}
                >
                  <SlidersHorizontal className="w-4 h-4" />
                </button>
                <button
                  type="button"
                  onClick={handleDownloadCurrentPage}
                  disabled={pages.length === 0}
                  className="flex w-9 h-9 rounded-full bg-white/12 items-center justify-center cursor-pointer disabled:opacity-35 liquid-tactile liquid-focus-ring"
                  title={t('reader.saveCurrentPage')}
                >
                  <Download className="w-4 h-4" />
                </button>
                <button
                  type="button"
                  onClick={() => setHelpOpen(true)}
                  className="hidden sm:flex w-9 h-9 rounded-full bg-white/12 items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                  title={t('reader.shortcutsTitle')}
                >
                  <HelpCircle className="w-4 h-4" />
                </button>
                <button
                  type="button"
                  onClick={toggleFullscreen}
                  className="hidden sm:flex w-9 h-9 rounded-full bg-white/12 items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                  title={t('reader.fullscreen')}
                >
                  {isFullscreen ? <Minimize2 className="w-4 h-4" /> : <Maximize2 className="w-4 h-4" />}
                </button>
              </div>
            </div>
          </LiquidGlass>
        </div>
      </header>

      {/* 阅读主舞台 */}
      <div
        ref={stageRef}
        onClick={handleStageClick}
        onWheel={handleStageWheel}
        onDoubleClick={(e) => {
          e.stopPropagation();
          if (clickTimerRef.current !== null) {
            window.clearTimeout(clickTimerRef.current);
            clickTimerRef.current = null;
          }
          if (zoomScale > 1) {
            resetZoom();
          } else {
            setZoomScale(1.75);
          }
        }}
        onPointerDown={(e) => {
          if (readerMode !== 'vertical' && zoomScale > 1) {
            e.currentTarget.setPointerCapture?.(e.pointerId);
            panDragRef.current = {
              startX: e.clientX,
              startY: e.clientY,
              origX: panOffset.x,
              origY: panOffset.y,
              moved: false,
              lockedAxis: null,
            };
          }
        }}
        onPointerMove={(e) => {
          if (!panDragRef.current || readerMode === 'vertical' || zoomScale <= 1) return;
          let dx = e.clientX - panDragRef.current.startX;
          let dy = e.clientY - panDragRef.current.startY;
          if (Math.hypot(dx, dy) > 4) {
            panDragRef.current.moved = true;
          }
          if (readerDragLock) {
            if (!panDragRef.current.lockedAxis && Math.hypot(dx, dy) > 8) {
              panDragRef.current.lockedAxis = Math.abs(dx) >= Math.abs(dy) ? 'x' : 'y';
            }
            if (panDragRef.current.lockedAxis === 'x') {
              dy = 0;
            } else if (panDragRef.current.lockedAxis === 'y') {
              dx = 0;
            }
          }
          const stage = stageRef.current;
          const overshoot = readerDragLock ? 0 : 40;
          const maxX = stage ? (stage.clientWidth * (zoomScale - 1)) / 2 + overshoot : 480;
          const maxY = stage ? (stage.clientHeight * (zoomScale - 1)) / 2 + overshoot : 480;
          const nextX = Math.max(-maxX, Math.min(maxX, panDragRef.current.origX + dx));
          const nextY = Math.max(-maxY, Math.min(maxY, panDragRef.current.origY + dy));
          setPanOffset({ x: nextX, y: nextY });
        }}
        onPointerUp={() => {
          panDragRef.current = null;
        }}
        onPointerCancel={() => {
          panDragRef.current = null;
        }}
        onTouchStart={(e) => {
          if (readerMode === 'vertical' || zoomScale > 1 || e.touches.length !== 1) {
            touchSwipeRef.current = null;
            return;
          }
          const t = e.touches[0];
          touchSwipeRef.current = { x: t.clientX, y: t.clientY, ts: Date.now() };
        }}
        onTouchEnd={(e) => {
          const start = touchSwipeRef.current;
          touchSwipeRef.current = null;
          if (!start || readerMode === 'vertical' || zoomScale > 1 || e.changedTouches.length !== 1) return;
          const t = e.changedTouches[0];
          const dx = t.clientX - start.x;
          const dy = t.clientY - start.y;
          if (Date.now() - start.ts < 650 && Math.abs(dx) > 48 && Math.abs(dx) > Math.abs(dy) * 1.35) {
            const rtl = readerMode === 'single-rtl' || (readerMode === 'double' && doublePageRtl);
            const nextDelta = dx < 0 ? (rtl ? -1 : 1) : (rtl ? 1 : -1);
            stepPage(nextDelta);
          }
        }}
        className={`flex-1 overflow-y-auto select-none ${zoomScale > 1 && readerMode === 'vertical' ? 'overflow-x-auto' : 'overflow-x-hidden'}`}
        style={{
          filter: readerBrightness < 100 ? `brightness(${readerBrightness / 100})` : undefined,
          cursor: readerMode !== 'vertical' && zoomScale > 1 ? 'grab' : undefined,
        }}
      >
        {isLoading ? (
          <div className={`h-full flex items-center justify-center text-[14px] ${isPaperBg ? 'text-[#1C1E21]/65' : 'text-white/60'}`}>
            {t('reader.loadingChapterImages')}
          </div>
        ) : loadError || pages.length === 0 ? (
          <div className="h-full flex flex-col items-center justify-center gap-3 px-6 text-center">
            <p className={`text-[14px] ${isPaperBg ? 'text-[#1C1E21]/80' : 'text-white/80'}`}>
              {loadError ? t('common.loadFailed', { msg: (loadError as Error).message }) : t('reader.noImages')}
            </p>
            <button
              type="button"
              onClick={(e) => {
                e.stopPropagation();
                retryChapter();
              }}
              className="min-h-[40px] px-5 py-2 rounded-full text-[13.5px] font-semibold cursor-pointer liquid-tactile"
              style={{ backgroundColor: '#E4EFEB', color: '#202929' }}
            >
              {t('common.reload')}
            </button>
          </div>
        ) : readerMode === 'vertical' ? (
          <div
            className="mx-auto flex flex-col items-center py-20"
            style={{
              maxWidth: fitWidth ? `${Math.round(920 * zoomScale)}px` : 'none',
              width: zoomScale > 1 ? `${Math.round(zoomScale * 100)}%` : undefined,
              gap: `${pageGap}px`,
              paddingLeft: readerSideInset > 0 ? `${readerSideInset}%` : undefined,
              paddingRight: readerSideInset > 0 ? `${readerSideInset}%` : undefined,
            }}
          >
            {pages.map((p) => (
              <div
                key={p.index}
                data-page-index={p.index}
                ref={(el) => {
                  verticalRefs.current[p.index] = el;
                }}
                className="w-full flex justify-center"
                style={{
                  contentVisibility: 'auto',
                  containIntrinsicSize: pageRatios[p.index] ? undefined : 'auto 780px',
                }}
              >
                <ComicImage
                  src={p.url}
                  alt={`Page ${p.index + 1}`}
                  isPaperBg={isPaperBg}
                  className={fitWidth ? 'w-full' : ''}
                  aspectRatio={fitWidth ? pageRatios[p.index] : undefined}
                  onDimensions={(ratio) =>
                    setPageRatios((prev) =>
                      prev[p.index] && Math.abs(prev[p.index] - ratio) < 0.01 ? prev : { ...prev, [p.index]: ratio }
                    )
                  }
                />
              </div>
            ))}
            {nextEp && (
              <button
                type="button"
                onClick={(e) => {
                  e.stopPropagation();
                  switchChapter(nextEp.id);
                }}
                className="mt-6 min-h-[46px] px-6 py-3 rounded-full text-[14.5px] font-semibold cursor-pointer liquid-tactile"
                style={{ backgroundColor: '#E4EFEB', color: '#202929' }}
              >
                {t('reader.nextChapterBtn', { name: nextEp.name })}
              </button>
            )}
          </div>
        ) : readerMode === 'double' ? (
          <div
            className="h-full w-full flex items-center justify-center gap-1 px-2 py-16 transition-transform duration-150"
            style={{
              transform: `translate3d(${panOffset.x}px, ${panOffset.y}px, 0) scale(${zoomScale})`,
              paddingLeft: readerSideInset > 0 ? `${readerSideInset}%` : undefined,
              paddingRight: readerSideInset > 0 ? `${readerSideInset}%` : undefined,
            }}
          >
            {doubleSpreadPages.map((pg, idx) => (
              <ComicImage
                key={pg.index}
                src={pg.url}
                alt={`Page ${pg.index + 1}`}
                isPaperBg={isPaperBg}
                className={
                  doubleSpreadPages.length === 1
                    ? 'h-full max-w-3xl w-full'
                    : idx === 0
                      ? 'h-full flex-1 justify-end'
                      : 'h-full flex-1 justify-start'
                }
              />
            ))}
          </div>
        ) : (
          <div
            className={`${fitWidth ? 'min-h-full w-full py-16' : 'h-full w-full flex items-center justify-center px-2 py-16'} transition-transform duration-150`}
            style={{
              transform: `translate3d(${panOffset.x}px, ${panOffset.y}px, 0) scale(${zoomScale})`,
              paddingLeft: readerSideInset > 0 ? `${readerSideInset}%` : undefined,
              paddingRight: readerSideInset > 0 ? `${readerSideInset}%` : undefined,
            }}
          >
            <ComicImage
              key={pages[currentIndex]?.url || currentIndex}
              src={pages[currentIndex]?.url || ''}
              alt={`Page ${currentIndex + 1}`}
              isPaperBg={isPaperBg}
              fitWidth={fitWidth}
              className={fitWidth ? 'w-full max-w-4xl mx-auto' : 'h-full w-full'}
            />
          </div>
        )}
      </div>

      {/* 单页 / 双页模式章末浮动「下一话」快捷胶囊 */}
      {!isLoading &&
        readerMode !== 'vertical' &&
        nextEp &&
        !hudVisible &&
        pages.length > 0 &&
        (readerMode === 'double'
          ? doubleSpreadPages.some((p) => p.index >= pages.length - 1)
          : currentIndex >= pages.length - 1) && (
          <div
            className={`fixed bottom-6 z-30 ${
              readerMode === 'single-rtl' || (readerMode === 'double' && doublePageRtl) ? 'left-5' : 'right-5'
            }`}
          >
            <LiquidGlass variant="clear" tone="dark" radius={999} interactive>
              <button
                type="button"
                onClick={(e) => {
                  e.stopPropagation();
                  switchChapter(nextEp.id);
                }}
                className="min-h-[42px] px-4 py-2 rounded-full text-[13px] font-semibold text-[#C7E4E5] cursor-pointer liquid-tactile liquid-focus-ring"
              >
                {readerMode === 'single-rtl' || (readerMode === 'double' && doublePageRtl)
                  ? t('reader.nextChapterPrevRtl', { name: nextEp.name })
                  : t('reader.nextChapterNextLtr', { name: nextEp.name })}
              </button>
            </LiquidGlass>
          </div>
        )}

      {/* 悬浮 Liquid Glass 底部胶囊控制台 */}
      <footer
        className={`fixed bottom-3 inset-x-0 z-30 px-3 sm:px-6 pb-[env(safe-area-inset-bottom)] text-white pointer-events-none transition-all duration-400 ${
          hudVisible ? 'translate-y-0 opacity-100' : 'translate-y-32 opacity-0'
        }`}
        style={{ transitionTimingFunction: 'cubic-bezier(0.26, 1.55, 0.52, 1)' }}
      >
        <div className="max-w-3xl mx-auto pointer-events-auto">
          <LiquidGlass variant="clear" tone="dark" radius={28} bezelWidth={16} refraction={14} className="px-4 py-3">
            <div className="space-y-2.5">
              {pages.length > 1 && (
                <div className="flex items-center gap-2.5">
                  <form
                    onSubmit={(e) => {
                      e.preventDefault();
                      const n = Number(jumpInput);
                      if (Number.isFinite(n) && n >= 1) {
                        goToPage(Math.min(pages.length, Math.max(1, Math.round(n))) - 1);
                      } else {
                        setJumpInput(String(currentIndex + 1));
                      }
                    }}
                  >
                    <input
                      type="number"
                      min={1}
                      max={pages.length}
                      value={jumpInput}
                      onChange={(e) => setJumpInput(e.target.value)}
                      onBlur={() => {
                        const n = Number(jumpInput);
                        if (Number.isFinite(n) && n >= 1) {
                          goToPage(Math.min(pages.length, Math.max(1, Math.round(n))) - 1);
                        } else {
                          setJumpInput(String(currentIndex + 1));
                        }
                      }}
                      aria-label={t('common.pageJumpAria')}
                      className="w-12 rounded-full bg-white/12 px-2 py-0.5 text-center text-[12px] text-white tabular-nums outline-none"
                    />
                  </form>
                  <input
                    type="range"
                    min={0}
                    max={pages.length - 1}
                    value={currentIndex}
                    onChange={(e) => goToPage(Number(e.target.value))}
                    className="flex-1 accent-[#C7E4E5]"
                  />
                  <span className="text-[12px] text-white/75 tabular-nums w-9">{pages.length}</span>
                </div>
              )}

              <div className="flex items-center justify-between gap-2">
                <button
                  type="button"
                  disabled={!prevEp}
                  onClick={() => prevEp && switchChapter(prevEp.id)}
                  className="min-h-[38px] inline-flex items-center gap-1 px-3.5 py-1.5 rounded-full bg-white/12 text-[13px] disabled:opacity-35 cursor-pointer liquid-tactile"
                >
                  <ChevronLeft className="w-4 h-4" /> {t('reader.prevChapter')}
                </button>

                <div className="hidden sm:block">
                  <SegmentedControl<ReaderMode>
                    onDark
                    value={readerMode}
                    onChange={setReaderMode}
                    options={[
                      { value: 'vertical', label: t('reader.mode.vertical') },
                      { value: 'single-ltr', label: t('reader.mode.singleLtr') },
                      { value: 'single-rtl', label: t('reader.mode.singleRtl') },
                      { value: 'double', label: t('reader.mode.double') },
                    ]}
                  />
                </div>

                <div className="flex items-center gap-1.5">
                  <button
                    type="button"
                    onClick={() => {
                      setBookmarkNote(currentBookmark?.note || '');
                      setBookmarksOpen(true);
                    }}
                    className="min-h-[38px] inline-flex items-center gap-1 px-3 py-1.5 rounded-full bg-white/12 text-[12.5px] cursor-pointer liquid-tactile sm:hidden"
                    title={t('reader.manageBookmarks')}
                  >
                    <Bookmark className="w-3.5 h-3.5" /> {t('reader.bookmarkShort')}
                  </button>
                  <button
                    type="button"
                    disabled={!nextEp}
                    onClick={() => nextEp && switchChapter(nextEp.id)}
                    className="min-h-[38px] inline-flex items-center gap-1 px-3.5 py-1.5 rounded-full bg-white/12 text-[13px] disabled:opacity-35 cursor-pointer liquid-tactile"
                  >
                    {t('reader.nextChapter')} <ChevronRight className="w-4 h-4" />
                  </button>
                </div>
              </div>
            </div>
          </LiquidGlass>
        </div>
      </footer>

      {/* 阅读器设置 Sheet */}
      <BottomSheet open={settingsOpen} onClose={() => setSettingsOpen(false)} title={t('reader.settingsTitle')}>
        <div className="space-y-4">
          <InsetGroup title={t('reader.groupLayout')}>
            <InsetRow
              label={t('reader.readingMode')}
              right={
                <SegmentedControl<ReaderMode>
                  value={readerMode}
                  onChange={setReaderMode}
                  options={[
                    { value: 'vertical', label: t('reader.mode.vertical') },
                    { value: 'single-ltr', label: t('reader.mode.singleShort') },
                    { value: 'single-rtl', label: t('reader.mode.singleRtl') },
                    { value: 'double', label: t('reader.mode.double') },
                  ]}
                />
              }
            />
            <InsetRow label={t('reader.fitWidth')} right={<LiquidSwitch checked={fitWidth} onChange={setFitWidth} />} />
            <InsetRow
              label={t('reader.doubleRtl')}
              right={<LiquidSwitch checked={doublePageRtl} onChange={setDoublePageRtl} />}
            />
            <InsetRow
              label={t('reader.doubleCoverOffset')}
              right={<LiquidSwitch checked={doublePageCoverOffset} onChange={setDoublePageCoverOffset} />}
            />
            <InsetRow
              label={t('reader.brightness', { val: readerBrightness })}
              right={
                <input
                  type="range"
                  min={40}
                  max={100}
                  value={readerBrightness}
                  onChange={(e) => setReaderBrightness(Number(e.target.value))}
                  className="w-28 accent-[#557B79]"
                />
              }
            />
            <InsetRow
              label={t('reader.backdrop')}
              right={
                <SegmentedControl<ReaderBackdropMode>
                  value={readerBg}
                  onChange={setReaderBg}
                  options={[
                    { value: 'obsidian', label: t('reader.bg.obsidian') },
                    { value: 'black', label: t('reader.bg.black') },
                    { value: 'paper', label: t('reader.bg.paper') },
                  ]}
                />
              }
            />
            <InsetRow
              label={t('reader.zoomRatio', { val: Math.round(zoomScale * 100) })}
              right={
                <div className="flex items-center gap-1.5">
                  <button
                    type="button"
                    onClick={() => setZoomScale((z) => Math.max(1, Number((z - 0.25).toFixed(2))))}
                    className="w-8 h-8 rounded-full flex items-center justify-center cursor-pointer"
                    style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                  >
                    <ZoomOut className="w-3.5 h-3.5" />
                  </button>
                  <button
                    type="button"
                    onClick={resetZoom}
                    className="px-2.5 h-8 rounded-full text-[12px] font-medium cursor-pointer"
                    style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                  >
                    {t('reader.reset')}
                  </button>
                  <button
                    type="button"
                    onClick={() => setZoomScale((z) => Math.min(2.5, Number((z + 0.25).toFixed(2))))}
                    className="w-8 h-8 rounded-full flex items-center justify-center cursor-pointer"
                    style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                  >
                    <ZoomIn className="w-3.5 h-3.5" />
                  </button>
                </div>
              }
            />
            <InsetRow
              label={t('reader.autoSpeed', { val: autoScrollSpeed })}
              right={
                <input
                  type="range"
                  min={15}
                  max={160}
                  value={autoScrollSpeed}
                  onChange={(e) => setAutoScrollSpeed(Number(e.target.value))}
                  className="w-28 accent-[#557B79]"
                />
              }
            />
            <InsetRow
              label={t('reader.viewAlbumBookmarks')}
              onClick={() => {
                setSettingsOpen(false);
                setBookmarksOpen(true);
              }}
              right={
                <span className="text-[13px]" style={{ color: 'var(--liquid-accent)' }}>
                  {t('reader.itemsCount', { count: bookmarksQuery.data?.length || 0 })}
                </span>
              }
            />
            <InsetRow
              label={t('reader.dragLock')}
              sublabel={t('reader.dragLockDesc')}
              right={<LiquidSwitch checked={readerDragLock} onChange={setReaderDragLock} />}
            />
            <InsetRow
              label={t('reader.sideInset', { val: readerSideInset })}
              right={
                <input
                  type="range"
                  min={0}
                  max={30}
                  step={2}
                  value={readerSideInset}
                  onChange={(e) => setReaderSideInset(Number(e.target.value))}
                  className="w-28 accent-[#557B79]"
                />
              }
            />
            <InsetRow
              label={t('reader.pageGap')}
              right={
                <input
                  type="number"
                  min={0}
                  max={40}
                  value={pageGap}
                  onChange={(e) => setPageGap(Number(e.target.value))}
                  className="w-20 rounded-full px-3 py-1 text-right text-[14px] outline-none"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                />
              }
            />
            <InsetRow
              label={t('reader.preloadPages')}
              isLast
              right={
                <input
                  type="number"
                  min={1}
                  max={20}
                  value={preloadCount}
                  onChange={(e) => setPreloadCount(Number(e.target.value))}
                  className="w-20 rounded-full px-3 py-1 text-right text-[14px] outline-none"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                />
              }
            />
          </InsetGroup>
        </div>
      </BottomSheet>

      {/* 章节与页码缩略图 Sheet */}
      <BottomSheet open={thumbsOpen} onClose={() => setThumbsOpen(false)} title={t('reader.thumbsSheetTitle')}>
        <div className="space-y-4">
          {chapters.length > 1 && (
            <InsetGroup title={t('reader.switchChapter')}>
              {chapters.map((c, idx) => (
                <InsetRow
                  key={c.id}
                  label={c.name}
                  isLast={idx === chapters.length - 1}
                  onClick={() => {
                    setThumbsOpen(false);
                    switchChapter(c.id);
                  }}
                  right={
                    c.id === photoId ? (
                      <span className="text-[12px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                        {t('reader.current')}
                      </span>
                    ) : undefined
                  }
                />
              ))}
            </InsetGroup>
          )}
          <div className="grid grid-cols-4 sm:grid-cols-6 gap-2.5">
            {thumbsOpen &&
              pages.slice(0, thumbsVisibleCount).map((p) => (
                <button
                  key={p.index}
                  type="button"
                  onClick={() => {
                    setThumbsOpen(false);
                    goToPage(p.index);
                  }}
                  className="aspect-[3/4] rounded-[12px] overflow-hidden relative cursor-pointer liquid-tactile"
                  style={{
                    border:
                      p.index === currentIndex
                        ? '2px solid var(--liquid-focus)'
                        : '1px solid var(--liquid-separator)',
                  }}
                >
                  <img src={p.url} alt={`Thumb ${p.index + 1}`} loading="lazy" className="w-full h-full object-cover" />
                  <span className="absolute bottom-1 right-1 px-1.5 rounded-full bg-black/70 text-white text-[10px] tabular-nums">
                    {p.index + 1}
                  </span>
                </button>
              ))}
          </div>
          {thumbsOpen && thumbsVisibleCount < pages.length && (
            <button
              type="button"
              onClick={() => setThumbsVisibleCount((c) => Math.min(pages.length, c + 48))}
              className="w-full min-h-[38px] rounded-full text-[13px] font-medium cursor-pointer liquid-tactile"
              style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
            >
              {t('reader.loadMoreThumbs', { shown: thumbsVisibleCount, total: pages.length })}
            </button>
          )}
        </div>
      </BottomSheet>

      {/* 章节目录跳转 Sheet */}
      <BottomSheet
        open={chaptersOpen}
        onClose={() => setChaptersOpen(false)}
        title={t('reader.chaptersSheetTitle', { count: chapters.length })}
      >
        <div className="space-y-3.5">
          {chapters.length > 1 && (
            <div className="flex items-center justify-between">
              <span className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                {t('reader.clickChapterHint')}
              </span>
              <button
                type="button"
                onClick={() => setEpReverse((r) => !r)}
                className="min-h-[34px] inline-flex items-center gap-1.5 px-3 py-1 rounded-full text-[12px] font-medium cursor-pointer liquid-tactile"
                style={{
                  backgroundColor: 'var(--liquid-solid)',
                  border: '1px solid var(--liquid-separator)',
                }}
              >
                <ArrowUpDown className="w-3.5 h-3.5" /> {epReverse ? t('album.reverse') : t('album.forward')}
              </button>
            </div>
          )}
          <InsetGroup>
            {orderedChapters.map((c, idx) => {
              const active = c.id === photoId;
              return (
                <InsetRow
                  key={c.id}
                  label={c.name}
                  isLast={idx === orderedChapters.length - 1}
                  onClick={() => {
                    setChaptersOpen(false);
                    if (!active) switchChapter(c.id);
                  }}
                  right={
                    active ? (
                      <span
                        className="px-2.5 py-0.5 rounded-full text-[11.5px] font-semibold"
                        style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                      >
                        {t('reader.current')}
                      </span>
                    ) : (
                      <ChevronRight className="w-4 h-4 opacity-45" />
                    )
                  }
                />
              );
            })}
          </InsetGroup>
        </div>
      </BottomSheet>

      {/* 本漫书签 Sheet */}
      <BottomSheet
        open={bookmarksOpen}
        onClose={() => setBookmarksOpen(false)}
        title={t('reader.bookmarksSheetTitle', { count: bookmarksQuery.data?.length || 0 })}
      >
        <div className="space-y-3.5">
          <form
            onSubmit={(e) => {
              e.preventDefault();
              bookmarkToggleMutation.mutate(bookmarkNote.trim());
            }}
            className="flex items-center gap-2"
          >
            <input
              type="text"
              value={bookmarkNote}
              onChange={(e) => setBookmarkNote(e.target.value)}
              placeholder={t('reader.bookmarkPlaceholder', { page: currentIndex + 1 })}
              className="flex-1 min-h-[40px] rounded-full px-4 py-1.5 text-[13.5px] outline-none liquid-focus-ring"
              style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
            />
            <button
              type="submit"
              className="min-h-[40px] px-4 py-1.5 rounded-full text-[13px] font-semibold text-white cursor-pointer liquid-tactile shrink-0"
              style={{ backgroundColor: 'var(--liquid-scene)' }}
            >
              {currentBookmark ? t('reader.updateBookmark') : t('reader.saveBookmark')}
            </button>
          </form>
          {currentBookmark && (
            <button
              type="button"
              onClick={() => bookmarkToggleMutation.mutate(undefined)}
              className="w-full min-h-[38px] rounded-full text-[13px] font-semibold cursor-pointer liquid-tactile"
              style={{ backgroundColor: 'rgba(197, 61, 67, 0.12)', color: 'var(--liquid-danger)' }}
            >
              {t('reader.removeCurrentBookmark', { page: currentIndex + 1 })}
            </button>
          )}
          {(bookmarksQuery.data?.length || 0) === 0 ? (
            <div className="py-6 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
              {t('reader.noBookmarks')}
            </div>
          ) : (
            <InsetGroup>
              {(bookmarksQuery.data || []).map((b, idx, arr) => (
                <InsetRow
                  key={b.bookmark_id}
                  label={`${b.chapter_title ? td(b.chapter_title) : t('album.chapterFallback', { id: b.photo_id })} · ${t('common.pageOnly', { page: b.page_index + 1 })}`}
                  sublabel={
                    b.note
                      ? `${t('fav.notePrefix', { note: b.note })} · ${new Date(b.updated_at).toLocaleString()}`
                      : new Date(b.updated_at).toLocaleString()
                  }
                  isLast={idx === arr.length - 1}
                  onClick={() => {
                    setBookmarksOpen(false);
                    if (b.photo_id === photoId) {
                      goToPage(b.page_index);
                    } else {
                      navigate(`/read/${source}/${albumId}/${b.photo_id}?page=${b.page_index}`, { replace: true });
                    }
                  }}
                  right={
                    <button
                      type="button"
                      onClick={async (e) => {
                        e.stopPropagation();
                        try {
                          await api.deleteBookmark(b.bookmark_id);
                          queryClient.invalidateQueries({ queryKey: ['bookmarks', albumId] });
                          queryClient.invalidateQueries({ queryKey: ['bookmarks'] });
                          showToast(t('reader.bookmarkRemovedToast'), 'success');
                        } catch (err) {
                          showToast((err as Error).message || t('reader.removeFailedToast'), 'error');
                        }
                      }}
                      className="p-2 cursor-pointer"
                      style={{ color: 'var(--liquid-danger)' }}
                    >
                      <Trash2 className="w-3.5 h-3.5" />
                    </button>
                  }
                />
              ))}
            </InsetGroup>
          )}
        </div>
      </BottomSheet>

      {/* 本地收藏书单 Sheet */}
      <LocalShelfSheet
        open={shelfSheetOpen}
        onClose={() => setShelfSheetOpen(false)}
        albumId={albumId}
        title={rawTitle || title}
        author={localAuthorText}
        coverUrl={coverUrl}
        tags={localTagsList}
        albumShelfIds={albumShelfIds}
        showToast={showToast}
      />

      {/* 快捷键说明 Sheet */}
      <BottomSheet open={helpOpen} onClose={() => setHelpOpen(false)} title={t('reader.helpTitle')}>
        <InsetGroup>
          <InsetRow label={t('reader.help.keys1')} sublabel={t('reader.help.desc1')} />
          <InsetRow label={t('reader.help.keys2')} sublabel={t('reader.help.desc2')} />
          <InsetRow label={t('reader.help.keys3')} sublabel={t('reader.help.desc3')} />
          <InsetRow label={t('reader.help.keys4')} sublabel={t('reader.help.desc4')} />
          <InsetRow label={t('reader.help.keys5')} sublabel={t('reader.help.desc5')} />
          <InsetRow label={t('reader.help.keys6')} sublabel={t('reader.help.desc6')} />
          <InsetRow label={t('reader.help.keys7')} sublabel={t('reader.help.desc7')} isLast />
        </InsetGroup>
      </BottomSheet>
    </div>
  );
}
