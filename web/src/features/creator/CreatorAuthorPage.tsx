import React, { useMemo } from 'react';
import { useNavigate, useParams, useSearchParams } from 'react-router-dom';
import { useQuery } from '@tanstack/react-query';
import { ArrowLeft, ExternalLink } from 'lucide-react';
import { api } from '../../api/client';
import { useI18n } from '../../i18n/useI18n';
import { useComicGrid } from '../../utils/grid';
import { CoverImage } from '../../components/liquid/CoverImage';
import { LiquidGlassDock, PaginationBar, PillSelect } from '../../components/liquid/LiquidControls';
import { extractCreatorFilterOptions } from './CreatorsPage';

export function CreatorAuthorPage() {
  const { id = '' } = useParams();
  const navigate = useNavigate();
  const { t, td } = useI18n();
  const { gridClass } = useComicGrid();
  const [params, setParams] = useSearchParams();

  const lang = params.get('lang') || '';
  const source = params.get('source') || '';
  const page = Math.max(1, Number(params.get('page') || 1) || 1);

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

  const { data, isLoading, error } = useQuery({
    queryKey: ['creatorAuthorWorks', id, page, lang, source],
    queryFn: () => api.getCreatorAuthorWorks(id, { page, lang, source }),
    enabled: Boolean(id),
  });

  const langOptions = useMemo(
    () => extractCreatorFilterOptions(data?.filters, ['lang', 'langs', 'language', 'languages']),
    [data?.filters]
  );
  const sourceOptions = useMemo(
    () => extractCreatorFilterOptions(data?.filters, ['source', 'sources', 'platform', 'platforms']),
    [data?.filters]
  );

  if (isLoading) {
    return (
      <div className="liquid-solid-card p-10 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
        {t('common.loading')}
      </div>
    );
  }

  if (error || !data || data.error) {
    return (
      <div className="liquid-solid-card p-10 text-center space-y-3">
        <p className="text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
          {data?.error || (error as Error)?.message || t('common.unknownError')}
        </p>
        <button
          type="button"
          onClick={() => navigate('/creators')}
          className="px-5 py-2 rounded-full text-[13.5px] font-semibold text-white cursor-pointer"
          style={{ backgroundColor: 'var(--liquid-scene)' }}
        >
          {t('common.back')}
        </button>
      </div>
    );
  }

  return (
    <div className="space-y-6">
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

      <section className="liquid-solid-card overflow-hidden">
        <div className="h-36 sm:h-48 w-full relative overflow-hidden" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
          {data.background_url && (
            <CoverImage src={data.background_url} alt={td(data.author_name)} fallbackTitle={data.author_name} />
          )}
        </div>
        <div className="p-5 sm:p-6 flex flex-col sm:flex-row sm:items-center gap-4">
          <div className="w-16 h-16 rounded-full overflow-hidden shrink-0 ring-2 ring-white/50">
            <CoverImage src={data.avatar_url} alt={td(data.author_name)} fallbackTitle={data.author_name} allowPreview={false} />
          </div>
          <div className="min-w-0 flex-1 space-y-1">
            <h1 className="text-[22px] sm:text-[26px] font-semibold truncate">
              {td(data.author_name) || `#${data.creator_id}`}
            </h1>
            {data.work_date && (
              <p className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                {data.work_date}
              </p>
            )}
          </div>
          {(() => {
            const safeSponsors = data.sponsors.filter((sp) => {
              try {
                const parsed = new URL(sp.platform_url);
                return parsed.protocol === 'http:' || parsed.protocol === 'https:';
              } catch {
                return false;
              }
            });
            if (safeSponsors.length === 0) return null;
            return (
              <div className="flex flex-wrap gap-2">
                {safeSponsors.map((sp, i) => (
                  <a
                    key={`${sp.platform_url}-${i}`}
                    href={sp.platform_url}
                    target="_blank"
                    rel="noopener noreferrer"
                    className="min-h-[34px] px-3.5 py-1 rounded-full inline-flex items-center gap-1.5 text-[12.5px] font-semibold"
                    style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                  >
                    {sp.platform_name || t('creator.sponsors')}
                    <ExternalLink className="w-3.5 h-3.5" />
                  </a>
                ))}
              </div>
            );
          })()}
        </div>
      </section>

      {(langOptions.length > 0 || sourceOptions.length > 0) && (
        <LiquidGlassDock
          rows={[
            <div key="author-filters" className="flex flex-wrap items-center gap-3">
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

      <section className="space-y-4">
        <h2 className="text-[19px] font-semibold">
          {t('creator.worksTitle', { count: data.works.length })}
        </h2>
        {data.works.length === 0 ? (
          <div className="liquid-solid-card p-10 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
            {t('creator.emptyWorks')}
          </div>
        ) : (
          <div className={gridClass}>
            {data.works.map((w) => (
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
                className="liquid-solid-card liquid-card-hover p-2.5 flex flex-col gap-2 cursor-pointer"
              >
                <div className="relative aspect-[3/4] rounded-[15px] overflow-hidden">
                  <CoverImage src={w.cover_url} alt={td(w.name)} fallbackTitle={w.name} />
                  {w.platform_name && (
                    <div className="absolute top-2 left-2 px-2 py-0.5 rounded-full text-[10.5px] font-semibold bg-black/55 text-white">
                      {w.platform_name}
                    </div>
                  )}
                </div>
                <div className="px-1 text-[13.5px] font-semibold line-clamp-2">{td(w.name)}</div>
                {w.work_date && (
                  <div className="px-1 text-[11px]" style={{ color: 'var(--liquid-muted)' }}>
                    {w.work_date}
                  </div>
                )}
              </div>
            ))}
          </div>
        )}
        <PaginationBar
          page={page}
          hasNext={data.works.length >= 16}
          onPageChange={(nextPage) => updateParams({ page: nextPage })}
        />
      </section>
    </div>
  );
}
