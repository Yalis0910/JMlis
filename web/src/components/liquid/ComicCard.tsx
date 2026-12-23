import React from 'react';
import { Link } from 'react-router-dom';
import type { AlbumSummary } from '../../api/client';
import { useI18n } from '../../i18n/useI18n';
import { useAppStore, type GridDensity } from '../../stores/useAppStore';
import { sanitizeGridDensity } from '../../utils/grid';
import { CoverImage } from './CoverImage';

function RankPill({ rank, dense = false }: { rank: number; dense?: boolean }) {
  const bg =
    rank === 1
      ? 'rgba(181, 117, 28, 0.88)'
      : rank === 2
        ? 'rgba(76, 93, 87, 0.88)'
        : rank === 3
          ? 'rgba(140, 88, 36, 0.88)'
          : 'rgba(15, 25, 32, 0.66)';

  return (
    <span
      className={
        dense
          ? 'absolute top-1.5 left-1.5 sm:top-2 sm:left-2 z-10 min-w-[22px] sm:min-w-[26px] h-[19px] sm:h-[22px] px-1.5 rounded-full text-[9.5px] sm:text-[10.5px] font-semibold text-white flex items-center justify-center tabular-nums backdrop-blur-md'
          : 'absolute top-2.5 left-2.5 z-10 min-w-[28px] h-[24px] px-2 rounded-full text-[11px] font-semibold text-white flex items-center justify-center tabular-nums backdrop-blur-md'
      }
      style={{
        backgroundColor: bg,
        boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.42), 0 4px 10px rgba(0,0,0,0.22)',
      }}
    >
      #{rank}
    </span>
  );
}

