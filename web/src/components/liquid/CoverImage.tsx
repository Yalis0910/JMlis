import React, { useEffect, useState } from 'react';
import { BookOpen, Eye, EyeOff, RotateCw } from 'lucide-react';
import { withPanelToken } from '../../api/client';
import { useI18n } from '../../i18n/useI18n';
import { useAppStore } from '../../stores/useAppStore';

export function CoverImage({
  src,
  alt,
  className = '',
  fallbackTitle,
  loading = 'lazy',
  allowRetry = false,
  allowPreview = true,
  compactPreview = false,
}: {
  src?: string;
  alt: string;
  className?: string;
  fallbackTitle?: string;
  loading?: 'lazy' | 'eager';
  allowRetry?: boolean;
  allowPreview?: boolean;
  compactPreview?: boolean;
}) {
  const { t, td } = useI18n();
  const showCovers = useAppStore((s) => s.showCovers);
  const coverPrivacyMode = useAppStore((s) => s.coverPrivacyMode);
  const effectiveMode = coverPrivacyMode || (showCovers ? 'show' : 'hide');
  const [status, setStatus] = useState<'loading' | 'loaded' | 'error'>(src ? 'loading' : 'error');
  const [attempt, setAttempt] = useState(0);
  const [tempReveal, setTempReveal] = useState(false);

  useEffect(() => {
    setStatus(src ? 'loading' : 'error');
    setAttempt(0);
    setTempReveal(false);
  }, [src, effectiveMode]);

  if (effectiveMode === 'hide') {
    return (
      <div className={`relative w-full h-full overflow-hidden ${className}`}>
        <div
          className="h-full w-full flex flex-col items-center justify-center gap-1.5 px-3 text-center"
          style={{
            backgroundColor: 'var(--liquid-fill-soft)',
            color: 'var(--liquid-muted)',
          }}
        >
          <EyeOff className="w-5 h-5 opacity-55" />
          <span className="text-[11px] font-medium opacity-80">{t('cover.hidden')}</span>
        </div>
      </div>
    );
  }

  const isBlurred = effectiveMode === 'blur' && !tempReveal;
  const tokenized = src ? withPanelToken(src) : '';
  const effectiveSrc =
    tokenized && attempt > 0
      ? `${tokenized}${tokenized.includes('?') ? '&' : '?'}retry=${attempt}`
      : tokenized;

  return (
    <div className={`relative w-full h-full overflow-hidden ${className}`}>
      {status === 'loading' && <div className="absolute inset-0 skeleton-shimmer" />}

      {status !== 'error' && effectiveSrc ? (
        <>
          <img
            src={effectiveSrc}
            alt={alt}
            loading={loading}
            decoding="async"
            onLoad={() => setStatus('loaded')}
            onError={() => setStatus('error')}
            className={`h-full w-full object-cover transition-all duration-300 ${
              status === 'loaded' ? 'opacity-100 scale-100' : 'opacity-0 scale-[1.02]'
            } ${isBlurred ? 'blur-xl scale-110' : ''}`}
          />
          {allowPreview && effectiveMode === 'blur' && status === 'loaded' && (
            <button
              type="button"
              onClick={(e) => {
                e.preventDefault();
                e.stopPropagation();
                setTempReveal((v) => !v);
              }}
              title={isBlurred ? t('cover.previewTitle') : t('cover.blurTitle')}
              aria-label={isBlurred ? t('cover.previewTitle') : t('cover.blurTitle')}
              className={
                compactPreview
                  ? 'absolute bottom-1.5 right-1.5 sm:bottom-2 sm:right-2 z-10 w-6 h-6 sm:w-7 sm:h-7 inline-flex items-center justify-center rounded-full text-white backdrop-blur-md cursor-pointer'
                  : 'absolute bottom-2 right-2 z-10 w-7 h-7 sm:w-auto sm:h-auto inline-flex items-center justify-center gap-1 sm:px-2 sm:py-0.5 rounded-full text-[10.5px] font-medium text-white backdrop-blur-md cursor-pointer'
              }
              style={{
                backgroundColor: 'rgba(15, 25, 32, 0.58)',
                boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.35)',
              }}
            >
              {isBlurred ? <Eye className="w-3 h-3 shrink-0" /> : <EyeOff className="w-3 h-3 shrink-0" />}
              {!compactPreview && (
                <span className="hidden sm:inline">{isBlurred ? t('cover.preview') : t('cover.mask')}</span>
              )}
            </button>
          )}
        </>
      ) : (
        <div
          className="h-full w-full flex flex-col items-center justify-center gap-2 px-3 text-center"
          style={{
            background: 'linear-gradient(155deg, rgba(37, 65, 74, 0.14) 0%, rgba(199, 228, 229, 0.18) 100%)',
            color: 'var(--liquid-muted)',
          }}
        >
          <BookOpen className="w-6 h-6 opacity-50" />
          <span className="text-[11px] font-medium line-clamp-2 leading-snug">
            {td(fallbackTitle || alt) || t('cover.noCover')}
          </span>
          {allowRetry && src && (
            <button
              type="button"
              onClick={(e) => {
                e.preventDefault();
                e.stopPropagation();
                setStatus('loading');
                setAttempt((a) => a + 1);
              }}
              className="mt-0.5 inline-flex items-center gap-1 px-3 py-1 rounded-full text-[11px] font-medium cursor-pointer liquid-tactile"
              style={{
                backgroundColor: 'var(--liquid-solid)',
                border: '1px solid var(--liquid-separator)',
                color: 'var(--liquid-accent)',
              }}
            >
              <RotateCw className="w-3 h-3" /> {t('common.retry')}
            </button>
          )}
        </div>
      )}
    </div>
  );
}
