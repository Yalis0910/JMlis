import { useEffect, useMemo, useState } from 'react';
import { api } from '../api/client';
import { useAppStore } from '../stores/useAppStore';
import {
  compileBlockRules,
  filterBlockedAlbums,
  type BlockableAlbum,
} from '../utils/filter';

const MAX_CLIENT_CACHE = 4000;
const resolvedTagsCache = new Map<string, string[]>();
const attemptedNoTags = new Set<string>();
const inflightIds = new Set<string>();
const listeners = new Set<() => void>();

function markAttemptedEmpty(aid: string) {
  if (attemptedNoTags.size >= MAX_CLIENT_CACHE) {
    const oldest = attemptedNoTags.values().next().value;
    if (oldest !== undefined) attemptedNoTags.delete(oldest);
  }
  attemptedNoTags.add(aid);
}

function rememberTags(aid: string, tags: string[]) {
  if (resolvedTagsCache.size >= MAX_CLIENT_CACHE) {
    const oldest = resolvedTagsCache.keys().next().value;
    if (oldest !== undefined) resolvedTagsCache.delete(oldest);
  }
  resolvedTagsCache.set(aid, tags);
  if (tags.length === 0) {
    markAttemptedEmpty(aid);
  } else {
    attemptedNoTags.delete(aid);
  }
}

function notifyEnrichmentListeners() {
  for (const listener of listeners) {
    listener();
  }
}

export function seedResolvedAlbumTags(albumId: string, tags: string[]) {
  const aid = String(albumId || '').trim();
  if (!aid) return;
  rememberTags(aid, tags);
}

/**
 * 仅在存在需要匹配标签的屏蔽规则且开启自动补全时，后台批量拉取缺失 tags。
 * 不阻塞首屏渲染；命中客户端内存缓存的 ID 零请求直接回填。
 */
export function useAlbumTagEnrichment(
  albums: Array<{ album_id: string; tags?: string[] }>,
  options?: {
    htmlHint?: Record<string, unknown>;
    enabled?: boolean;
    maxBatch?: number;
  }
): number {
  const blockedTags = useAppStore((s) => s.blockedTags);
  const enrichBlockedTags = useAppStore((s) => s.enrichBlockedTags);
  const [revision, setRevision] = useState(0);

  useEffect(() => {
    const bump = () => setRevision((r) => r + 1);
    listeners.add(bump);
    return () => {
      listeners.delete(bump);
    };
  }, []);

  const needsTagMatching = useMemo(() => {
    if (!enrichBlockedTags || options?.enabled === false) return false;
    const rules = compileBlockRules(blockedTags);
    return rules.some((r) => r.scope === 'all' || r.scope === 'tag');
  }, [blockedTags, enrichBlockedTags, options?.enabled]);

  const htmlHintKey = options?.htmlHint ? JSON.stringify(options.htmlHint) : '';
  const albumsKey = albums.map((a) => a.album_id).join(',');

  useEffect(() => {
    for (const a of albums) {
      if (a.album_id && a.tags && a.tags.length > 0) {
        rememberTags(String(a.album_id), a.tags);
      }
    }

    if (!needsTagMatching || albums.length === 0) return;

    const maxBatch = Math.min(80, options?.maxBatch ?? 40);
    const missing: string[] = [];
    const seen = new Set<string>();
    for (const a of albums) {
      const aid = String(a.album_id || '').trim();
      if (!aid || seen.has(aid)) continue;
      seen.add(aid);
      if (a.tags && a.tags.length > 0) continue;
      if (resolvedTagsCache.has(aid) || attemptedNoTags.has(aid) || inflightIds.has(aid)) continue;
      missing.push(aid);
      if (missing.length >= maxBatch) break;
    }

    if (missing.length === 0) return;

    for (const aid of missing) inflightIds.add(aid);
    const parsedHint = htmlHintKey ? (JSON.parse(htmlHintKey) as Record<string, unknown>) : undefined;

    api
      .fetchAlbumTagsBatch(missing, {
        fetchMissing: true,
        htmlHint: parsedHint,
      })
      .then((res) => {
        const map = res.tags_map || {};
        const attemptedSet = Array.isArray(res.attempted_ids) ? new Set(res.attempted_ids) : null;
        let updated = false;
        for (const aid of missing) {
          const got = map[aid];
          if (Array.isArray(got)) {
            rememberTags(aid, got);
            updated = true;
          } else if (!res.circuit_open && attemptedSet && attemptedSet.has(aid)) {
            markAttemptedEmpty(aid);
          }
        }
        if (updated) {
          notifyEnrichmentListeners();
        }
      })
      .catch(() => {
        // 后台补全失败时静默降级，不影响主列表浏览
      })
      .finally(() => {
        for (const aid of missing) inflightIds.delete(aid);
      });
  }, [needsTagMatching, albumsKey, htmlHintKey, options?.maxBatch]);

  return revision;
}

export function applyCachedTagsToAlbums<T extends BlockableAlbum & { album_id: string }>(
  albums: T[],
  _revision?: number
): T[] {
  if (albums.length === 0 || resolvedTagsCache.size === 0) return albums;
  let changed = false;
  const next = albums.map((album) => {
    if (album.tags && album.tags.length > 0) return album;
    const cached = resolvedTagsCache.get(String(album.album_id));
    if (cached && cached.length > 0) {
      changed = true;
      return { ...album, tags: cached };
    }
    return album;
  });
  return changed ? next : albums;
}

export function useEnrichedBlockedAlbums<T extends BlockableAlbum & { album_id: string }>(
  albums: T[],
  options?: {
    htmlHint?: Record<string, unknown>;
    enabled?: boolean;
    maxBatch?: number;
  }
): { visible: T[]; hiddenCount: number } {
  const blockedTags = useAppStore((s) => s.blockedTags);
  const revision = useAlbumTagEnrichment(albums, options);
  return useMemo(() => {
    const hydrated = applyCachedTagsToAlbums(albums, revision);
    return filterBlockedAlbums(hydrated, blockedTags);
  }, [albums, blockedTags, revision]);
}
