import React, { useEffect, useMemo, useState } from 'react';
import { useNavigate, useParams } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import {
  ArrowLeft,
  ChevronLeft,
  ChevronRight,
  List,
  MessageCircle,
  Minus,
  Plus,
  Send,
} from 'lucide-react';
import { api } from '../../api/client';
import { useAppStore } from '../../stores/useAppStore';
import { useI18n } from '../../i18n/useI18n';
import {
  convertSimplifiedToTraditional,
  convertTraditionalToSimplified,
} from '../../utils/opencc';
import { LiquidGlass } from '../../components/liquid/LiquidGlass';
import { BottomSheet } from '../../components/liquid/LiquidControls';
import { CommentCard } from '../../components/liquid/CommentCard';

type BackdropTheme = 'paper' | 'obsidian' | 'black';

const THEME_STYLES: Record<BackdropTheme, { bg: string; fg: string; muted: string }> = {
  paper: { bg: '#F3F2ED', fg: '#202929', muted: '#5D6C6B' },
  obsidian: { bg: '#0E1619', fg: '#E4ECEA', muted: '#8CA0A1' },
  black: { bg: '#000000', fg: '#E5E7EB', muted: '#9CA3AF' },
};

export function NovelReaderPage() {
  const { id = '', ncid = '' } = useParams();
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const { t, td, convertRemote } = useI18n();
  const { showToast } = useAppStore();

  const [fontSize, setFontSize] = useState(17);
  const [backdrop, setBackdrop] = useState<BackdropTheme>('paper');
  const [lang, setLang] = useState<'0' | '1'>(() => (convertRemote ? '1' : '0'));
  const [tocOpen, setTocOpen] = useState(false);
  const [commentsOpen, setCommentsOpen] = useState(false);
  const [commentText, setCommentText] = useState('');

  useEffect(() => {
    setCommentText('');
    window.scrollTo({ top: 0, behavior: 'auto' });
  }, [id, ncid]);

  const { data: userStatus } = useQuery({
    queryKey: ['userStatus'],
    queryFn: api.getUserStatus,
  });

  const detailQuery = useQuery({
    queryKey: ['novelDetail', id, userStatus?.username || ''],
    queryFn: () => api.getNovelDetail(id),
    enabled: Boolean(id),
  });

  const chapterQuery = useQuery({
    queryKey: ['novelChapter', ncid],
    queryFn: () => api.getNovelChapter(ncid, '0'),
    enabled: Boolean(ncid),
  });

  const formatReaderText = (raw?: string | null) => {
    if (!raw) return '';
    return lang === '1'
      ? convertTraditionalToSimplified(raw)
      : convertSimplifiedToTraditional(raw);
  };

  const commentsQuery = useQuery({
    queryKey: ['novelComments', id, ncid],
    queryFn: () => api.getNovelComments(id, 1, ncid),
    enabled: Boolean(id && ncid && commentsOpen),
  });

  const commentMutation = useMutation({
    mutationFn: () => api.postNovelComment(id, commentText.trim(), undefined, ncid),
    onSuccess: () => {
      setCommentText('');
      showToast(t('album.toastCommentSent'), 'success');
      queryClient.invalidateQueries({ queryKey: ['novelComments', id, ncid] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const chapters = detailQuery.data?.chapters || [];
  const currentIdx = useMemo(
    () => chapters.findIndex((c) => String(c.ncid) === String(ncid)),
    [chapters, ncid]
  );
  const prevChap = currentIdx > 0 ? chapters[currentIdx - 1] : null;
  const nextChap = currentIdx >= 0 && currentIdx < chapters.length - 1 ? chapters[currentIdx + 1] : null;

  const palette = THEME_STYLES[backdrop];
  const chapter = chapterQuery.data;
  const paragraphs = chapter?.paragraphs?.length
    ? chapter.paragraphs
    : chapter?.content_text
      ? chapter.content_text.split('\n').filter((p) => p.trim().length > 0)
      : [];

  return (
    <div
      className="min-h-screen transition-colors duration-200 pb-28"
      style={{ backgroundColor: palette.bg, color: palette.fg }}
    >
      {/* 顶部悬浮胶囊栏 */}
      <header className="sticky top-3 z-30 px-4">
        <div className="max-w-3xl mx-auto">
          <LiquidGlass variant="tinted" radius={999} className="px-3.5 py-2">
            <div className="flex items-center justify-between gap-2">
              <button
                type="button"
                onClick={() => navigate(`/novel/${id}`)}
                className="min-h-[36px] px-3 py-1 rounded-full inline-flex items-center gap-1.5 text-[13px] font-semibold cursor-pointer"
                style={{ color: 'var(--liquid-ink)' }}
              >
                <ArrowLeft className="w-4 h-4" />
                <span className="hidden sm:inline">{t('common.back')}</span>
              </button>

              <div className="min-w-0 flex-1 text-center">
                <div className="text-[13.5px] font-semibold truncate" style={{ color: 'var(--liquid-ink)' }}>
                  {chapter?.title
                    ? formatReaderText(chapter.title)
                    : detailQuery.data?.name
                      ? formatReaderText(detailQuery.data.name)
                      : ''}
                </div>
              </div>

              <div className="flex items-center gap-1">
                <button
                  type="button"
                  onClick={() => setLang((l) => (l === '0' ? '1' : '0'))}
                  className="min-h-[32px] px-2.5 rounded-full text-[11.5px] font-semibold cursor-pointer"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
                >
                  {lang === '0' ? t('novel.reader.langTrad') : t('novel.reader.langSimp')}
                </button>
                <button
                  type="button"
                  onClick={() => setCommentsOpen(true)}
                  className="w-8 h-8 rounded-full flex items-center justify-center cursor-pointer"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
                  aria-label={t('novel.commentsTitle')}
                >
                  <MessageCircle className="w-4 h-4" />
                </button>
                <button
                  type="button"
                  onClick={() => setTocOpen(true)}
                  className="w-8 h-8 rounded-full flex items-center justify-center cursor-pointer"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
                  aria-label={t('novel.reader.toc')}
                >
                  <List className="w-4 h-4" />
                </button>
              </div>
            </div>
          </LiquidGlass>
        </div>
      </header>

      {/* 正文排版区域 */}
      <main className="max-w-3xl mx-auto px-5 sm:px-8 pt-8">
        {chapterQuery.isLoading ? (
          <div className="py-20 text-center text-[14px]" style={{ color: palette.muted }}>
            {t('common.loading')}
          </div>
        ) : chapterQuery.error ? (
          <div className="py-20 text-center text-[14px]" style={{ color: 'var(--liquid-danger)' }}>
            {t('common.loadFailed', { msg: (chapterQuery.error as Error).message })}
          </div>
        ) : (
          <article className="space-y-6">
            <header className="space-y-2 pb-4 border-b" style={{ borderColor: 'rgba(128,128,128,0.2)' }}>
              <h1 className="text-[24px] sm:text-[28px] font-semibold leading-snug">
                {chapter?.title ? formatReaderText(chapter.title) : formatReaderText(chapter?.name || '')}
              </h1>
              {chapter?.adddt && (
                <div className="text-[12px]" style={{ color: palette.muted }}>
                  {chapter.adddt}
                </div>
              )}
            </header>

            {paragraphs.length === 0 ? (
              <p className="py-12 text-center text-[14px]" style={{ color: palette.muted }}>
                {t('novel.reader.emptyContent')}
              </p>
            ) : (
              <div className="space-y-4 leading-[1.88] tracking-[0.01em]" style={{ fontSize }}>
                {paragraphs.map((para, idx) => (
                  <p key={idx} className="indent-[2em] break-words">
                    {formatReaderText(para)}
                  </p>
                ))}
              </div>
            )}

            <div className="flex items-center justify-between gap-3 pt-8 border-t" style={{ borderColor: 'rgba(128,128,128,0.2)' }}>
              <button
                type="button"
                disabled={!prevChap}
                onClick={() => prevChap && navigate(`/novel/${id}/chapter/${prevChap.ncid}`, { replace: true })}
                className="min-h-[42px] px-4 py-2 rounded-full inline-flex items-center gap-1.5 text-[13.5px] font-semibold cursor-pointer disabled:opacity-40"
                style={{ backgroundColor: 'rgba(128,128,128,0.14)' }}
              >
                <ChevronLeft className="w-4 h-4" />
                {t('novel.reader.prevChapter')}
              </button>
              <button
                type="button"
                disabled={!nextChap}
                onClick={() => nextChap && navigate(`/novel/${id}/chapter/${nextChap.ncid}`, { replace: true })}
                className="min-h-[42px] px-4 py-2 rounded-full inline-flex items-center gap-1.5 text-[13.5px] font-semibold cursor-pointer disabled:opacity-40"
                style={{ backgroundColor: 'rgba(128,128,128,0.14)' }}
              >
                {t('novel.reader.nextChapter')}
                <ChevronRight className="w-4 h-4" />
              </button>
            </div>
          </article>
        )}
      </main>

      {/* 底部悬浮阅读工具栏 */}
      <div className="fixed bottom-4 inset-x-0 z-30 px-4 pointer-events-none">
        <div className="max-w-md mx-auto pointer-events-auto">
          <LiquidGlass variant="tinted" radius={999} className="px-4 py-2">
            <div className="flex items-center justify-between gap-3">
              <div className="flex items-center gap-1.5">
                <button
                  type="button"
                  onClick={() => setFontSize((s) => Math.max(13, s - 1))}
                  className="w-8 h-8 rounded-full flex items-center justify-center cursor-pointer"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
                >
                  <Minus className="w-3.5 h-3.5" />
                </button>
                <span className="text-[12.5px] font-semibold tabular-nums min-w-[34px] text-center" style={{ color: 'var(--liquid-ink)' }}>
                  {fontSize}
                </span>
                <button
                  type="button"
                  onClick={() => setFontSize((s) => Math.min(28, s + 1))}
                  className="w-8 h-8 rounded-full flex items-center justify-center cursor-pointer"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-ink)' }}
                >
                  <Plus className="w-3.5 h-3.5" />
                </button>
              </div>

              <div className="flex items-center gap-1.5">
                {(['paper', 'obsidian', 'black'] as BackdropTheme[]).map((themeKey) => (
                  <button
                    key={themeKey}
                    type="button"
                    onClick={() => setBackdrop(themeKey)}
                    className="w-7 h-7 rounded-full border-2 cursor-pointer"
                    style={{
                      backgroundColor: THEME_STYLES[themeKey].bg,
                      borderColor: backdrop === themeKey ? 'var(--liquid-accent)' : 'rgba(128,128,128,0.35)',
                    }}
                    aria-label={themeKey}
                  />
                ))}
              </div>
            </div>
          </LiquidGlass>
        </div>
      </div>

      <BottomSheet open={tocOpen} onClose={() => setTocOpen(false)} title={t('novel.reader.toc')}>
        <div className="space-y-1.5 max-h-[60vh] overflow-y-auto">
          {chapters.map((ch) => {
            const active = String(ch.ncid) === String(ncid);
            return (
              <button
                key={ch.ncid}
                type="button"
                onClick={() => {
                  setTocOpen(false);
                  navigate(`/novel/${id}/chapter/${ch.ncid}`, { replace: true });
                }}
                className="w-full px-4 py-2.5 rounded-xl text-left text-[13.5px] font-medium cursor-pointer"
                style={{
                  backgroundColor: active ? 'var(--liquid-focus-soft)' : 'var(--liquid-fill-soft)',
                  color: active ? 'var(--liquid-accent)' : 'var(--liquid-ink)',
                }}
              >
                {formatReaderText(ch.title)}
              </button>
            );
          })}
        </div>
      </BottomSheet>

      <BottomSheet open={commentsOpen} onClose={() => setCommentsOpen(false)} title={t('novel.commentsTitle')}>
        <div className="space-y-4">
          {userStatus?.is_logged_in && (
            <div className="flex items-center gap-2">
              <input
                type="text"
                value={commentText}
                onChange={(e) => setCommentText(e.target.value)}
                placeholder={t('album.commentPlaceholder')}
                className="flex-1 min-h-[38px] px-3.5 rounded-full text-[13px] outline-none"
                style={{
                  backgroundColor: 'var(--liquid-solid)',
                  border: '1px solid var(--liquid-separator)',
                  color: 'var(--liquid-ink)',
                }}
              />
              <button
                type="button"
                disabled={!commentText.trim() || commentMutation.isPending}
                onClick={() => commentMutation.mutate()}
                className="min-h-[38px] px-4 rounded-full text-[12.5px] font-semibold text-white inline-flex items-center gap-1 cursor-pointer disabled:opacity-50"
                style={{ backgroundColor: 'var(--liquid-scene)' }}
              >
                <Send className="w-3.5 h-3.5" />
                {t('album.send')}
              </button>
            </div>
          )}
          <div className="space-y-2.5 max-h-[55vh] overflow-y-auto">
            {commentsQuery.isLoading ? (
              <div className="py-8 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                {t('common.loading')}
              </div>
            ) : commentsQuery.error ? (
              <div className="py-8 text-center text-[13px]" style={{ color: 'var(--liquid-danger)' }}>
                {t('common.loadFailed', { msg: (commentsQuery.error as Error).message })}
              </div>
            ) : (commentsQuery.data?.comments || []).length === 0 ? (
              <div className="py-8 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
                {t('album.emptyCommentsPreview')}
              </div>
            ) : (
              (commentsQuery.data?.comments || []).map((c) => <CommentCard key={c.cid} item={c} />)
            )}
          </div>
        </div>
      </BottomSheet>
    </div>
  );
}
