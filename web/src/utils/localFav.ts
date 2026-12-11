import { api, type LocalShelf } from '../api/client';

export const DEFAULT_LOCAL_FAV_SHELF_ID = 'default_local_fav';

export function isDefaultLocalFavShelf(shelf: LocalShelf): boolean {
  if (shelf.shelf_id === DEFAULT_LOCAL_FAV_SHELF_ID) return true;
  const clean = shelf.name.trim().toLowerCase();
  return clean === '本地收藏' || clean === '本機收藏' || clean === 'local favorites';
}

export async function toggleDefaultLocalFavorite(params: {
  albumId: string;
  title: string;
  author?: string;
  coverUrl?: string;
  tags?: string[];
  defaultShelfName: string;
}): Promise<{ added: boolean; shelf: LocalShelf; shelfIds: string[] }> {
  const [shelves, joined] = await Promise.all([
    api.listShelves(),
    api.listAlbumShelves(params.albumId),
  ]);

  let target = shelves.find(isDefaultLocalFavShelf);
  let added: boolean;

  if (target && joined.includes(target.shelf_id)) {
    await api.removeShelfItem(target.shelf_id, params.albumId);
    added = false;
  } else {
    if (!target) {
      target = await api.saveShelf({
        shelf_id: DEFAULT_LOCAL_FAV_SHELF_ID,
        name: params.defaultShelfName,
      });
    }
    await api.addShelfItem(target.shelf_id, {
      album_id: params.albumId,
      title: params.title,
      author: params.author || '',
      cover_url: params.coverUrl || '',
      tags: params.tags || [],
    });
    added = true;
  }

  const shelfIds = await api.listAlbumShelves(params.albumId);
  return { added, shelf: target, shelfIds };
}
