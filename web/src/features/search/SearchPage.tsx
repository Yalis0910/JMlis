import React, { useEffect, useMemo, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { AlertCircle, Search, Sparkles, X } from 'lucide-react';
import { api } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { ComicCard } from '../../components/liquid/ComicCard';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { PaginationBar, PillSelect, SegmentedControl, SkeletonCardGrid } from '../../components/liquid/LiquidControls';
import { extractHotTags, resolveCategories, resolveSubCategories } from '../../utils/categories';
import { filterBlockedAlbums } from '../../utils/filter';
import { lookupComicById } from '../../utils/albumJump';

export function SearchPage() {
  const navigate = useNavigate();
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
    () => resolveCategories(categoriesMetaQuery.data),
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
          SEARCH · JMLIS
        </p>
        <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
          全站搜索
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
              placeholder="关键词、JM 车号、+包含 -排除..."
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
                直达 JM{directIdMatch[1]} →
              </button>
            )}
            <button
              type="submit"
              disabled={lookingUpId}
              className="min-h-[42px] px-6 rounded-full text-[14px] font-semibold text-white cursor-pointer disabled:opacity-70 liquid-tactile liquid-focus-ring"
              style={{ backgroundColor: 'var(--liquid-scene)' }}
            >
              {lookingUpId ? '跳查中...' : '搜索'}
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
              { value: 'all', label: '全部' },
              { value: 'author', label: '作者' },
              { value: 'tag', label: '标签' },
              { value: 'work', label: '作品' },
              { value: 'actor', label: '角色' },
            ]}
          />
          <SegmentedControl
            value={orderBy}
            onChange={(v) => {
              setOrderBy(v);
              if (queryText) updateParams({ order: v, page: '1' });
            }}
            options={[
              { value: 'mr', label: '最新' },
              { value: 'mv', label: '观看' },
              { value: 'tf', label: '点赞' },
              { value: 'mp', label: '页数' },
              { value: 'tr', label: '评分' },
              { value: 'md', label: '评论' },
            ]}
          />
          <PillSelect
            value={timeRange}
            onChange={(v) => {
              setTimeRange(v);
              if (queryText) updateParams({ time: v, page: '1' });
            }}
            options={[
              { value: 'a', label: '全部时间' },
              { value: 't', label: '今天' },
              { value: 'w', label: '本周' },
              { value: 'm', label: '本月' },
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
                {c.label}
              </button>
            );
          })}
        </div>

        {subCategories.length > 0 && (
          <div className="flex items-center gap-1.5 overflow-x-auto no-scrollbar pt-0.5">
            <span className="text-[11.5px] font-semibold pr-1 shrink-0" style={{ color: 'var(--liquid-muted)' }}>
              子分类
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
              全部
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
                  {sc.name}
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
                <h2 className="text-[16px] font-semibold">最近搜索</h2>
                <button
                  type="button"
                  onClick={clearRecentSearches}
                  className="text-[12.5px] font-medium cursor-pointer"
                  style={{ color: 'var(--liquid-accent)' }}
                >
                  清空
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
              <h2 className="text-[16px] font-semibold">热门标签与搜索技巧</h2>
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
                  #{tag}
                </button>
              ))}
            </div>
            <p className="text-[12.5px] leading-relaxed" style={{ color: 'var(--liquid-muted)' }}>
              提示：支持直接输入 JM 数字车号跳转；使用{' '}
              <code className="px-1.5 py-0.5 rounded bg-black/5 dark:bg-white/10">+标签 -排除词</code> 可精确组合检索。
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
            未找到车号 <strong className="font-semibold tabular-nums">JM{missingId}</strong> 对应的漫画，已为你展示关键词搜索结果。
          </span>
        </div>
      )}

      {isLoading && <SkeletonCardGrid count={10} />}

      {error && (
        <div className="liquid-solid-card p-8 text-center space-y-3">
          <p className="text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
            搜索失败：{(error as Error).message}
          </p>
          <button
            type="button"
            onClick={() => updateParams({ page: String(page) })}
            className="min-h-[38px] px-5 py-1.5 rounded-full text-[13px] font-semibold text-white cursor-pointer liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            重新搜索
          </button>
        </div>
      )}

      {data && (() => {
        const { visible: filteredAlbums, hiddenCount } = filterBlockedAlbums(data.albums, blockedTags);
        return (
          <>
            <div className="text-[13px] font-medium" style={{ color: 'var(--liquid-muted)' }}>
              共找到 <span className="tabular-nums font-semibold" style={{ color: 'var(--liquid-ink)' }}>{data.total}</span> 条结果
              {hiddenCount > 0 && <span className="ml-2">（已屏蔽 {hiddenCount} 条）</span>}
            </div>
            {filteredAlbums.length === 0 ? (
              <div className="liquid-solid-card p-10 text-center space-y-2">
                <p className="text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
                  {hiddenCount > 0 ? `本页 ${hiddenCount} 条结果均已被屏蔽词过滤` : '未找到匹配的作品，可尝试换个关键词或调整筛选条件'}
                </p>
              </div>
            ) : (
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-4 sm:gap-5">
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
