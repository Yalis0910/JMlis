import React, { useEffect, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { useQuery } from '@tanstack/react-query';
import { Search, X } from 'lucide-react';
import { api } from '../../api/client';
import { useI18n } from '../../i18n/useI18n';
import { useComicGrid } from '../../utils/grid';
import { useAppStore } from '../../stores/useAppStore';
import { NovelCard } from '../../components/liquid/NovelCard';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import {
  LiquidGlassDock,
  PaginationBar,
  SkeletonCardGrid,
  SlidingRail,
} from '../../components/liquid/LiquidControls';
import { filterBlockedNovels } from '../../utils/filter';

export function NovelsPage() {
  const { t } = useI18n();
  const { gridClass } = useComicGrid();
  const [params, setParams] = useSearchParams();

  const order = params.get('order') || 'mr';
  const q = params.get('q') || '';
  const page = Math.max(1, Number(params.get('page') || 1) || 1);

  const [input, setInput] = useState(q);

  useEffect(() => {
    setInput(q);
  }, [q]);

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

  const listQuery = useQuery({
    queryKey: ['novels', q ? 'search' : 'list', q || order, page],
    queryFn: () => (q.trim() ? api.searchNovels(q.trim(), page) : api.getNovelList(order, page)),
  });

  const blockedTags = useAppStore((s) => s.blockedTags);
  const rawNovels = listQuery.data?.novels || [];
  const { visible: novels, hiddenCount } = React.useMemo(
    () => filterBlockedNovels(rawNovels, blockedTags),
    [rawNovels, blockedTags]
  );
  const isLoading = listQuery.isLoading;
  const error = listQuery.error;

  return (
    <div className="space-y-6">
      <div className="flex flex-col sm:flex-row sm:items-end sm:justify-between gap-4">
        <div>
          <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
            {t('novel.eyebrow')}
          </p>
          <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
            {t('novel.title')}
          </h1>
        </div>
      </div>

      <div className="space-y-3">
        <form
          onSubmit={(e) => {
            e.preventDefault();
            updateParams({ q: input.trim() || undefined, page: 1 });
          }}
        >
          <LiquidGlass variant="tinted" radius={999} className="p-1.5">
            <div className="flex items-center gap-2 pl-3.5 pr-1">
              <Search className="w-4.5 h-4.5 shrink-0" style={{ color: 'var(--liquid-muted)' }} />
              <input
                type="search"
                value={input}
                onChange={(e) => setInput(e.target.value)}
                placeholder={t('novel.searchPlaceholder')}
                className="flex-1 min-h-[42px] bg-transparent text-[14.5px] outline-none"
                style={{ color: 'var(--liquid-ink)' }}
              />
              {q && (
                <button
                  type="button"
                  onClick={() => {
                    setInput('');
                    updateParams({ q: undefined, page: 1 });
                  }}
                  className="w-8 h-8 rounded-full flex items-center justify-center cursor-pointer"
                  style={{ color: 'var(--liquid-muted)' }}
                >
                  <X className="w-4 h-4" />
                </button>
              )}
              <button
                type="submit"
                className="min-h-[40px] px-5 rounded-full text-[13.5px] font-semibold text-white cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                {t('nav.search')}
              </button>
            </div>
          </LiquidGlass>
        </form>

        {!q && (
          <LiquidGlassDock
            rows={[
              <SlidingRail
                key="novel-order"
                value={order}
                onChange={(v) => updateParams({ order: v, page: 1 })}
                options={[
                  { value: 'mr', label: t('novel.order.mr') },
                  { value: 'mv', label: t('novel.order.mv') },
                  { value: 'tf', label: t('novel.order.tf') },
                ]}
              />,
            ]}
          />
        )}
      </div>

      {isLoading ? (
        <SkeletonCardGrid count={10} />
      ) : error ? (
        <div className="liquid-solid-card p-8 text-center space-y-3">
          <p className="text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
            {t('common.loadFailed', { msg: (error as Error).message })}
          </p>
        </div>
      ) : (
        <>
          {novels.length === 0 ? (
            <div className="liquid-solid-card p-10 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
              {hiddenCount > 0 ? t('section.allHidden', { count: hiddenCount }) : t('novel.empty')}
            </div>
          ) : (
            <div className={gridClass}>
              {novels.map((n) => (
                <NovelCard key={n.id} novel={n} />
              ))}
            </div>
          )}
          {(() => {
            const total = listQuery.data?.total ?? 0;
            const hasNext =
              rawNovels.length >= 16 ||
              (rawNovels.length > 0 && total > page * rawNovels.length);
            if (page <= 1 && !hasNext) return null;
            return (
              <PaginationBar
                page={page}
                hasNext={hasNext}
                onPageChange={(nextPage) => updateParams({ page: nextPage })}
              />
            );
          })()}
        </>
      )}
    </div>
  );
}
