import type { CategoriesMeta } from '../api/client';
import { convertTraditionalToSimplified, type AppLanguage } from './opencc';

export interface CategoryOption {
  value: string;
  label: string;
}

export interface SubCategoryOption {
  slug: string;
  name: string;
}

export const FALLBACK_CATEGORIES: CategoryOption[] = [
  { value: '0', label: '全部' },
  { value: 'doujin', label: '同人' },
  { value: 'single', label: '单行本' },
  { value: 'short', label: '短篇' },
  { value: 'hanman', label: '韩漫' },
  { value: 'meiman', label: 'English / 美漫' },
  { value: 'another', label: '其他' },
  { value: 'another_cosplay', label: 'Cosplay' },
  { value: '3D', label: '3D' },
  { value: '禁漫漢化組', label: '禁漫汉化组' },
];

export const FALLBACK_SUB_CATEGORIES: Record<string, SubCategoryOption[]> = {
  doujin: [
    { slug: 'chinese', name: '汉化' },
    { slug: 'japanese', name: '日语' },
    { slug: 'CG', name: 'CG' },
    { slug: 'no_mosaic', name: '去码' },
    { slug: 'coloring', name: '上色' },
  ],
  single: [
    { slug: 'chinese', name: '汉化' },
    { slug: 'japanese', name: '日语' },
    { slug: 'youth', name: '青年' },
    { slug: 'no_mosaic', name: '去码' },
    { slug: 'coloring', name: '上色' },
  ],
  short: [
    { slug: 'chinese', name: '汉化' },
    { slug: 'japanese', name: '日语' },
    { slug: 'no_mosaic', name: '去码' },
    { slug: 'coloring', name: '上色' },
  ],
  another: [
    { slug: 'other', name: '其他' },
    { slug: '3d', name: '3D' },
    { slug: 'cosplay', name: 'Cosplay' },
  ],
  hanman: [{ slug: 'chinese', name: '汉化' }],
  meiman: [
    { slug: 'irodori', name: 'IRODORI' },
    { slug: 'fakku', name: 'FAKKU' },
    { slug: '18scan', name: '18scan' },
    { slug: 'manhwa', name: 'Manhwa' },
    { slug: 'comic', name: 'Comic' },
    { slug: 'other', name: 'Other' },
  ],
};

const CATEGORY_LABELS: Record<AppLanguage, Record<string, string>> = {
  'zh-Hans': {
    '0': '全部',
    doujin: '同人',
    single: '单行本',
    short: '短篇',
    hanman: '韩漫',
    meiman: 'English / 美漫',
    another: '其他',
    another_cosplay: 'Cosplay',
    '3D': '3D',
    禁漫漢化組: '禁漫汉化组',
  },
  'zh-Hant': {
    '0': '全部',
    doujin: '同人',
    single: '單行本',
    short: '短篇',
    hanman: '韓漫',
    meiman: 'English / 美漫',
    another: '其他',
    another_cosplay: 'Cosplay',
    '3D': '3D',
    禁漫漢化組: '禁漫漢化組',
  },
  en: {
    '0': 'All',
    doujin: 'Doujin',
    single: 'Tankobon',
    short: 'Short',
    hanman: 'Korean',
    meiman: 'English Manga',
    another: 'Other',
    another_cosplay: 'Cosplay',
    '3D': '3D',
    禁漫漢化組: 'JM Fansub',
  },
};

