import { create } from 'zustand';
import { persist } from 'zustand/middleware';
import { normalizeHalfWidth } from '../utils/filter';
import type { AppLanguage, RemoteConversionMode } from '../utils/opencc';

export type ThemeMode = 'system' | 'light' | 'dark';
export type ReaderMode = 'vertical' | 'single-ltr' | 'single-rtl' | 'double';
export type CoverPrivacyMode = 'show' | 'blur' | 'hide';
export type ReaderBackdropMode = 'obsidian' | 'black' | 'paper';
export type GridDensity = 'auto' | 'comfortable' | 'compact' | 'dense';
export type { AppLanguage, RemoteConversionMode };

interface ToastState {
  id: number;
  message: string;
  tone: 'default' | 'error' | 'success';
}

interface AppStore {
  theme: ThemeMode;
  setTheme: (theme: ThemeMode) => void;
  language: AppLanguage;
  setLanguage: (language: AppLanguage) => void;
  remoteConversionMode: RemoteConversionMode;
  setRemoteConversionMode: (mode: RemoteConversionMode) => void;

  readerMode: ReaderMode;
  setReaderMode: (mode: ReaderMode) => void;
  preloadCount: number;
  setPreloadCount: (n: number) => void;
  fitWidth: boolean;
  setFitWidth: (v: boolean) => void;
  showThumbStrip: boolean;
  setShowThumbStrip: (v: boolean) => void;
  showCovers: boolean;
  setShowCovers: (v: boolean) => void;
  coverPrivacyMode: CoverPrivacyMode;
  setCoverPrivacyMode: (mode: CoverPrivacyMode) => void;
  gridDensity: GridDensity;
  setGridDensity: (density: GridDensity) => void;
  doublePageRtl: boolean;
  setDoublePageRtl: (v: boolean) => void;
  doublePageCoverOffset: boolean;
  setDoublePageCoverOffset: (v: boolean) => void;
  readerBrightness: number;
  setReaderBrightness: (v: number) => void;
  pageGap: number;
  setPageGap: (px: number) => void;
  readerDragLock: boolean;
  setReaderDragLock: (v: boolean) => void;
  readerSideInset: number;
  setReaderSideInset: (pct: number) => void;
  readerBg: ReaderBackdropMode;
  setReaderBg: (bg: ReaderBackdropMode) => void;
  novelReaderBg: ReaderBackdropMode;
  setNovelReaderBg: (bg: ReaderBackdropMode) => void;
  autoScrollSpeed: number;
  setAutoScrollSpeed: (pxPerSec: number) => void;
  downloadNotifications: boolean;
  setDownloadNotifications: (v: boolean) => void;
  blockedTags: string[];
  blockedTagsUpdatedAt: number;
  enrichBlockedTags: boolean;
  setEnrichBlockedTags: (v: boolean) => void;
  setBlockedTags: (tags: string[], updatedAt?: number) => void;
  addBlockedTag: (tag: string) => void;
  removeBlockedTag: (tag: string) => void;
  clearBlockedTags: () => void;
  commentBlockedKeywords: string[];
  addCommentBlockedKeyword: (keyword: string) => void;
  removeCommentBlockedKeyword: (keyword: string) => void;
  clearCommentBlockedKeywords: () => void;

  recentSearches: string[];
  addRecentSearch: (q: string) => void;
  removeRecentSearch: (q: string) => void;
  clearRecentSearches: () => void;

  quickTags: string[];
  quickTagsUpdatedAt: number;
  setQuickTags: (tags: string[], updatedAt?: number) => void;
  addQuickTag: (tag: string) => void;
  removeQuickTag: (tag: string) => void;
  favoriteTagsPanelOpen: boolean;
  setFavoriteTagsPanelOpen: (open: boolean) => void;
  favContentType: 'comic' | 'novel';
  setFavContentType: (type: 'comic' | 'novel') => void;

  pinRequired: boolean;
  setPinRequired: (v: boolean) => void;

  toast: ToastState | null;
  showToast: (message: string, tone?: ToastState['tone']) => void;
}

