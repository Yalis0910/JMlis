import React, { useEffect, useMemo, useRef, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import {
  Bookmark,
  Copy,
  Download,
  Eye,
  EyeOff,
  Globe,
  HardDrive,
  Palette,
  Plus,
  QrCode,
  ShieldBan,
  ShieldCheck,
  Star,
  Upload,
  X,
} from 'lucide-react';
import { api, getPanelToken, setPanelToken } from '../../api/client';
import { useAppStore, type CoverPrivacyMode, type GridDensity, type ReaderMode, type ThemeMode } from '../../stores/useAppStore';
import { pushBlockedTags, pushLocalFavoriteTags } from '../../utils/tagSync';
import {
  formatCommentBlockRuleLabel,
  formatScopedBlockRule,
  type BlockRuleScope,
} from '../../utils/filter';
import { ConfirmSheet, InsetGroup, InsetRow, LiquidSwitch, SegmentedControl } from '../../components/liquid/LiquidControls';
import { useI18n } from '../../i18n/useI18n';
import type { AppLanguage, RemoteConversionMode } from '../../utils/opencc';
import { SettingsNav, type SettingsSectionId, type SettingsSectionItem } from './SettingsNav';

const VALID_SECTIONS = new Set<SettingsSectionId>(['general', 'server', 'network', 'security', 'data']);

const SUPPORTED_PROXY_PROTOCOLS = new Set(['http:', 'https:', 'socks5:', 'socks5h:', 'socks4:']);

function isValidProxyAddress(raw: string): boolean {
  const trimmed = raw.trim();
  if (!trimmed) return false;
  try {
    const normalized = trimmed.includes('://') ? trimmed : `http://${trimmed}`;
    const parsed = new URL(normalized);
    if (!SUPPORTED_PROXY_PROTOCOLS.has(parsed.protocol.toLowerCase())) return false;
    if (!parsed.hostname) return false;
    const portNum = Number(parsed.port);
    return Number.isInteger(portNum) && portNum >= 1 && portNum <= 65535;
  } catch {
    return false;
  }
}

async function copyTextWithFallback(text: string): Promise<boolean> {
  if (!text) return false;
  if (navigator.clipboard?.writeText) {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {
      // HTTP 局域网环境可能拒绝 clipboard API，继续走 execCommand 回退
    }
  }
  try {
    const el = document.createElement('textarea');
    el.value = text;
    el.setAttribute('readonly', 'true');
    el.style.position = 'fixed';
    el.style.opacity = '0';
    document.body.appendChild(el);
    el.select();
    const ok = document.execCommand('copy');
    el.remove();
    return ok;
  } catch {
    return false;
  }
}

export function SettingsPage() {
  const queryClient = useQueryClient();
  const [searchParams, setSearchParams] = useSearchParams();
  const { language, setLanguage, remoteConversionMode, setRemoteConversionMode, t } = useI18n();
  const {
    theme,
    setTheme,
    readerMode,
    setReaderMode,
    preloadCount,
    setPreloadCount,
    fitWidth,
    setFitWidth,
    showThumbStrip,
    setShowThumbStrip,
    coverPrivacyMode,
    setCoverPrivacyMode,
    gridDensity,
    setGridDensity,
    doublePageRtl,
    setDoublePageRtl,
    doublePageCoverOffset,
    setDoublePageCoverOffset,
    blockedTags,
    addBlockedTag,
    removeBlockedTag,
    clearBlockedTags,
    setBlockedTags,
    commentBlockedKeywords,
    addCommentBlockedKeyword,
    removeCommentBlockedKeyword,
    clearCommentBlockedKeywords,
    enrichBlockedTags,
    setEnrichBlockedTags,
    quickTags,
    addQuickTag,
    removeQuickTag,
    setQuickTags,
    showToast,
  } = useAppStore();

  const { data: settingsData } = useQuery({
    queryKey: ['settings'],
    queryFn: api.getSettings,
  });

  const { data: netInfo } = useQuery({
    queryKey: ['networkInfo'],
    queryFn: api.getNetworkInfo,
  });

  const { data: domains, refetch: refetchDomains, isFetching: domainsFetching } = useQuery({
    queryKey: ['domains'],
    queryFn: api.getDomains,
  });

  const [clientImpl, setClientImpl] = useState<'api' | 'html'>('api');
  const [downloadDir, setDownloadDir] = useState('');
  const [dirRule, setDirRule] = useState('');
  const [threadCount, setThreadCount] = useState(4);
  const [maxConcurrentDownloads, setMaxConcurrentDownloads] = useState(2);
  const [downloadAutoRetry, setDownloadAutoRetry] = useState(1);
  const [cacheDir, setCacheDir] = useState('');
  const [cacheMaxFiles, setCacheMaxFiles] = useState(5000);
  const [cacheMaxMb, setCacheMaxMb] = useState(2048);
  const [blockInput, setBlockInput] = useState('');
  const [blockScope, setBlockScope] = useState<BlockRuleScope>('all');
  const [blockExact, setBlockExact] = useState(false);
  const [commentBlockInput, setCommentBlockInput] = useState('');
  const [localTagInput, setLocalTagInput] = useState('');
  const [qrSvg, setQrSvg] = useState('');
  const [showQr, setShowQr] = useState(false);
  const [selectedNetUrl, setSelectedNetUrl] = useState('');
  const restoreInputRef = useRef<HTMLInputElement>(null);

  const [proxyEnabled, setProxyEnabled] = useState(false);
  const [proxyUrl, setProxyUrl] = useState('');
  const [proxyUsername, setProxyUsername] = useState('');
  const [proxyPassword, setProxyPassword] = useState('');
  const [showProxyPassword, setShowProxyPassword] = useState(false);
  const [proxyTestMsg, setProxyTestMsg] = useState<{ ok: boolean; text: string } | null>(null);
  const [domainProbe, setDomainProbe] = useState<{
    api: Array<{ domain: string; reachable: boolean; latency_ms: number | null; status_code: number | null; error: string }>;
    html: Array<{ domain: string; reachable: boolean; latency_ms: number | null; status_code: number | null; error: string }>;
    image: Array<{ domain: string; reachable: boolean; latency_ms: number | null; status_code: number | null; error: string }>;
  } | null>(null);
  const [retryTimes, setRetryTimes] = useState(5);

  const [pinEnabled, setPinEnabled] = useState(false);
  const [newPin, setNewPin] = useState('');
  const [confirmClearCacheOpen, setConfirmClearCacheOpen] = useState(false);

  useEffect(() => {
    if (!settingsData) return;
    const p = settingsData.panel;
    setClientImpl((p.client_impl as 'api' | 'html') || 'api');
    setDownloadDir(p.download_dir || '');
    setDirRule(p.dir_rule || 'Bd_Aauthor_Atitle');
    setThreadCount(Number(p.image_thread_count || 4));
    setMaxConcurrentDownloads(Number(p.max_concurrent_downloads || 2));
    setDownloadAutoRetry(Number(p.download_auto_retry ?? 1));
    setCacheDir(p.image_cache_dir || '');
    setCacheMaxFiles(Number(p.image_cache_max_files || 5000));
    setCacheMaxMb(Number(p.image_cache_max_size_mb || 2048));
    setPinEnabled(Boolean(p.pin_enabled));

    const opt = settingsData.option || {};
    const optProxies = opt?.client?.postman?.meta_data?.proxies;
    const fallbackProxy =
      typeof optProxies === 'string'
        ? optProxies
        : optProxies && typeof optProxies === 'object'
          ? optProxies.https || optProxies.http || ''
          : '';
    setProxyUrl(p.proxy_url || fallbackProxy || '');
    setProxyUsername(p.proxy_username || '');
    setProxyPassword(p.proxy_password || '');
    setProxyEnabled(
      typeof p.proxy_enabled === 'boolean' ? p.proxy_enabled : Boolean(fallbackProxy),
    );
    setRetryTimes(Number(opt?.client?.retry_times ?? 5));
  }, [settingsData]);

  useEffect(() => {
    if (!netInfo?.urls?.length) return;
    if (!selectedNetUrl || !netInfo.urls.includes(selectedNetUrl)) {
      setSelectedNetUrl(netInfo.urls[0]);
    }
  }, [netInfo?.urls, selectedNetUrl]);

  const activeNetUrl =
    selectedNetUrl && netInfo?.urls?.includes(selectedNetUrl)
      ? selectedNetUrl
      : netInfo?.urls?.[0] || '';

  const activePairingUri = React.useMemo(() => {
    if (!netInfo) return '';
    if (!activeNetUrl || activeNetUrl === netInfo.urls?.[0]) {
      return netInfo.pairing_uri;
    }
    const params = new URLSearchParams();
    params.set('url', activeNetUrl);
    const tok = netInfo.pin_enabled ? getPanelToken() : '';
    if (tok) params.set('token', tok);
    const alts = (netInfo.urls || []).filter((u) => u !== activeNetUrl);
    if (alts.length > 0) params.set('alt', alts.join(','));
    return `jmlis://connect?${params.toString()}`;
  }, [netInfo, activeNetUrl]);

  useEffect(() => {
    if (!showQr || !activePairingUri) return;
    let cancelled = false;
    import('qrcode')
      .then((mod) => mod.default.toDataURL(activePairingUri, { margin: 1, width: 180 }))
      .then((dataUrl) => {
        if (!cancelled) setQrSvg(dataUrl);
      })
      .catch(() => {
        if (!cancelled) setQrSvg('');
      });
    return () => {
      cancelled = true;
    };
  }, [showQr, activePairingUri]);

  const handleExportBackup = async () => {
    try {
      const data = await api.exportBackup();
      const blob = new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' });
      const url = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = url;
      a.download = `jmlis-backup-${new Date().toISOString().slice(0, 10)}.json`;
      document.body.appendChild(a);
      a.click();
      a.remove();
      window.setTimeout(() => URL.revokeObjectURL(url), 1000);
      showToast(t('settings.toastBackupExported'), 'success');
    } catch (err: any) {
      showToast(err.message || t('settings.toastExportFailed'), 'error');
    }
  };

  const handleImportBackup = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    if (!file) return;
    if (file.size > 50 * 1024 * 1024) {
      showToast('备份文件过大（超过 50MB）', 'error');
      return;
    }
    try {
      const text = await file.text();
      const parsed = JSON.parse(text);
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
        showToast('无效的备份文件格式（根节点必须为 JSON 对象）', 'error');
        return;
      }
      const rec = parsed as Record<string, unknown>;
      const arrayKeys = ['history', 'bookmarks', 'shelves', 'tracked', 'blocked_tags', 'local_favorite_tags'];
      const hasKnownField = arrayKeys.some((k) => Array.isArray(rec[k]));
      if (!hasKnownField) {
        showToast('备份文件中未包含可识别的数据字段', 'error');
        return;
      }
      const hLen = Array.isArray(rec.history) ? rec.history.length : 0;
      const bLen = Array.isArray(rec.bookmarks) ? rec.bookmarks.length : 0;
      const sLen = Array.isArray(rec.shelves) ? rec.shelves.length : 0;
      const trLen = Array.isArray(rec.tracked) ? rec.tracked.length : 0;
      const confirmed = window.confirm(
        `确认导入备份吗？\n历史 ${hLen} 条、书签 ${bLen} 条、书单 ${sLen} 个、追漫 ${trLen} 部\n将按时间戳与当前数据合并。`
      );
      if (!confirmed) return;
      const res = await api.restoreBackup(rec);
      showToast(
        t('settings.toastBackupRestored', {
          history: res.imported_history,
          bookmarks: res.imported_bookmarks,
          shelves: res.imported_shelves,
          tracked: res.imported_tracked,
        }),
        'success'
      );
      queryClient.invalidateQueries({ queryKey: ['history'] });
      queryClient.invalidateQueries({ queryKey: ['bookmarks'] });
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
      queryClient.invalidateQueries({ queryKey: ['tracked'] });
      void api.getPreferences().then((prefs) => {
        const blockedTs = Number(prefs.blocked_tags_updated_at ?? prefs.updated_at ?? 0);
        if (blockedTs > 0 && Array.isArray(prefs.blocked_tags)) {
          setBlockedTags(prefs.blocked_tags, blockedTs);
        }
        if (prefs.local_favorite_tags_updated_at > 0) {
          setQuickTags(prefs.local_favorite_tags, prefs.local_favorite_tags_updated_at);
        }
      }).catch(() => {});
    } catch (err: any) {
      showToast(
        t('settings.toastImportFailed', { msg: err.message || t('settings.toastInvalidJson') }),
        'error'
      );
    }
  };

  const saveServerMutation = useMutation({
    mutationFn: () =>
      api.updateSettings({
        client_impl: clientImpl,
        download_dir: downloadDir,
        dir_rule: dirRule,
        image_thread_count: threadCount,
        max_concurrent_downloads: maxConcurrentDownloads,
        download_auto_retry: downloadAutoRetry,
        image_cache_dir: cacheDir,
        image_cache_max_files: cacheMaxFiles,
        image_cache_max_size_mb: cacheMaxMb,
      }),
    onSuccess: () => {
      showToast(t('settings.toastServerSaved'), 'success');
      queryClient.invalidateQueries({ queryKey: ['settings'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const proxyConfigReady = isValidProxyAddress(proxyUrl);

  const saveNetworkConfig = async (nextEnabled: boolean) => {
    const cleanProxy = proxyUrl.trim();
    const cleanUser = proxyUsername.trim();
    if (nextEnabled && !isValidProxyAddress(cleanProxy)) {
      throw new Error(t('settings.toastProxyInvalid'));
    }
    const res = await api.updateSettings({
      proxy_enabled: nextEnabled && Boolean(cleanProxy),
      proxy_url: cleanProxy,
      proxy_username: cleanUser,
      proxy_password: proxyPassword,
    });
    if (!res?.panel || !('proxy_url' in res.panel)) {
      throw new Error(t('settings.toastOldBackend'));
    }
    await api.updateOption({
      client: {
        retry_times: Math.max(0, Math.min(10, Number(retryTimes) || 0)),
      },
    });
  };

  const saveOptionMutation = useMutation({
    mutationFn: () => saveNetworkConfig(proxyConfigReady ? proxyEnabled : false),
    onSuccess: () => {
      if (!proxyConfigReady && proxyEnabled) {
        setProxyEnabled(false);
      }
      showToast(t('settings.toastProxySaved'), 'success');
      queryClient.invalidateQueries({ queryKey: ['settings'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const toggleProxyMutation = useMutation({
    mutationFn: (enabled: boolean) => saveNetworkConfig(enabled),
    onSuccess: (_, enabled) => {
      setProxyEnabled(enabled);
      showToast(enabled ? t('settings.toastProxyEnabled') : t('settings.toastProxyDisabled'), 'success');
      queryClient.invalidateQueries({ queryKey: ['settings'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const testProxyMutation = useMutation({
    mutationFn: () => {
      if (!proxyConfigReady) {
        throw new Error(t('settings.toastProxyTestInvalid'));
      }
      return api.testProxy({
        proxy_url: proxyUrl.trim(),
        proxy_username: proxyUsername.trim(),
        proxy_password: proxyPassword,
      });
    },
    onSuccess: (res) => {
      setProxyTestMsg({ ok: Boolean(res.reachable), text: res.message });
      showToast(res.message, res.reachable ? 'success' : 'error');
    },
    onError: (err: Error) => {
      setProxyTestMsg({ ok: false, text: err.message });
      showToast(err.message, 'error');
    },
  });

  const clearCacheMutation = useMutation({
    mutationFn: api.clearCache,
    onSuccess: () => {
      showToast(t('settings.toastCacheCleared'), 'success');
      queryClient.invalidateQueries({ queryKey: ['settings'] });
    },
    onError: (err: Error) => showToast(err.message || t('settings.toastCacheClearFailed'), 'error'),
  });

  const pinMutation = useMutation({
    mutationFn: ({ enabled, pin }: { enabled: boolean; pin?: string }) => api.configurePin(enabled, pin),
    onSuccess: (res, vars) => {
      setPanelToken(vars.enabled ? res?.token || '' : '');
      setPinEnabled(vars.enabled);
      setNewPin('');
      showToast(vars.enabled ? t('settings.toastPinEnabled') : t('settings.toastPinDisabled'), 'success');
      queryClient.invalidateQueries({ queryKey: ['settings'] });
      queryClient.invalidateQueries({ queryKey: ['health'] });
      queryClient.invalidateQueries({ queryKey: ['networkInfo'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const probeDomainsMutation = useMutation({
    mutationFn: api.probeDomains,
    onSuccess: (res) => {
      setDomainProbe(res);
      showToast(t('settings.toastProbeDone'), 'success');
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const pinDomainMutation = useMutation({
    mutationFn: (payload: { kind: 'api' | 'html' | 'image'; domain?: string; order?: string[] }) => api.pinDomain(payload),
    onSuccess: () => {
      showToast(t('settings.toastDomainPinned'), 'success');
      queryClient.invalidateQueries({ queryKey: ['domains'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const cacheStats = settingsData?.cache;

  const rawSection = searchParams.get('section') as SettingsSectionId | null;
  const activeSection: SettingsSectionId =
    rawSection && VALID_SECTIONS.has(rawSection) ? rawSection : 'general';

  const handleSectionChange = (next: SettingsSectionId) => {
    setSearchParams({ section: next }, { replace: true });
  };

  const sections = useMemo<SettingsSectionItem[]>(
    () => [
      {
        id: 'general',
        label: t('settings.tab.general'),
        desc: t('settings.tab.generalDesc'),
        icon: Palette,
      },
      {
        id: 'server',
        label: t('settings.tab.server'),
        desc: t('settings.tab.serverDesc'),
        icon: HardDrive,
      },
      {
        id: 'network',
        label: t('settings.tab.network'),
        desc: t('settings.tab.networkDesc'),
        icon: Globe,
        badgeActive: proxyEnabled && proxyConfigReady,
      },
      {
        id: 'security',
        label: t('settings.tab.security'),
        desc: t('settings.tab.securityDesc'),
        icon: ShieldCheck,
        badgeActive: pinEnabled,
      },
      {
        id: 'data',
        label: t('settings.tab.data'),
        desc: t('settings.tab.dataDesc'),
        icon: QrCode,
      },
    ],
    [t, proxyEnabled, proxyConfigReady, pinEnabled]
  );

  return (
    <div className="space-y-6 max-w-5xl">
      <div>
        <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
          {t('settings.eyebrow')}
        </p>
        <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
          {t('settings.title')}
        </h1>
      </div>

      <div className="flex flex-col md:flex-row md:items-start gap-6 lg:gap-8">
        <SettingsNav
          sections={sections}
          activeSection={activeSection}
          onChange={handleSectionChange}
        />

        <div className="flex-1 min-w-0 space-y-6">
          {activeSection === 'general' && (
            <>
              <InsetGroup title={t('settings.groupInterface')}>
                <InsetRow
                  label={t('settings.language')}
                  right={
                    <SegmentedControl<AppLanguage>
                      value={language}
                      onChange={setLanguage}
                      options={[
                        { value: 'zh-Hans', label: t('settings.lang.zhHans') },
                        { value: 'zh-Hant', label: t('settings.lang.zhHant') },
                        { value: 'en', label: t('settings.lang.en') },
                      ]}
                    />
                  }
                />
                <InsetRow
                  label={t('settings.remoteConversion')}
                  sublabel={t('settings.remoteConversionDesc')}
                  right={
                    <SegmentedControl<RemoteConversionMode>
                      value={remoteConversionMode}
                      onChange={setRemoteConversionMode}
                      options={[
                        { value: 'auto', label: t('settings.conv.auto') },
                        { value: 'always', label: t('settings.conv.always') },
                        { value: 'off', label: t('settings.conv.off') },
                      ]}
                    />
                  }
                />
                <InsetRow
                  label={t('settings.theme')}
                  right={
                    <SegmentedControl<ThemeMode>
                      value={theme}
                      onChange={setTheme}
                      options={[
                        { value: 'system', label: t('settings.theme.system') },
                        { value: 'light', label: t('settings.theme.light') },
                        { value: 'dark', label: t('settings.theme.dark') },
                      ]}
                    />
                  }
                />
                <InsetRow
                  label={t('settings.coverPrivacy')}
                  sublabel={t('settings.coverPrivacyDesc')}
                  right={
                    <SegmentedControl<CoverPrivacyMode>
                      value={coverPrivacyMode || 'show'}
                      onChange={setCoverPrivacyMode}
                      options={[
                        { value: 'show', label: t('settings.cover.show') },
                        { value: 'blur', label: t('settings.cover.blur') },
                        { value: 'hide', label: t('settings.cover.hide') },
                      ]}
                    />
                  }
                />
                <InsetRow
                  label={t('settings.gridDensity')}
                  sublabel={t('settings.gridDensityDesc')}
                  isLast
                  right={
                    <SegmentedControl<GridDensity>
                      value={gridDensity || 'auto'}
                      onChange={setGridDensity}
                      options={[
                        { value: 'auto', label: t('settings.grid.auto') },
                        { value: 'comfortable', label: t('settings.grid.comfortable') },
                        { value: 'compact', label: t('settings.grid.compact') },
                        { value: 'dense', label: t('settings.grid.dense') },
                      ]}
                    />
                  }
                />
              </InsetGroup>

              <InsetGroup title={t('settings.groupReader')}>
                <InsetRow
                  label={t('settings.defaultReaderMode')}
                  right={
                    <SegmentedControl<ReaderMode>
                      value={readerMode}
                      onChange={setReaderMode}
                      options={[
                        { value: 'vertical', label: t('reader.mode.vertical') },
                        { value: 'single-ltr', label: t('reader.mode.singleShort') },
                        { value: 'single-rtl', label: t('reader.mode.singleRtl') },
                        { value: 'double', label: t('reader.mode.double') },
                      ]}
                    />
                  }
                />
                <InsetRow
                  label={t('settings.fitWidth')}
                  right={<LiquidSwitch checked={fitWidth} onChange={setFitWidth} />}
                />
                <InsetRow
                  label={t('settings.showThumbStrip')}
                  right={<LiquidSwitch checked={showThumbStrip} onChange={setShowThumbStrip} />}
                />
                <InsetRow
                  label={t('settings.doubleRtl')}
                  right={<LiquidSwitch checked={doublePageRtl} onChange={setDoublePageRtl} />}
                />
                <InsetRow
                  label={t('settings.doubleCoverOffset')}
                  sublabel={t('settings.doubleCoverOffsetDesc')}
                  right={<LiquidSwitch checked={doublePageCoverOffset} onChange={setDoublePageCoverOffset} />}
                />
                <InsetRow
                  label={t('settings.preloadCount')}
                  isLast
                  right={
                    <input
                      type="number"
                      min={1}
                      max={20}
                      value={preloadCount}
                      onChange={(e) => setPreloadCount(Number(e.target.value))}
                      className="w-20 rounded-full px-3 py-1.5 text-right text-[14px] tabular-nums outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                  }
                />
              </InsetGroup>
            </>
          )}

          {activeSection === 'server' && (
            <InsetGroup title={t('settings.groupServer')} footer={t('settings.groupServerFooter')}>
              <InsetRow
                label={t('settings.protocol')}
                sublabel={t('settings.protocolDesc')}
                right={
                  <SegmentedControl<'api' | 'html'>
                    value={clientImpl}
                    onChange={setClientImpl}
                    options={[
                      { value: 'api', label: t('settings.channelApp') },
                      { value: 'html', label: t('settings.channelHtml') },
                    ]}
                  />
                }
              />
              <InsetRow
                label={t('settings.downloadDir')}
                right={
                  <input
                    type="text"
                    value={downloadDir}
                    onChange={(e) => setDownloadDir(e.target.value)}
                    className="w-48 sm:w-72 rounded-full px-3.5 py-1.5 text-[13.5px] outline-none liquid-focus-ring"
                    style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                  />
                }
              />
              <InsetRow
                label={t('settings.dirRule')}
                right={
                  <input
                    type="text"
                    value={dirRule}
                    onChange={(e) => setDirRule(e.target.value)}
                    className="w-48 sm:w-72 rounded-full px-3.5 py-1.5 text-[13.5px] outline-none liquid-focus-ring"
                    style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                  />
                }
              />
              <InsetRow
                label={t('settings.imageThreads')}
                right={
                  <input
                    type="number"
                    min={1}
                    max={16}
                    value={threadCount}
                    onChange={(e) => setThreadCount(Number(e.target.value))}
                    className="w-20 rounded-full px-3 py-1.5 text-right text-[14px] tabular-nums outline-none liquid-focus-ring"
                    style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                  />
                }
              />
              <InsetRow
                label={t('settings.maxConcurrentDl')}
                sublabel={t('settings.maxConcurrentDlDesc')}
                right={
                  <input
                    type="number"
                    min={1}
                    max={5}
                    value={maxConcurrentDownloads}
                    onChange={(e) => setMaxConcurrentDownloads(Number(e.target.value))}
                    className="w-20 rounded-full px-3 py-1.5 text-right text-[14px] tabular-nums outline-none liquid-focus-ring"
                    style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                  />
                }
              />
              <InsetRow
                label={t('settings.dlRetry')}
                sublabel={t('settings.dlRetryDesc')}
                right={
                  <input
                    type="number"
                    min={0}
                    max={3}
                    value={downloadAutoRetry}
                    onChange={(e) => setDownloadAutoRetry(Number(e.target.value))}
                    className="w-20 rounded-full px-3 py-1.5 text-right text-[14px] tabular-nums outline-none liquid-focus-ring"
                    style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                  />
                }
              />
              <InsetRow
                label={t('settings.cacheLimit')}
                sublabel={
                  cacheStats
                    ? t('settings.cacheStats', { mb: cacheStats.size_mb, files: cacheStats.file_count })
                    : undefined
                }
                right={
                  <div className="flex items-center gap-2">
                    <input
                      type="number"
                      value={cacheMaxMb}
                      onChange={(e) => setCacheMaxMb(Number(e.target.value))}
                      className="w-20 rounded-full px-3 py-1.5 text-right text-[13.5px] tabular-nums outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <input
                      type="number"
                      value={cacheMaxFiles}
                      onChange={(e) => setCacheMaxFiles(Number(e.target.value))}
                      className="w-20 rounded-full px-3 py-1.5 text-right text-[13.5px] tabular-nums outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                  </div>
                }
              />
              <InsetRow
                label={t('settings.saveServer')}
                onClick={() => saveServerMutation.mutate()}
                right={
                  <span className="text-[14px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                    {saveServerMutation.isPending ? t('common.saving') : t('common.save')}
                  </span>
                }
              />
              <InsetRow
                label={t('settings.clearCache')}
                destructive
                isLast
                onClick={() => setConfirmClearCacheOpen(true)}
                right={
                  clearCacheMutation.isPending ? (
                    <span className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                      {t('settings.clearing')}
                    </span>
                  ) : undefined
                }
              />
            </InsetGroup>
          )}

          {activeSection === 'network' && (
            <>
              <InsetGroup
                title={t('settings.groupProxy')}
                footer={t('settings.groupProxyFooter')}
              >
                <InsetRow
                  label={t('settings.proxyEnable')}
                  sublabel={
                    proxyEnabled && proxyConfigReady
                      ? t('settings.proxyOnDesc', { url: proxyUrl.trim() })
                      : proxyConfigReady
                        ? t('settings.proxyReadyOffDesc')
                        : t('settings.proxyIncompleteDesc')
                  }
                  right={
                    <LiquidSwitch
                      checked={proxyEnabled}
                      disabled={(!proxyConfigReady && !proxyEnabled) || toggleProxyMutation.isPending}
                      onChange={(next) => {
                        if (next && !proxyConfigReady) {
                          showToast(t('settings.toastProxyInvalid'), 'error');
                          return;
                        }
                        toggleProxyMutation.mutate(next);
                      }}
                    />
                  }
                />
                <InsetRow
                  label={t('settings.proxyUrlLabel')}
                  right={
                    <input
                      type="text"
                      value={proxyUrl}
                      onChange={(e) => {
                        const val = e.target.value;
                        setProxyUrl(val);
                        setProxyTestMsg(null);
                        if (!isValidProxyAddress(val) && proxyEnabled) {
                          setProxyEnabled(false);
                        }
                      }}
                      placeholder="http://127.0.0.1:7890"
                      className="w-48 sm:w-72 rounded-full px-3.5 py-1.5 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                  }
                />
                <InsetRow
                  label={t('settings.proxyUserLabel')}
                  right={
                    <input
                      type="text"
                      value={proxyUsername}
                      onChange={(e) => {
                        setProxyUsername(e.target.value);
                        setProxyTestMsg(null);
                      }}
                      placeholder={t('settings.proxyOptionalAuth')}
                      autoComplete="off"
                      className="w-48 sm:w-72 rounded-full px-3.5 py-1.5 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                  }
                />
                <InsetRow
                  label={t('settings.proxyPassLabel')}
                  sublabel={t('settings.proxyPassDesc')}
                  right={
                    <div className="flex items-center gap-1.5">
                      <input
                        type={showProxyPassword ? 'text' : 'password'}
                        value={proxyPassword}
                        onChange={(e) => {
                          setProxyPassword(e.target.value);
                          setProxyTestMsg(null);
                        }}
                        placeholder={t('settings.proxyOptionalAuth')}
                        autoComplete="new-password"
                        className="w-40 sm:w-64 rounded-full px-3.5 py-1.5 text-[13.5px] outline-none liquid-focus-ring"
                        style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                      />
                      <button
                        type="button"
                        aria-label={showProxyPassword ? t('settings.hideProxyPass') : t('settings.showProxyPass')}
                        onClick={() => setShowProxyPassword((v) => !v)}
                        className="inline-flex h-8 w-8 items-center justify-center rounded-full cursor-pointer liquid-tactile"
                        style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
                      >
                        {showProxyPassword ? <EyeOff className="w-4 h-4" /> : <Eye className="w-4 h-4" />}
                      </button>
                    </div>
                  }
                />
                <InsetRow
                  label={t('settings.retryTimes')}
                  right={
                    <input
                      type="number"
                      min={0}
                      max={10}
                      value={retryTimes}
                      onChange={(e) => setRetryTimes(Number(e.target.value))}
                      className="w-20 rounded-full px-3 py-1.5 text-right text-[14px] tabular-nums outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                  }
                />
                <InsetRow
                  label={t('settings.testProxy')}
                  sublabel={
                    proxyTestMsg
                      ? proxyTestMsg.text
                      : t('settings.testProxyDesc')
                  }
                  onClick={() => {
                    if (!testProxyMutation.isPending) {
                      testProxyMutation.mutate();
                    }
                  }}
                  right={
                    <span
                      className="text-[14px] font-semibold"
                      style={{
                        color: !proxyConfigReady
                          ? 'var(--liquid-muted)'
                          : proxyTestMsg
                            ? proxyTestMsg.ok
                              ? 'var(--liquid-accent)'
                              : 'var(--liquid-danger)'
                            : 'var(--liquid-accent)',
                      }}
                    >
                      {testProxyMutation.isPending ? t('settings.testing') : t('settings.testConnect')}
                    </span>
                  }
                />
                <InsetRow
                  label={t('settings.saveProxy')}
                  isLast
                  onClick={() => saveOptionMutation.mutate()}
                  right={
                    <span className="text-[14px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                      {saveOptionMutation.isPending ? t('common.saving') : t('common.save')}
                    </span>
                  }
                />
              </InsetGroup>

              {domains && (
                <InsetGroup title={t('settings.groupDomains')}>
                  <InsetRow label={t('settings.apiDomains')} sublabel={domains.api_domains.join(', ')} />
                  <InsetRow label={t('settings.htmlDomains')} sublabel={domains.html_domains.join(', ')} />
                  {domains.image_domains && domains.image_domains.length > 0 && (
                    <InsetRow label={t('settings.imageDomains')} sublabel={domains.image_domains.join(', ')} />
                  )}
                  <InsetRow
                    label={t('settings.probeDomains')}
                    sublabel={t('settings.probeDomainsDesc')}
                    onClick={() => probeDomainsMutation.mutate()}
                    right={
                      <span className="text-[13.5px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                        {probeDomainsMutation.isPending ? t('settings.probing') : t('settings.probeDomains')}
                      </span>
                    }
                  />
                  <InsetRow
                    label={t('settings.refreshDomains')}
                    isLast={!domainProbe}
                    onClick={() => refetchDomains()}
                    right={
                      <span className="text-[13.5px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                        {domainsFetching ? t('common.checking') : t('common.refresh')}
                      </span>
                    }
                  />
                  {domainProbe && (
                    <div className="px-5 py-3.5 space-y-3">
                      {(
                        [
                          { kind: 'api', title: t('settings.apiDomains'), current: domains.api_domains, rows: domainProbe.api },
                          { kind: 'html', title: t('settings.htmlDomains'), current: domains.html_domains, rows: domainProbe.html },
                          { kind: 'image', title: t('settings.imageDomains'), current: domains.image_domains || [], rows: domainProbe.image },
                        ] as const
                      ).map((group) => {
                        const reachableOrder = group.rows.filter((r) => r.reachable).map((r) => r.domain);
                        return (
                          <div key={group.kind} className="space-y-1.5">
                            <div className="flex items-center justify-between gap-2">
                              <span className="text-[12px] font-semibold" style={{ color: 'var(--liquid-muted)' }}>
                                {group.title}
                              </span>
                              {reachableOrder.length > 0 && (
                                <button
                                  type="button"
                                  disabled={pinDomainMutation.isPending}
                                  onClick={() => pinDomainMutation.mutate({ kind: group.kind, order: reachableOrder })}
                                  className="text-[12px] font-semibold cursor-pointer disabled:opacity-50"
                                  style={{ color: 'var(--liquid-accent)' }}
                                >
                                  {t('settings.pinFastest')}
                                </button>
                              )}
                            </div>
                            <div className="space-y-1">
                              {group.rows.map((r) => {
                                const isPrimary = group.current[0] === r.domain;
                                return (
                                  <div
                                    key={r.domain}
                                    className="flex items-center justify-between gap-2 px-3 py-1.5 rounded-[10px] text-[12.5px]"
                                    style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                                  >
                                    <div className="min-w-0 flex items-center gap-2">
                                      <span className="truncate font-mono">{r.domain}</span>
                                      {isPrimary && (
                                        <span
                                          className="px-2 py-0.5 rounded-full text-[10.5px] font-semibold shrink-0"
                                          style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                                        >
                                          {t('settings.pinnedBadge')}
                                        </span>
                                      )}
                                    </div>
                                    <div className="flex items-center gap-2 shrink-0">
                                      <span
                                        className="tabular-nums font-medium"
                                        style={{ color: r.reachable ? 'var(--liquid-success)' : 'var(--liquid-danger)' }}
                                      >
                                        {r.reachable && r.latency_ms !== null
                                          ? `${r.latency_ms}ms`
                                          : r.error || t('settings.unreachable')}
                                      </span>
                                      {r.reachable && !isPrimary && (
                                        <button
                                          type="button"
                                          disabled={pinDomainMutation.isPending}
                                          onClick={() => pinDomainMutation.mutate({ kind: group.kind, domain: r.domain })}
                                          className="px-2 py-0.5 rounded-full text-[11px] font-semibold cursor-pointer"
                                          style={{ backgroundColor: 'var(--liquid-solid)', color: 'var(--liquid-accent)' }}
                                        >
                                          {t('settings.pinThis')}
                                        </button>
                                      )}
                                    </div>
                                  </div>
                                );
                              })}
                            </div>
                          </div>
                        );
                      })}
                    </div>
                  )}
                </InsetGroup>
              )}
            </>
          )}

          {activeSection === 'security' && (
            <>
              <InsetGroup
                title={t('settings.groupPin')}
                footer={t('settings.groupPinFooter')}
              >
                <InsetRow
                  label={t('settings.pinStatus')}
                  sublabel={pinEnabled ? t('settings.pinEnabledDesc') : t('settings.pinDisabledDesc')}
                  right={
                    pinEnabled ? (
                      <button
                        type="button"
                        onClick={() => pinMutation.mutate({ enabled: false })}
                        className="text-[14px] font-medium cursor-pointer"
                        style={{ color: 'var(--liquid-danger)' }}
                      >
                        {t('settings.pinDisable')}
                      </button>
                    ) : undefined
                  }
                />
                <div className="px-5 py-3.5 flex items-center gap-2.5">
                  <input
                    type="password"
                    inputMode="numeric"
                    value={newPin}
                    onChange={(e) => setNewPin(e.target.value)}
                    placeholder={t('settings.pinPlaceholder')}
                    className="flex-1 min-h-[42px] rounded-full px-4 py-2 text-[14px] outline-none liquid-focus-ring"
                    style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                  />
                  <button
                    type="button"
                    disabled={newPin.length < 4}
                    onClick={() => pinMutation.mutate({ enabled: true, pin: newPin })}
                    className="min-h-[42px] px-5 py-2 rounded-full text-[14px] font-medium text-white cursor-pointer disabled:opacity-40 liquid-tactile"
                    style={{ backgroundColor: 'var(--liquid-scene)' }}
                  >
                    {pinEnabled ? t('settings.pinUpdate') : t('settings.pinEnable')}
                  </button>
                </div>
              </InsetGroup>

              <InsetGroup
                title={t('settings.groupBlocked')}
                footer={t('settings.groupBlockedFooter')}
              >
                <div className="px-5 py-3.5 space-y-3">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <div className="flex flex-wrap items-center gap-1.5">
                      {(
                        [
                          { id: 'all', label: t('settings.blockedScopeAll') },
                          { id: 'tag', label: t('settings.blockedScopeTag') },
                          { id: 'author', label: t('settings.blockedScopeAuthor') },
                          { id: 'title', label: t('settings.blockedScopeTitle') },
                        ] as const
                      ).map((opt) => {
                        const active = blockScope === opt.id;
                        return (
                          <button
                            key={opt.id}
                            type="button"
                            onClick={() => setBlockScope(opt.id)}
                            className="px-2.5 py-1 rounded-full text-[11.5px] font-medium cursor-pointer transition-colors"
                            style={{
                              backgroundColor: active ? 'var(--liquid-focus-soft)' : 'var(--liquid-fill-soft)',
                              color: active ? 'var(--liquid-accent)' : 'var(--liquid-muted)',
                              border: active
                                ? '1px solid var(--liquid-focus)'
                                : '1px solid var(--liquid-separator)',
                            }}
                          >
                            {opt.label}
                          </button>
                        );
                      })}
                      <button
                        type="button"
                        onClick={() => setBlockExact((v) => !v)}
                        className="px-2.5 py-1 rounded-full text-[11.5px] font-medium cursor-pointer transition-colors"
                        style={{
                          backgroundColor: blockExact ? 'var(--liquid-focus-soft)' : 'var(--liquid-fill-soft)',
                          color: blockExact ? 'var(--liquid-accent)' : 'var(--liquid-muted)',
                          border: blockExact
                            ? '1px solid var(--liquid-focus)'
                            : '1px solid var(--liquid-separator)',
                        }}
                      >
                        ={t('settings.blockedExact')}
                      </button>
                    </div>
                    {blockedTags.length > 0 && (
                      <button
                        type="button"
                        onClick={() => {
                          clearBlockedTags();
                          const next = useAppStore.getState();
                          void pushBlockedTags(next.blockedTags, next.blockedTagsUpdatedAt);
                        }}
                        className="text-[11.5px] font-medium cursor-pointer opacity-75 hover:opacity-100"
                        style={{ color: 'var(--liquid-danger)' }}
                      >
                        {t('settings.blockedClearAll')}
                      </button>
                    )}
                  </div>
                  <form
                    onSubmit={(e) => {
                      e.preventDefault();
                      const formatted = formatScopedBlockRule(blockInput, blockScope, blockExact);
                      if (formatted) {
                        addBlockedTag(formatted);
                        setBlockInput('');
                        const next = useAppStore.getState();
                        void pushBlockedTags(next.blockedTags, next.blockedTagsUpdatedAt);
                      }
                    }}
                    className="flex items-center gap-2"
                  >
                    <input
                      type="text"
                      value={blockInput}
                      onChange={(e) => setBlockInput(e.target.value)}
                      placeholder={t('settings.blockedPlaceholder')}
                      className="flex-1 min-h-[40px] rounded-full px-4 py-1.5 text-[14px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <button
                      type="submit"
                      disabled={!blockInput.trim()}
                      className="min-h-[40px] inline-flex items-center gap-1 px-4 py-1.5 rounded-full text-[13.5px] font-semibold text-white cursor-pointer disabled:opacity-40 liquid-tactile"
                      style={{ backgroundColor: 'var(--liquid-scene)' }}
                    >
                      <Plus className="w-4 h-4" /> {t('common.add')}
                    </button>
                  </form>
                  {blockedTags.length > 0 ? (
                    <div className="flex flex-wrap gap-1.5">
                      {blockedTags.map((tag) => (
                        <span
                          key={tag}
                          className="inline-flex items-center gap-1.5 pl-3 pr-2 py-1 rounded-full text-[12.5px] font-medium"
                          style={{
                            backgroundColor: 'var(--liquid-fill-soft)',
                            border: '1px solid var(--liquid-separator)',
                          }}
                        >
                          <ShieldBan className="w-3 h-3 opacity-60" />
                          {tag}
                          <button
                            type="button"
                            onClick={() => {
                              removeBlockedTag(tag);
                              const next = useAppStore.getState();
                              void pushBlockedTags(next.blockedTags, next.blockedTagsUpdatedAt);
                            }}
                            className="opacity-65 hover:opacity-100 cursor-pointer"
                          >
                            <X className="w-3.5 h-3.5" />
                          </button>
                        </span>
                      ))}
                    </div>
                  ) : (
                    <div className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                      {t('settings.blockedEmpty')}
                    </div>
                  )}
                  <div className="text-[11.5px] leading-relaxed" style={{ color: 'var(--liquid-muted)' }}>
                    {t('settings.blockedSyntaxHint')}
                  </div>
                </div>
                <InsetRow
                  icon={<ShieldCheck className="w-4 h-4" />}
                  label={t('settings.blockedEnrichLabel')}
                  sublabel={t('settings.blockedEnrichDesc')}
                  isLast
                  right={
                    <LiquidSwitch
                      checked={enrichBlockedTags}
                      onChange={setEnrichBlockedTags}
                    />
                  }
                />
              </InsetGroup>

              <InsetGroup
                title={t('settings.groupCommentBlock')}
                footer={t('settings.groupCommentBlockFooter')}
              >
                <div className="px-5 py-3.5 space-y-3">
                  <div className="flex items-center justify-end">
                    {commentBlockedKeywords.length > 0 && (
                      <button
                        type="button"
                        onClick={clearCommentBlockedKeywords}
                        className="text-[11.5px] font-medium cursor-pointer opacity-75 hover:opacity-100"
                        style={{ color: 'var(--liquid-danger)' }}
                      >
                        {t('settings.blockedClearAll')}
                      </button>
                    )}
                  </div>
                  <form
                    onSubmit={(e) => {
                      e.preventDefault();
                      const clean = commentBlockInput.trim();
                      if (clean) {
                        addCommentBlockedKeyword(clean);
                        setCommentBlockInput('');
                      }
                    }}
                    className="flex items-center gap-2"
                  >
                    <input
                      type="text"
                      value={commentBlockInput}
                      onChange={(e) => setCommentBlockInput(e.target.value)}
                      placeholder={t('settings.commentBlockPlaceholder')}
                      className="flex-1 min-h-[40px] rounded-full px-4 py-1.5 text-[14px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <button
                      type="submit"
                      disabled={!commentBlockInput.trim()}
                      className="min-h-[40px] inline-flex items-center gap-1 px-4 py-1.5 rounded-full text-[13.5px] font-semibold text-white cursor-pointer disabled:opacity-40 liquid-tactile"
                      style={{ backgroundColor: 'var(--liquid-scene)' }}
                    >
                      <Plus className="w-4 h-4" /> {t('common.add')}
                    </button>
                  </form>
                  {commentBlockedKeywords.length > 0 ? (
                    <div className="flex flex-wrap gap-1.5">
                      {commentBlockedKeywords.map((kw) => (
                        <span
                          key={kw}
                          title={kw}
                          className="inline-flex items-center gap-1.5 pl-3 pr-2 py-1 rounded-full text-[12.5px] font-medium max-w-full"
                          style={{
                            backgroundColor: 'var(--liquid-fill-soft)',
                            border: '1px solid var(--liquid-separator)',
                          }}
                        >
                          <EyeOff className="w-3 h-3 opacity-60 shrink-0" />
                          <span className="truncate max-w-[240px]">
                            {formatCommentBlockRuleLabel(kw, 32)}
                          </span>
                          <button
                            type="button"
                            onClick={() => removeCommentBlockedKeyword(kw)}
                            className="opacity-65 hover:opacity-100 cursor-pointer shrink-0"
                          >
                            <X className="w-3.5 h-3.5" />
                          </button>
                        </span>
                      ))}
                    </div>
                  ) : (
                    <div className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                      {t('settings.commentBlockEmpty')}
                    </div>
                  )}
                </div>
              </InsetGroup>

              <InsetGroup
                title={t('settings.groupLocalFavTags')}
                footer={t('settings.groupLocalFavTagsFooter')}
              >
                <div className="px-5 py-3.5 space-y-3">
                  <form
                    onSubmit={(e) => {
                      e.preventDefault();
                      const clean = localTagInput.trim();
                      if (clean) {
                        addQuickTag(clean);
                        setLocalTagInput('');
                        const next = useAppStore.getState();
                        void pushLocalFavoriteTags(next.quickTags, next.quickTagsUpdatedAt);
                      }
                    }}
                    className="flex items-center gap-2"
                  >
                    <input
                      type="text"
                      value={localTagInput}
                      onChange={(e) => setLocalTagInput(e.target.value)}
                      placeholder={t('settings.localFavTagsPlaceholder')}
                      className="flex-1 min-h-[40px] rounded-full px-4 py-1.5 text-[14px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <button
                      type="submit"
                      disabled={!localTagInput.trim()}
                      className="min-h-[40px] inline-flex items-center gap-1 px-4 py-1.5 rounded-full text-[13.5px] font-semibold text-white cursor-pointer disabled:opacity-40 liquid-tactile"
                      style={{ backgroundColor: 'var(--liquid-scene)' }}
                    >
                      <Plus className="w-4 h-4" /> {t('common.add')}
                    </button>
                  </form>
                  {quickTags.length > 0 ? (
                    <div className="flex flex-wrap gap-1.5">
                      {quickTags.map((tag) => (
                        <span
                          key={tag}
                          className="inline-flex items-center gap-1.5 pl-3 pr-2 py-1 rounded-full text-[12.5px] font-medium"
                          style={{
                            backgroundColor: 'var(--liquid-focus-soft)',
                            color: 'var(--liquid-accent)',
                          }}
                        >
                          <Bookmark className="w-3 h-3 opacity-75" />
                          {tag}
                          <button
                            type="button"
                            onClick={() => {
                              removeQuickTag(tag);
                              const next = useAppStore.getState();
                              void pushLocalFavoriteTags(next.quickTags, next.quickTagsUpdatedAt);
                            }}
                            className="opacity-70 hover:opacity-100 cursor-pointer"
                            style={{ color: 'var(--liquid-danger)' }}
                          >
                            <X className="w-3.5 h-3.5" />
                          </button>
                        </span>
                      ))}
                    </div>
                  ) : (
                    <div className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                      {t('settings.localFavTagsEmpty')}
                    </div>
                  )}
                </div>
              </InsetGroup>
            </>
          )}

          {activeSection === 'data' && (
            <>
              {netInfo && (
                <InsetGroup
                  title={t('settings.groupPairing')}
                  footer={t('settings.groupPairingFooter')}
                >
                  <InsetRow
                    label={t('settings.lanUrl')}
                    sublabel={activeNetUrl || netInfo.urls.join(' · ')}
                    right={
                      <button
                        type="button"
                        onClick={async () => {
                          const ok = await copyTextWithFallback(activeNetUrl || netInfo.urls[0] || '');
                          showToast(ok ? t('settings.toastLanCopied') : t('settings.toastCopyFailed'), ok ? 'success' : 'error');
                        }}
                        className="inline-flex items-center gap-1 text-[13px] font-semibold cursor-pointer"
                        style={{ color: 'var(--liquid-accent)' }}
                      >
                        <Copy className="w-3.5 h-3.5" /> {t('settings.copy')}
                      </button>
                    }
                  />
                  {netInfo.urls.length > 1 && (
                    <div className="px-5 py-2.5 flex flex-wrap items-center gap-1.5">
                      <span className="text-[12px] mr-1" style={{ color: 'var(--liquid-muted)' }}>
                        {t('settings.switchInterface')}
                      </span>
                      {netInfo.urls.map((u) => {
                        const active = u === activeNetUrl;
                        return (
                          <button
                            key={u}
                            type="button"
                            onClick={() => setSelectedNetUrl(u)}
                            className="px-2.5 py-1 rounded-full text-[12px] font-medium cursor-pointer transition-colors"
                            style={{
                              backgroundColor: active ? 'var(--liquid-scene)' : 'var(--liquid-fill-soft)',
                              color: active ? '#fff' : 'var(--liquid-ink)',
                            }}
                          >
                            {u}
                          </button>
                        );
                      })}
                    </div>
                  )}
                  <InsetRow
                    label={t('settings.copyPairingUri')}
                    sublabel={
                      netInfo.pin_enabled
                        ? t('settings.copyPairingPinDesc')
                        : t('settings.copyPairingNoPinDesc')
                    }
                    onClick={async () => {
                      const ok = await copyTextWithFallback(activePairingUri);
                      showToast(
                        ok ? t('settings.toastPairingCopied') : t('settings.toastPairingCopyFailed'),
                        ok ? 'success' : 'error'
                      );
                    }}
                    right={<Copy className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                  <InsetRow
                    label={showQr ? t('settings.hideQr') : t('settings.showQr')}
                    isLast={!showQr}
                    onClick={() => setShowQr((v) => !v)}
                    right={<QrCode className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                  {showQr && qrSvg && (
                    <div className="px-5 py-4 flex flex-col items-center gap-2">
                      <div className="p-3 rounded-[18px] bg-white">
                        <img src={qrSvg} alt={t('settings.qrAlt')} className="w-44 h-44 block" />
                      </div>
                      <span className="text-[11.5px] break-all text-center" style={{ color: 'var(--liquid-muted)' }}>
                        {activePairingUri}
                      </span>
                    </div>
                  )}
                </InsetGroup>
              )}

              <InsetGroup
                title={t('settings.groupBackup')}
                footer={t('settings.groupBackupFooter')}
              >
                <InsetRow
                  label={t('settings.exportBackup')}
                  sublabel={t('settings.exportBackupDesc')}
                  onClick={handleExportBackup}
                  right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                />
                <InsetRow
                  label={t('settings.restoreBackup')}
                  sublabel={t('settings.restoreBackupDesc')}
                  isLast
                  onClick={() => restoreInputRef.current?.click()}
                  right={<Upload className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                />
                <input
                  ref={restoreInputRef}
                  type="file"
                  accept=".json,application/json"
                  onChange={handleImportBackup}
                  className="hidden"
                />
              </InsetGroup>

              <InsetGroup
                title={t('settings.groupAbout')}
                footer={t('settings.groupAboutFooter')}
              >
                <InsetRow
                  label={t('settings.starLabel')}
                  sublabel={t('settings.starSublabel')}
                  isLast
                  onClick={() => window.open('https://github.com/Yalis0910/JMlis', '_blank', 'noopener,noreferrer')}
                  right={
                    <span
                      className="inline-flex items-center gap-1.5 px-3 py-1 rounded-full text-[12.5px] font-semibold"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
                    >
                      <Star className="w-3.5 h-3.5 fill-amber-400 text-amber-400" />
                      {t('settings.starBtn')}
                    </span>
                  }
                />
              </InsetGroup>
            </>
          )}
        </div>
      </div>

      <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title={t('settings.clearCacheModalTitle')}
        message={t('settings.clearCacheModalMsg')}
        confirmLabel={t('settings.clearCacheConfirm')}
        destructive
        loading={clearCacheMutation.isPending}
        onConfirm={async () => {
          try {
            await clearCacheMutation.mutateAsync();
          } catch {
            // handled by mutation onError
          } finally {
            setConfirmClearCacheOpen(false);
          }
        }}
      />
    </div>
  );
}
