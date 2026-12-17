import React, { useEffect, useState } from 'react';
import { useNavigate, useParams } from 'react-router-dom';
import { useQuery } from '@tanstack/react-query';
import { ArrowLeft, RefreshCw } from 'lucide-react';
import { api, withPanelToken } from '../../api/client';
import { useI18n } from '../../i18n/useI18n';
import { useComicGrid } from '../../utils/grid';
import { CoverImage } from '../../components/liquid/CoverImage';

function CreatorWorkPageImage({
  src,
  alt,
  pageLabel,
  retryLabel,
}: {
  src: string;
  alt: string;
  pageLabel: string;
  retryLabel: string;
}) {
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);
  const [attempt, setAttempt] = useState(0);

  const resolvedSrc = withPanelToken(src);
  const imgUrl = attempt > 0
    ? `${resolvedSrc}${resolvedSrc.includes('?') ? '&' : '?'}r=${attempt}`
    : resolvedSrc;

  return (
    <div
      className={`relative w-full max-w-3xl mx-auto rounded-[14px] overflow-hidden ${!loaded ? 'min-h-[260px] liquid-skeleton' : ''}`}
      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
    >
      {failed ? (
        <div className="min-h-[260px] flex flex-col items-center justify-center gap-3 p-6 text-center">
          <span className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
            #{pageLabel}
          </span>
          <button
            type="button"
            onClick={() => {
              setFailed(false);
              setLoaded(false);
              setAttempt((a) => a + 1);
            }}
            className="px-4 py-1.5 rounded-full inline-flex items-center gap-1.5 text-[12.5px] font-semibold cursor-pointer"
            style={{ backgroundColor: 'var(--liquid-solid)', color: 'var(--liquid-ink)' }}
          >
            <RefreshCw className="w-3.5 h-3.5" />
            {retryLabel}
          </button>
        </div>
      ) : (
        <img
          src={imgUrl}
          alt={alt}
          loading="lazy"
          decoding="async"
          onLoad={() => setLoaded(true)}
          onError={() => {
            setLoaded(true);
            setFailed(true);
          }}
          className={`w-full h-auto block transition-opacity duration-300 ${loaded ? 'opacity-100' : 'opacity-0'}`}
        />
      )}
    </div>
  );
}

export function CreatorWorkDetailPage() {
  const { id = '' } = useParams();
  const navigate = useNavigate();
  const { t, td } = useI18n();
  const { gridClass } = useComicGrid();

  useEffect(() => {
    window.scrollTo({ top: 0 });
  }, [id]);

  const detailQuery = useQuery({
    queryKey: ['creatorWorkDetail', id],
    queryFn: () => api.getCreatorWorkDetail(id),
    enabled: Boolean(id),
  });

  const infoQuery = useQuery({
    queryKey: ['creatorWorkInfo', id],
    queryFn: () => api.getCreatorWorkInfo(id),
    enabled: Boolean(id),
  });

  if (detailQuery.isLoading) {
    return (
      <div className="liquid-solid-card p-10 text-center text-[14px]" style={{ color: 'var(--liquid-muted)' }}>
        {t('common.loading')}
      </div>
    );
  }

  if (detailQuery.error || !detailQuery.data) {
    return (
      <div className="liquid-solid-card p-10 text-center space-y-3">
        <p className="text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
          {t('common.loadFailed', {
            msg: (detailQuery.error as Error)?.message || t('common.unknownError'),
          })}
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

  const work = detailQuery.data;
  const info = infoQuery.data;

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

      <section className="liquid-solid-card p-5 sm:p-7 space-y-3">
        <div className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
          {t('creator.workDetail')}
        </div>
        <h1 className="text-[24px] sm:text-[30px] font-semibold leading-tight">
          {td(work.name || info?.work_title || '') || `#${work.id}`}
        </h1>
        <div className="flex flex-wrap items-center gap-4 text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
          {info?.author_name && <span>{td(info.author_name)}</span>}
          {(work.adddt || info?.work_date) && <span>{work.adddt || info?.work_date}</span>}
          {work.total_page > 0 && <span>{t('creator.workPages', { count: work.total_page })}</span>}
        </div>
        {work.content && (
          <p className="text-[14px] leading-relaxed whitespace-pre-line pt-2" style={{ color: 'var(--liquid-ink)' }}>
            {td(work.content)}
          </p>
        )}
      </section>

      {work.images.length > 0 && (
        <section className="space-y-4">
          {work.images.map((img) => (
            <div key={`${img.page}-${img.proxy_url}`} className="liquid-solid-card p-2 sm:p-3 overflow-hidden">
              <CreatorWorkPageImage
                src={img.proxy_url}
                alt={`${td(work.name)} - ${img.page}`}
                pageLabel={`${img.page}`}
                retryLabel={t('common.reload')}
              />
            </div>
          ))}
        </section>
      )}

      {info && info.related_works.length > 0 && (
        <section className="space-y-3">
          <h2 className="text-[19px] font-semibold">{t('album.related')}</h2>
          <div className={gridClass}>
            {info.related_works.map((rw) => (
              <div
                key={rw.id}
                role="button"
                tabIndex={0}
                onClick={() => navigate(`/creator-work/${rw.id}`)}
                onKeyDown={(e) => {
                  if (e.key === 'Enter' || e.key === ' ') {
                    e.preventDefault();
                    navigate(`/creator-work/${rw.id}`);
                  }
                }}
                className="liquid-solid-card liquid-card-hover p-2.5 space-y-2 cursor-pointer"
              >
                <div className="aspect-[3/4] rounded-[15px] overflow-hidden">
                  <CoverImage src={rw.cover_url} alt={td(rw.name)} fallbackTitle={rw.name} />
                </div>
                <div className="px-1 text-[13px] font-semibold line-clamp-2">{td(rw.name)}</div>
              </div>
            ))}
          </div>
        </section>
      )}
    </div>
  );
}
