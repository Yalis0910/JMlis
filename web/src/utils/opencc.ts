import { Converter } from 'opencc-js/t2cn';

export type AppLanguage = 'zh-Hans' | 'zh-Hant' | 'en';
export type RemoteConversionMode = 'auto' | 'always' | 'off';

const MAX_CACHE_SIZE = 2000;
const conversionCache = new Map<string, string>();
let twpToCnConverter: ((text: string) => string) | null = null;

function getConverter(): (text: string) => string {
  if (!twpToCnConverter) {
    twpToCnConverter = Converter({ from: 'twp', to: 'cn' });
  }
  return twpToCnConverter;
}

function isAsciiOnly(text: string): boolean {
  for (let i = 0; i < text.length; i += 1) {
    if (text.charCodeAt(i) > 0x7f) return false;
  }
  return true;
}

/**
 * Determine whether remote JM server strings should be converted from Traditional to Simplified Chinese.
 */
export function shouldConvertRemoteTraditional(
  language: AppLanguage,
  mode: RemoteConversionMode
): boolean {
  if (mode === 'always') return true;
  if (mode === 'off') return false;
  return language === 'zh-Hans';
}

/**
 * Convert Traditional Chinese text to Simplified Chinese using OpenCC (twp -> cn) with an LRU cache.
 */
export function convertTraditionalToSimplified(text?: string | null): string {
  if (!text) return '';
  if (isAsciiOnly(text)) return text;

  const cached = conversionCache.get(text);
  if (cached !== undefined) {
    conversionCache.delete(text);
    conversionCache.set(text, cached);
    return cached;
  }

  const converted = getConverter()(text);
  if (conversionCache.size >= MAX_CACHE_SIZE) {
    const oldestKey = conversionCache.keys().next().value;
    if (oldestKey !== undefined) {
      conversionCache.delete(oldestKey);
    }
  }
  conversionCache.set(text, converted);
  return converted;
}
