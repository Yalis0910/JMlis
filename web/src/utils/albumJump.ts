import type { QueryClient } from '@tanstack/react-query';
import { api, ApiError } from '../api/client';

export function extractComicIdQuery(raw: string): string | null {
  const m = raw.trim().match(/^(?:jm)?(\d{4,8})$/i);
  return m ? m[1] : null;
}

export type ComicLookupOutcome =
  | { matched: false }
  | { matched: true; found: true; albumId: string }
  | { matched: true; found: false; albumId: string; notFound: boolean; errorMessage: string };

/**
 * 若输入为 JM 车牌号（纯 4~8 位数字或 JM+数字），先验证详情接口：
 * 存在则交由调用方直接跳转详情页；不存在或网络异常则返回明确状态供搜索页展示提示。
 */
export async function lookupComicById(
  rawQuery: string,
  queryClient: QueryClient
): Promise<ComicLookupOutcome> {
  const albumId = extractComicIdQuery(rawQuery);
  if (!albumId) return { matched: false };

  try {
    await queryClient.fetchQuery({
      queryKey: ['album', albumId],
      queryFn: () => api.getAlbum(albumId),
      staleTime: 60_000,
      retry: false,
    });
    return { matched: true, found: true, albumId };
  } catch (err) {
    const isNotFound =
      err instanceof ApiError &&
      (err.status === 404 || /不存在|未找到|MissingAlbum/i.test(err.message));
    return {
      matched: true,
      found: false,
      albumId,
      notFound: isNotFound,
      errorMessage: err instanceof Error ? err.message : '车号查询失败',
    };
  }
}
