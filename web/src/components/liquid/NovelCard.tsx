import React from 'react';
import { useNavigate } from 'react-router-dom';
import { Heart } from 'lucide-react';
import type { NovelSummary } from '../../api/client';
import { useI18n } from '../../i18n/useI18n';
import { CoverImage } from './CoverImage';

export function NovelCard({
  novel,
  badge,
}: {
  novel: NovelSummary;
  badge?: string;
}) {
  const navigate = useNavigate();
  const { td } = useI18n();
  return (
    <div
      role="button"
      tabIndex={0}
      onClick={() => navigate(`/novel/${novel.id}`)}
      onKeyDown={(e) => {
        if (e.key === 'Enter' || e.key === ' ') {
          e.preventDefault();
          navigate(`/novel/${novel.id}`);
        }
      }}
      className="liquid-solid-card liquid-card-hover p-2.5 flex flex-col gap-2.5 cursor-pointer group liquid-focus-ring"
    >
      <div className="relative aspect-[3/4] w-full rounded-[15px] overflow-hidden">
        <CoverImage
          src={novel.cover_url}
          alt={td(novel.name)}
          fallbackTitle={novel.name || `Novel ${novel.id}`}
          className="group-hover:scale-[1.04] transition-transform duration-300"
        />
        {badge && (
          <div
            className="pointer-events-none absolute top-2 right-2 z-10 px-2 py-0.5 rounded-full text-[10.5px] font-semibold text-white/95 backdrop-blur-md"
            style={{
              backgroundColor: 'rgba(23, 43, 50, 0.64)',
              border: '1px solid rgba(199, 228, 229, 0.28)',
            }}
          >
            {badge}
          </div>
        )}
        {novel.likes && novel.likes !== '0' && (
          <div
            className="pointer-events-none absolute bottom-2 left-2 z-10 px-2 py-0.5 rounded-full text-[10.5px] font-medium text-white/95 inline-flex items-center gap-1 backdrop-blur-md tabular-nums"
            style={{
              backgroundColor: 'rgba(15, 25, 32, 0.48)',
              boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.34)',
            }}
          >
            <Heart className="w-2.5 h-2.5 fill-current" />
            {novel.likes}
          </div>
        )}
      </div>
      <div className="px-1 pb-0.5 space-y-1">
        <div className="text-[13.5px] font-semibold line-clamp-2 leading-snug">
          {td(novel.name) || `#${novel.id}`}
        </div>
        {novel.author && (
          <div className="text-[11.5px] truncate" style={{ color: 'var(--liquid-muted)' }}>
            {td(novel.author)}
          </div>
        )}
        {novel.last_chapter_title && (
          <div className="text-[11px] truncate" style={{ color: 'var(--liquid-accent)' }}>
            {td(novel.last_chapter_title)}
          </div>
        )}
      </div>
    </div>
  );
}