export function ComicCard({
  album,
  badge,
  rank,
  onClick,
  density,
}: {
  album: AlbumSummary;
  badge?: string;
  rank?: number;
  onClick?: () => void;
  density?: GridDensity;
}) {
  const { t, td } = useI18n();
  const storeDensity = useAppStore((s) => s.gridDensity);
  const showCovers = useAppStore((s) => s.showCovers);
  const coverPrivacyMode = useAppStore((s) => s.coverPrivacyMode);
  const effectivePrivacy = coverPrivacyMode || (showCovers ? 'show' : 'hide');
  const resolvedDensity = sanitizeGridDensity(density ?? storeDensity);
  const isCompact = resolvedDensity === 'compact';
  const isDense = resolvedDensity === 'dense';
  const isNarrow = isCompact || isDense;

  const categoryLabel = td(album.category?.trim() || '');
  const displayTitle = td(album.title) || `JM${album.album_id}`;
  const displayAuthor = td(album.author);

  const articleClass = isDense
    ? 'group liquid-solid-card liquid-card-hover !rounded-[14px] sm:!rounded-[18px] p-1.5 sm:p-2 cursor-pointer flex flex-col gap-1.5 sm:gap-2 h-full'
    : isCompact
      ? 'group liquid-solid-card liquid-card-hover !rounded-[16px] sm:!rounded-[20px] p-1.5 sm:p-2.5 cursor-pointer flex flex-col gap-1.5 sm:gap-2.5 h-full'
      : 'group liquid-solid-card liquid-card-hover p-2.5 cursor-pointer flex flex-col gap-2.5 h-full';

  const coverWrapClass = isDense
    ? 'relative aspect-[3/4] w-full overflow-hidden rounded-[10px] sm:rounded-[14px]'
    : isCompact
      ? 'relative aspect-[3/4] w-full overflow-hidden rounded-[12px] sm:rounded-[16px]'
      : 'relative aspect-[3/4] w-full overflow-hidden rounded-[16px]';

  const chipHideClass = isDense ? 'hidden md:inline-flex' : isCompact ? 'hidden sm:inline-flex' : 'inline-flex';
  const focusRadiusClass = isDense
    ? 'rounded-[14px] sm:rounded-[18px]'
    : isCompact
      ? 'rounded-[16px] sm:rounded-[20px]'
      : 'rounded-[24px]';

  const inner = (
    <article className={articleClass}>
      <div
        className={coverWrapClass}
        style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
      >
        <CoverImage
          src={album.cover_url}
          alt={displayTitle}
          fallbackTitle={displayTitle}
          compactPreview={isNarrow}
          className="transition-transform duration-300 group-hover:scale-[1.03]"
        />

        <div
          className={`pointer-events-none absolute inset-x-0 bottom-0 ${
            isNarrow ? 'h-9 sm:h-12' : 'h-14'
          } bg-gradient-to-t from-[#0f1920]/65 via-[#0f1920]/15 to-transparent`}
        />

        {typeof rank === 'number' && !isNarrow && <RankPill rank={rank} dense={isNarrow} />}

        {badge ? (
          <span
            className={
              isNarrow
                ? 'absolute top-1.5 right-1.5 sm:top-2 sm:right-2 z-10 max-w-[56px] sm:max-w-[84px] truncate px-1.5 sm:px-2 py-0.5 rounded-full text-[9px] sm:text-[10px] font-semibold text-white backdrop-blur-md'
                : 'absolute top-2.5 right-2.5 z-10 px-2.5 py-0.5 rounded-full text-[10.5px] font-semibold text-white backdrop-blur-md'
            }
            style={{
              backgroundColor: 'rgba(15, 25, 32, 0.56)',
              boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.42)',
            }}
          >
            {badge}
          </span>
        ) : (
          categoryLabel && (
            <span
              className={
                isNarrow
                  ? 'absolute top-1.5 right-1.5 sm:top-2 sm:right-2 z-10 max-w-[56px] sm:max-w-[84px] truncate px-1.5 sm:px-2 py-0.5 rounded-full text-[9px] sm:text-[10px] font-semibold tracking-wide text-white/95 backdrop-blur-md'
                  : 'absolute top-2.5 right-2.5 z-10 max-w-[84px] truncate px-2.5 py-0.5 rounded-full text-[10.5px] font-semibold tracking-wide text-white/95 backdrop-blur-md'
              }
              style={{
                backgroundColor: 'rgba(23, 43, 50, 0.64)',
                border: '1px solid rgba(199, 228, 229, 0.28)',
                boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.42), 0 4px 12px rgba(15,25,32,0.20)',
              }}
              title={categoryLabel}
            >
              {categoryLabel}
            </span>
          )
        )}

        {/* Clear Glass Metadata Chips over Cover Texture */}
        <div
          className={`${chipHideClass} pointer-events-none absolute bottom-2 left-2 ${
            effectivePrivacy === 'blur' ? (isNarrow ? 'right-10' : 'right-10 sm:right-20') : 'right-2'
          } items-center justify-start gap-1.5 text-[10.5px] text-white/95 font-medium`}
        >
          <span
            className="max-w-full truncate px-2 py-0.5 rounded-full backdrop-blur-md tabular-nums"
            style={{
              backgroundColor: 'rgba(15, 25, 32, 0.44)',
              boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.34)',
            }}
          >
            JM{album.album_id}
          </span>
        </div>
      </div>

      {/* Solid Content Text Area */}
      <div className={`${isNarrow ? 'px-0.5' : 'px-1'} pb-0.5 flex-1 flex flex-col justify-between gap-1`}>
        <h3
          className={
            isDense
              ? 'text-[10.5px] sm:text-[12.5px] font-semibold leading-tight line-clamp-2 transition-colors group-hover:text-[var(--liquid-accent)]'
              : isCompact
                ? 'text-[11.5px] sm:text-[13px] font-semibold leading-tight sm:leading-snug line-clamp-2 transition-colors group-hover:text-[var(--liquid-accent)]'
                : 'text-[13.5px] font-semibold leading-snug line-clamp-2 transition-colors group-hover:text-[var(--liquid-accent)]'
          }
          style={{ color: 'var(--liquid-ink)' }}
          title={displayTitle}
        >
          {displayTitle}
        </h3>
        <p
          className={`${isDense ? 'text-[9.5px] sm:text-[11px]' : isCompact ? 'text-[10px] sm:text-[11.5px]' : 'text-[11.5px]'} truncate`}
          style={{ color: 'var(--liquid-muted)' }}
        >
          {displayAuthor || (album.tags?.slice(0, 2).map((tag) => `#${td(tag)}`).join(' ') || t('common.featuredComic'))}
        </p>
      </div>
    </article>
  );

  if (onClick) {
    return (
      <div
        onClick={onClick}
        onKeyDown={(e) => {
          if (e.key === 'Enter' || e.key === ' ') {
            e.preventDefault();
            onClick();
          }
        }}
        role="button"
        tabIndex={0}
        className={`h-full ${focusRadiusClass} liquid-focus-ring`}
      >
        {inner}
      </div>
    );
  }
  return (
    <Link
      to={`/album/${album.album_id}`}
      state={{ summary: album }}
      className={`block h-full ${focusRadiusClass} liquid-focus-ring`}
    >
      {inner}
    </Link>
  );
}
