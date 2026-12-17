import React, { useMemo } from 'react';
import { useNavigate } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { Bookmark, Cloud, Search, ShieldBan } from 'lucide-react';
import { api } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import {
  findMatchingBlockRule,
  formatScopedBlockRule,
  isSameCanonicalTag,
} from '../../utils/filter';
import { pushBlockedTags, pushLocalFavoriteTags } from '../../utils/tagSync';
import { useI18n } from '../../i18n/useI18n';
import { BottomSheet, InsetGroup, InsetRow, LiquidSwitch } from './LiquidControls';

export function TagCollectSheet({
  open,
  tag,
  onClose,
}: {
  open: boolean;
  tag: string | null;
  onClose: () => void;
}) {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const { t, td } = useI18n();
  const {
    quickTags,
    addQuickTag,
    removeQuickTag,
    blockedTags,
    addBlockedTag,
    removeBlockedTag,
    showToast,
  } = useAppStore();

  const cleanTag = (tag || '').trim();

  const { data: userStatus } = useQuery({
    queryKey: ['userStatus'],
    queryFn: api.getUserStatus,
  });

  const isLoggedIn = Boolean(userStatus?.is_logged_in);

  const { data: cloudData, isLoading: cloudLoading } = useQuery({
    queryKey: ['favoriteTags', userStatus?.username || ''],
    queryFn: api.getFavoriteTags,
    enabled: isLoggedIn && open,
    staleTime: 60_000,
  });

  const matchedCloudTag = useMemo(() => {
    if (!cleanTag || !cloudData?.tags) return null;
    return cloudData.tags.find((it) => isSameCanonicalTag(it.tag, cleanTag)) || null;
  }, [cleanTag, cloudData?.tags]);

  const matchedLocalTag = useMemo(() => {
    if (!cleanTag) return null;
    return quickTags.find((it) => isSameCanonicalTag(it, cleanTag)) || null;
  }, [cleanTag, quickTags]);

  const cloudMutation = useMutation({
    mutationFn: async (nextOn: boolean) => {
      if (!cleanTag) return;
      if (nextOn) {
        return api.addFavoriteTags([cleanTag]);
      }
      return api.removeFavoriteTags([matchedCloudTag?.tag || cleanTag]);
    },
    onSuccess: (res, nextOn) => {
      if (res) {
        queryClient.setQueryData(['favoriteTags', userStatus?.username || ''], res);
      } else {
        queryClient.invalidateQueries({ queryKey: ['favoriteTags'] });
      }
      showToast(nextOn ? t('tags.toastCloudAdded') : t('tags.toastCloudRemoved'), 'success');
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const matchedBlockedTagRule = useMemo(() => {
    if (!cleanTag) return null;
    return findMatchingBlockRule(blockedTags, cleanTag, 'tag');
  }, [cleanTag, blockedTags]);

  const handleToggleBlockTag = (nextOn: boolean) => {
    if (!cleanTag) return;
    if (nextOn) {
      const rule = formatScopedBlockRule(cleanTag, 'tag', false);
      if (!rule) return;
      addBlockedTag(rule);
      showToast(t('tags.toastBlockAdded', { rule }), 'success');
    } else if (matchedBlockedTagRule) {
      removeBlockedTag(matchedBlockedTagRule);
      showToast(t('tags.toastBlockRemoved', { rule: matchedBlockedTagRule }));
    }
    const nextState = useAppStore.getState();
    void pushBlockedTags(nextState.blockedTags, nextState.blockedTagsUpdatedAt);
  };

  const handleToggleLocal = (nextOn: boolean) => {
    if (!cleanTag) return;
    if (nextOn) {
      addQuickTag(cleanTag);
      showToast(t('tags.toastLocalAdded'), 'success');
    } else {
      removeQuickTag(matchedLocalTag || cleanTag);
      showToast(t('tags.toastLocalRemoved'));
    }
    const nextState = useAppStore.getState();
    void pushLocalFavoriteTags(nextState.quickTags, nextState.quickTagsUpdatedAt);
  };

  if (!cleanTag) return null;

  return (
    <BottomSheet open={open} onClose={onClose} title={t('tags.sheetTitle', { tag: td(cleanTag) })}>
      <div className="space-y-4">
        <InsetGroup>
          {isLoggedIn ? (
            <InsetRow
              icon={<Cloud className="w-4 h-4" />}
              label={t('tags.cloudOption')}
              sublabel={t('tags.cloudOptionDesc')}
              right={
                <LiquidSwitch
                  checked={Boolean(matchedCloudTag)}
                  disabled={cloudLoading || cloudMutation.isPending}
                  onChange={(v) => cloudMutation.mutate(v)}
                />
              }
            />
          ) : (
            <InsetRow
              icon={<Cloud className="w-4 h-4" />}
              label={t('tags.cloudOption')}
              sublabel={t('tags.loginHint')}
              onClick={() => {
                onClose();
                navigate('/favorites?tab=fav');
              }}
              right={
                <span className="text-[12.5px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                  {t('tags.goLogin')}
                </span>
              }
            />
          )}

          <InsetRow
            icon={<Bookmark className="w-4 h-4" />}
            label={t('tags.localOption')}
            sublabel={t('tags.localOptionDesc')}
            right={<LiquidSwitch checked={Boolean(matchedLocalTag)} onChange={handleToggleLocal} />}
          />

          <InsetRow
            icon={<ShieldBan className="w-4 h-4" />}
            label={t('tags.blockOption')}
            sublabel={t('tags.blockOptionDesc')}
            isLast
            right={<LiquidSwitch checked={Boolean(matchedBlockedTagRule)} onChange={handleToggleBlockTag} />}
          />
        </InsetGroup>

        <button
          type="button"
          onClick={() => {
            onClose();
            navigate(`/search?q=${encodeURIComponent(cleanTag)}&type=tag`);
          }}
          className="w-full min-h-[44px] inline-flex items-center justify-center gap-2 rounded-full text-[13.5px] font-semibold cursor-pointer liquid-tactile"
          style={{
            backgroundColor: 'var(--liquid-fill-soft)',
            border: '1px solid var(--liquid-separator)',
            color: 'var(--liquid-ink)',
          }}
        >
          <Search className="w-4 h-4" />
          {t('tags.searchThisTag')}
        </button>
      </div>
    </BottomSheet>
  );
}
