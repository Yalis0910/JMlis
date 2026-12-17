import React, { useEffect, useMemo, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { useQuery } from '@tanstack/react-query';
import { Palette, Search, User, X } from 'lucide-react';
import { api } from '../../api/client';
import { useI18n } from '../../i18n/useI18n';
import { useComicGrid } from '../../utils/grid';
import { CoverImage } from '../../components/liquid/CoverImage';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import {
  EditorialTabBar,
  LiquidGlassDock,
  PaginationBar,
  PillSelect,
  SkeletonCardGrid,
} from '../../components/liquid/LiquidControls';

export function extractCreatorFilterOptions(
  filters: Record<string, unknown> | undefined,
  candidateKeys: string[]
): Array<{ value: string; label: string }> {
  if (!filters) return [];
  for (const k of candidateKeys) {
    const raw = filters[k];
    if (!raw) continue;
    if (Array.isArray(raw)) {
      const out: Array<{ value: string; label: string }> = [];
      for (const entry of raw) {
        if (typeof entry === 'string') {
          const val = entry.trim();
          if (val) out.push({ value: val, label: val });
        } else if (entry && typeof entry === 'object') {
          const obj = entry as Record<string, unknown>;
          const val = String(obj.value ?? obj.id ?? obj.key ?? obj.slug ?? obj.code ?? '').trim();
          const label = String(obj.name ?? obj.label ?? obj.title ?? val).trim();
          if (val) out.push({ value: val, label: label || val });
        }
      }
      if (out.length > 0) return out;
    } else if (typeof raw === 'object') {
      const obj = raw as Record<string, unknown>;
      const out = Object.entries(obj)
        .map(([val, lbl]) => ({ value: val.trim(), label: String(lbl ?? val).trim() }))
        .filter((x) => x.value.length > 0);
      if (out.length > 0) return out;
    }
  }
  return [];
}

export function CreatorsPage() {
  const navigate = useNavigate();
  const { t, td } = useI18n();
  const { gridClass } = useComicGrid();
  const [params, setParams] = useSearchParams();

  const tab = (params.get('tab') as 'authors' | 'works') || 'authors';
  const q = params.get('q') || '';
  const lang = params.get('lang') || '';
  const source = params.get('source') || '';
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

  const authorsQuery = useQuery({
    queryKey: ['creatorAuthors', page, q],
    queryFn: () => api.getCreatorAuthors(page, q),
    enabled: tab === 'authors',
  });

  const worksQuery = useQuery({
    queryKey: ['creatorWorks', page, q, lang, source],
    queryFn: () => api.getCreatorWorks({ page, q, lang, source }),
    enabled: tab === 'works',
  });

  const langOptions = useMemo(
    () => extractCreatorFilterOptions(worksQuery.data?.filters, ['lang', 'langs', 'language', 'languages']),
    [worksQuery.data?.filters]
  );
  const sourceOptions = useMemo(
    () => extractCreatorFilterOptions(worksQuery.data?.filters, ['source', 'sources', 'platform', 'platforms']),
    [worksQuery.data?.filters]
  );

  const isLoading = tab === 'authors' ? authorsQuery.isLoading : worksQuery.isLoading;
  const error = tab === 'authors' ? authorsQuery.error : worksQuery.error;

  return (
    <div className="space-y-6">
      <div className="flex flex-col sm:flex-row sm:items-end sm:justify-between gap-4">
        <div>
          <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
            {t('creator.eyebrow')}
          </p>
          <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
            {t('creator.title')}
          </h1>
        </div>
        <EditorialTabBar
          value={tab}
          onChange={(v) => {
            setInput('');
            updateParams({ tab: v, q: undefined, lang: undefined, source: undefined, page: 1 });
          }}
          options={[
            { value: 'authors', label: t('creator.tab.authors') },
            { value: 'works', label: t('creator.tab.works') },
          ]}
        />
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
                placeholder={
                  tab === 'authors'
                    ? t('creator.searchAuthorPlaceholder')
                    : t('creator.searchWorkPlaceholder')
                }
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

        {tab === 'works' && (langOptions.length > 0 || sourceOptions.length > 0) && (
          <LiquidGlassDock
            rows={[
              <div key="creator-filters" className="flex flex-wrap items-center gap-3">
                {langOptions.length > 0 && (
                  <PillSelect
                    value={lang}
                    onChange={(v) => updateParams({ lang: v || undefined, page: 1 })}
                    options={[
                      { value: '', label: t('creator.allLangs') },
                      ...langOptions.map((o) => ({ value: o.value, label: td(o.label) })),
                    ]}
                  />
                )}
                {sourceOptions.length > 0 && (
                  <PillSelect
                    value={source}
                    onChange={(v) => updateParams({ source: v || undefined, page: 1 })}
                    options={[
                      { value: '', label: t('creator.allSources') },
                      ...sourceOptions.map((o) => ({ value: o.value, label: td(o.label) })),
                    ]}
                  />
                )}
              </div>,
            ]}
          />
        )}
      </div>

      {isLoading ? (
        <SkeletonCardGrid count={10} />
      ) : error ? (
        <div className="liquid-solid-card p-8 text-center text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
          {t('common.loadFailed', { msg: (error as Error).message })}
        </div>
      ) : tab === 'authors' ? (
        <>
          {(authorsQuery.data?.authors || []).length === 0 ? (
            <div className="liquid-solid-card p-10 text-center space-y-2">
              <User className="w-9 h-9 mx-auto opacity-30" />
              <p className="text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
                {t('creator.emptyAuthors')}
              </p>
            </div>
          ) : (
            <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
              {(authorsQuery.data?.authors || []).map((a) => (
                <div
                  key={a.id}
                  role="button"
                  tabIndex={0}
                  onClick={() => navigate(`/creator/${a.id}`)}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault();
                      navigate(`/creator/${a.id}`);
                    }
                  }}
                  className="liquid-solid-card liquid-card-hover overflow-hidden cursor-pointer flex flex-col"
                >
                  <div className="h-24 w-full relative overflow-hidden" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                    {a.background_url && (
                      <CoverImage src={a.background_url} alt={td(a.name)} fallbackTitle={a.name} />
                    )}
                  </div>
                  <div className="p-4 flex items-center gap-3.5">
                    <div className="w-12 h-12 rounded-full overflow-hidden shrink-0 ring-2 ring-white/40">
                      <CoverImage src={a.avatar_url} alt={td(a.name)} fallbackTitle={a.name} allowPreview={false} />
                    </div>
                    <div className="min-w-0 flex-1">
                      <div className="text-[15px] font-semibold truncate">{td(a.name) || `#${a.id}`}</div>
                      {a.update_date && (
                        <div className="text-[12px] truncate" style={{ color: 'var(--liquid-muted)' }}>
                          {a.update_date}
                        </div>
                      )}
                    </div>
                  </div>
                </div>
              ))}
            </div>
          )}
          {(() => {
            const list = authorsQuery.data?.authors || [];
            const total = authorsQuery.data?.total ?? 0;
            const hasNext = list.length >= 16 || (list.length > 0 && total > page * list.length);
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
      ) : (
        <>
          {(worksQuery.data?.works || []).length === 0 ? (
            <div className="liquid-solid-card p-10 text-center space-y-2">
              <Palette className="w-9 h-9 mx-auto opacity-30" />
              <p className="text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
                {t('creator.emptyWorks')}
              </p>
            </div>
          ) : (
            <div className={gridClass}>
              {(worksQuery.data?.works || []).map((w) => (
                <div
                  key={w.id}
                  role="button"
                  tabIndex={0}
                  onClick={() => navigate(`/creator-work/${w.id}`)}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault();
                      navigate(`/creator-work/${w.id}`);
                    }
                  }}
                  className="liquid-solid-card liquid-card-hover p-2.5 flex flex-col gap-2.5 cursor-pointer group"
                >
                  <div className="relative aspect-[3/4] w-full rounded-[15px] overflow-hidden">
                    <CoverImage
                      src={w.cover_url}
                      alt={td(w.name)}
                      fallbackTitle={w.name}
                      className="group-hover:scale-[1.04] transition-transform duration-300"
                    />
                    {w.platform_name && (
                      <div className="absolute top-2 left-2 px-2 py-0.5 rounded-full text-[10.5px] font-semibold bg-black/55 text-white backdrop-blur-xs">
                        {w.platform_name}
                      </div>
                    )}
                  </div>
                  <div className="px-1 pb-0.5 space-y-1">
                    <div className="text-[13.5px] font-semibold line-clamp-2 leading-snug">
                      {td(w.name) || `#${w.id}`}
                    </div>
                    {w.author_name && (
                      <div className="text-[11.5px] truncate" style={{ color: 'var(--liquid-muted)' }}>
                        {td(w.author_name)}
                      </div>
                    )}
                  </div>
                </div>
              ))}
            </div>
          )}
          {(() => {
            const list = worksQuery.data?.works || [];
            const total = worksQuery.data?.total ?? 0;
            const hasNext = list.length >= 16 || (list.length > 0 && total > page * list.length);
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
