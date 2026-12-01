import React, { useMemo, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { BookOpen, Download, FolderOpen, Pencil, RefreshCw, Search, Sparkles, Trash2 } from 'lucide-react';
import { api, type LocalComic } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { ComicCard } from '../../components/liquid/ComicCard';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { BottomSheet, InsetGroup, InsetRow, PillSelect, SegmentedControl, SkeletonCardGrid } from '../../components/liquid/LiquidControls';

export function LibraryPage() {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const { showToast } = useAppStore();
  const [filter, setFilter] = useState('');
  const [formatFilter, setFormatFilter] = useState<'all' | 'folder' | 'zip' | 'pdf'>('all');
  const [readFilter, setReadFilter] = useState<'all' | 'unread' | 'reading' | 'finished'>('all');
  const [sortBy, setSortBy] = useState<'scanned_at' | 'size_bytes' | 'page_count' | 'title'>('scanned_at');
  const [selected, setSelected] = useState<LocalComic | null>(null);
  const [scrapeJmId, setScrapeJmId] = useState('');
  const [editingMeta, setEditingMeta] = useState(false);
  const [metaTitle, setMetaTitle] = useState('');
  const [metaAuthor, setMetaAuthor] = useState('');
  const [metaTags, setMetaTags] = useState('');

  const { data: items = [], isLoading } = useQuery({
    queryKey: ['library'],
    queryFn: api.listLibrary,
  });

  const { data: history = [] } = useQuery({
    queryKey: ['history'],
    queryFn: api.listHistory,
  });

  const { data: detail } = useQuery({
    queryKey: ['libraryDetail', selected?.album_id],
    queryFn: () => api.getLibraryDetail(selected!.album_id),
    enabled: !!selected,
  });

  const scanMutation = useMutation({
    mutationFn: api.scanLibrary,
    onSuccess: (res) => {
      showToast(`扫描完成，共 ${res.count} 本本地漫画`, 'success');
      queryClient.setQueryData(['library'], res.items);
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const deleteMutation = useMutation({
    mutationFn: ({ id, removeFiles }: { id: string; removeFiles: boolean }) =>
      api.deleteLibraryItem(id, removeFiles),
    onSuccess: () => {
      setSelected(null);
      showToast('已删除', 'success');
      queryClient.invalidateQueries({ queryKey: ['library'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const scrapeMutation = useMutation({
    mutationFn: ({ id, jmId }: { id: string; jmId?: string }) => api.scrapeLibraryItem(id, jmId),
    onSuccess: (updated) => {
      setSelected(updated);
      setScrapeJmId('');
      showToast('已从在线接口补全元信息', 'success');
      queryClient.invalidateQueries({ queryKey: ['library'] });
      queryClient.invalidateQueries({ queryKey: ['libraryDetail', updated.album_id] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const updateMetaMutation = useMutation({
    mutationFn: () => {
      if (!selected) throw new Error('未选择漫画');
      return api.updateLibraryMeta(selected.album_id, {
        title: metaTitle.trim(),
        author: metaAuthor.trim(),
        tags: metaTags
          .split(/[,，\s]+/)
          .map((t) => t.trim())
          .filter(Boolean),
      });
    },
    onSuccess: (updated) => {
      setSelected(updated);
      setEditingMeta(false);
      showToast('本地元信息已保存', 'success');
      queryClient.invalidateQueries({ queryKey: ['library'] });
      queryClient.invalidateQueries({ queryKey: ['libraryDetail', updated.album_id] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const historyMap = useMemo(() => {
    const m = new Map<string, (typeof history)[number]>();
    for (const h of history) {
      m.set(String(h.album_id), h);
    }
    return m;
  }, [history]);

  const filtered = useMemo(() => {
    const q = filter.trim().toLowerCase();
    const list = items.filter((i) => {
      if (formatFilter !== 'all' && i.format !== formatFilter) return false;
      if (readFilter !== 'all') {
        const h = historyMap.get(String(i.album_id));
        const isFinished = Boolean(h && h.total_pages > 0 && h.page_index >= h.total_pages - 1);
        const isReading = Boolean(h && !isFinished);
        if (readFilter === 'unread' && h) return false;
        if (readFilter === 'reading' && !isReading) return false;
        if (readFilter === 'finished' && !isFinished) return false;
      }
      if (!q) return true;
      return (
        i.title.toLowerCase().includes(q) ||
        i.album_id.toLowerCase().includes(q) ||
        i.author.toLowerCase().includes(q) ||
        i.tags.some((t) => t.toLowerCase().includes(q))
      );
    });
    return [...list].sort((a, b) => {
      if (sortBy === 'size_bytes') return b.size_bytes - a.size_bytes;
      if (sortBy === 'page_count') return b.page_count - a.page_count;
      if (sortBy === 'title') return a.title.localeCompare(b.title, 'zh-CN');
      return b.scanned_at - a.scanned_at || a.title.localeCompare(b.title, 'zh-CN');
    });
  }, [items, filter, formatFilter, readFilter, sortBy, historyMap]);

  const selectedHistory = useMemo(
    () => (selected ? history.find((h) => h.album_id === selected.album_id) : undefined),
    [history, selected]
  );

  return (
    <div className="space-y-7">
      <div className="flex items-end justify-between gap-3">
        <div>
          <p className="text-[12px] font-semibold uppercase tracking-[0.06em]" style={{ color: 'var(--liquid-accent)' }}>
            LOCAL ARCHIVE
          </p>
          <h1 className="text-[32px] sm:text-[38px] font-medium tracking-[-0.03em] leading-[1.12]">
            本地书库
          </h1>
        </div>
        <button
          type="button"
          onClick={() => scanMutation.mutate()}
          disabled={scanMutation.isPending}
          className="min-h-[42px] inline-flex items-center gap-1.5 px-5 py-2 rounded-full text-[13.5px] font-semibold text-white cursor-pointer disabled:opacity-60 liquid-tactile liquid-focus-ring"
          style={{ backgroundColor: 'var(--liquid-scene)' }}
        >
          <RefreshCw className={`w-4 h-4 ${scanMutation.isPending ? 'animate-spin' : ''}`} />
          扫描目录
        </button>
      </div>

      <LiquidGlass variant="tinted" radius={999} className="px-4 py-1">
        <div className="flex items-center gap-2.5 min-h-[42px]">
          <Search className="w-4 h-4 shrink-0" style={{ color: 'var(--liquid-muted)' }} />
          <input
            type="search"
            value={filter}
            onChange={(e) => setFilter(e.target.value)}
            placeholder="筛选本地已下载漫画..."
            className="flex-1 bg-transparent text-[14.5px] outline-none"
            style={{ color: 'var(--liquid-ink)' }}
          />
        </div>
      </LiquidGlass>

      <div className="flex flex-wrap items-center justify-between gap-2.5">
        <div className="flex flex-wrap items-center gap-2">
          <SegmentedControl<'all' | 'unread' | 'reading' | 'finished'>
            value={readFilter}
            onChange={setReadFilter}
            options={[
              { value: 'all', label: '全部状态' },
              { value: 'unread', label: '未读' },
              { value: 'reading', label: '在读' },
              { value: 'finished', label: '已读完' },
            ]}
          />
          <PillSelect<'all' | 'folder' | 'zip' | 'pdf'>
            value={formatFilter}
            onChange={setFormatFilter}
            options={[
              { value: 'all', label: '全部格式' },
              { value: 'folder', label: '文件夹' },
              { value: 'zip', label: 'ZIP/CBZ' },
              { value: 'pdf', label: 'PDF' },
            ]}
          />
        </div>
        <PillSelect<'scanned_at' | 'size_bytes' | 'page_count' | 'title'>
          value={sortBy}
          onChange={setSortBy}
          options={[
            { value: 'scanned_at', label: '按最新扫描' },
            { value: 'size_bytes', label: '按体积大小' },
            { value: 'page_count', label: '按页数最多' },
            { value: 'title', label: '按标题排序' },
          ]}
        />
      </div>

      {isLoading ? (
        <SkeletonCardGrid count={10} />
      ) : filtered.length === 0 ? (
        <div className="liquid-solid-card p-12 text-center space-y-2">
          <FolderOpen className="w-10 h-10 mx-auto opacity-30" />
          <p className="text-[15px] font-semibold">暂无本地已下载漫画</p>
          <p className="text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
            下载的文件夹或 ZIP 漫画会自动出现在这里，局域网内可高速离线直读
          </p>
        </div>
      ) : (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-4 sm:gap-5">
          {filtered.map((item) => (
            <ComicCard
              key={item.album_id}
              onClick={() => {
                setSelected(item);
                setEditingMeta(false);
                setScrapeJmId('');
                setMetaTitle(item.title);
                setMetaAuthor(item.author);
                setMetaTags(item.tags.join(', '));
              }}
              badge={
                item.format === 'zip'
                  ? item.chapter_count > 1
                    ? `ZIP · ${item.chapter_count}话`
                    : 'ZIP'
                  : item.format === 'pdf'
                    ? 'PDF'
                    : `${item.page_count}P`
              }
              album={{
                album_id: item.album_id,
                title: item.title,
                author: [item.author, `${(item.size_bytes / 1024 / 1024).toFixed(1)} MB`].filter(Boolean).join(' · '),
                tags: item.tags,
                cover_url: item.format === 'pdf' ? '' : `/api/v2/library/${item.album_id}/cover`,
              }}
            />
          ))}
        </div>
      )}

      <BottomSheet
        open={!!selected}
        onClose={() => setSelected(null)}
        title={selected?.title || '本地漫画'}
      >
        {selected && (
          <div className="space-y-4">
            <div className="text-[12.5px] break-all px-1 space-y-1" style={{ color: 'var(--liquid-muted)' }}>
              {selected.author && <div>作者：{selected.author}</div>}
              <div>路径：{selected.path}</div>
            </div>
            {selectedHistory && selected.format !== 'pdf' && (
              <button
                type="button"
                onClick={() => {
                  setSelected(null);
                  navigate(`/read/local/${selected.album_id}/${selectedHistory.photo_id}?page=${selectedHistory.page_index}`);
                }}
                className="w-full min-h-[42px] inline-flex items-center justify-center gap-2 px-5 py-2 rounded-full text-[13.5px] font-semibold text-white cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                <BookOpen className="w-4 h-4" /> 继续阅读（第 {selectedHistory.page_index + 1} 页）
              </button>
            )}
            {selected.format === 'pdf' ? (
              <InsetGroup title="PDF 文档">
                <InsetRow
                  label="在浏览器中打开 PDF"
                  sublabel="直接在线预览本地 PDF 漫画"
                  onClick={() => window.open(api.getLibraryExportUrl(selected.album_id, true), '_blank')}
                  right={<BookOpen className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                />
                <InsetRow
                  label="下载 PDF 到本机"
                  isLast
                  onClick={() => window.open(api.getLibraryExportUrl(selected.album_id), '_blank')}
                  right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                />
              </InsetGroup>
            ) : (
              <>
                <InsetGroup title={`章节 (${detail?.chapters?.length || selected.chapter_count})`}>
                  {(detail?.chapters || [{ chapter_id: '1', index: 1, name: selected.title, page_count: selected.page_count }]).map(
                    (ch, idx, arr) => (
                      <InsetRow
                        key={ch.chapter_id}
                        label={ch.name}
                        sublabel={`${ch.page_count} 页`}
                        isLast={idx === arr.length - 1}
                        onClick={() => {
                          setSelected(null);
                          navigate(`/read/local/${selected.album_id}/${ch.chapter_id}`);
                        }}
                        right={
                          <span className="text-[13px] font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                            阅读
                          </span>
                        }
                      />
                    )
                  )}
                </InsetGroup>
                <InsetGroup title="导出与元信息">
                  <InsetRow
                    label="导出打包下载到本地 (.zip)"
                    sublabel="标准 ZIP 压缩包"
                    onClick={() => window.open(api.getLibraryExportUrl(selected.album_id, false, 'zip'), '_blank')}
                    right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                  <InsetRow
                    label="导出漫画归档 (.cbz)"
                    sublabel="适用于第三方专业漫画阅读器"
                    onClick={() => window.open(api.getLibraryExportUrl(selected.album_id, false, 'cbz'), '_blank')}
                    right={<Download className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                  <InsetRow
                    label="编辑标题 / 作者 / 标签"
                    sublabel="保存至 .jmlis-meta.json 持久化"
                    isLast
                    onClick={() => setEditingMeta((v) => !v)}
                    right={<Pencil className="w-4 h-4" style={{ color: 'var(--liquid-accent)' }} />}
                  />
                </InsetGroup>

                <div className="liquid-solid-card p-3.5 space-y-2.5">
                  <div className="text-[12.5px] font-semibold flex items-center gap-1.5">
                    <Sparkles className="w-3.5 h-3.5" style={{ color: 'var(--liquid-accent)' }} />
                    在线刮削补全信息
                  </div>
                  <div className="flex items-center gap-2">
                    <input
                      type="text"
                      value={scrapeJmId}
                      onChange={(e) => setScrapeJmId(e.target.value)}
                      placeholder={/^\d+$/.test(selected.album_id) ? `留空则用 JM${selected.album_id}` : '输入纯数字 JM ID...'}
                      className="flex-1 min-h-[38px] rounded-full px-3.5 py-1 text-[13px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)', border: '1px solid var(--liquid-separator)' }}
                    />
                    <button
                      type="button"
                      disabled={scrapeMutation.isPending}
                      onClick={() => scrapeMutation.mutate({ id: selected.album_id, jmId: scrapeJmId.trim() || undefined })}
                      className="min-h-[38px] px-4 py-1 rounded-full text-[13px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile"
                      style={{ backgroundColor: 'var(--liquid-scene)' }}
                    >
                      {scrapeMutation.isPending ? '刮削中...' : '刮削'}
                    </button>
                  </div>
                </div>

                {editingMeta && (
                  <form
                    onSubmit={(e) => {
                      e.preventDefault();
                      updateMetaMutation.mutate();
                    }}
                    className="liquid-solid-card p-3.5 space-y-2.5"
                  >
                    <input
                      type="text"
                      value={metaTitle}
                      onChange={(e) => setMetaTitle(e.target.value)}
                      placeholder="作品标题"
                      className="w-full min-h-[38px] rounded-full px-3.5 py-1 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <input
                      type="text"
                      value={metaAuthor}
                      onChange={(e) => setMetaAuthor(e.target.value)}
                      placeholder="作者"
                      className="w-full min-h-[38px] rounded-full px-3.5 py-1 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <input
                      type="text"
                      value={metaTags}
                      onChange={(e) => setMetaTags(e.target.value)}
                      placeholder="标签（逗号或空格分隔）"
                      className="w-full min-h-[38px] rounded-full px-3.5 py-1 text-[13.5px] outline-none liquid-focus-ring"
                      style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
                    />
                    <button
                      type="submit"
                      disabled={updateMetaMutation.isPending}
                      className="w-full min-h-[38px] rounded-full text-[13.5px] font-semibold text-white cursor-pointer liquid-tactile"
                      style={{ backgroundColor: 'var(--liquid-scene)' }}
                    >
                      {updateMetaMutation.isPending ? '保存中...' : '保存元信息'}
                    </button>
                  </form>
                )}
              </>
            )}
            <InsetGroup>
              <InsetRow
                label="删除本地漫画文件"
                sublabel="从磁盘永久移除该目录或压缩包"
                destructive
                isLast
                onClick={() => deleteMutation.mutate({ id: selected.album_id, removeFiles: true })}
                right={<Trash2 className="w-4 h-4" style={{ color: 'var(--liquid-danger)' }} />}
              />
            </InsetGroup>
          </div>
        )}
      </BottomSheet>
    </div>
  );
}
