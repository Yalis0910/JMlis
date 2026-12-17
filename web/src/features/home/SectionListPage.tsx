import React from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { useQuery } from '@tanstack/react-query';
import { ArrowLeft, Flame, Sparkles } from 'lucide-react';
import { api, AlbumSummary } from '../../api/client';
import { useI18n } from '../../i18n/useI18n';
import { ComicCard } from '../../components/liquid/ComicCard';
import { PaginationBar, SkeletonCardGrid } from '../../components/liquid/LiquidControls';
import { useEnrichedBlockedAlbums } from '../../hooks/useBlockedTagEnrichment';
import { useComicGrid } from '../../utils/grid';

export type SectionKind = 'promote' | 'category' | 'search' | 'latest';

export function cleanSectionTitle(raw: string): string {
  const cleaned = raw.replace(/→右滑看更多→|→+$/g, '').trim();
  return cleaned || raw.trim() || '分类作品';
}

export function SectionListPage() {
  const { t, td } = useI18n();
  const { gridClass } = useComicGrid();
  const navigate = useNavigate();
  const [params, setParams] = useSearchParams();

  const rawKind = params.get('kind') || 'promote';
  const kind: SectionKind =
    rawKind === 'category' || rawKind === 'search' || rawKind === 'latest' ? rawKind : 'promote';
  const promoteId = params.get('id') || '';
  const category = params.get('category') || '0';
  const searchQuery = params.get('q') || '';
  const page = Math.max(1, Number(params.get('page') || 1) || 1);
  const titleParam = params.get('title') || '';
  const displayTitle =
    kind === 'latest' && (!titleParam || titleParam === '最新更新')
      ? t('home.latestUpdates')
      : titleParam
        ? td(cleanSectionTitle(titleParam))
        : searchQuery
          ? td(searchQuery)
          : t('section.fallbackFeatured');

  const validRequest =
    (kind === 'promote' && Boolean(promoteId)) ||
    (kind === 'category' && Boolean(category)) ||
    (kind === 'search' && Boolean(searchQuery)) ||
    kind === 'latest';

  const { data, isLoading, error, refetch } = useQuery<{
    albums: AlbumSummary[];
    total?: number;
    pageCount?: number;
    hasNext?: boolean;
  }>({
    queryKey: ['sectionList', kind, promoteId, category, searchQuery, page],
    enabled: validRequest,
    queryFn: async () => {
      if (kind === 'promote') {
        const res = await api.getPromoteList(promoteId, page);
        return {
          albums: res.albums,
          total: res.total,
          pageCount: res.page_count,
          hasNext: page < res.page_count,
        };
      }
      if (kind === 'category') {
        const res = await api.getCategoryFilter({
          page,
          time: 'a',
          order_by: 'mr',
          category,
        });
        return {
          albums: res.albums,
          total: res.total,
          pageCount: res.page_count,
          hasNext: page < res.page_count,
        };
      }
      if (kind === 'search') {
        const res = await api.search({
          q: searchQuery,
          type: 'all',
          page,
          order_by: 'mr',
        });
        return {
          albums: res.albums,
          total: res.total,
          pageCount: res.page_count,
          hasNext: page < res.page_count,
        };
      }
      const res = await api.getLatest(page);
      return {
        albums: res.albums,
        hasNext: res.has_next ?? res.albums.length >= 40,
      };
    },
  });

  const handlePageChange = (nextPage: number) => {
    const next = new URLSearchParams(params);
    next.set('page', String(Math.max(1, nextPage)));
    setParams(next);
    window.scrollTo({ top: 0, behavior: 'smooth' });
  };

  const htmlHint = React.useMemo(() => {
    if (kind === 'latest') return { kind: 'latest', page, page_size: 40 };
    if (kind === 'category') return { kind: 'filter', category, order_by: 'mr', time_range: 'a', page, page_size: 40 };
    if (kind === 'search' && searchQuery) {
      return { kind: 'search', query: searchQuery, search_type: 'all', order_by: 'mr', time_range: 'a', page, page_size: 40 };
    }
    return undefined;
  }, [kind, category, searchQuery, page]);
  const { visible: albums, hiddenCount } = useEnrichedBlockedAlbums(data?.albums || [], {
    htmlHint,
    enabled: Boolean(data?.albums?.length),
  });
  const total = data?.total;
  const pageCount = data?.pageCount;
  const hasNext = data?.hasNext ?? false;

  return (
    <div className="space-y-7">
      <div className="flex flex-col sm:flex-row sm:items-end justify-between gap-4">
        <div className="space-y-2">
          <button
            type="button"
            onClick={() => (window.history.length > 1 ? navigate(-1) : navigate('/'))}
            className="inline-flex items-center gap-1.5 text-[13px] font-semibold cursor-pointer liquid-focus-ring rounded-full px-3 py-1.5 liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
          >
            <ArrowLeft className="w-4 h-4" />
            {t('common.back')}
          </button>
          <div className="flex items-center gap-2 pt-1">
            {kind === 'latest' ? (
              <Flame className="w-4.5 h-4.5 shrink-0" style={{ color: 'var(--liquid-accent)' }} />
            ) : (
              <Sparkles className="w-4.5 h-4.5 shrink-0" style={{ color: 'var(--liquid-accent)' }} />
            )}
            <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
              {kind === 'latest' ? 'LATEST UPDATES' : 'DISCOVER · MORE'}
            </p>
          </div>
          <h1 className="text-[30px] sm:text-[36px] font-medium tracking-[-0.03em] leading-[1.12]">
            {displayTitle}
          </h1>
        </div>

        <div className="flex items-center gap-2.5 self-start sm:self-end">
          {typeof total === 'number' && total > 0 && (
            <span
              className="px-3.5 py-1.5 rounded-full text-[12.5px] font-semibold tabular-nums"
              style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
            >
              {t('common.totalWorks', { count: total })}
            </span>
          )}
          {kind === 'category' && (
            <button
              type="button"
              onClick={() => navigate('/explore')}
              className="px-3.5 py-1.5 rounded-full text-[12.5px] font-semibold cursor-pointer liquid-tactile liquid-focus-ring"
              style={{
                backgroundColor: 'var(--liquid-solid)',
                border: '1px solid var(--liquid-separator)',
                color: 'var(--liquid-ink)',
              }}
            >
              {t('section.moreFilters')}
            </button>
          )}
        </div>
      </div>

      {!validRequest ? (
        <div className="liquid-solid-card p-8 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
          {t('section.missingParams')}
        </div>
      ) : isLoading ? (
        <SkeletonCardGrid count={10} />
      ) : error ? (
        <div className="liquid-solid-card p-8 text-center space-y-3">
          <p className="text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
            {t('common.loadFailed', { msg: (error as Error).message })}
          </p>
          <button
            type="button"
            onClick={() => refetch()}
            className="min-h-[42px] px-5 py-2 rounded-full text-[13.5px] font-semibold text-white cursor-pointer liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            {t('common.reload')}
          </button>
        </div>
      ) : albums.length === 0 ? (
        <div className="liquid-solid-card p-8 text-center space-y-4">
          <p className="text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
            {hiddenCount > 0
              ? t('section.allHidden', { count: hiddenCount })
              : page > 1
                ? t('section.noMoreOnPage')
                : t('section.emptyCategory')}
          </p>
          {(page > 1 || hasNext) && (
            <PaginationBar
              page={page}
              pageCount={pageCount}
              hasNext={hasNext}
              onPageChange={handlePageChange}
            />
          )}
        </div>
      ) : (
        <>
          <div className={gridClass}>
            {albums.map((album) => (
              <ComicCard key={album.album_id} album={album} />
            ))}
          </div>
          {(page > 1 || (pageCount && pageCount > 1) || hasNext) && (
            <PaginationBar
              page={page}
              pageCount={pageCount}
              hasNext={hasNext}
              onPageChange={handlePageChange}
            />
          )}
        </>
      )}
    </div>
  );
}
