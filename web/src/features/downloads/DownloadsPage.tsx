import React, { useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { Bell, BellOff, Download, RotateCcw, Trash2, XCircle } from 'lucide-react';
import { api, type DownloadTask } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { CoverImage } from '../../components/liquid/CoverImage';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { InsetGroup, PillSelect } from '../../components/liquid/LiquidControls';
import { useI18n } from '../../i18n/useI18n';

const STATUS_STYLE: Record<DownloadTask['status'], { color: string; bg: string }> = {
  pending: { color: 'var(--liquid-muted)', bg: 'var(--liquid-fill-soft)' },
  running: { color: 'var(--liquid-accent)', bg: 'var(--liquid-focus-soft)' },
  completed: { color: 'var(--liquid-success)', bg: 'rgba(42, 123, 98, 0.14)' },
  failed: { color: 'var(--liquid-danger)', bg: 'rgba(197, 61, 67, 0.14)' },
  cancelled: { color: 'var(--liquid-warning)', bg: 'rgba(181, 117, 28, 0.14)' },
};

export function DownloadsPage() {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const { t, td } = useI18n();
  const { showToast, downloadNotifications, setDownloadNotifications } = useAppStore();
  const [albumId, setAlbumId] = useState('');
  const [photoId, setPhotoId] = useState('');
  const [fmt, setFmt] = useState<DownloadTask['download_type']>('folder');
  const [pkgMode, setPkgMode] = useState<'album' | 'chapter'>('album');

  const formatOptions: { value: DownloadTask['download_type']; label: string }[] = [
    { value: 'folder', label: t('dl.fmt.folder') },
    { value: 'zip', label: t('dl.fmt.zip') },
    { value: 'cbz', label: t('dl.fmt.cbz') },
    { value: 'pdf', label: t('dl.fmt.pdf') },
    { value: 'long_img', label: t('dl.fmt.long_img') },
  ];

  const pkgModeOptions: { value: 'album' | 'chapter'; label: string }[] = [
    { value: 'album', label: t('dl.pkgAlbum') },
    { value: 'chapter', label: t('dl.pkgChapter') },
  ];

  const { data: tasks = [] } = useQuery({
    queryKey: ['downloads'],
    queryFn: api.listDownloads,
  });

  const createMutation = useMutation({
    mutationFn: async () => {
      const ids = albumId
        .split(/[\s,，;；]+/)
        .map((s) => s.trim().replace(/^jm/i, ''))
        .filter(Boolean);
      const effectivePkg = fmt !== 'folder' && !photoId.trim() ? pkgMode : 'album';
      if (ids.length > 1) {
        const created = await api.createBatchDownload(
          ids.map((aid) => ({ album_id: aid, download_type: fmt, package_mode: effectivePkg })),
          fmt,
          effectivePkg
        );
        return { batch: true, count: created.length, taskId: created[0]?.task_id || '' };
      }
      const single = await api.createDownload(ids[0] || albumId.trim(), fmt, photoId.trim() || undefined, effectivePkg);
      return { batch: false, count: 1, taskId: single.task_id };
    },
    onSuccess: (res) => {
      setAlbumId('');
      setPhotoId('');
      showToast(
        res.batch
          ? t('dl.toastBatchQueued', { count: res.count })
          : t('dl.toastTaskCreated', { id: res.taskId }),
        'success'
      );
      queryClient.invalidateQueries({ queryKey: ['downloads'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const toggleNotifications = async () => {
    if (downloadNotifications) {
      setDownloadNotifications(false);
      showToast(t('dl.toastNotifOff'));
      return;
    }
    if (typeof Notification === 'undefined') {
      showToast(t('dl.toastNotifUnsupported'), 'error');
      return;
    }
    const perm = Notification.permission === 'granted' ? 'granted' : await Notification.requestPermission();
    if (perm === 'granted') {
      setDownloadNotifications(true);
      showToast(t('dl.toastNotifOn'), 'success');
    } else {
      showToast(t('dl.toastNotifDenied'), 'error');
    }
  };

  const retryMutation = useMutation({
    mutationFn: (taskId: string) => api.retryDownload(taskId),
    onSuccess: () => {
      showToast(t('dl.toastRequeued'), 'success');
      queryClient.invalidateQueries({ queryKey: ['downloads'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const clearMutation = useMutation({
    mutationFn: api.clearFinishedDownloads,
    onSuccess: () => {
      showToast(t('dl.toastCleared'));
      queryClient.invalidateQueries({ queryKey: ['downloads'] });
    },
    onError: (err: Error) => showToast(err.message || t('dl.toastClearFailed'), 'error'),
  });

  return (
    <div className="space-y-7">
      <div className="flex items-end justify-between gap-3">
        <div>
          <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
            {t('dl.eyebrow')}
          </p>
          <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
            {t('dl.title')}
          </h1>
        </div>
        <div className="flex items-center gap-2">
          <button
            type="button"
            onClick={toggleNotifications}
            className="min-h-[40px] inline-flex items-center gap-1.5 px-3.5 py-1.5 rounded-full text-[13px] font-semibold cursor-pointer liquid-tactile liquid-focus-ring"
            style={{
              backgroundColor: downloadNotifications ? 'var(--liquid-focus-soft)' : 'var(--liquid-solid)',
              border: '1px solid var(--liquid-separator)',
              color: 'var(--liquid-accent)',
            }}
          >
            {downloadNotifications ? <Bell className="w-3.5 h-3.5" /> : <BellOff className="w-3.5 h-3.5" />}
            {downloadNotifications ? t('dl.notifOn') : t('dl.notifOff')}
          </button>
          <button
            type="button"
            onClick={() => clearMutation.mutate()}
            className="min-h-[40px] px-4 py-1.5 rounded-full text-[13px] font-semibold cursor-pointer liquid-tactile liquid-focus-ring"
            style={{
              backgroundColor: 'var(--liquid-solid)',
              border: '1px solid var(--liquid-separator)',
              color: 'var(--liquid-accent)',
            }}
          >
            {t('dl.clearFinished')}
          </button>
        </div>
      </div>

      {/* 快速创建下载任务 */}
      <LiquidGlass variant="tinted" radius={24} className="p-3.5">
        <form
          onSubmit={(e) => {
            e.preventDefault();
            if (albumId.trim()) createMutation.mutate();
          }}
          className="flex flex-wrap sm:flex-nowrap items-center gap-2.5"
        >
          <input
            type="text"
            value={albumId}
            onChange={(e) => setAlbumId(e.target.value)}
            placeholder={t('dl.albumIdPlaceholder')}
            className="flex-1 min-w-[160px] min-h-[42px] rounded-full px-4 py-2 text-[14.5px] outline-none liquid-focus-ring"
            style={{
              backgroundColor: 'var(--liquid-solid)',
              border: '1px solid var(--liquid-separator)',
              color: 'var(--liquid-ink)',
            }}
          />
          <input
            type="text"
            value={photoId}
            onChange={(e) => setPhotoId(e.target.value)}
            placeholder={t('dl.photoIdPlaceholder')}
            className="w-36 min-h-[42px] rounded-full px-4 py-2 text-[14px] outline-none liquid-focus-ring"
            style={{
              backgroundColor: 'var(--liquid-solid)',
              border: '1px solid var(--liquid-separator)',
              color: 'var(--liquid-ink)',
            }}
          />
          <PillSelect<DownloadTask['download_type']> value={fmt} onChange={setFmt} options={formatOptions} />
          {fmt !== 'folder' && !photoId.trim() && (
            <PillSelect<'album' | 'chapter'> value={pkgMode} onChange={setPkgMode} options={pkgModeOptions} />
          )}
          <button
            type="submit"
            disabled={createMutation.isPending || !albumId.trim()}
            className="min-h-[42px] inline-flex items-center gap-1.5 px-5 py-2 rounded-full text-[14px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            <Download className="w-4 h-4" /> {t('dl.addTask')}
          </button>
        </form>
      </LiquidGlass>

      {tasks.length === 0 ? (
        <div className="liquid-solid-card p-12 text-center space-y-2">
          <Download className="w-9 h-9 mx-auto opacity-30" />
          <p className="text-[15px] font-semibold">{t('dl.emptyTitle')}</p>
          <p className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
            {t('dl.emptyDesc')}
          </p>
        </div>
      ) : (
        <InsetGroup title={t('dl.queueTitle', { count: tasks.length })}>
          {tasks.map((task, idx) => {
            const stStyle = STATUS_STYLE[task.status];
            const stLabel = t(`dl.status.${task.status}`);
            const displayTitle = task.title ? td(task.title) : `JM${task.album_id}`;
            return (
              <div
                key={task.task_id}
                className={`px-5 py-4 space-y-2.5 ${idx < tasks.length - 1 ? 'liquid-hairline-b' : ''}`}
              >
                <div className="flex items-center justify-between gap-3">
                  <button
                    type="button"
                    onClick={() => navigate(`/album/${task.album_id}`)}
                    className="min-w-0 flex items-center gap-3 text-left cursor-pointer"
                  >
                    <div className="w-11 aspect-[3/4] rounded-[10px] overflow-hidden shrink-0">
                      <CoverImage src={`/api/v2/media/cover/${task.album_id}`} alt={displayTitle} allowPreview={false} />
                    </div>
                    <div className="min-w-0">
                      <div className="text-[14.5px] font-semibold truncate">
                        {displayTitle}
                      </div>
                      <div className="text-[12px] tabular-nums mt-0.5" style={{ color: 'var(--liquid-muted)' }}>
                        {t('dl.taskMeta', {
                          id: task.album_id,
                          type:
                            task.package_mode === 'chapter'
                              ? `${task.download_type.toUpperCase()} · ${t('dl.chapterModeBadge')}`
                              : task.download_type.toUpperCase(),
                          done: task.completed_count,
                          total: task.total_count || '?',
                        })}
                        {task.total_chapters > 1
                          ? t('dl.taskChapter', {
                              cur: Math.max(1, task.current_chapter_index),
                              total: task.total_chapters,
                            })
                          : ''}
                      </div>
                    </div>
                  </button>

                  <div className="flex items-center gap-2 shrink-0">
                    {task.status === 'completed' && (
                      <button
                        type="button"
                        onClick={() => navigate('/favorites?tab=shelves&sub=downloaded')}
                        className="px-2.5 py-1 rounded-full text-[11.5px] font-semibold cursor-pointer liquid-tactile"
                        style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                      >
                        {t('dl.localLibrary')}
                      </button>
                    )}
                    <span
                      className="px-3 py-1 rounded-full text-[11.5px] font-semibold tabular-nums"
                      style={{ color: stStyle.color, backgroundColor: stStyle.bg }}
                    >
                      {task.status === 'running' ? `${task.progress}%` : stLabel}
                    </span>
                    {task.status === 'running' || task.status === 'pending' ? (
                      <button
                        type="button"
                        title={t('common.cancel')}
                        onClick={async () => {
                          try {
                            await api.cancelDownload(task.task_id);
                            showToast(t('dl.toastCancelled'));
                          } catch (err) {
                            showToast((err as Error).message || t('dl.toastCancelFailed'), 'error');
                          }
                        }}
                        className="p-2 cursor-pointer"
                        style={{ color: 'var(--liquid-warning)' }}
                      >
                        <XCircle className="w-4 h-4" />
                      </button>
                    ) : (
                      <>
                        {(task.status === 'failed' || task.status === 'cancelled') && (
                          <button
                            type="button"
                            title={t('common.retry')}
                            onClick={() => retryMutation.mutate(task.task_id)}
                            className="p-2 cursor-pointer"
                            style={{ color: 'var(--liquid-accent)' }}
                          >
                            <RotateCcw className="w-4 h-4" />
                          </button>
                        )}
                        <button
                          type="button"
                          title={t('common.delete')}
                          onClick={async () => {
                            try {
                              await api.deleteDownload(task.task_id);
                              queryClient.invalidateQueries({ queryKey: ['downloads'] });
                            } catch (err) {
                              showToast((err as Error).message || t('dl.toastDeleteFailed'), 'error');
                            }
                          }}
                          className="p-2 cursor-pointer opacity-70 hover:opacity-100"
                          style={{ color: 'var(--liquid-danger)' }}
                        >
                          <Trash2 className="w-4 h-4" />
                        </button>
                      </>
                    )}
                  </div>
                </div>

                {task.status === 'running' && (
                  <div className="h-1.5 rounded-full overflow-hidden" style={{ backgroundColor: 'var(--liquid-fill-soft)' }}>
                    <div
                      className="h-full rounded-full transition-all duration-300"
                      style={{ width: `${task.progress}%`, backgroundColor: 'var(--liquid-focus)' }}
                    />
                  </div>
                )}

                {task.error && (
                  <div className="text-[12px]" style={{ color: 'var(--liquid-danger)' }}>
                    {task.error}
                  </div>
                )}
              </div>
            );
          })}
        </InsetGroup>
      )}
    </div>
  );
}