const SUB_CATEGORY_LABELS: Record<AppLanguage, Record<string, string>> = {
  'zh-Hans': {
    chinese: '汉化',
    japanese: '日语',
    CG: 'CG',
    no_mosaic: '去码',
    coloring: '上色',
    youth: '青年',
    other: '其他',
    '3d': '3D',
    cosplay: 'Cosplay',
    irodori: 'IRODORI',
    fakku: 'FAKKU',
    '18scan': '18scan',
    manhwa: 'Manhwa',
    comic: 'Comic',
  },
  'zh-Hant': {
    chinese: '漢化',
    japanese: '日語',
    CG: 'CG',
    no_mosaic: '去碼',
    coloring: '上色',
    youth: '青年',
    other: '其他',
    '3d': '3D',
    cosplay: 'Cosplay',
    irodori: 'IRODORI',
    fakku: 'FAKKU',
    '18scan': '18scan',
    manhwa: 'Manhwa',
    comic: 'Comic',
  },
  en: {
    chinese: 'Chinese',
    japanese: 'Japanese',
    CG: 'CG',
    no_mosaic: 'Uncensored',
    coloring: 'Colored',
    youth: 'Seinen',
    other: 'Other',
    '3d': '3D',
    cosplay: 'Cosplay',
    irodori: 'IRODORI',
    fakku: 'FAKKU',
    '18scan': '18scan',
    manhwa: 'Manhwa',
    comic: 'Comic',
  },
};

export function localizeCategoryLabel(
  value: string,
  rawLabel: string,
  language: AppLanguage,
  convertRemote: boolean
): string {
  const mapped = CATEGORY_LABELS[language]?.[value];
  if (mapped) return mapped;
  return convertRemote ? convertTraditionalToSimplified(rawLabel) : rawLabel;
}

export function localizeSubCategoryLabel(
  slug: string,
  rawName: string,
  language: AppLanguage,
  convertRemote: boolean
): string {
  const mapped = SUB_CATEGORY_LABELS[language]?.[slug];
  if (mapped) return mapped;
  return convertRemote ? convertTraditionalToSimplified(rawName) : rawName;
}

const ALLOWED_SEARCH_CATEGORIES = new Set(['another_cosplay', '3D', '禁漫漢化組']);

/** 合并服务端 /categories 动态元数据与本地兜底主分类，按 slug 与 label 双重去重，并保留已适配的搜索快捷项。 */
export function resolveCategories(meta?: CategoriesMeta): CategoryOption[] {
  const map = new Map<string, string>();
  const seenLabels = new Set<string>();
  for (const item of FALLBACK_CATEGORIES) {
    map.set(item.value, item.label);
    seenLabels.add(item.label.toLowerCase());
  }
  for (const raw of meta?.categories || []) {
    const slug = String(raw.slug ?? '').trim();
    const id = String(raw.id ?? '').trim();
    const value = slug || id || '0';
    if (raw.type === 'search' && !ALLOWED_SEARCH_CATEGORIES.has(value)) continue;
    const label = String(raw.name ?? raw.title ?? '').trim();
    if (!value || !label) continue;
    if (!map.has(value) && !seenLabels.has(label.toLowerCase())) {
      map.set(value, label);
      seenLabels.add(label.toLowerCase());
    }
  }
  return Array.from(map.entries()).map(([value, label]) => ({ value, label }));
}

export function resolveSubCategories(meta: CategoriesMeta | undefined, category: string): SubCategoryOption[] {
  const fromMeta = meta?.sub_categories?.[category];
  if (Array.isArray(fromMeta) && fromMeta.length > 0) return fromMeta;
  return FALLBACK_SUB_CATEGORIES[category] || [];
}

/** 从 /categories 返回的 blocks 块中提取官方热门标签列表。 */
export function extractHotTags(meta?: CategoriesMeta, limit = 18): string[] {
  const seen = new Set<string>();
  const tags: string[] = [];
  for (const block of meta?.blocks || []) {
    const items = Array.isArray(block.content) ? block.content : [];
    for (const entry of items) {
      const text =
        typeof entry === 'string'
          ? entry.trim()
          : String((entry as Record<string, unknown>)?.name ?? (entry as Record<string, unknown>)?.title ?? '').trim();
      if (!text || seen.has(text)) continue;
      seen.add(text);
      tags.push(text);
      if (tags.length >= limit) return tags;
    }
  }
  return tags;
}
