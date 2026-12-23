import React, { useMemo, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { useQuery } from '@tanstack/react-query';
import { BookText, ChevronDown, ChevronUp, Palette, Tags } from 'lucide-react';
import { api } from '../../api/client';
import { ComicCard } from '../../components/liquid/ComicCard';
import { CommentCard } from '../../components/liquid/CommentCard';
import { FavoriteTagsPanel } from '../../components/liquid/FavoriteTagsPanel';
import { LiquidGlassDock, EditorialTabBar, PaginationBar, PillSelect, SkeletonCardGrid, SlidingRail, SoftTag, SoftTagRow } from '../../components/liquid/LiquidControls';
import {
  extractCategoryBlocks,
  localizeCategoryLabel,
  localizeSubCategoryLabel,
  resolveCategories,
  resolveSubCategories,
} from '../../utils/categories';
import { useEnrichedBlockedAlbums } from '../../hooks/useBlockedTagEnrichment';
import { readSwrCache, writeSwrCache } from '../../utils/swrCache';
import { useComicGrid } from '../../utils/grid';
import { useI18n } from '../../i18n/useI18n';

type ExploreTab = 'ranking' | 'filter' | 'week' | 'forum';
type RankType = 'day' | 'week' | 'month' | 'all' | 'likes' | 'latest';

const VALID_TABS = new Set<ExploreTab>(['ranking', 'filter', 'week', 'forum']);
const VALID_RANKS = new Set<RankType>(['day', 'week', 'month', 'all', 'likes', 'latest']);

export function ExplorePage() {
  const navigate = useNavigate();
  const [params, setParams] = useSearchParams();
  const { language, convertRemote, t, td } = useI18n();
  const { gridClass } = useComicGrid();

  const rawTab = params.get('tab') as ExploreTab | null;
  const tab: ExploreTab = rawTab && VALID_TABS.has(rawTab) ? rawTab : 'ranking';
  const rawRank = params.get('rank') as RankType | null;
  const rankType: RankType = rawRank && VALID_RANKS.has(rawRank) ? rawRank : 'latest';
  const category = params.get('cat') || '0';
  const subCategory = params.get('sub') || '';
  const orderBy = params.get('order') || 'mv';
  const timeRange = params.get('time') || 'a';
  const rawPage = Number(params.get('page') || 1);
  const page = Number.isFinite(rawPage) && rawPage >= 1 ? Math.floor(rawPage) : 1;
  const weekCatId = params.get('weekCat') || '';
  const weekTypeId = params.get('weekType') || 'manga';

  const updateParams = (patch: Record<string, string | number | undefined>) => {
    const next = new URLSearchParams(params);
    for (const [k, v] of Object.entries(patch)) {
      if (v === undefined || v === '' || (k === 'page' && Number(v) <= 1)) {
        next.delete(k);
      } else {
        next.set(k, String(v));
      }
    }
    setParams(next, { replace: true });
  };

  const categoriesMetaQuery = useQuery({
    queryKey: ['categoriesMeta'],
    queryFn: async () => {
      const res = await api.getCategoriesMeta();
      writeSwrCache('categories_meta', res);
      return res;
    },
    initialData: () => readSwrCache<Awaited<ReturnType<typeof api.getCategoriesMeta>>>('categories_meta'),
    initialDataUpdatedAt: 0,
    staleTime: 30 * 60 * 1000,
  });

  const categories = useMemo(
    () => resolveCategories(categoriesMetaQuery.data),
    [categoriesMetaQuery.data]
  );

  const subCategories = useMemo(
    () => resolveSubCategories(categoriesMetaQuery.data, category),
    [categoriesMetaQuery.data, category]
  );

  const tagBlocks = useMemo(
    () => extractCategoryBlocks(categoriesMetaQuery.data),
    [categoriesMetaQuery.data]
  );
  const [blocksExpanded, setBlocksExpanded] = useState(false);

  const rankQuery = useQuery({
    queryKey: ['ranking', rankType, page, category],
    queryFn: () => api.getRanking(rankType, page, category),
    enabled: tab === 'ranking',
  });

  const filterQuery = useQuery({
    queryKey: ['categoryFilter', page, timeRange, orderBy, category, subCategory],
    queryFn: () =>
      api.getCategoryFilter({
        page,
        time: timeRange,
        order_by: orderBy,
        category,
        sub_category: subCategory || undefined,
      }),
    enabled: tab === 'filter',
  });

  const weekMetaQuery = useQuery({
    queryKey: ['weekMeta'],
    queryFn: api.getWeekMeta,
    enabled: tab === 'week',
  });

  const activeWeekId = weekCatId || weekMetaQuery.data?.categories?.[0]?.id || '';
  const weekListQuery = useQuery({
    queryKey: ['weekFilter', activeWeekId, weekTypeId],
    queryFn: () => api.getWeekFilter(activeWeekId, weekTypeId),
    enabled: tab === 'week' && !!activeWeekId,
  });

  const forumQuery = useQuery({
    queryKey: ['forumComments', page],
    queryFn: () => api.getForum(page),
    enabled: tab === 'forum',
  });

  const activeData = tab === 'ranking' ? rankQuery.data : tab === 'filter' ? filterQuery.data : undefined;
  const isLoading =
    tab === 'ranking'
      ? rankQuery.isLoading
      : tab === 'filter'
        ? filterQuery.isLoading
        : tab === 'week'
          ? weekMetaQuery.isLoading || weekListQuery.isLoading
          : forumQuery.isLoading;
  const error =
    tab === 'ranking'
      ? rankQuery.error
      : tab === 'filter'
        ? filterQuery.error
        : tab === 'week'
          ? weekMetaQuery.error || weekListQuery.error
          : forumQuery.error;

  const refetchActive = () => {
    if (tab === 'ranking') rankQuery.refetch();
    else if (tab === 'filter') filterQuery.refetch();
    else if (tab === 'week') {
      if (weekMetaQuery.error) weekMetaQuery.refetch();
      else weekListQuery.refetch();
    } else forumQuery.refetch();
  };

  const rawAlbums = tab === 'week' ? weekListQuery.data?.albums || [] : activeData?.albums || [];
  const pageSize = activeData?.page_size || 40;
  const htmlHint = useMemo(() => {
    if (tab === 'ranking') {
      return { kind: 'ranking', ranking_type: rankType, category, page, page_size: pageSize };
    }
    if (tab === 'filter') {
      return {
        kind: 'filter',
        category,
        sub_category: subCategory || undefined,
        order_by: orderBy,
        time_range: timeRange,
        page,
        page_size: pageSize,
      };
    }
    return undefined;
  }, [tab, rankType, category, subCategory, orderBy, timeRange, page, pageSize]);
  const { visible: albums, hiddenCount } = useEnrichedBlockedAlbums(rawAlbums, {
    htmlHint,
    enabled: tab !== 'forum',
  });

  const handleSelectCategory = (nextCat: string) => {
    updateParams({ cat: nextCat === '0' ? undefined : nextCat, sub: undefined, page: 1 });
  };

  return (
    <div className="space-y-5">
      <div className="flex flex-col sm:flex-row sm:items-end sm:justify-between gap-4">
        <div>
          <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
            {t('explore.eyebrow')}
          </p>
          <div className="flex flex-wrap items-center gap-3">
            <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
              {t('explore.title')}
            </h1>
            <button
              type="button"
              onClick={() => navigate('/novels')}
              className="md:hidden min-h-[32px] px-3 py-1 rounded-full inline-flex items-center gap-1.5 text-[12px] font-semibold cursor-pointer liquid-tactile"
              style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
            >
              <BookText className="w-3.5 h-3.5" />
              {t('nav.novels')}
            </button>
            <button
              type="button"
              onClick={() => navigate('/creators')}
              className="md:hidden min-h-[32px] px-3 py-1 rounded-full inline-flex items-center gap-1.5 text-[12px] font-semibold cursor-pointer liquid-tactile"
              style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
            >
              <Palette className="w-3.5 h-3.5" />
              {t('nav.creators')}
            </button>
          </div>
        </div>
        <EditorialTabBar
          value={tab}
          onChange={(v) => updateParams({ tab: v, page: 1 })}
          options={[
            { value: 'ranking', label: t('explore.tab.ranking') },
            { value: 'filter', label: t('explore.tab.filter') },
            { value: 'week', label: t('explore.tab.week') },
            { value: 'forum', label: t('explore.tab.forum') },
          ]}
        />
      </div>

      {/* 我的收藏标签 + 分类标签区块（合并为单张轻量化卡片） */}
      <FavoriteTagsPanel
        collapsible
        compact
        headerAccessory={
          tagBlocks.length > 0 && (tab === 'ranking' || tab === 'filter') ? (
            <button
              type="button"
              onClick={() => setBlocksExpanded((v) => !v)}
              className="min-h-[30px] px-2.5 rounded-full inline-flex items-center gap-1 text-[12px] font-medium cursor-pointer liquid-tactile"
              style={{
                backgroundColor: blocksExpanded ? 'var(--liquid-focus-soft)' : 'var(--liquid-fill-soft)',
                color: blocksExpanded ? 'var(--liquid-accent)' : 'var(--liquid-ink)',
              }}
              aria-expanded={blocksExpanded}
            >
              <Tags className="w-3.5 h-3.5" style={{ color: 'var(--liquid-accent)' }} />
              <span>{t('explore.tagBlocks')}</span>
              <span className="tabular-nums opacity-70">({tagBlocks.length})</span>
              {blocksExpanded ? <ChevronUp className="w-3.5 h-3.5" /> : <ChevronDown className="w-3.5 h-3.5" />}
            </button>
          ) : undefined
        }
        footerContent={
          blocksExpanded && tagBlocks.length > 0 && (tab === 'ranking' || tab === 'filter') ? (
            <div className="space-y-3 pt-3 border-t" style={{ borderColor: 'var(--liquid-separator)' }}>
              {tagBlocks.map((block, idx) => (
                <div key={`${block.title || 'block'}-${idx}`} className="space-y-1.5">
                  <div className="text-[11.5px] font-semibold" style={{ color: 'var(--liquid-muted)' }}>
                    {block.title ? td(block.title) : t('explore.tagBlocksDefault')}
                  </div>
                  <div className="flex flex-wrap gap-1.5">
                    {block.tags.map((tag) => (
                      <button
                        key={`${idx}-${tag}`}
                        type="button"
                        onClick={() => navigate(`/search?q=${encodeURIComponent(tag)}`)}
                        className="min-h-[28px] px-2.5 py-0.5 rounded-full text-[12px] font-medium cursor-pointer liquid-tactile"
                        style={{
                          backgroundColor: 'var(--liquid-fill-soft)',
                          border: '1px solid var(--liquid-separator)',
                          color: 'var(--liquid-ink)',
                        }}
                      >
                        #{td(tag)}
                      </button>
                    ))}
                  </div>
                </div>
              ))}
            </div>
          ) : undefined
        }
      />

      {/* L2 Tinted Glass Dock 筛选控制舱 */}
      {tab === 'ranking' && (
        <LiquidGlassDock
          rows={[
            <SlidingRail
              key="rank"
              value={rankType}
              onChange={(v) => updateParams({ rank: v, page: 1 })}
              options={[
                { value: 'latest', label: t('explore.rank.latest') },
                { value: 'likes', label: t('explore.rank.likes') },
                { value: 'day', label: t('explore.rank.day') },
                { value: 'week', label: t('explore.rank.week') },
                { value: 'month', label: t('explore.rank.month') },
                { value: 'all', label: t('explore.rank.all') },
              ]}
            />,
            <SoftTagRow key="cats">
              {categories.map((c) => {
                const label = localizeCategoryLabel(c.value, c.label, language, convertRemote);
                return (
                  <SoftTag
                    key={c.value}
                    label={label}
                    active={category === c.value}
                    onClick={() => handleSelectCategory(c.value)}
                  />
                );
              })}
            </SoftTagRow>,
          ]}
        />
      )}

      {tab === 'filter' && (
        <LiquidGlassDock
          rows={[
            <SlidingRail
              key="order"
              value={orderBy}
              onChange={(v) => updateParams({ order: v, page: 1 })}
              options={[
                { value: 'mv', label: t('explore.order.mv') },
                { value: 'tf', label: t('explore.order.tf') },
                { value: 'mr', label: t('explore.order.mr') },
                { value: 'mp', label: t('explore.order.mp') },
                { value: 'tr', label: t('explore.order.tr') },
                { value: 'md', label: t('explore.order.md') },
              ]}
            />,
            <SoftTagRow key="time-cat">
              {[
                { value: 'a', label: t('explore.time.a') },
                { value: 't', label: t('explore.time.t') },
                { value: 'w', label: t('explore.time.w') },
                { value: 'm', label: t('explore.time.m') },
              ].map((tm) => (
                <SoftTag
                  key={tm.value}
                  compact
                  label={tm.label}
                  active={timeRange === tm.value}
                  onClick={() => updateParams({ time: tm.value, page: 1 })}
                />
              ))}
              <span
                aria-hidden="true"
                className="w-px h-3.5 mx-1.5 shrink-0"
                style={{ backgroundColor: 'var(--liquid-separator)' }}
              />
              {categories.map((c) => (
                <SoftTag
                  key={c.value}
                  label={localizeCategoryLabel(c.value, c.label, language, convertRemote)}
                  active={category === c.value}
                  onClick={() => handleSelectCategory(c.value)}
                />
              ))}
            </SoftTagRow>,
            subCategories.length > 0 && (
              <SoftTagRow key="subcats">
                <span className="text-[11.5px] font-semibold pr-1 shrink-0" style={{ color: 'var(--liquid-muted)' }}>
                  {t('explore.subCategories')}
                </span>
                <SoftTag
                  compact
                  label={t('common.all')}
                  active={subCategory === ''}
                  onClick={() => updateParams({ sub: undefined, page: 1 })}
                />
                {subCategories.map((sc) => (
                  <SoftTag
                    key={sc.slug}
                    compact
                    label={localizeSubCategoryLabel(sc.slug, sc.name, language, convertRemote)}
                    active={subCategory === sc.slug}
                    onClick={() => updateParams({ sub: sc.slug, page: 1 })}
                  />
                ))}
              </SoftTagRow>
            ),
          ]}
        />
      )}

      {tab === 'week' && weekMetaQuery.data && (
        <LiquidGlassDock
          rows={[
            <div key="week-controls" className="flex flex-wrap items-center gap-3">
              <PillSelect
                value={activeWeekId}
                onChange={(v) => updateParams({ weekCat: v })}
                options={weekMetaQuery.data.categories.map((c) => ({
                  value: c.id,
                  label: c.title ? td(c.title) : c.time ? td(c.time) : t('explore.weekIssue', { id: c.id }),
                }))}
              />
              <div className="min-w-0 flex-1">
                <SlidingRail
                  value={weekTypeId}
                  onChange={(v) => updateParams({ weekType: v })}
                  options={
                    weekMetaQuery.data.types.length > 0
                      ? weekMetaQuery.data.types.map((tItem) => ({
                          value: tItem.id,
                          label:
                            tItem.id === 'hanman'
                              ? localizeCategoryLabel('hanman', '韩漫', language, convertRemote)
                              : tItem.title
                                ? td(tItem.title)
                                : tItem.id,
                        }))
                      : [{ value: 'manga', label: t('explore.mangaDefault') }]
                  }
                />
              </div>
            </div>,
          ]}
        />
      )}

      {isLoading ? (
        <SkeletonCardGrid count={10} />
      ) : error ? (
        <div className="liquid-solid-card p-8 text-center space-y-3">
          <p className="text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
            {t('common.loadFailed', { msg: (error as Error).message })}
          </p>
          <button
            type="button"
            onClick={refetchActive}
            className="min-h-[40px] px-5 py-2 rounded-full text-[13.5px] font-semibold text-white cursor-pointer liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            {t('common.reload')}
          </button>
        </div>
      ) : tab === 'forum' ? (
        <>
          <div className="grid gap-4 md:grid-cols-2">
            {(forumQuery.data?.comments || []).map((c) => (
              <CommentCard
                key={c.cid}
                item={c}
                onOpenAlbum={(aid) => navigate(`/album/${aid}`)}
              />
            ))}
          </div>
          {(forumQuery.data?.comments?.length || 0) === 0 && (
            <div className="liquid-solid-card p-8 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
              {t('explore.emptyForum')}
            </div>
          )}
          {(forumQuery.data?.page_count || 0) > 1 && (
            <PaginationBar
              page={page}
              pageCount={forumQuery.data?.page_count}
              onPageChange={(nextPage) => updateParams({ page: nextPage })}
            />
          )}
        </>
      ) : (
        <>
          {hiddenCount > 0 && (
            <div className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
              {t('explore.hiddenCount', { count: hiddenCount })}
            </div>
          )}
          {albums.length === 0 ? (
            <div className="liquid-solid-card p-10 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
              {hiddenCount > 0
                ? t('explore.allHiddenOnPage', { count: hiddenCount })
                : tab === 'ranking' &&
                    category === 'another_cosplay' &&
                    ['day', 'week', 'month'].includes(rankType)
                  ? t('explore.cosplayTimeEmpty')
                  : t('explore.emptyAlbums')}
            </div>
          ) : (
            <div className={gridClass}>
              {albums.map((a, idx) => (
                <ComicCard
                  key={a.album_id}
                  album={a}
                  rank={tab === 'ranking' ? (page - 1) * pageSize + idx + 1 : undefined}
                />
              ))}
            </div>
          )}

          {tab !== 'week' && activeData && activeData.page_count > 1 && (
            <PaginationBar page={page} pageCount={activeData.page_count} onPageChange={(nextPage) => updateParams({ page: nextPage })} />
          )}
        </>
      )}
    </div>
  );
}
