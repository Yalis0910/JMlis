const SWR_PREFIX = 'jmlis_swr_v1:';

interface SwrEnvelope<T> {
  savedAt: number;
  data: T;
}

export function readSwrCache<T>(key: string, maxAgeMs = 7 * 24 * 60 * 60 * 1000): T | undefined {
  try {
    if (typeof window === 'undefined' || !window.localStorage) return undefined;
    const raw = window.localStorage.getItem(SWR_PREFIX + key);
    if (!raw) return undefined;
    const parsed = JSON.parse(raw) as SwrEnvelope<T>;
    if (!parsed || typeof parsed.savedAt !== 'number' || parsed.data === undefined) {
      return undefined;
    }
    if (maxAgeMs > 0 && Date.now() - parsed.savedAt > maxAgeMs) {
      window.localStorage.removeItem(SWR_PREFIX + key);
      return undefined;
    }
    return parsed.data;
  } catch {
    return undefined;
  }
}

export function writeSwrCache<T>(key: string, data: T): void {
  try {
    if (typeof window === 'undefined' || !window.localStorage) return;
    if (data === undefined || data === null) return;
    const env: SwrEnvelope<T> = { savedAt: Date.now(), data };
    window.localStorage.setItem(SWR_PREFIX + key, JSON.stringify(env));
  } catch {
    // 忽略 localStorage 配额满或隐私模式异常
  }
}

export function clearSwrCache(): void {
  try {
    if (typeof window === 'undefined' || !window.localStorage) return;
    const toRemove: string[] = [];
    for (let i = 0; i < window.localStorage.length; i += 1) {
      const k = window.localStorage.key(i);
      if (k && k.startsWith(SWR_PREFIX)) {
        toRemove.push(k);
      }
    }
    for (const k of toRemove) {
      window.localStorage.removeItem(k);
    }
  } catch {
    // 忽略隐私模式或存储访问异常
  }
}
