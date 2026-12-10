import type { AlbumSummary } from '../api/client';
import { convertTraditionalToSimplified } from './opencc';

export function filterBlockedAlbums<T extends Pick<AlbumSummary, 'title' | 'author' | 'tags'>>(
  albums: T[],
  blockedTags: string[]
): { visible: T[]; hiddenCount: number } {
  if (!blockedTags || blockedTags.length === 0 || albums.length === 0) {
    return { visible: albums, hiddenCount: 0 };
  }
  const needles = blockedTags
    .map((t) => convertTraditionalToSimplified(t.trim()).toLowerCase())
    .filter(Boolean);
  if (needles.length === 0) {
    return { visible: albums, hiddenCount: 0 };
  }
  const visible: T[] = [];
  let hiddenCount = 0;
  for (const album of albums) {
    const rawHaystack = [
      album.title || '',
      album.author || '',
      ...(album.tags || []),
    ]
      .join(' ')
      .toLowerCase();
    const normHaystack = convertTraditionalToSimplified(rawHaystack).toLowerCase();
    if (needles.some((n) => rawHaystack.includes(n) || normHaystack.includes(n))) {
      hiddenCount++;
    } else {
      visible.push(album);
    }
  }
  return { visible, hiddenCount };
}
