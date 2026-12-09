import React, { useCallback, useEffect, useRef, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { ArrowRight, BookOpen, ChevronLeft, ChevronRight, Clock, Flame, Search, Sparkles } from 'lucide-react';
import { api, withPanelToken, type AlbumSummary } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { ComicCard } from '../../components/liquid/ComicCard';
import { CoverImage } from '../../components/liquid/CoverImage';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { SkeletonCardGrid } from '../../components/liquid/LiquidControls';
import { extractHotTags } from '../../utils/categories';
import { filterBlockedAlbums } from '../../utils/filter';
import { lookupComicById } from '../../utils/albumJump';

import { cleanSectionTitle } from './SectionListPage';

type PromoteSectionItem = {
  id: string;
  title: string;
  slug: string;
  type: string;
  filter_val?: string;
};

function buildSectionUrl(sec: PromoteSectionItem): string | null {
  const title = cleanSectionTitle(sec.title);
  if (sec.type === 'promote' && sec.id) {
    return `/section?kind=promote&id=${encodeURIComponent(sec.id)}&title=${encodeURIComponent(title)}`;
  }
  if (sec.type === 'category_id') {
    const cat = sec.slug || sec.filter_val || '';
    if (cat) {
      return `/section?kind=category&category=${encodeURIComponent(cat)}&title=${encodeURIComponent(title)}`;
    }
  }
  if (sec.type === 'not_in_category_id') {
    const q = sec.slug || title;
    if (q) {
      return `/section?kind=search&q=${encodeURIComponent(q)}&title=${encodeURIComponent(title)}`;
    }
  }
  return null;
}

function HorizontalAlbumStrip({ albums }: { albums: AlbumSummary[] }) {
  const trackRef = useRef<HTMLDivElement>(null);
  const [canPrev, setCanPrev] = useState(false);
  const [canNext, setCanNext] = useState(false);

  const syncScrollState = useCallback(() => {
    const el = trackRef.current;
    if (!el) return;
    setCanPrev(el.scrollLeft > 8);
    setCanNext(el.scrollLeft + el.clientWidth < el.scrollWidth - 8);
  }, []);

  useEffect(() => {
    syncScrollState();
    window.addEventListener('resize', syncScrollState);
    return () => window.removeEventListener('resize', syncScrollState);
  }, [albums, syncScrollState]);

  const scrollByStep = (direction: -1 | 1) => {
    const el = trackRef.current;
    if (!el) return;
    const step = Math.max(280, Math.round(el.clientWidth * 0.78));
    el.scrollBy({ left: direction * step, behavior: 'smooth' });
  };

  return (
    <div className="relative group/strip">
      <div
        ref={trackRef}
        onScroll={syncScrollState}
        className="flex gap-4 overflow-x-auto no-scrollbar pb-2 scroll-smooth snap-x snap-proximity"
      >
        {albums.map((album) => (
          <div key={album.album_id} className="w-[152px] sm:w-[176px] md:w-[188px] shrink-0 snap-start">
            <ComicCard album={album} />
          </div>
        ))}
      </div>

      {canPrev && (
        <button
          type="button"
          aria-label="向左滚动"
          onClick={() => scrollByStep(-1)}
          className="hidden sm:flex items-center justify-center absolute left-2 top-1/2 -translate-y-1/2 z-10 w-10 h-10 rounded-full text-white backdrop-blur-md cursor-pointer opacity-75 md:opacity-0 md:group-hover/strip:opacity-100 transition-opacity liquid-tactile liquid-focus-ring"
          style={{
            backgroundColor: 'rgba(15, 25, 32, 0.58)',
            boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.4), 0 8px 20px rgba(0,0,0,0.24)',
          }}
        >
          <ChevronLeft className="w-5 h-5" />
        </button>
      )}

      {canNext && (
        <button
          type="button"
          aria-label="向右滚动"
          onClick={() => scrollByStep(1)}
          className="hidden sm:flex items-center justify-center absolute right-2 top-1/2 -translate-y-1/2 z-10 w-10 h-10 rounded-full text-white backdrop-blur-md cursor-pointer opacity-75 md:opacity-0 md:group-hover/strip:opacity-100 transition-opacity liquid-tactile liquid-focus-ring"
          style={{
            backgroundColor: 'rgba(15, 25, 32, 0.58)',
            boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.4), 0 8px 20px rgba(0,0,0,0.24)',
          }}
        >
          <ChevronRight className="w-5 h-5" />
        </button>
      )}
    </div>
  );
}

