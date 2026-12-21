import React, { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { NavLink, Outlet, useLocation, useNavigate } from 'react-router-dom';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import {
  BookText,
  Compass,
  Download,
  FolderHeart,
  LayoutGrid,
  Moon,
  Palette,
  Search,
  Settings,
  Sun,
  X,
} from 'lucide-react';
import { api, getPanelToken } from '../../api/client';
import { useI18n } from '../../i18n/useI18n';
import { useAppStore } from '../../stores/useAppStore';
import { lookupComicById } from '../../utils/albumJump';
import { syncPreferencesOnBoot } from '../../utils/tagSync';
import { LiquidGlass } from './LiquidGlass';

const DESKTOP_NAV = [
  { to: '/', labelKey: 'nav.discover' as const, icon: Compass, end: true },
  { to: '/explore', labelKey: 'nav.explore' as const, icon: LayoutGrid },
  { to: '/novels', labelKey: 'nav.novels' as const, icon: BookText },
  { to: '/creators', labelKey: 'nav.creators' as const, icon: Palette },
  { to: '/downloads', labelKey: 'nav.downloads' as const, icon: Download },
  { to: '/favorites', labelKey: 'nav.favorites' as const, icon: FolderHeart },
];

const MOBILE_TABS = [
  { to: '/', labelKey: 'nav.discover' as const, icon: Compass, end: true },
  { to: '/explore', labelKey: 'nav.exploreShort' as const, icon: LayoutGrid },
  { to: '/downloads', labelKey: 'nav.downloadsShort' as const, icon: Download },
  { to: '/favorites', labelKey: 'nav.favoritesShort' as const, icon: FolderHeart },
];

function BrandLogo({ size = 32 }: { size?: number }) {
  const [err, setErr] = useState(false);
  if (err) {
    return (
      <div
        className="rounded-full flex items-center justify-center text-white font-semibold shrink-0 text-[12px]"
        style={{ width: size, height: size, backgroundColor: 'var(--liquid-scene)' }}
      >
        JL
      </div>
    );
  }
  return (
    <img
      src="/icon.png"
      alt="JMlis"
      onError={() => setErr(true)}
      className="rounded-full object-cover shrink-0 ring-1 ring-white/30"
      style={{ width: size, height: size }}
    />
  );
}

function QuickSearchModal({ open, onClose }: { open: boolean; onClose: () => void }) {
  const { t, td } = useI18n();
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const { recentSearches, quickTags, addRecentSearch } = useAppStore();
  const [q, setQ] = useState('');
  const [lookingUp, setLookingUp] = useState(false);

  const { data: hotTagsData } = useQuery({
    queryKey: ['hotTags'],
    queryFn: api.getHotTags,
    enabled: open,
    staleTime: 10 * 60 * 1000,
  });

  const lookupSeqRef = useRef(0);
  const openRef = useRef(open);
  openRef.current = open;

  useEffect(() => {
    if (!open) {
      lookupSeqRef.current += 1;
      return;
    }
    setQ('');
    setLookingUp(false);
    const onEsc = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onEsc);
    return () => window.removeEventListener('keydown', onEsc);
  }, [open, onClose]);

  if (!open) return null;

  const go = async (keyword: string, type = 'all', bypassIdLookup = false) => {
    const clean = keyword.trim();
    if (!clean || lookingUp) return;
    addRecentSearch(clean);
    const seq = ++lookupSeqRef.current;
    if (type === 'all' && !bypassIdLookup) {
      setLookingUp(true);
      try {
        const res = await lookupComicById(clean, queryClient);
        if (!openRef.current || lookupSeqRef.current !== seq) return;
        if (res.matched) {
          onClose();
          if (res.found) {
            navigate(`/album/${res.albumId}`);
            return;
          }
          if (res.notFound) {
            navigate(`/search?q=${encodeURIComponent(clean)}&missing=${encodeURIComponent(res.albumId)}`);
            return;
          }
        }
      } finally {
        if (lookupSeqRef.current === seq) {
          setLookingUp(false);
        }
      }
    }
    if (!openRef.current || lookupSeqRef.current !== seq) return;
    onClose();
    navigate(`/search?q=${encodeURIComponent(clean)}&type=${type}`);
  };

  const directIdMatch = q.trim().match(/^(?:jm)?(\d{4,8})$/i);

  return (
    <div
      className="fixed inset-0 z-50 flex items-start justify-center pt-[12vh] px-4 bg-black/35 backdrop-blur-xs"
      onClick={onClose}
    >
      <div className="w-full max-w-xl animate-liquid-in" onClick={(e) => e.stopPropagation()}>
        <LiquidGlass variant="tinted" radius={28} className="p-4 sm:p-5">
          <form
            onSubmit={(e) => {
              e.preventDefault();
              go(q);
            }}
            className="flex items-center gap-2.5 pb-3 liquid-hairline-b"
          >
            <Search className="w-4.5 h-4.5 shrink-0" style={{ color: 'var(--liquid-accent)' }} />
            <input
              autoFocus
              type="search"
              value={q}
              onChange={(e) => setQ(e.target.value)}
              placeholder={t('nav.quickSearchPlaceholder')}
              className="flex-1 bg-transparent text-[15px] outline-none placeholder:opacity-60"
              style={{ color: 'var(--liquid-ink)' }}
            />
            <button
              type="button"
              onClick={onClose}
              aria-label={t('nav.closeSearch')}
              className="w-8 h-8 rounded-full flex items-center justify-center cursor-pointer liquid-focus-ring"
              style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
            >
              <X className="w-4 h-4" />
            </button>
          </form>

          <div className="pt-3.5 space-y-3.5">
            {directIdMatch && (
              <button
                type="button"
                disabled={lookingUp}
                onClick={() => go(directIdMatch[1], 'all')}
                className="w-full min-h-[42px] px-4 py-2 rounded-full flex items-center justify-between text-[13.5px] font-semibold text-white cursor-pointer disabled:opacity-70 liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                <span>
                  {lookingUp
                    ? t('nav.lookingUpId', { id: directIdMatch[1] })
                    : t('nav.directJumpId', { id: directIdMatch[1] })}
                </span>
                <span>{t('nav.go')}</span>
              </button>
            )}
            {recentSearches.length > 0 && (
              <div className="space-y-2">
                <div className="text-[11px] font-medium uppercase tracking-wider" style={{ color: 'var(--liquid-muted)' }}>
                  {t('nav.recentSearches')}
                </div>
                <div className="flex flex-wrap gap-1.5">
                  {recentSearches.slice(0, 8).map((item) => (
                    <button
                      key={item}
                      type="button"
                      onClick={() => go(item)}
                      className="min-h-[32px] px-3 py-1 rounded-full text-[12.5px] font-medium cursor-pointer liquid-tactile"
                      style={{
                        backgroundColor: 'var(--liquid-solid)',
                        border: '1px solid var(--liquid-separator)',
                        color: 'var(--liquid-ink)',
                      }}
                    >
                      {item}
                    </button>
                  ))}
                </div>
              </div>
            )}

            <div className="space-y-2">
              <div className="text-[11px] font-medium uppercase tracking-wider" style={{ color: 'var(--liquid-muted)' }}>
                {t('nav.hotTags')}
              </div>
              <div className="flex flex-wrap gap-1.5">
                {quickTags.map((tag) => (
                  <button
                    key={tag}
                    type="button"
                    onClick={() => go(tag, 'all', true)}
                    className="min-h-[32px] px-3 py-1 rounded-full text-[12.5px] font-medium cursor-pointer liquid-tactile"
                    style={{
                      backgroundColor: 'var(--liquid-focus-soft)',
                      color: 'var(--liquid-accent)',
                    }}
                  >
                    #{td(tag)}
                  </button>
                ))}
              </div>
            </div>

            {((hotTagsData?.tags || []).length > 0) && (
              <div className="space-y-2">
                <div className="text-[11px] font-medium uppercase tracking-wider" style={{ color: 'var(--liquid-muted)' }}>
                  {t('nav.officialHotTags')}
                </div>
                <div className="flex flex-wrap gap-1.5">
                  {(hotTagsData?.tags || []).slice(0, 12).map((tag) => (
                    <button
                      key={`hot-${tag}`}
                      type="button"
                      onClick={() => go(tag, 'all', true)}
                      className="min-h-[30px] px-3 py-1 rounded-full text-[12px] font-medium cursor-pointer liquid-tactile"
                      style={{
                        backgroundColor: 'var(--liquid-solid)',
                        border: '1px solid var(--liquid-separator)',
                        color: 'var(--liquid-ink)',
                      }}
                    >
                      #{td(tag)}
                    </button>
                  ))}
                </div>
              </div>
            )}

            <div className="flex items-center justify-between pt-1 text-[12px]" style={{ color: 'var(--liquid-muted)' }}>
              <span>{t('nav.quickSearchHint')}</span>
              <button
                type="button"
                onClick={() => {
                  onClose();
                  navigate('/search');
                }}
                className="font-semibold cursor-pointer"
                style={{ color: 'var(--liquid-accent)' }}
              >
                {t('nav.openSearchPage')}
              </button>
            </div>
          </div>
        </LiquidGlass>
      </div>
    </div>
  );
}

