import React, { useEffect, useRef, useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { Copy, Download, Eye, EyeOff, Plus, QrCode, ShieldBan, Star, Upload, X } from 'lucide-react';
import { api, getPanelToken, setPanelToken } from '../../api/client';
import { useAppStore, type CoverPrivacyMode, type ReaderMode, type ThemeMode } from '../../stores/useAppStore';
import { ConfirmSheet, InsetGroup, InsetRow, LiquidSwitch, SegmentedControl } from '../../components/liquid/LiquidControls';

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
    doublePageRtl,
    setDoublePageRtl,
    doublePageCoverOffset,
    setDoublePageCoverOffset,
    blockedTags,
    addBlockedTag,
    removeBlockedTag,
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
      a.click();
      URL.revokeObjectURL(url);
      showToast('已导出阅读数据备份', 'success');
    } catch (err: any) {
      showToast(err.message || '导出失败', 'error');
    }
  };

  const handleImportBackup = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    if (!file) return;
    try {
      const text = await file.text();
      const parsed = JSON.parse(text);
      const res = await api.restoreBackup(parsed);
      showToast(
        `已恢复：历史 ${res.imported_history}、书签 ${res.imported_bookmarks}、书单 ${res.imported_shelves}、追漫 ${res.imported_tracked}`,
        'success'
      );
      queryClient.invalidateQueries({ queryKey: ['history'] });
      queryClient.invalidateQueries({ queryKey: ['bookmarks'] });
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
      queryClient.invalidateQueries({ queryKey: ['tracked'] });
    } catch (err: any) {
      showToast(`导入失败：${err.message || 'JSON 格式无效'}`, 'error');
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
      showToast('服务端设置已保存并立即生效', 'success');
      queryClient.invalidateQueries({ queryKey: ['settings'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const proxyConfigReady = isValidProxyAddress(proxyUrl);

  const saveNetworkConfig = async (nextEnabled: boolean) => {
    const cleanProxy = proxyUrl.trim();
    const cleanUser = proxyUsername.trim();
    if (nextEnabled && !isValidProxyAddress(cleanProxy)) {
      throw new Error('请先填写完整有效的代理地址与端口后再开启');
    }
    const res = await api.updateSettings({
      proxy_enabled: nextEnabled && Boolean(cleanProxy),
      proxy_url: cleanProxy,
      proxy_username: cleanUser,
      proxy_password: proxyPassword,
    });
    if (!res?.panel || !('proxy_url' in res.panel)) {
      throw new Error('当前后端进程仍是旧版本，请先重启后端服务后再保存代理设置');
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
      showToast('网络与代理配置已保存并同步至 option.yml', 'success');
      queryClient.invalidateQueries({ queryKey: ['settings'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const toggleProxyMutation = useMutation({
    mutationFn: (enabled: boolean) => saveNetworkConfig(enabled),
    onSuccess: (_, enabled) => {
      setProxyEnabled(enabled);
      showToast(enabled ? '已开启代理并立即生效' : '已关闭代理，当前使用直连', 'success');
      queryClient.invalidateQueries({ queryKey: ['settings'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const testProxyMutation = useMutation({
    mutationFn: () => {
      if (!proxyConfigReady) {
        throw new Error('请先填写完整有效的代理地址与端口后再测试');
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
      showToast('图片磁盘缓存已清空', 'success');
      queryClient.invalidateQueries({ queryKey: ['settings'] });
    },
    onError: (err: Error) => showToast(err.message || '清空缓存失败', 'error'),
  });

  const pinMutation = useMutation({
    mutationFn: ({ enabled, pin }: { enabled: boolean; pin?: string }) => api.configurePin(enabled, pin),
    onSuccess: (res, vars) => {
      setPanelToken(vars.enabled ? res?.token || '' : '');
      setPinEnabled(vars.enabled);
      setNewPin('');
      showToast(vars.enabled ? '局域网 PIN 保护已开启' : '已关闭 PIN 保护', 'success');
      queryClient.invalidateQueries({ queryKey: ['settings'] });
      queryClient.invalidateQueries({ queryKey: ['health'] });
      queryClient.invalidateQueries({ queryKey: ['networkInfo'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const cacheStats = settingsData?.cache;

  return (
    <div className="space-y-7 max-w-3xl">
      <div>
        <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
          PREFERENCES · JMLIS
        </p>
        <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
          系统设置
        </h1>
      </div>

      <InsetGroup title="外观与阅读器（本地即时生效）">
        <InsetRow
          label="外观主题"
          right={
            <SegmentedControl<ThemeMode>
              value={theme}
              onChange={setTheme}
              options={[
                { value: 'system', label: '系统' },
                { value: 'light', label: '浅色' },
                { value: 'dark', label: '深色' },
              ]}
            />
          }
        />
        <InsetRow
          label="默认阅读模式"
          right={
            <SegmentedControl<ReaderMode>
              value={readerMode}
              onChange={setReaderMode}
              options={[
                { value: 'vertical', label: '条漫' },
                { value: 'single-ltr', label: '单页' },
                { value: 'single-rtl', label: '日漫' },
                { value: 'double', label: '双页' },
              ]}
            />
          }
        />
        <InsetRow
          label="图片宽度自适应"
          right={<LiquidSwitch checked={fitWidth} onChange={setFitWidth} />}
        />
        <InsetRow
          label="显示缩略图导航"
          right={<LiquidSwitch checked={showThumbStrip} onChange={setShowThumbStrip} />}
        />
        <InsetRow
          label="封面隐私模式"
          sublabel="模糊模式支持点击封面临时预览"
          right={
            <SegmentedControl<CoverPrivacyMode>
              value={coverPrivacyMode || 'show'}
              onChange={setCoverPrivacyMode}
              options={[
                { value: 'show', label: '显示' },
                { value: 'blur', label: '模糊' },
                { value: 'hide', label: '隐藏' },
              ]}
            />
          }
        />
        <InsetRow
          label="双页日漫方向 (右→左)"
          right={<LiquidSwitch checked={doublePageRtl} onChange={setDoublePageRtl} />}
        />
        <InsetRow
          label="双页封面单独成页"
          sublabel="防止跨页拆错偶/奇数页"
          right={<LiquidSwitch checked={doublePageCoverOffset} onChange={setDoublePageCoverOffset} />}
        />
        <InsetRow
          label="预加载页数"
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

      <InsetGroup title="服务端与下载配置" footer="更改后将自动同步至 option.yml 并重建客户端池。">
        <InsetRow
          label="协议通道"
          sublabel="APP 端接口信息更全；HTML 端支持副分类检索"
          right={
            <SegmentedControl<'api' | 'html'>
              value={clientImpl}
              onChange={setClientImpl}
              options={[
                { value: 'api', label: 'APP 端' },
                { value: 'html', label: '网页端' },
              ]}
            />
          }
        />
        <InsetRow
          label="下载目录"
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
          label="目录规则"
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
          label="下载图片并发数"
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
          label="下载队列最大并行任务数"
          sublabel="超出部分将进入排队等待"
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
          label="下载失败自动重试次数"
          sublabel="网络波动时按指数退避重试 (0-3)"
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
          label="缓存上限 (MB / 文件数)"
          sublabel={
            cacheStats
              ? `当前占用 ${cacheStats.size_mb} MB（${cacheStats.file_count} 个文件）`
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
              <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title="清空图片磁盘缓存"
        message="确认清空服务端全部图片磁盘缓存？已下载到本地书库的漫画不会受影响。"
        confirmLabel="清空缓存"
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
          }
        />
        <InsetRow
          label="保存服务端配置"
          onClick={() => saveServerMutation.mutate()}
          right={
            <span className="text-[14px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
              {saveServerMutation.isPending ? '保存中...' : '保存'}
            </span>
          }
        />
        <InsetRow
          label="清空图片磁盘缓存"
          destructive
          isLast
          onClick={() => setConfirmClearCacheOpen(true)}
          right={
            clearCacheMutation.isPending ? (
              <span className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                清理中...
              </span>
            ) : undefined
          }
        />
      </InsetGroup>

      <InsetGroup
        title="局域网访问保护 (PIN 锁)"
        footer="开启后局域网内浏览器与 App 均需输入 PIN 解锁接口，默认关闭。"
      >
        <InsetRow
          label="PIN 锁状态"
          sublabel={pinEnabled ? '已启用（已保护所有业务接口）' : '未启用'}
          right={
            pinEnabled ? (
              <button
                type="button"
                onClick={() => pinMutation.mutate({ enabled: false })}
                className="text-[14px] font-medium cursor-pointer"
                style={{ color: 'var(--liquid-danger)' }}
              >
                关闭保护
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
            placeholder="设置至少 4 位数字 PIN..."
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
            {pinEnabled ? '修改 PIN' : '开启'}
          </button>
          <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title="清空图片磁盘缓存"
        message="确认清空服务端全部图片磁盘缓存？已下载到本地书库的漫画不会受影响。"
        confirmLabel="清空缓存"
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
      </InsetGroup>

      <InsetGroup
        title="网络与代理配置 (option.yml)"
        footer="填写完整代理地址与端口后才能开启开关；开启后经代理访问，关闭则恢复直连并保留已填配置。支持 http://127.0.0.1:7890、socks5://127.0.0.1:7891 或 http://用户名:密码@代理IP:端口。"
      >
        <InsetRow
          label="启用服务端代理"
          sublabel={
            proxyEnabled && proxyConfigReady
              ? `已开启：${proxyUrl.trim()}`
              : proxyConfigReady
                ? '已关闭（当前直连，开启后走上方所填代理）'
                : '请先填写有效代理地址与端口后方可开启'
          }
          right={
            <LiquidSwitch
              checked={proxyEnabled}
              disabled={(!proxyConfigReady && !proxyEnabled) || toggleProxyMutation.isPending}
              onChange={(next) => {
                if (next && !proxyConfigReady) {
                  showToast('请先填写完整有效的代理地址与端口后再开启', 'error');
                  return;
                }
                toggleProxyMutation.mutate(next);
              }}
            />
          }
        />
        <InsetRow
          label="HTTP / SOCKS 代理地址"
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
          label="代理用户名（可选）"
          right={
            <input
              type="text"
              value={proxyUsername}
              onChange={(e) => {
                setProxyUsername(e.target.value);
                setProxyTestMsg(null);
              }}
              placeholder="无认证可留空"
              autoComplete="off"
              className="w-48 sm:w-72 rounded-full px-3.5 py-1.5 text-[13.5px] outline-none liquid-focus-ring"
              style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
            />
          }
        />
        <InsetRow
          label="代理密码（可选）"
          sublabel="单独填写可自动转义 @、: 等特殊字符"
          right={
            <div className="flex items-center gap-1.5">
              <input
                type={showProxyPassword ? 'text' : 'password'}
                value={proxyPassword}
                onChange={(e) => {
                  setProxyPassword(e.target.value);
                  setProxyTestMsg(null);
                }}
                placeholder="无认证可留空"
                autoComplete="new-password"
                className="w-40 sm:w-64 rounded-full px-3.5 py-1.5 text-[13.5px] outline-none liquid-focus-ring"
                style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
              />
              <button
                type="button"
                aria-label={showProxyPassword ? '隐藏代理密码' : '显示代理密码'}
                onClick={() => setShowProxyPassword((v) => !v)}
                className="inline-flex h-8 w-8 items-center justify-center rounded-full cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
              >
                {showProxyPassword ? <EyeOff className="w-4 h-4" /> : <Eye className="w-4 h-4" />}
              </button>
              <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title="清空图片磁盘缓存"
        message="确认清空服务端全部图片磁盘缓存？已下载到本地书库的漫画不会受影响。"
        confirmLabel="清空缓存"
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
          }
        />
        <InsetRow
          label="请求重试次数"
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
          label="测试代理连通性"
          sublabel={
            proxyTestMsg
              ? proxyTestMsg.text
              : '验证所填代理能否经服务端访问禁漫接口'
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
              {testProxyMutation.isPending ? '测试中...' : '测试连通'}
            </span>
          }
        />
        <InsetRow
          label="保存网络与代理配置"
          isLast
          onClick={() => saveOptionMutation.mutate()}
          right={
            <span className="text-[14px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
              {saveOptionMutation.isPending ? '保存中...' : '保存'}
            </span>
          }
        />
      </InsetGroup>

      {domains && (
        <InsetGroup title="当前生效域名">
          <InsetRow label="APP API 域名" sublabel={domains.api_domains.join(', ')} />
          <InsetRow label="HTML 域名" sublabel={domains.html_domains.join(', ')} />
          <InsetRow
            label="重新获取最新可用域名"
            isLast
            onClick={() => refetchDomains()}
            right={
              <span className="text-[13.5px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                {domainsFetching ? '检测中...' : '刷新'}
              </span>
            }
          />
        </InsetGroup>
      )}

      <InsetGroup
        title="内容屏蔽词 / 标签黑名单"
        footer="命中关键词或标签的漫画将在探索、排行和搜索列表中自动隐藏，并同步至服务端与手机端。"
      >
        <div className="px-5 py-3.5 space-y-3">
          <form
            onSubmit={(e) => {
              e.preventDefault();
              const clean = blockInput.trim();
              if (clean) {
                addBlockedTag(clean);
                setBlockInput('');
                const next = useAppStore.getState().blockedTags;
                api.updatePreferences({ blocked_tags: next }).catch(() => {});
              }
            }}
            className="flex items-center gap-2"
          >
            <input
              type="text"
              value={blockInput}
              onChange={(e) => setBlockInput(e.target.value)}
              placeholder="输入需要屏蔽的标签或标题关键词..."
              className="flex-1 min-h-[40px] rounded-full px-4 py-1.5 text-[14px] outline-none liquid-focus-ring"
              style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
            />
            <button
              type="submit"
              disabled={!blockInput.trim()}
              className="min-h-[40px] inline-flex items-center gap-1 px-4 py-1.5 rounded-full text-[13.5px] font-semibold text-white cursor-pointer disabled:opacity-40 liquid-tactile"
              style={{ backgroundColor: 'var(--liquid-scene)' }}
            >
              <Plus className="w-4 h-4" /> 添加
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
                      const next = useAppStore.getState().blockedTags;
                      api.updatePreferences({ blocked_tags: next }).catch(() => {});
                    }}
                    className="opacity-65 hover:opacity-100 cursor-pointer"
                  >
                    <X className="w-3.5 h-3.5" />
                  </button>
                </span>
              ))}
              <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title="清空图片磁盘缓存"
        message="确认清空服务端全部图片磁盘缓存？已下载到本地书库的漫画不会受影响。"
        confirmLabel="清空缓存"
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
          ) : (
            <div className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
              当前未设置屏蔽词
              <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title="清空图片磁盘缓存"
        message="确认清空服务端全部图片磁盘缓存？已下载到本地书库的漫画不会受影响。"
        confirmLabel="清空缓存"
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
          )}
          <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title="清空图片磁盘缓存"
        message="确认清空服务端全部图片磁盘缓存？已下载到本地书库的漫画不会受影响。"
        confirmLabel="清空缓存"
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
      </InsetGroup>

      {netInfo && (
        <InsetGroup
          title="手机 App 局域网配对"
          footer="同一 Wi-Fi 下在手机 App 设置页填入下方地址，或扫码 / 复制配对串一键导入。"
        >
          <InsetRow
            label="本机局域网服务地址"
            sublabel={activeNetUrl || netInfo.urls.join(' · ')}
            right={
              <button
                type="button"
                onClick={async () => {
                  const ok = await copyTextWithFallback(activeNetUrl || netInfo.urls[0] || '');
                  showToast(ok ? '已复制局域网地址' : '复制失败，请长按地址手动复制', ok ? 'success' : 'error');
                }}
                className="inline-flex items-center gap-1 text-[13px] font-semibold cursor-pointer"
                style={{ color: 'var(--liquid-accent)' }}
              >
                <Copy className="w-3.5 h-3.5" /> 复制
              </button>
            }
          />
          {netInfo.urls.length > 1 && (
            <div className="px-5 py-2.5 flex flex-wrap items-center gap-1.5">
              <span className="text-[12px] mr-1" style={{ color: 'var(--liquid-muted)' }}>
                切换网卡地址：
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
              <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title="清空图片磁盘缓存"
        message="确认清空服务端全部图片磁盘缓存？已下载到本地书库的漫画不会受影响。"
        confirmLabel="清空缓存"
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
          )}
          <InsetRow
            label="复制手机 App 配对配置串"
            sublabel={
              netInfo.pin_enabled
                ? '已包含当前选定地址与 PIN 解锁 Token'
                : '包含当前选定服务端地址与备用地址'
            }
            onClick={async () => {
              const ok = await copyTextWithFallback(activePairingUri);
              showToast(
                ok ? '已复制 jmlis:// 配对串，可粘贴到手机 App 设置页导入' : '复制失败，请显示二维码扫码或手动复制',
                ok ? 'success' : 'error'
              );
            }}
            right={<Copy className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
          />
          <InsetRow
            label={showQr ? '收起配对二维码' : '显示配对二维码'}
            isLast={!showQr}
            onClick={() => setShowQr((v) => !v)}
            right={<QrCode className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
          />
          {showQr && qrSvg && (
            <div className="px-5 py-4 flex flex-col items-center gap-2">
              <div className="p-3 rounded-[18px] bg-white">
                <img src={qrSvg} alt="局域网配对二维码" className="w-44 h-44 block" />
                <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title="清空图片磁盘缓存"
        message="确认清空服务端全部图片磁盘缓存？已下载到本地书库的漫画不会受影响。"
        confirmLabel="清空缓存"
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
              <span className="text-[11.5px] break-all text-center" style={{ color: 'var(--liquid-muted)' }}>
                {activePairingUri}
              </span>
              <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title="清空图片磁盘缓存"
        message="确认清空服务端全部图片磁盘缓存？已下载到本地书库的漫画不会受影响。"
        confirmLabel="清空缓存"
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
          )}
        </InsetGroup>
      )}

      <InsetGroup
        title="数据备份与迁移"
        footer="备份包仅含阅读历史、书签、本地书单与追漫列表，不包含 JM 账号密码或 PIN 密钥。"
      >
        <InsetRow
          label="导出阅读数据备份 (.json)"
          sublabel="保存到本机用于重装或迁移恢复"
          onClick={handleExportBackup}
          right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
        />
        <InsetRow
          label="从备份文件恢复 (.json)"
          sublabel="按时间合并，不会覆盖更新的阅读进度"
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
        title="关于 JMlis"
        footer="用着顺手的话，欢迎来 GitHub 给作者点个 Star 支持一下 ~"
      >
        <InsetRow
          label="觉得好用？去给作者点个 Star 吧"
          sublabel="Yalis0910/JMlis · 逛逛主页或提点建议"
          isLast
          onClick={() => window.open('https://github.com/Yalis0910/JMlis', '_blank', 'noopener,noreferrer')}
          right={
            <span
              className="inline-flex items-center gap-1.5 px-3 py-1 rounded-full text-[12.5px] font-semibold"
              style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
            >
              <Star className="w-3.5 h-3.5 fill-amber-400 text-amber-400" />
              去点 Star
            </span>
          }
        />
      </InsetGroup>
      <ConfirmSheet
        open={confirmClearCacheOpen}
        onClose={() => setConfirmClearCacheOpen(false)}
        title="清空图片磁盘缓存"
        message="确认清空服务端全部图片磁盘缓存？已下载到本地书库的漫画不会受影响。"
        confirmLabel="清空缓存"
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
