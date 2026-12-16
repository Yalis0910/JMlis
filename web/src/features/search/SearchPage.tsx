import React, { useEffect, useMemo, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { AlertCircle, Search, Sparkles, X } from 'lucide-react';
import { api } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { ComicCard } from '../../components/liquid/ComicCard';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { PaginationBar, PillSelect, SegmentedControl, SkeletonCardGrid } from '../../components/liquid/LiquidControls';
import { extractHotTags, localizeCategoryLabel, localizeSubCategoryLabel, resolveCategories, resolveSubCategories } from '../../utils/categories';
import { filterBlockedAlbums } from '../../utils/filter';
import { useComicGrid } from '../../utils/grid';
import { lookupComicById } from '../../utils/albumJump';
import { useI18n } from '../../i18n/useI18n';

export function SearchPage() {
  const navigate = useNavigate();
  const { language, convertRemote, t, td } = useI18n();
  const { gridClass } = useComicGrid();
  const queryClient = useQueryClient();
  const [params, setParams] = useSearchParams();
  const initialQ = params.get('q') || '';
  const initialType = params.get('type') || 'all';
  const [lookingUpId, setLookingUpId] = useState(false);

  const [input, setInput] = useState(initialQ);
  const [searchType, setSearchType] = useState(initialType);
  const [orderBy, setOrderBy] = useState(params.get('order') || 'mr');
  const [timeRange, setTimeRange] = useState(params.get('time') || 'a');
  const [category, setCategory] = useState(params.get('cat') || '0');
  const [subCategory, setSubCategory] = useState(params.get('sub') || '');
  const { recentSearches, quickTags, blockedTags, addRecentSearch, removeRecentSearch, clearRecentSearches } = useAppStore();

  useEffect(() => {
    setInput(params.get('q') || '');
    setSearchType(params.get('type') || 'all');
    setOrderBy(params.get('order') || 'mr');
    setTimeRange(params.get('time') || 'a');
    setCategory(params.get('cat') || '0');
    setSubCategory(params.get('sub') || '');
  }, [params]);

  const queryText = params.get('q') || '';
  const page = Number(params.get('page') || 1);
  const missingId = params.get('missing') || '';

  const categoriesMetaQuery = useQuery({
    queryKey: ['categoriesMeta'],
    queryFn: api.getCategoriesMeta,
    staleTime: 30 * 60 * 1000,
  });

  const categories = useMemo(
    () => resolveCategories(categoriesMetaQuery.data).filter((c) => c.value !== '禁漫漢化組'),
    [categoriesMetaQuery.data]
  );

  const subCategories = useMemo(
    () => resolveSubCategories(categoriesMetaQuery.data, category),
    [categoriesMetaQuery.data, category]
  );

  const mergedHotTags = useMemo(() => {
    const official = extractHotTags(categoriesMetaQuery.data, 16);
    const seen = new Set<string>();
    const out: string[] = [];
    for (const t of [...official, ...quickTags]) {
      if (!seen.has(t)) {
        seen.add(t);
        out.push(t);
      }
    }
    return out;
  }, [categoriesMetaQuery.data, quickTags]);

  const { data, isLoading, error } = useQuery({
    queryKey: ['search', queryText, searchType, page, orderBy, timeRange, category, subCategory],
    queryFn: () =>
      api.search({
        q: queryText,
        type: searchType,
        page,
        order_by: orderBy,
        time: timeRange,
        category,
        sub_category: subCategory || undefined,
      }),
    enabled: !!queryText.trim(),
  });

  const updateParams = (overrides: Record<string, string | undefined>) => {
    const next: Record<string, string> = {
      q: overrides.q ?? queryText,
      type: overrides.type ?? searchType,
      page: overrides.page ?? '1',
      order: overrides.order ?? orderBy,
      time: overrides.time ?? timeRange,
      cat: overrides.cat ?? category,
    };
    const nextSub = overrides.sub ?? subCategory;
    if (nextSub) next.sub = nextSub;
    if (overrides.missing) next.missing = overrides.missing;
    setParams(next);
  };

  const submitSearch = async (q: string, nextType = searchType) => {
    const clean = q.trim();
    if (!clean || lookingUpId) return;
    addRecentSearch(clean);
    if (nextType === 'all') {
      setLookingUpId(true);
      try {
        const res = await lookupComicById(clean, queryClient);
        if (res.matched) {
          if (res.found) {
            navigate(`/album/${res.albumId}`);
            return;
          }
          if (res.notFound) {
            updateParams({ q: clean, type: nextType, page: '1', missing: res.albumId });
            return;
          }
        }
      } finally {
        setLookingUpId(false);
      }
    }
    updateParams({ q: clean, type: nextType, page: '1', missing: undefined });
  };

  const directIdMatch = (input || queryText).trim().match(/^(?:jm)?(\d{4,8})$/i);

  return (
    <div className="space-y-7">
      <div>
        <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
          {t('search.eyebrow')}
        </p>
        <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
          {t('search.title')}
        </h1>
      </div>

      {/* Glass Search Field */}
      <form
        onSubmit={(e) => {
          e.preventDefault();
          submitSearch(input);
        }}
      >
        <LiquidGlass variant="tinted" radius={999} className="p-1.5">
          <div className="flex items-center gap-2 pl-3.5 pr-1">
            <Search className="w-4.5 h-4.5 shrink-0" style={{ color: 'var(--liquid-muted)' }} />
            <input
              type="search"
              value={input}
              onChange={(e) => setInput(e.target.value)}
              placeholder={t('search.placeholder')}
              className="flex-1 min-h-[44px] bg-transparent text-[15px] outline-none"
              style={{ color: 'var(--liquid-ink)' }}
            />
            {directIdMatch && (
              <button
                type="button"
                onClick={() => navigate(`/album/${directIdMatch[1]}`)}
                className="min-h-[38px] px-4 rounded-full text-[13px] font-semibold cursor-pointer liquid-tactile shrink-0"
                style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
              >
                {t('search.directId', { id: directIdMatch[1] })}
              </button>
            )}
            <button
              type="submit"
              disabled={lookingUpId}
              className="min-h-[42px] px-6 rounded-full text-[14px] font-semibold text-white cursor-pointer disabled:opacity-70 liquid-tactile liquid-focus-ring"
              style={{ backgroundColor: 'var(--liquid-scene)' }}
            >
              {lookingUpId ? t('home.searching') : t('nav.search')}
            </button>
          </div>
        </LiquidGlass>
      </form>

      {/* L2 筛选层：类型 / 排序 / 时间 / 分类 / 条件子分类 */}
      <LiquidGlass variant="tinted" radius={24} className="p-4 space-y-3">
        <div className="flex flex-wrap items-center gap-3">
          <SegmentedControl
            value={searchType}
            onChange={(v) => {
              setSearchType(v);
              if (queryText) updateParams({ type: v, page: '1' });
            }}
            options={[
              { value: 'all', label: t('search.type.all') },
              { value: 'author', label: t('search.type.author') },
              { value: 'tag', label: t('search.type.tag') },
              { value: 'work', label: t('search.type.work') },
              { value: 'actor', label: t('search.type.actor') },
            ]}
          />
          <SegmentedControl
            value={orderBy}
            onChange={(v) => {
              setOrderBy(v);
              if (queryText) updateParams({ order: v, page: '1' });
            }}
            options={[
              { value: 'mr', label: t('search.order.mr') },
              { value: 'mv', label: t('search.order.mv') },
              { value: 'tf', label: t('search.order.tf') },
              { value: 'mp', label: t('search.order.mp') },
              { value: 'tr', label: t('search.order.tr') },
              { value: 'md', label: t('search.order.md') },
            ]}
          />
          <PillSelect
            value={timeRange}
            onChange={(v) => {
              setTimeRange(v);
              if (queryText) updateParams({ time: v, page: '1' });
            }}
            options={[
              { value: 'a', label: t('search.time.all') },
              { value: 't', label: t('explore.time.t') },
              { value: 'w', label: t('explore.time.w') },
              { value: 'm', label: t('explore.time.m') },
            ]}
          />
        </div>

        <div className="flex items-center gap-1.5 overflow-x-auto no-scrollbar">
          {categories.map((c) => {
            const active = category === c.value;
            return (
              <button
                key={c.value}
                type="button"
                onClick={() => {
                  setCategory(c.value);
                  setSubCategory('');
                  if (queryText) updateParams({ cat: c.value, sub: '', page: '1' });
                }}
                className="min-h-[34px] px-3.5 py-1 rounded-full text-[12.5px] font-medium cursor-pointer shrink-0 liquid-tactile"
                style={{
                  backgroundColor: active ? 'var(--liquid-scene)' : 'var(--liquid-solid)',
                  color: active ? '#ffffff' : 'var(--liquid-ink)',
                  border: active ? '1px solid transparent' : '1px solid var(--liquid-separator)',
                }}
              >
                {localizeCategoryLabel(c.value, c.label, language, convertRemote)}
              </button>
            );
          })}
        </div>

        {subCategories.length > 0 && (
          <div className="flex items-center gap-1.5 overflow-x-auto no-scrollbar pt-0.5">
            <span className="text-[11.5px] font-semibold pr-1 shrink-0" style={{ color: 'var(--liquid-muted)' }}>
              {t('explore.subCategories')}
            </span>
            <button
              type="button"
              onClick={() => {
                setSubCategory('');
                if (queryText) updateParams({ sub: '', page: '1' });
              }}
              className="min-h-[30px] px-3 py-1 rounded-full text-[12px] font-medium cursor-pointer shrink-0"
              style={{
                backgroundColor: subCategory === '' ? 'var(--liquid-focus-soft)' : 'var(--liquid-fill-soft)',
                color: subCategory === '' ? 'var(--liquid-accent)' : 'var(--liquid-muted)',
              }}
            >
              {t('common.all')}
            </button>
            {subCategories.map((sc) => {
              const active = subCategory === sc.slug;
              return (
                <button
                  key={sc.slug}
                  type="button"
                  onClick={() => {
                    setSubCategory(sc.slug);
                    if (queryText) updateParams({ sub: sc.slug, page: '1' });
                  }}
                  className="min-h-[30px] px-3 py-1 rounded-full text-[12px] font-medium cursor-pointer shrink-0"
                  style={{
                    backgroundColor: active ? 'var(--liquid-focus-soft)' : 'var(--liquid-fill-soft)',
                    color: active ? 'var(--liquid-accent)' : 'var(--liquid-muted)',
                  }}
                >
                  {localizeSubCategoryLabel(sc.slug, sc.name, language, convertRemote)}
                </button>
              );
            })}
          </div>
        )}
      </LiquidGlass>

      {!queryText && (
        <div className="grid gap-5 md:grid-cols-2">
          {recentSearches.length > 0 && (
            <section className="liquid-solid-card p-6 space-y-3.5">
              <div className="flex items-center justify-between">
                <h2 className="text-[16px] font-semibold">{t('nav.recentSearches')}</h2>
                <button
                  type="button"
                  onClick={clearRecentSearches}
                  className="text-[12.5px] font-medium cursor-pointer"
                  style={{ color: 'var(--liquid-accent)' }}
                >
                  {t('common.clear')}
                </button>
              </div>
              <div className="flex flex-wrap gap-2">
                {recentSearches.map((item) => (
                  <div
                    key={item}
                    className="inline-flex items-center gap-1.5 pl-3.5 pr-2.5 py-1.5 rounded-full text-[13px]"
                    style={{
                      backgroundColor: 'var(--liquid-fill-soft)',
                      border: '1px solid var(--liquid-separator)',
                    }}
                  >
                    <button type="button" onClick={() => submitSearch(item)} className="cursor-pointer font-medium">
                      {item}
                    </button>
                    <button
                      type="button"
                      onClick={() => removeRecentSearch(item)}
                      className="opacity-60 hover:opacity-100 cursor-pointer"
                    >
                      <X className="w-3.5 h-3.5" />
                    </button>
                  </div>
                ))}
              </div>
            </section>
          )}

          <section className="liquid-solid-card p-6 space-y-3.5">
            <div className="flex items-center gap-1.5">
              <Sparkles className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />
              <h2 className="text-[16px] font-semibold">{t('search.hotAndTips')}</h2>
            </div>
            <div className="flex flex-wrap gap-2">
              {mergedHotTags.map((tag) => (
                <button
                  key={tag}
                  type="button"
                  onClick={() => submitSearch(tag, 'tag')}
                  className="min-h-[34px] px-3.5 py-1 rounded-full text-[12.5px] font-medium cursor-pointer liquid-tactile"
                  style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                >
                  #{td(tag)}
                </button>
              ))}
            </div>
            <p className="text-[12.5px] leading-relaxed" style={{ color: 'var(--liquid-muted)' }}>
              {t('search.tipsBeforeCode')}{' '}
              <code className="px-1.5 py-0.5 rounded bg-black/5 dark:bg-white/10">{t('search.tipsCode')}</code> {t('search.tipsAfterCode')}
            </p>
          </section>
        </div>
      )}

      {missingId && (
        <div
          className="liquid-solid-card px-4 py-3.5 flex items-center gap-2.5 text-[13.5px]"
          style={{
            borderColor: 'var(--liquid-warning)',
            backgroundColor: 'rgba(181, 117, 28, 0.08)',
            color: 'var(--liquid-ink)',
          }}
        >
          <AlertCircle className="w-4 h-4 shrink-0" style={{ color: 'var(--liquid-warning)' }} />
          <span>
            {t('search.missingIdPrefix')} <strong className="font-semibold tabular-nums">JM{missingId}</strong> {t('search.missingIdSuffix')}
          </span>
        </div>
      )}

      {isLoading && <SkeletonCardGrid count={10} />}

      {error && (
        <div className="liquid-solid-card p-8 text-center space-y-3">
          <p className="text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
            {t('search.failed', { msg: (error as Error).message })}
          </p>
          <button
            type="button"
            onClick={() => updateParams({ page: String(page) })}
            className="min-h-[38px] px-5 py-1.5 rounded-full text-[13px] font-semibold text-white cursor-pointer liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            {t('search.retry')}
          </button>
        </div>
      )}

      {data && (() => {
        const { visible: filteredAlbums, hiddenCount } = filterBlockedAlbums(data.albums, blockedTags);
        return (
          <>
            <div className="text-[13px] font-medium" style={{ color: 'var(--liquid-muted)' }}>
              {t('search.foundBefore')} <span className="tabular-nums font-semibold" style={{ color: 'var(--liquid-ink)' }}>{data.total}</span> {t('search.foundAfter')}
              {hiddenCount > 0 && <span className="ml-2">{t('search.hiddenSuffix', { count: hiddenCount })}</span>}
            </div>
            {filteredAlbums.length === 0 ? (
              <div className="liquid-solid-card p-10 text-center space-y-2">
                <p className="text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
                  {hiddenCount > 0
                    ? t('search.allHidden', { count: hiddenCount })
                    : queryText.trim().length === 1 && searchType !== 'author'
                      ? t('search.shortQueryEmpty')
                      : t('search.emptyResult')}
                </p>
              </div>
            ) : (
              <div className={gridClass}>
                {filteredAlbums.map((a) => (
                  <ComicCard key={a.album_id} album={a} />
                ))}
              </div>
            )}
            {data.page_count > 1 && (
              <PaginationBar
                page={page}
                pageCount={data.page_count}
                onPageChange={(nextPage) => updateParams({ page: String(nextPage) })}
              />
            )}
          </>
        );
      })()}
    </div>
  );
}