export function LiquidLayout() {
  const { language, t, td } = useI18n();
  const { theme, setTheme, toast } = useAppStore();
  const queryClient = useQueryClient();
  const navigate = useNavigate();
  const location = useLocation();
  const [quickSearchOpen, setQuickSearchOpen] = useState(false);

  const navItemRefs = useRef<(HTMLAnchorElement | null)[]>([]);
  const [activePill, setActivePill] = useState<{ left: number; width: number }>({ left: 0, width: 0 });

  const { data: downloads = [] } = useQuery({
    queryKey: ['downloads'],
    queryFn: api.listDownloads,
    refetchInterval: false,
  });

  const { data: userStatus } = useQuery({
    queryKey: ['userStatus'],
    queryFn: api.getUserStatus,
  });

  const { data: tracked = [] } = useQuery({
    queryKey: ['tracked'],
    queryFn: api.listTracked,
    staleTime: 60_000,
  });

  // 同步服务端屏蔽词与收藏标签偏好（基于时间戳 LWW 对齐）
  useEffect(() => {
    void syncPreferencesOnBoot();
  }, []);

  // 节流后台巡检追漫更新（每 12 小时最多静默检查一次）
  useEffect(() => {
    if (tracked.length === 0) return;
    const key = 'jm_last_tracked_auto_check';
    const last = Number(localStorage.getItem(key) || 0);
    if (Date.now() - last < 12 * 3600 * 1000) return;
    localStorage.setItem(key, String(Date.now()));
    api
      .checkTrackedUpdates()
      .then((res) => {
        if (res.checked > 0) {
          queryClient.invalidateQueries({ queryKey: ['tracked'] });
        }
      })
      .catch(() => {});
  }, [tracked.length, queryClient]);

  const runningCount = downloads.filter((d) => d.status === 'running').length;
  const trackedUpdateCount = tracked.filter((t) => Boolean(t.has_update)).length;

  const activeNavIdx = DESKTOP_NAV.findIndex((item) =>
    item.end ? location.pathname === item.to : location.pathname.startsWith(item.to)
  );

  useLayoutEffect(() => {
    const updatePill = () => {
      if (activeNavIdx < 0) {
        setActivePill({ left: 0, width: 0 });
        return;
      }
      const el = navItemRefs.current[activeNavIdx];
      if (!el) return;
      setActivePill({ left: el.offsetLeft, width: el.offsetWidth });
    };
    updatePill();
    window.addEventListener('resize', updatePill);
    return () => window.removeEventListener('resize', updatePill);
  }, [activeNavIdx, location.pathname, runningCount, language]);

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault();
        setQuickSearchOpen((v) => !v);
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, []);

  useEffect(() => {
    const token = getPanelToken();
    const url = token ? `/api/v2/download/events?token=${encodeURIComponent(token)}` : '/api/v2/download/events';
    const es = new EventSource(url);
    es.addEventListener('snapshot', (e) => {
      try {
        queryClient.setQueryData(['downloads'], JSON.parse((e as MessageEvent).data));
      } catch {}
    });
    es.addEventListener('task_update', (e) => {
      try {
        const updated = JSON.parse((e as MessageEvent).data);
        queryClient.setQueryData(['downloads'], (old: any[] | undefined) => {
          const list = old ? [...old] : [];
          const idx = list.findIndex((t) => t.task_id === updated.task_id);
          if (idx >= 0) list[idx] = updated;
          else list.unshift(updated);
          return list;
        });
        if (updated.status === 'completed') {
          queryClient.invalidateQueries({ queryKey: ['library'] });
        }
        if (
          (updated.status === 'completed' || updated.status === 'failed') &&
          useAppStore.getState().downloadNotifications &&
          typeof Notification !== 'undefined' &&
          Notification.permission === 'granted'
        ) {
          const title = td(updated.title) || `JM${updated.album_id}`;
          new Notification(
            updated.status === 'completed' ? t('nav.dlDoneTitle') : t('nav.dlFailTitle'),
            {
              body:
                updated.status === 'completed'
                  ? t('nav.dlDoneBody', { title })
                  : t('nav.dlFailBody', { title, err: updated.error || t('nav.dlFailFallback') }),
              icon: '/icon.png',
              tag: `jmlis-dl-${updated.task_id}-${updated.status}`,
            }
          );
        }
      } catch {}
    });
    es.addEventListener('task_deleted', (e) => {
      try {
        const { task_id } = JSON.parse((e as MessageEvent).data);
        queryClient.setQueryData(['downloads'], (old: any[] | undefined) =>
          (old || []).filter((t) => t.task_id !== task_id)
        );
      } catch {}
    });
    es.addEventListener('tasks_cleared', () => {
      queryClient.invalidateQueries({ queryKey: ['downloads'] });
    });
    return () => es.close();
  }, [queryClient]);

  const toggleDark = () => {
    const isDark = document.documentElement.getAttribute('data-theme') === 'dark';
    setTheme(isDark ? 'light' : 'dark');
  };

  return (
    <div className="min-h-screen liquid-canvas-backdrop flex flex-col">
      {/* 桌面端悬浮液态玻璃胶囊顶栏 (Floating Glass Navigation Dock) */}
      <div className="hidden md:block sticky top-4 z-30 px-6 pointer-events-none">
        <div className="max-w-[1120px] mx-auto flex items-center justify-between gap-3">
          <div className="pointer-events-auto flex-1 flex items-center justify-between gap-3">
            <LiquidGlass variant="clear" radius={999} bezelWidth={16} refraction={14} className="w-full px-3 py-1.5">
              <div className="flex items-center justify-between gap-2 min-h-[48px]">
                {/* Brand */}
                <button
                  type="button"
                  onClick={() => navigate('/')}
                  className="flex items-center gap-2.5 pl-1 pr-2 py-1 rounded-full cursor-pointer liquid-tactile liquid-focus-ring shrink-0"
                >
                  <BrandLogo size={32} />
                  <span className="text-[17px] font-semibold tracking-tight" style={{ color: 'var(--liquid-ink)' }}>
                    JMlis
                  </span>
                </button>

                {/* Primary Floating Nav Pills with Spring Sliding Thumb */}
                <nav aria-label={t('nav.mainNavAria')} className="relative flex items-center gap-0.5">
                  {activePill.width > 0 && (
                    <span
                      aria-hidden="true"
                      className="absolute top-0 bottom-0 rounded-full pointer-events-none"
                      style={{
                        left: activePill.left,
                        width: activePill.width,
                        backgroundColor: 'var(--liquid-solid-elevated)',
                        boxShadow: '0 4px 14px rgba(19, 37, 41, 0.10), inset 0 1px 0 rgba(255,255,255,0.8)',
                        transition: 'left var(--liquid-release), width var(--liquid-release)',
                      }}
                    />
                  )}
                  {DESKTOP_NAV.map((item, idx) => {
                    const Icon = item.icon;
                    return (
                      <NavLink
                        key={item.to}
                        ref={(el) => {
                          navItemRefs.current[idx] = el;
                        }}
                        to={item.to}
                        end={item.end}
                        className="relative z-10 min-h-[40px] px-3.5 py-2 rounded-full inline-flex items-center gap-1.5 text-[13.5px] font-medium whitespace-nowrap liquid-focus-ring liquid-tactile"
                        style={({ isActive }) => ({
                          color: isActive ? 'var(--liquid-ink)' : 'var(--liquid-muted)',
                          fontWeight: isActive ? 600 : 500,
                        })}
                      >
                        <Icon className="w-4 h-4" strokeWidth={1.9} />
                        <span>{t(item.labelKey)}</span>
                        {item.to === '/downloads' && runningCount > 0 && (
                          <span
                            className="px-1.5 py-0.5 text-[10.5px] rounded-full text-white tabular-nums font-semibold"
                            style={{ backgroundColor: 'var(--liquid-accent)' }}
                          >
                            {runningCount}
                          </span>
                        )}
                        {item.to === '/favorites' && trackedUpdateCount > 0 && (
                          <span
                            className="px-1.5 py-0.5 text-[10.5px] rounded-full text-white tabular-nums font-semibold"
                            style={{ backgroundColor: 'var(--liquid-danger)' }}
                          >
                            {trackedUpdateCount}
                          </span>
                        )}
                      </NavLink>
                    );
                  })}
                </nav>

                {/* Right Utilities: Search Pill, Theme, Settings, Account */}
                <div className="flex items-center gap-1.5 shrink-0">
                  <button
                    type="button"
                    onClick={() => setQuickSearchOpen(true)}
                    className="min-h-[38px] px-3 rounded-full inline-flex items-center gap-2 text-[12.5px] cursor-pointer liquid-tactile liquid-focus-ring"
                    style={{
                      backgroundColor: 'var(--liquid-fill-soft)',
                      border: '1px solid var(--liquid-separator)',
                      color: 'var(--liquid-muted)',
                    }}
                  >
                    <Search className="w-3.5 h-3.5" />
                    <span className="hidden lg:inline">{t('nav.search')}</span>
                    <kbd
                      className="hidden xl:inline px-1.5 py-0.5 rounded text-[10px] font-mono"
                      style={{ backgroundColor: 'var(--liquid-solid)', color: 'var(--liquid-ink)' }}
                    >
                      Ctrl K
                    </kbd>
                  </button>

                  <button
                    type="button"
                    onClick={toggleDark}
                    aria-label={t('nav.toggleTheme')}
                    className="w-9 h-9 rounded-full flex items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                    style={{
                      backgroundColor: 'var(--liquid-fill-soft)',
                      border: '1px solid var(--liquid-separator)',
                      color: 'var(--liquid-ink)',
                    }}
                  >
                    {theme === 'dark' ? <Sun className="w-4 h-4" /> : <Moon className="w-4 h-4" />}
                  </button>

                  <NavLink
                    to="/settings"
                    aria-label={t('nav.settings')}
                    className="w-9 h-9 rounded-full flex items-center justify-center liquid-tactile liquid-focus-ring"
                    style={({ isActive }) => ({
                      backgroundColor: isActive ? 'var(--liquid-solid-elevated)' : 'var(--liquid-fill-soft)',
                      border: '1px solid var(--liquid-separator)',
                      color: isActive ? 'var(--liquid-accent)' : 'var(--liquid-ink)',
                    })}
                  >
                    <Settings className="w-4 h-4" />
                  </NavLink>

                  <button
                    type="button"
                    onClick={() => navigate('/favorites')}
                    title={userStatus?.is_logged_in ? userStatus.username : t('nav.loginAccount')}
                    className="w-9 h-9 rounded-full flex items-center justify-center text-[13px] font-semibold text-white cursor-pointer liquid-tactile liquid-focus-ring"
                    style={{
                      backgroundColor: userStatus?.is_logged_in ? 'var(--liquid-scene)' : 'var(--liquid-focus)',
                    }}
                  >
                    {userStatus?.is_logged_in ? (userStatus.username || 'J').slice(0, 1).toUpperCase() : t('nav.loginBadge')}
                  </button>
                </div>
              </div>
            </LiquidGlass>
          </div>
        </div>
      </div>

      {/* 移动端悬浮顶部小胶囊栏 */}
      <header className="md:hidden sticky top-3 z-30 px-3 pointer-events-none">
        <div className="pointer-events-auto">
          <LiquidGlass variant="clear" radius={999} bezelWidth={14} refraction={12} className="px-3 py-1.5">
            <div className="flex items-center justify-between min-h-[44px]">
              <button
                type="button"
                onClick={() => navigate('/')}
                className="flex items-center gap-2 cursor-pointer liquid-tactile liquid-focus-ring"
              >
                <BrandLogo size={28} />
                <span className="text-[16px] font-semibold tracking-tight" style={{ color: 'var(--liquid-ink)' }}>
                  JMlis
                </span>
              </button>
              <div className="flex items-center gap-1.5">
                <button
                  type="button"
                  onClick={() => setQuickSearchOpen(true)}
                  aria-label={t('nav.search')}
                  className="w-9 h-9 rounded-full flex items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
                >
                  <Search className="w-4 h-4" />
                </button>
                <button
                  type="button"
                  onClick={toggleDark}
                  aria-label={t('nav.toggleThemeShort')}
                  className="w-9 h-9 rounded-full flex items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
                >
                  {theme === 'dark' ? <Sun className="w-4 h-4" /> : <Moon className="w-4 h-4" />}
                </button>
                <button
                  type="button"
                  onClick={() => navigate('/settings')}
                  aria-label={t('nav.settingsShort')}
                  className="w-9 h-9 rounded-full flex items-center justify-center cursor-pointer liquid-tactile liquid-focus-ring"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
                >
                  <Settings className="w-4 h-4" />
                </button>
              </div>
            </div>
          </LiquidGlass>
        </div>
      </header>

      {/* 主内容画布 (max-width: 1120px) */}
      <main className="w-full max-w-[1120px] mx-auto px-4 sm:px-6 md:px-8 pt-6 sm:pt-8 pb-28 md:pb-16 flex-1 animate-liquid-in">
        <Outlet />
      </main>

      {/* 移动端底部悬浮液态玻璃胶囊导航栏 */}
      <div className="md:hidden fixed bottom-0 inset-x-0 z-30 px-3 pb-[max(12px,env(safe-area-inset-bottom))] pointer-events-none">
        <div className="pointer-events-auto max-w-md mx-auto">
          <LiquidGlass variant="clear" radius={999} bezelWidth={16} refraction={14} draggable className="px-2 py-1.5">
            <nav aria-label={t('nav.mobileNavAria')} className="flex items-center justify-around">
              {MOBILE_TABS.map((tab) => {
                const Icon = tab.icon;
                return (
                  <NavLink
                    key={tab.to}
                    to={tab.to}
                    end={tab.end}
                    className="relative min-w-[54px] min-h-[46px] flex flex-col items-center justify-center gap-0.5 px-2.5 py-1 rounded-full text-[11px] font-medium liquid-tactile liquid-focus-ring"
                    style={({ isActive }) => ({
                      backgroundColor: isActive ? 'var(--liquid-solid-elevated)' : 'transparent',
                      color: isActive ? 'var(--liquid-ink)' : 'var(--liquid-muted)',
                      boxShadow: isActive ? '0 4px 12px rgba(19, 37, 41, 0.12)' : 'none',
                    })}
                  >
                    <Icon className="w-[19px] h-[19px]" strokeWidth={1.9} />
                    <span>{t(tab.labelKey)}</span>
                    {tab.to === '/downloads' && runningCount > 0 && (
                      <span
                        className="absolute top-1 right-1.5 min-w-[16px] h-4 px-1 rounded-full text-[10px] text-white flex items-center justify-center tabular-nums font-semibold"
                        style={{ backgroundColor: 'var(--liquid-accent)' }}
                      >
                        {runningCount}
                      </span>
                    )}
                    {tab.to === '/favorites' && trackedUpdateCount > 0 && (
                      <span
                        className="absolute top-1 right-1.5 min-w-[16px] h-4 px-1 rounded-full text-[10px] text-white flex items-center justify-center tabular-nums font-semibold"
                        style={{ backgroundColor: 'var(--liquid-danger)' }}
                      >
                        {trackedUpdateCount}
                      </span>
                    )}
                  </NavLink>
                );
              })}
            </nav>
          </LiquidGlass>
        </div>
      </div>

      <QuickSearchModal open={quickSearchOpen} onClose={() => setQuickSearchOpen(false)} />
    </div>
  );
}