export const useAppStore = create<AppStore>()(
  persist(
    (set, get) => ({
      theme: 'system',
      setTheme: (theme) => set({ theme }),
      language: 'zh-Hans',
      setLanguage: (language) => set({ language }),
      remoteConversionMode: 'auto',
      setRemoteConversionMode: (remoteConversionMode) => set({ remoteConversionMode }),

      readerMode: 'vertical',
      setReaderMode: (readerMode) => set({ readerMode }),
      preloadCount: 6,
      setPreloadCount: (preloadCount) => set({ preloadCount: Math.max(1, Math.min(20, preloadCount)) }),
      fitWidth: true,
      setFitWidth: (fitWidth) => set({ fitWidth }),
      showThumbStrip: true,
      setShowThumbStrip: (showThumbStrip) => set({ showThumbStrip }),
      showCovers: true,
      setShowCovers: (showCovers) =>
        set({ showCovers, coverPrivacyMode: showCovers ? 'show' : 'hide' }),
      coverPrivacyMode: 'show',
      setCoverPrivacyMode: (coverPrivacyMode) =>
        set({ coverPrivacyMode, showCovers: coverPrivacyMode === 'show' }),
      gridDensity: 'auto',
      setGridDensity: (gridDensity) => set({ gridDensity }),
      doublePageRtl: false,
      setDoublePageRtl: (doublePageRtl) => set({ doublePageRtl }),
      doublePageCoverOffset: true,
      setDoublePageCoverOffset: (doublePageCoverOffset) => set({ doublePageCoverOffset }),
      readerBrightness: 100,
      setReaderBrightness: (readerBrightness) =>
        set({ readerBrightness: Math.max(40, Math.min(100, readerBrightness)) }),
      pageGap: 8,
      setPageGap: (pageGap) => set({ pageGap }),
      readerDragLock: false,
      setReaderDragLock: (readerDragLock) => set({ readerDragLock }),
      readerSideInset: 0,
      setReaderSideInset: (readerSideInset) =>
        set({ readerSideInset: Math.max(0, Math.min(30, Math.round(readerSideInset))) }),
      readerBg: 'obsidian',
      setReaderBg: (readerBg) => set({ readerBg }),
      novelReaderBg: 'paper',
      setNovelReaderBg: (novelReaderBg) => set({ novelReaderBg }),
      autoScrollSpeed: 40,
      setAutoScrollSpeed: (autoScrollSpeed) =>
        set({ autoScrollSpeed: Math.max(10, Math.min(180, autoScrollSpeed)) }),
      downloadNotifications: false,
      setDownloadNotifications: (downloadNotifications) => set({ downloadNotifications }),
      blockedTags: [],
      blockedTagsUpdatedAt: 0,
      enrichBlockedTags: true,
      setEnrichBlockedTags: (enrichBlockedTags) => set({ enrichBlockedTags }),
      setBlockedTags: (tags, updatedAt) => {
        const seen = new Set<string>();
        const cleaned: string[] = [];
        for (const t of tags) {
          const v = t.trim();
          if (v && !seen.has(v.toLowerCase())) {
            seen.add(v.toLowerCase());
            cleaned.push(v);
          }
        }
        set({
          blockedTags: cleaned,
          blockedTagsUpdatedAt: updatedAt ?? Date.now(),
        });
      },
      addBlockedTag: (tag) => {
        const clean = tag.trim();
        if (!clean) return;
        const exists = get().blockedTags.some((t) => t.toLowerCase() === clean.toLowerCase());
        if (!exists) {
          set({
            blockedTags: [...get().blockedTags, clean],
            blockedTagsUpdatedAt: Date.now(),
          });
        }
      },
      removeBlockedTag: (tag) =>
        set({
          blockedTags: get().blockedTags.filter((t) => t !== tag),
          blockedTagsUpdatedAt: Date.now(),
        }),
      clearBlockedTags: () =>
        set({
          blockedTags: [],
          blockedTagsUpdatedAt: Date.now(),
        }),
      commentBlockedKeywords: [],
      addCommentBlockedKeyword: (keyword) => {
        const clean = normalizeHalfWidth(keyword);
        if (!clean) return;
        const lower = clean.toLowerCase();
        const exists = get().commentBlockedKeywords.some(
          (k) => normalizeHalfWidth(k).toLowerCase() === lower
        );
        if (!exists) {
          set({ commentBlockedKeywords: [...get().commentBlockedKeywords, clean] });
        }
      },
      removeCommentBlockedKeyword: (keyword) => {
        const targetLower = normalizeHalfWidth(keyword).toLowerCase();
        set({
          commentBlockedKeywords: get().commentBlockedKeywords.filter(
            (k) => k !== keyword && normalizeHalfWidth(k).toLowerCase() !== targetLower
          ),
        });
      },
      clearCommentBlockedKeywords: () => set({ commentBlockedKeywords: [] }),

      recentSearches: [],
      addRecentSearch: (q) => {
        const clean = q.trim();
        if (!clean) return;
        const next = [clean, ...get().recentSearches.filter((x) => x !== clean)].slice(0, 16);
        set({ recentSearches: next });
      },
      removeRecentSearch: (q) => set({ recentSearches: get().recentSearches.filter((x) => x !== q) }),
      clearRecentSearches: () => set({ recentSearches: [] }),

      quickTags: ['同人', '单行本', '全彩', '无修正', '中文', '短篇', '韩漫'],
      quickTagsUpdatedAt: 0,
      setQuickTags: (tags, updatedAt) => {
        const seen = new Set<string>();
        const cleaned: string[] = [];
        for (const t of tags) {
          const v = t.trim();
          if (v && !seen.has(v.toLowerCase())) {
            seen.add(v.toLowerCase());
            cleaned.push(v);
          }
        }
        set({
          quickTags: cleaned,
          quickTagsUpdatedAt: updatedAt ?? Date.now(),
        });
      },
      addQuickTag: (tag) => {
        const clean = tag.trim();
        if (!clean) return;
        const exists = get().quickTags.some((t) => t.toLowerCase() === clean.toLowerCase());
        if (exists) return;
        set({
          quickTags: [...get().quickTags, clean],
          quickTagsUpdatedAt: Date.now(),
        });
      },
      removeQuickTag: (tag) => {
        const clean = tag.trim().toLowerCase();
        set({
          quickTags: get().quickTags.filter((t) => t.trim().toLowerCase() !== clean),
          quickTagsUpdatedAt: Date.now(),
        });
      },
      favoriteTagsPanelOpen: true,
      setFavoriteTagsPanelOpen: (favoriteTagsPanelOpen) => set({ favoriteTagsPanelOpen }),
      favContentType: 'comic',
      setFavContentType: (favContentType) => set({ favContentType }),

      pinRequired: false,
      setPinRequired: (pinRequired) => set({ pinRequired }),

      toast: null,
      showToast: (message, tone = 'default') => {
        const id = Date.now();
        set({ toast: { id, message, tone } });
        setTimeout(() => {
          if (get().toast?.id === id) set({ toast: null });
        }, 2800);
      },
    }),
    {
      name: 'jm-panel-store',
      partialize: (state) => ({
        theme: state.theme,
        language: state.language,
        remoteConversionMode: state.remoteConversionMode,
        readerMode: state.readerMode,
        preloadCount: state.preloadCount,
        fitWidth: state.fitWidth,
        showThumbStrip: state.showThumbStrip,
        showCovers: state.showCovers,
        coverPrivacyMode: state.coverPrivacyMode,
        doublePageRtl: state.doublePageRtl,
        doublePageCoverOffset: state.doublePageCoverOffset,
        readerBrightness: state.readerBrightness,
        pageGap: state.pageGap,
        readerDragLock: state.readerDragLock,
        readerSideInset: state.readerSideInset,
        readerBg: state.readerBg,
        novelReaderBg: state.novelReaderBg,
        autoScrollSpeed: state.autoScrollSpeed,
        downloadNotifications: state.downloadNotifications,
        blockedTags: state.blockedTags,
        blockedTagsUpdatedAt: state.blockedTagsUpdatedAt,
        commentBlockedKeywords: state.commentBlockedKeywords,
        enrichBlockedTags: state.enrichBlockedTags,
        recentSearches: state.recentSearches,
        quickTags: state.quickTags,
        quickTagsUpdatedAt: state.quickTagsUpdatedAt,
        favoriteTagsPanelOpen: state.favoriteTagsPanelOpen,
        favContentType: state.favContentType,
      }),
    }
  )
);