export function HomePage() {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [keyword, setKeyword] = useState('');
  const [searchingId, setSearchingId] = useState(false);
  const { quickTags, blockedTags, addRecentSearch, showCovers, coverPrivacyMode } = useAppStore();
  const canShowBackdrop = coverPrivacyMode ? coverPrivacyMode === 'show' : showCovers;

  const { data: history = [] } = useQuery({
    queryKey: ['history'],
    queryFn: api.listHistory,
  });

  const { data: promote, isLoading: promoteLoading, error: promoteError, refetch } = useQuery({
    queryKey: ['promote', 1],
    queryFn: () => api.getPromote(1),
    staleTime: 5 * 60 * 1000,
  });

  const { data: latest } = useQuery({
    queryKey: ['latest', 1],
    queryFn: () => api.getLatest(1),
    staleTime: 5 * 60 * 1000,
  });

  const { data: categoriesMeta } = useQuery({
    queryKey: ['categoriesMeta'],
    queryFn: api.getCategoriesMeta,
    staleTime: 30 * 60 * 1000,
  });

  const mergedTags = React.useMemo(() => {
    const official = extractHotTags(categoriesMeta, 12);
    const seen = new Set<string>();
    const out: string[] = [];
    for (const t of [...official, ...quickTags]) {
      if (!seen.has(t)) {
        seen.add(t);
        out.push(t);
      }
    }
    return out.slice(0, 14);
  }, [categoriesMeta, quickTags]);

  const onSearchSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    const clean = keyword.trim();
    if (!clean || searchingId) return;
    addRecentSearch(clean);
    setSearchingId(true);
    try {
      const res = await lookupComicById(clean, queryClient);
      if (res.matched) {
        if (res.found) {
          navigate(`/album/${res.albumId}`);
          return;
        }
        if (res.notFound) {
          navigate(`/search?q=${encodeURIComponent(clean)}&missing=${encodeURIComponent(res.albumId)}`);
          return;
        }
      }
      navigate(`/search?q=${encodeURIComponent(clean)}`);
    } finally {
      setSearchingId(false);
    }
  };

  const visibleHistory = React.useMemo(
    () =>
      filterBlockedAlbums(
        history.map((item) => ({ ...item, author: '', tags: [] as string[] })),
        blockedTags
      ).visible,
    [history, blockedTags]
  );

  const featuredAlbum = React.useMemo(() => {
    const firstSection = promote?.sections?.[0]?.albums || [];
    return filterBlockedAlbums(firstSection, blockedTags).visible[0] || firstSection[0];
  }, [promote, blockedTags]);
  const latestResume = visibleHistory[0];

  return (
    <div className="space-y-12">
      {/* Deep Sea Scenic Hero Stage — Clear Glass Controls over Textured Scene */}
      <section className="relative overflow-hidden rounded-[28px] liquid-scene-stage text-white p-6 sm:p-9 shadow-[0_20px_50px_-20px_rgba(19,37,41,0.45)]">
        {canShowBackdrop && featuredAlbum?.cover_url && (
          <div
            aria-hidden="true"
            className="pointer-events-none absolute inset-0 opacity-25 scale-110 blur-2xl bg-cover bg-center"
            style={{ backgroundImage: `url(${withPanelToken(featuredAlbum.cover_url)})` }}
          />
        )}
        <div
          aria-hidden="true"
          className="pointer-events-none absolute inset-0"
          style={{
            background:
              'linear-gradient(125deg, rgba(23, 43, 50, 0.88) 12%, rgba(37, 65, 74, 0.56) 65%, rgba(37, 65, 74, 0.78) 100%)',
          }}
        />

        <div className="relative z-10 grid grid-cols-1 lg:grid-cols-[1fr_auto] gap-6 items-end">
          <div className="space-y-5 min-w-0">
            <div className="flex flex-wrap items-center gap-2.5">
              <span
                className="px-3 py-1 rounded-full text-[11px] font-medium uppercase tracking-[0.06em] text-[#C7E4E5]"
                style={{
                  backgroundColor: 'rgba(255, 255, 255, 0.12)',
                  boxShadow: 'inset 0 1px 0 rgba(255, 255, 255, 0.36)',
                }}
              >
                DISCOVER · JMLIS
              </span>
              {featuredAlbum && (
                <span className="text-[12px] text-white/70 truncate">
                  当期精选：{featuredAlbum.title}
                </span>
              )}
            </div>

            <div className="space-y-2">
              <h1 className="text-[32px] sm:text-[42px] font-medium tracking-[-0.035em] leading-[1.12]">
                探索精选画廊
              </h1>
              <p className="text-[14.5px] text-white/75 max-w-xl leading-relaxed">
                在清晰、克制的阅读画布上浏览精选漫画与本地归档，悬浮玻璃控件随手势响应。
              </p>
            </div>

            {/* Glass Search Field */}
            <form onSubmit={onSearchSubmit} className="max-w-2xl">
              <LiquidGlass variant="clear" tone="dark" radius={999} bezelWidth={14} refraction={12} className="p-1.5">
                <div className="flex items-center gap-2 pl-3 pr-1">
                  <Search className="w-4 h-4 text-white/75 shrink-0" />
                  <input
                    type="search"
                    value={keyword}
                    onChange={(e) => setKeyword(e.target.value)}
                    placeholder="搜索漫画标题、JM 车号、作者或标签..."
                    className="flex-1 min-h-[42px] bg-transparent text-[14.5px] text-white placeholder:text-[#d5e0e0]/75 outline-none"
                  />
                  <button
                    type="submit"
                    disabled={searchingId}
                    className="min-h-[40px] px-5 rounded-full text-[13.5px] font-semibold cursor-pointer disabled:opacity-70 liquid-tactile liquid-focus-ring shrink-0"
                    style={{
                      backgroundColor: 'rgba(228, 239, 235, 0.92)',
                      color: '#202929',
                    }}
                  >
                    {searchingId ? '跳查中...' : '搜索'}
                  </button>
                </div>
              </LiquidGlass>
            </form>

            {/* Clear Glass Quick Tags */}
            <div className="flex items-center gap-2 overflow-x-auto no-scrollbar pt-0.5">
              {mergedTags.map((tag) => (
                <button
                  key={tag}
                  type="button"
                  onClick={() => navigate(`/search?q=${encodeURIComponent(tag)}&type=tag`)}
                  className="shrink-0 min-h-[36px] px-3.5 py-1.5 rounded-full text-[12.5px] font-medium text-white/95 cursor-pointer liquid-tactile liquid-focus-ring backdrop-blur-md"
                  style={{
                    backgroundColor: 'rgba(255, 255, 255, 0.12)',
                    boxShadow: 'inset 0 0 0 1px rgba(255,255,255,0.22), inset 0 1px 0 rgba(255,255,255,0.45)',
                  }}
                >
                  #{tag}
                </button>
              ))}
            </div>
          </div>

          {/* Right Action Capsules over Scene */}
          <div className="flex flex-wrap lg:flex-col items-stretch sm:items-end gap-2.5 shrink-0">
            {latestResume && (
              <LiquidGlass variant="clear" tone="dark" radius={999} interactive className="inline-block">
                <button
                  type="button"
                  onClick={() =>
                    navigate(
                      `/read/${latestResume.source || 'online'}/${latestResume.album_id}/${latestResume.photo_id}?page=${latestResume.page_index}`
                    )
                  }
                  className="min-h-[46px] px-5 py-2.5 rounded-full inline-flex items-center gap-2 text-[13.5px] font-semibold text-white cursor-pointer liquid-focus-ring"
                >
                  <BookOpen className="w-4 h-4 text-[#C7E4E5]" />
                  <span>继续第 {latestResume.page_index + 1} 页</span>
                </button>
              </LiquidGlass>
            )}
            <LiquidGlass variant="clear" tone="dark" radius={999} interactive className="inline-block">
              <button
                type="button"
                onClick={() => navigate('/explore')}
                className="min-h-[46px] px-5 py-2.5 rounded-full inline-flex items-center gap-2 text-[13.5px] font-semibold text-white cursor-pointer liquid-focus-ring"
              >
                <span>排行与分类</span>
                <ArrowRight className="w-4 h-4" />
              </button>
            </LiquidGlass>
          </div>
        </div>
      </section>

      {/* 继续阅读 Bento Strip (Solid Reading Cards) */}
      {visibleHistory.length > 0 && (
        <section className="space-y-4">
          <div className="flex items-center justify-between">
            <div className="flex items-center gap-2">
              <Clock className="w-4.5 h-4.5" style={{ color: 'var(--liquid-accent)' }} />
              <h2 className="text-[22px] font-semibold tracking-[-0.02em]">继续阅读</h2>
            </div>
            <button
              type="button"
              onClick={() => navigate('/favorites?tab=history')}
              className="inline-flex items-center gap-1 text-[13px] font-semibold cursor-pointer liquid-focus-ring rounded-full px-2 py-1"
              style={{ color: 'var(--liquid-accent)' }}
            >
              全部记录 <ChevronRight className="w-4 h-4" />
            </button>
          </div>
          <div className="flex gap-4 overflow-x-auto no-scrollbar pb-2">
            {visibleHistory.slice(0, 10).map((item) => {
              const pct = item.total_pages
                ? Math.min(100, Math.round(((item.page_index + 1) / item.total_pages) * 100))
                : 0;
              return (
                <div
                  key={item.album_id}
                  role="button"
                  tabIndex={0}
                  onClick={() => navigate(`/album/${item.album_id}`)}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault();
                      navigate(`/album/${item.album_id}`);
                    }
                  }}
                  className="w-40 shrink-0 text-left liquid-solid-card liquid-card-hover p-2.5 cursor-pointer group flex flex-col gap-2.5 liquid-focus-ring"
                >
                  <div className="relative aspect-[3/4] w-full rounded-[15px] overflow-hidden">
                    <CoverImage
                      src={item.cover_url || `/api/v2/media/cover/${item.album_id}`}
                      alt={item.title}
                      fallbackTitle={item.title || `JM${item.album_id}`}
                      className="group-hover:scale-[1.04] transition-transform duration-300"
                    />
                    <div className="absolute inset-x-0 bottom-0 h-1.5 bg-black/40">
                      <div
                        className="h-full transition-all"
                        style={{ width: `${pct}%`, backgroundColor: 'var(--liquid-ice)' }}
                      />
                    </div>
                  </div>
                  <div className="px-1 pb-0.5 space-y-1">
                    <div className="text-[13px] font-semibold line-clamp-1">
                      {item.title || `JM${item.album_id}`}
                    </div>
                    <div className="flex items-center justify-between gap-1">
                      <span className="text-[11px] tabular-nums truncate" style={{ color: 'var(--liquid-muted)' }}>
                        第 {item.page_index + 1} / {item.total_pages || '?'} 页
                      </span>
                      <button
                        type="button"
                        onClick={(e) => {
                          e.stopPropagation();
                          navigate(`/read/${item.source || 'online'}/${item.album_id}/${item.photo_id}?page=${item.page_index}`);
                        }}
                        className="px-2 py-0.5 rounded-full text-[10.5px] font-semibold text-white shrink-0 cursor-pointer liquid-tactile"
                        style={{ backgroundColor: 'var(--liquid-scene)' }}
                      >
                        续读
                      </button>
                    </div>
                  </div>
                </div>
              );
            })}
          </div>
        </section>
      )}

      {/* 加载与报错 */}
      {promoteLoading && <SkeletonCardGrid count={10} />}

      {promoteError && (
        <div className="liquid-solid-card p-8 text-center space-y-3">
          <p className="text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
            推荐流加载失败：{(promoteError as Error).message}
          </p>
          <button
            type="button"
            onClick={() => refetch()}
            className="min-h-[42px] px-5 py-2 rounded-full text-[13.5px] font-semibold text-white cursor-pointer liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            重新加载
          </button>
        </div>
      )}

      {/* 首页精选推荐分区 */}
      {promote?.sections.map((sec) => {
        const moreUrl = buildSectionUrl(sec);
        const { visible: secAlbums } = filterBlockedAlbums(sec.albums, blockedTags);
        if (secAlbums.length === 0) return null;
        return (
          <section key={sec.id || sec.title} className="space-y-4">
            <div className="flex items-center justify-between gap-3">
              <div className="flex items-center gap-2 min-w-0">
                <Sparkles className="w-4.5 h-4.5 shrink-0" style={{ color: 'var(--liquid-accent)' }} />
                <h2 className="text-[22px] font-semibold tracking-[-0.02em] truncate">{sec.title}</h2>
              </div>
              {moreUrl ? (
                <button
                  type="button"
                  onClick={() => navigate(moreUrl)}
                  className="inline-flex items-center gap-1 text-[13px] font-semibold cursor-pointer liquid-focus-ring rounded-full px-3 py-1.5 liquid-tactile shrink-0"
                  style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                >
                  查看更多 <ChevronRight className="w-4 h-4" />
                </button>
              ) : (
                <span className="text-[12.5px] font-medium tabular-nums shrink-0" style={{ color: 'var(--liquid-muted)' }}>
                  {secAlbums.length} 部作品
                </span>
              )}
            </div>
            <HorizontalAlbumStrip albums={secAlbums} />
          </section>
        );
      })}

      {/* 最新更新 */}
      {latest && (() => {
        const { visible: latestAlbums } = filterBlockedAlbums(latest.albums, blockedTags);
        if (latestAlbums.length === 0) return null;
        return (
          <section className="space-y-4">
            <div className="flex items-center justify-between gap-3">
              <div className="flex items-center gap-2 min-w-0">
                <Flame className="w-4.5 h-4.5 shrink-0" style={{ color: 'var(--liquid-accent)' }} />
                <h2 className="text-[22px] font-semibold tracking-[-0.02em]">最新更新</h2>
              </div>
              <button
                type="button"
                onClick={() => navigate(`/section?kind=latest&title=${encodeURIComponent('最新更新')}`)}
                className="inline-flex items-center gap-1 text-[13px] font-semibold cursor-pointer liquid-focus-ring rounded-full px-3 py-1.5 liquid-tactile shrink-0"
                style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
              >
                查看更多 <ChevronRight className="w-4 h-4" />
              </button>
            </div>
            <HorizontalAlbumStrip albums={latestAlbums} />
          </section>
        );
      })()}
    </div>
  );
}
