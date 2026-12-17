import { api } from '../api/client';
import { useAppStore } from '../stores/useAppStore';

let inflightBootSync: Promise<void> | null = null;

export async function pushBlockedTags(tags: string[], updatedAt: number): Promise<void> {
  try {
    await api.updatePreferences({
      blocked_tags: tags,
      blocked_tags_updated_at: updatedAt,
    });
  } catch {
    // 离线或 PIN 锁定期间保持本地持久化，下次同步时按 updatedAt 对齐
  }
}

export async function pushLocalFavoriteTags(tags: string[], updatedAt: number): Promise<void> {
  try {
    await api.updatePreferences({
      local_favorite_tags: tags,
      local_favorite_tags_updated_at: updatedAt,
    });
  } catch {
    // 离线或 PIN 锁定期间保持本地持久化，下次同步时按 updatedAt 对齐
  }
}

const DEFAULT_QUICK_TAGS_SET = new Set(['同人', '单行本', '全彩', '无修正', '中文', '短篇', '韩漫']);

export function syncPreferencesOnBoot(): Promise<void> {
  if (inflightBootSync) return inflightBootSync;
  inflightBootSync = (async () => {
    try {
      const remote = await api.getPreferences();
      const state = useAppStore.getState();

      // 1. 屏蔽词 LWW 双向同步（兼容首次带时间戳迁移）
      const remoteBlocked = remote.blocked_tags || [];
      const remoteBlockedTs = Number(remote.blocked_tags_updated_at ?? remote.updated_at ?? 0);
      const localBlocked = state.blockedTags || [];
      const localBlockedTs = Number(state.blockedTagsUpdatedAt || 0);

      if (remoteBlockedTs === 0) {
        if (localBlocked.length > 0) {
          const nextTs = localBlockedTs || Date.now();
          state.setBlockedTags(localBlocked, nextTs);
          await api.updatePreferences({
            blocked_tags: localBlocked,
            blocked_tags_updated_at: nextTs,
          });
        }
      } else if (localBlockedTs === 0 && localBlocked.length > 0) {
        // 旧版升级首次迁移：合并本地历史屏蔽词与服务端并确立时间戳
        const merged = await api.updatePreferences({
          blocked_tags: localBlocked,
          merge: true,
        });
        state.setBlockedTags(
          merged.blocked_tags || [],
          Number(merged.blocked_tags_updated_at ?? merged.updated_at ?? Date.now())
        );
      } else if (remoteBlockedTs > localBlockedTs) {
        state.setBlockedTags(remoteBlocked, remoteBlockedTs);
      } else if (localBlockedTs > remoteBlockedTs) {
        await api.updatePreferences({
          blocked_tags: localBlocked,
          blocked_tags_updated_at: localBlockedTs,
        });
      }

      // 2. 本地收藏标签同步（重新读取最新 store 状态，避免 await 期间的用户编辑被旧快照覆盖）
      const latestState = useAppStore.getState();
      const localQuick = latestState.quickTags || [];
      const remoteFavTs = Number(remote.local_favorite_tags_updated_at || 0);
      const localFavTs = Number(latestState.quickTagsUpdatedAt || 0);

      if (remoteFavTs === 0) {
        if (localQuick.length > 0) {
          const nextTs = localFavTs || Date.now();
          latestState.setQuickTags(localQuick, nextTs);
          await api.updatePreferences({
            local_favorite_tags: localQuick,
            local_favorite_tags_updated_at: nextTs,
          });
        }
        return;
      }

      const hasCustomLegacyQuickTags =
        localFavTs === 0 &&
        localQuick.some((t) => !DEFAULT_QUICK_TAGS_SET.has(t.trim()));

      if (hasCustomLegacyQuickTags) {
        const merged = await api.updatePreferences({
          local_favorite_tags: localQuick,
          merge: true,
        });
        latestState.setQuickTags(
          merged.local_favorite_tags || [],
          Number(merged.local_favorite_tags_updated_at || Date.now())
        );
      } else if (remoteFavTs > localFavTs) {
        latestState.setQuickTags(remote.local_favorite_tags || [], remoteFavTs);
      } else if (localFavTs > remoteFavTs) {
        await api.updatePreferences({
          local_favorite_tags: localQuick,
          local_favorite_tags_updated_at: localFavTs,
        });
      }
    } catch {
      // 忽略启动同步异常，避免影响首屏浏览
    } finally {
      inflightBootSync = null;
    }
  })();
  return inflightBootSync;
}
