import React, { useMemo, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import {
  Bookmark,
  ChevronDown,
  ChevronUp,
  Cloud,
  CloudUpload,
  Plus,
  RefreshCw,
  SlidersHorizontal,
  X,
} from 'lucide-react';
import { api } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { buildCanonicalVariants, isSameCanonicalTag } from '../../utils/filter';
import { pushLocalFavoriteTags } from '../../utils/tagSync';
import { useI18n } from '../../i18n/useI18n';

export function FavoriteTagsPanel({
  collapsible = false,
  compact = false,
  onSelectTag,
  headerAccessory,
  footerContent,
  className = '',
}: {
  collapsible?: boolean;
  compact?: boolean;
  onSelectTag?: (tag: string) => void;
  headerAccessory?: React.ReactNode;
  footerContent?: React.ReactNode;
  className?: string;
}) {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const { t, td } = useI18n();
  const {
    quickTags,
    addQuickTag,
    removeQuickTag,
    favoriteTagsPanelOpen,
    setFavoriteTagsPanelOpen,
    showToast,
  } = useAppStore();

  const [managing, setManaging] = useState(false);
  const [newTag, setNewTag] = useState('');

  const { data: userStatus } = useQuery({
    queryKey: ['userStatus'],
    queryFn: api.getUserStatus,
  });

  const isLoggedIn = Boolean(userStatus?.is_logged_in);

  const cloudQuery = useQuery({
    queryKey: ['favoriteTags', userStatus?.username || ''],
    queryFn: api.getFavoriteTags,
    enabled: isLoggedIn,
    staleTime: 60_000,
  });

  const cloudTags = cloudQuery.data?.tags || [];

  const cloudSet = useMemo(() => {
    const s = new Set<string>();
    for (const item of cloudTags) {
      for (const v of buildCanonicalVariants(item.tag)) s.add(v);
    }
    return s;
  }, [cloudTags]);

  const localSet = useMemo(() => {
    const s = new Set<string>();
    for (const tag of quickTags) {
      for (const v of buildCanonicalVariants(tag)) s.add(v);
    }
    return s;
  }, [quickTags]);

  const addCloudMutation = useMutation({
    mutationFn: (tag: string) => api.addFavoriteTags([tag]),
    onSuccess: (res) => {
      queryClient.setQueryData(['favoriteTags', userStatus?.username || ''], res);
      showToast(t('tags.toastCloudAdded'), 'success');
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const removeCloudMutation = useMutation({
    mutationFn: (tag: string) => api.removeFavoriteTags([tag]),
    onSuccess: (res) => {
      queryClient.setQueryData(['favoriteTags', userStatus?.username || ''], res);
      showToast(t('tags.toastCloudRemoved'));
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const handleSelect = (tag: string) => {
    if (onSelectTag) {
      onSelectTag(tag);
    } else {
      navigate(`/search?q=${encodeURIComponent(tag)}&type=tag`);
    }
  };

  const handleAddLocal = (e: React.FormEvent) => {
    e.preventDefault();
    const clean = newTag.trim();
    if (!clean) return;
    setNewTag('');
    if (quickTags.some((x) => isSameCanonicalTag(x, clean))) {
      return;
    }
    addQuickTag(clean);
    const nextState = useAppStore.getState();
    void pushLocalFavoriteTags(nextState.quickTags, nextState.quickTagsUpdatedAt);
    showToast(t('tags.toastLocalAdded'), 'success');
  };

  const handleSaveLocal = (tag: string) => {
    addQuickTag(tag);
    const nextState = useAppStore.getState();
    void pushLocalFavoriteTags(nextState.quickTags, nextState.quickTagsUpdatedAt);
    showToast(t('tags.toastLocalAdded'), 'success');
  };

  const handleRemoveLocal = (tag: string) => {
    removeQuickTag(tag);
    const nextState = useAppStore.getState();
    void pushLocalFavoriteTags(nextState.quickTags, nextState.quickTagsUpdatedAt);
    showToast(t('tags.toastLocalRemoved'));
  };

  const isOpen = collapsible ? favoriteTagsPanelOpen : true;

  const summaryText = isLoggedIn
    ? `${t('tags.cloudBadge', { count: cloudTags.length })} · ${t('tags.localBadge', { count: quickTags.length })}`
    : t('tags.localBadge', { count: quickTags.length });

  return (
    <section
      className={`liquid-solid-card ${compact ? 'px-4 py-3 space-y-2.5' : 'p-5 space-y-4'} ${className}`}
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2 min-w-0">
          <Bookmark className="w-4 h-4 shrink-0" style={{ color: 'var(--liquid-accent)' }} />
          <h2 className={`${compact ? 'text-[14px]' : 'text-[15.5px]'} font-semibold tracking-tight`}>
            {t('tags.panelTitle')}
          </h2>
          <span className="text-[12px] font-medium tabular-nums truncate" style={{ color: 'var(--liquid-muted)' }}>
            {summaryText}
          </span>
        </div>

        <div className="flex items-center gap-1.5 flex-wrap">
          {headerAccessory}
          {isLoggedIn && isOpen && (
            <button
              type="button"
              title={t('tags.refresh')}
              disabled={cloudQuery.isFetching}
              onClick={() => cloudQuery.refetch()}
              className="w-8 h-8 rounded-full inline-flex items-center justify-center cursor-pointer liquid-tactile"
              style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
            >
              <RefreshCw className={`w-3.5 h-3.5 ${cloudQuery.isFetching ? 'animate-spin' : ''}`} />
            </button>
          )}
          {isOpen && (
            <button
              type="button"
              onClick={() => setManaging((v) => !v)}
              className="min-h-[30px] px-3 rounded-full inline-flex items-center gap-1 text-[12px] font-medium cursor-pointer liquid-tactile"
              style={{
                backgroundColor: managing ? 'var(--liquid-scene)' : 'var(--liquid-fill-soft)',
                color: managing ? '#ffffff' : 'var(--liquid-ink)',
              }}
            >
              <SlidersHorizontal className="w-3 h-3" />
              {managing ? t('tags.done') : t('tags.manage')}
            </button>
          )}
          {collapsible && (
            <button
              type="button"
              onClick={() => setFavoriteTagsPanelOpen(!favoriteTagsPanelOpen)}
              className="w-8 h-8 rounded-full inline-flex items-center justify-center cursor-pointer liquid-tactile"
              style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
              aria-expanded={isOpen}
            >
              {isOpen ? <ChevronUp className="w-4 h-4" /> : <ChevronDown className="w-4 h-4" />}
            </button>
          )}
        </div>
      </div>

      {isOpen && compact && !managing && (
        <div className="space-y-2">
          {cloudQuery.error && isLoggedIn && (
            <div className="flex items-center gap-2 text-[12px]" style={{ color: 'var(--liquid-danger)' }}>
              <span>{t('common.loadFailed', { msg: (cloudQuery.error as Error).message })}</span>
              <button type="button" onClick={() => cloudQuery.refetch()} className="underline cursor-pointer">
                {t('common.reload')}
              </button>
            </div>
          )}
          {(!isLoggedIn || cloudTags.length === 0) && quickTags.length === 0 && !cloudQuery.isLoading ? (
            <div className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
              {t('tags.localEmpty')}
            </div>
          ) : (
            <div className="flex flex-wrap items-center gap-1.5">
              {isLoggedIn &&
                cloudTags.map((item) => (
                  <button
                    key={`cloud-${item.tag}`}
                    type="button"
                    title={item.updated_at ? td(item.updated_at) : td(item.tag)}
                    onClick={() => handleSelect(item.tag)}
                    className="inline-flex items-center gap-1 min-h-[29px] px-3 py-0.5 rounded-full text-[12.5px] font-medium cursor-pointer liquid-tactile"
                    style={{
                      backgroundColor: 'var(--liquid-focus-soft)',
                      color: 'var(--liquid-accent)',
                    }}
                  >
                    <Cloud className="w-3 h-3 shrink-0 opacity-80" />
                    <span>#{td(item.tag)}</span>
                  </button>
                ))}
              {quickTags.map((tag) => (
                <button
                  key={`local-${tag}`}
                  type="button"
                  onClick={() => handleSelect(tag)}
                  className="inline-flex items-center min-h-[29px] px-3 py-0.5 rounded-full text-[12.5px] font-medium cursor-pointer liquid-tactile"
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
          )}
        </div>
      )}

      {isOpen && (!compact || managing) && (
        <div className="space-y-3.5 pt-0.5">
          {isLoggedIn && (
            <div className="space-y-2">
              <div className="flex items-center gap-1.5 text-[12px] font-semibold" style={{ color: 'var(--liquid-muted)' }}>
                <Cloud className="w-3.5 h-3.5" style={{ color: 'var(--liquid-accent)' }} />
                <span>{t('tags.cloudSection')}</span>
              </div>
              {cloudQuery.isLoading ? (
                <div className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                  {t('common.loading')}
                </div>
              ) : cloudQuery.error ? (
                <div className="flex items-center gap-2 text-[12.5px]" style={{ color: 'var(--liquid-danger)' }}>
                  <span>{t('common.loadFailed', { msg: (cloudQuery.error as Error).message })}</span>
                  <button
                    type="button"
                    onClick={() => cloudQuery.refetch()}
                    className="underline cursor-pointer"
                  >
                    {t('common.reload')}
                  </button>
                </div>
              ) : cloudTags.length === 0 ? (
                <div className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                  {t('tags.cloudEmpty')}
                </div>
              ) : (
                <div className="flex flex-wrap gap-1.5">
                  {cloudTags.map((item) => {
                    const alreadyLocal = buildCanonicalVariants(item.tag).some((v) => localSet.has(v));
                    return (
                      <div
                        key={`cloud-${item.tag}`}
                        title={item.updated_at ? td(item.updated_at) : undefined}
                        className="inline-flex items-center gap-1.5 min-h-[30px] px-3 py-1 rounded-full text-[12.5px] font-medium"
                        style={{
                          backgroundColor: 'var(--liquid-focus-soft)',
                          color: 'var(--liquid-accent)',
                        }}
                      >
                        <Cloud className="w-3 h-3 shrink-0 opacity-80" />
                        <button
                          type="button"
                          onClick={() => handleSelect(item.tag)}
                          className="cursor-pointer font-medium hover:underline text-left"
                        >
                          #{td(item.tag)}
                        </button>
                        {managing && !alreadyLocal && (
                          <button
                            type="button"
                            title={t('tags.copyToLocal')}
                            onClick={() => handleSaveLocal(item.tag)}
                            className="p-0.5 opacity-75 hover:opacity-100 cursor-pointer"
                          >
                            <Bookmark className="w-3 h-3" />
                          </button>
                        )}
                        {managing && (
                          <button
                            type="button"
                            title={t('tags.removeFromCloud')}
                            disabled={removeCloudMutation.isPending}
                            onClick={() => removeCloudMutation.mutate(item.tag)}
                            className="p-0.5 opacity-75 hover:opacity-100 cursor-pointer"
                            style={{ color: 'var(--liquid-danger)' }}
                          >
                            <X className="w-3.5 h-3.5" />
                          </button>
                        )}
                      </div>
                    );
                  })}
                </div>
              )}
            </div>
          )}

          <div
            className={`space-y-2.5 ${isLoggedIn ? 'pt-3 border-t' : ''}`}
            style={isLoggedIn ? { borderColor: 'var(--liquid-separator)' } : undefined}
          >
            <div className="flex items-center justify-between gap-2">
              <div className="flex items-center gap-1.5 text-[12px] font-semibold" style={{ color: 'var(--liquid-muted)' }}>
                <Bookmark className="w-3.5 h-3.5" style={{ color: 'var(--liquid-accent)' }} />
                <span>{t('tags.localSection')}</span>
              </div>
              {!isLoggedIn && (
                <button
                  type="button"
                  onClick={() => navigate('/favorites?tab=fav')}
                  className="text-[11.5px] font-medium cursor-pointer hover:underline"
                  style={{ color: 'var(--liquid-accent)' }}
                >
                  {t('tags.loginHint')} · {t('tags.goLogin')}
                </button>
              )}
            </div>

            {managing && (
              <form onSubmit={handleAddLocal} className="flex items-center gap-2 max-w-md">
                <input
                  type="text"
                  value={newTag}
                  onChange={(e) => setNewTag(e.target.value)}
                  placeholder={t('tags.addPlaceholder')}
                  className="flex-1 min-h-[34px] rounded-full px-3.5 py-1 text-[13px] outline-none liquid-focus-ring"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
                />
                <button
                  type="submit"
                  disabled={!newTag.trim()}
                  className="min-h-[34px] px-3.5 rounded-full inline-flex items-center gap-1 text-[12.5px] font-semibold text-white cursor-pointer disabled:opacity-40 liquid-tactile"
                  style={{ backgroundColor: 'var(--liquid-scene)' }}
                >
                  <Plus className="w-3.5 h-3.5" /> {t('common.add')}
                </button>
              </form>
            )}

            {quickTags.length === 0 ? (
              <div className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                {t('tags.localEmpty')}
              </div>
            ) : (
              <div className="flex flex-wrap gap-1.5">
                {quickTags.map((tag) => {
                  const alreadyCloud = buildCanonicalVariants(tag).some((v) => cloudSet.has(v));
                  return (
                    <div
                      key={`local-${tag}`}
                      className="inline-flex items-center gap-1.5 min-h-[30px] px-3 py-1 rounded-full text-[12.5px] font-medium"
                      style={{
                        backgroundColor: 'var(--liquid-fill-soft)',
                        border: '1px solid var(--liquid-separator)',
                        color: 'var(--liquid-ink)',
                      }}
                    >
                      <button
                        type="button"
                        onClick={() => handleSelect(tag)}
                        className="cursor-pointer font-medium hover:underline"
                      >
                        #{td(tag)}
                      </button>
                      {managing && isLoggedIn && !alreadyCloud && (
                        <button
                          type="button"
                          title={t('tags.copyToCloud')}
                          disabled={addCloudMutation.isPending}
                          onClick={() => addCloudMutation.mutate(tag)}
                          className="opacity-75 hover:opacity-100 cursor-pointer"
                          style={{ color: 'var(--liquid-accent)' }}
                        >
                          <CloudUpload className="w-3.5 h-3.5" />
                        </button>
                      )}
                      {managing && (
                        <button
                          type="button"
                          title={t('tags.removeFromLocal')}
                          onClick={() => handleRemoveLocal(tag)}
                          className="opacity-75 hover:opacity-100 cursor-pointer"
                          style={{ color: 'var(--liquid-danger)' }}
                        >
                          <X className="w-3.5 h-3.5" />
                        </button>
                      )}
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        </div>
      )}

      {footerContent}
    </section>
  );
}
