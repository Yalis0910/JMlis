import React, { useEffect } from 'react';
import { BrowserRouter, Navigate, Route, Routes } from 'react-router-dom';
import { QueryClient, QueryClientProvider, useQuery } from '@tanstack/react-query';
import { api, ApiError, getPanelToken } from './api/client';
import { useAppStore } from './stores/useAppStore';
import { clearSwrCache } from './utils/swrCache';
import { syncPreferencesOnBoot } from './utils/tagSync';
import { LiquidLayout } from './components/liquid/LiquidLayout';
import { LiquidGlass } from './components/liquid/LiquidGlass';
import { PinLockScreen } from './components/liquid/PinLockScreen';
import { HomePage } from './features/home/HomePage';
import { SectionListPage } from './features/home/SectionListPage';
import { ExplorePage } from './features/explore/ExplorePage';
import { SearchPage } from './features/search/SearchPage';
import { AlbumDetailPage } from './features/album/AlbumDetailPage';
import { DownloadsPage } from './features/downloads/DownloadsPage';
import { FavoritesPage } from './features/favorites/FavoritesPage';
import { SettingsPage } from './features/settings/SettingsPage';
import { ReaderPage } from './features/reader/ReaderPage';
import { NovelsPage } from './features/novel/NovelsPage';
import { NovelDetailPage } from './features/novel/NovelDetailPage';
import { NovelReaderPage } from './features/novel/NovelReaderPage';
import { CreatorsPage } from './features/creator/CreatorsPage';
import { CreatorAuthorPage } from './features/creator/CreatorAuthorPage';
import { CreatorWorkDetailPage } from './features/creator/CreatorWorkDetailPage';

const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      staleTime: 2 * 60 * 1000,
      gcTime: 15 * 60 * 1000,
      retry: (count, err) => {
        if (err instanceof ApiError && err.status === 401) {
          clearSwrCache();
          useAppStore.getState().setPinRequired(true);
          return false;
        }
        return count < 1;
      },
      refetchOnWindowFocus: false,
    },
  },
});

function ThemeWatcher() {
  const theme = useAppStore((s) => s.theme);
  const language = useAppStore((s) => s.language);

  useEffect(() => {
    document.documentElement.lang = language;
  }, [language]);

  useEffect(() => {
    const apply = () => {
      const dark =
        theme === 'dark' ||
        (theme === 'system' && window.matchMedia?.('(prefers-color-scheme: dark)').matches);
      document.documentElement.setAttribute('data-theme', dark ? 'dark' : 'light');
      const meta = document.querySelector('meta[name="theme-color"]');
      if (meta) {
        meta.setAttribute('content', dark ? '#0E1619' : '#F3F2ED');
      }
    };
    apply();
    const mq = window.matchMedia?.('(prefers-color-scheme: dark)');
    mq?.addEventListener('change', apply);
    return () => mq?.removeEventListener('change', apply);
  }, [theme]);

  return null;
}

function GlobalToastViewport() {
  const toast = useAppStore((s) => s.toast);
  if (!toast) return null;
  return (
    <div className="fixed top-20 left-1/2 -translate-x-1/2 z-[90] pointer-events-none animate-liquid-in">
      <LiquidGlass variant="tinted" radius={999} className="px-5 py-2.5">
        <span
          className="text-[13.5px] font-medium"
          style={{
            color:
              toast.tone === 'error'
                ? 'var(--liquid-danger)'
                : toast.tone === 'success'
                  ? 'var(--liquid-success)'
                  : 'var(--liquid-ink)',
          }}
        >
          {toast.message}
        </span>
      </LiquidGlass>
    </div>
  );
}

function AppShell() {
  const { pinRequired, setPinRequired } = useAppStore();

  const { data: health, isPending: healthPending, isError: healthError } = useQuery({
    queryKey: ['health'],
    queryFn: api.health,
  });

  const hasToken = Boolean(getPanelToken());
  const needsPinGate = pinRequired || Boolean(health?.pin_enabled && !hasToken);

  useEffect(() => {
    if (health?.pin_enabled && !hasToken) {
      clearSwrCache();
      setPinRequired(true);
    } else if (health) {
      void syncPreferencesOnBoot();
    }
  }, [health, hasToken, setPinRequired]);

  if (needsPinGate) {
    return (
      <PinLockScreen
        onUnlocked={() => {
          queryClient.invalidateQueries();
          void syncPreferencesOnBoot();
        }}
      />
    );
  }

  if (!hasToken && healthPending && !healthError) {
    return <div className="min-h-screen" style={{ backgroundColor: 'var(--liquid-canvas)' }} />;
  }

  return (
    <>
      <Routes>
        <Route element={<LiquidLayout />}>
          <Route path="/" element={<HomePage />} />
          <Route path="/section" element={<SectionListPage />} />
          <Route path="/explore" element={<ExplorePage />} />
          <Route path="/search" element={<SearchPage />} />
          <Route path="/album/:id" element={<AlbumDetailPage />} />
          <Route path="/downloads" element={<DownloadsPage />} />
          <Route path="/favorites" element={<FavoritesPage />} />
          <Route path="/novels" element={<NovelsPage />} />
          <Route path="/novel/:id" element={<NovelDetailPage />} />
          <Route path="/creators" element={<CreatorsPage />} />
          <Route path="/creator/:id" element={<CreatorAuthorPage />} />
          <Route path="/creator-work/:id" element={<CreatorWorkDetailPage />} />
          <Route path="/settings" element={<SettingsPage />} />
        </Route>
        <Route path="/novel/:id/chapter/:ncid" element={<NovelReaderPage />} />
        <Route path="/read/:source/:albumId/:photoId" element={<ReaderPage />} />
        <Route path="*" element={<Navigate to="/" replace />} />
      </Routes>
      <GlobalToastViewport />
    </>
  );
}

export default function App() {
  return (
    <QueryClientProvider client={queryClient}>
      <BrowserRouter>
        <ThemeWatcher />
        <AppShell />
      </BrowserRouter>
    </QueryClientProvider>
  );
}
