import React, { useEffect, useState } from 'react';
import { createPortal } from 'react-dom';
import { ArrowUpRight, EyeOff, MessageSquareReply, ThumbsUp, X } from 'lucide-react';
import type { CommentItem } from '../../api/client';
import { useI18n } from '../../i18n/useI18n';
import { useAppStore } from '../../stores/useAppStore';
import {
  buildCommentContentBlockRule,
  buildCommentUserBlockRule,
  formatCommentBlockRuleLabel,
  matchCommentBlockedKeyword,
  normalizeHalfWidth,
} from '../../utils/filter';
import { cleanHtmlText } from '../../utils/text';

const AVATAR_PALETTES = ['#25414A', '#355B63', '#557B79', '#3E6B66', '#4A5E6D'];

function avatarBg(name: string): string {
  let hash = 0;
  for (let i = 0; i < name.length; i++) hash = (hash * 31 + name.charCodeAt(i)) | 0;
  return AVATAR_PALETTES[Math.abs(hash) % AVATAR_PALETTES.length];
}

function capRunes(text: string, maxRunes: number): string {
  const chars = Array.from(text);
  return chars.length <= maxRunes ? text : chars.slice(0, maxRunes).join('');
}

interface CommentBlockTarget {
  content: string;
  username: string;
  isReply: boolean;
  replyKey?: string;
}

function CommentBlockModal({
  target,
  onClose,
  onBlocked,
}: {
  target: CommentBlockTarget;
  onClose: () => void;
  onBlocked: (replyKey?: string) => void;
}) {
  const { t, td } = useI18n();
  const addCommentBlockedKeyword = useAppStore((s) => s.addCommentBlockedKeyword);
  const showToast = useAppStore((s) => s.showToast);
  const normContent = normalizeHalfWidth(target.content);
  const cleanUser = normalizeHalfWidth(target.username);
  const [customKeyword, setCustomKeyword] = useState(() => capRunes(normContent, 120));

  useEffect(() => {
    const onEsc = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        onClose();
      }
    };
    window.addEventListener('keydown', onEsc, true);
    return () => window.removeEventListener('keydown', onEsc, true);
  }, [onClose]);

  if (typeof document === 'undefined') return null;

  const handleBlockContent = () => {
    const rule = buildCommentContentBlockRule(target.content);
    if (!rule) return;
    addCommentBlockedKeyword(rule);
    onBlocked(target.replyKey);
    onClose();
    showToast(t('comment.toastBlockedContent'), 'success');
  };

  const handleBlockCustom = (e: React.FormEvent) => {
    e.preventDefault();
    const clean = normalizeHalfWidth(customKeyword);
    if (!clean) return;
    addCommentBlockedKeyword(clean);
    onBlocked(target.replyKey);
    onClose();
    showToast(
      t('comment.toastBlockedKeyword', { keyword: formatCommentBlockRuleLabel(clean, 20) }),
      'success'
    );
  };

  const handleBlockUser = () => {
    const rule = buildCommentUserBlockRule(cleanUser);
    if (!rule) return;
    addCommentBlockedKeyword(rule);
    onBlocked(target.replyKey);
    onClose();
    showToast(t('comment.toastBlockedUser', { user: td(cleanUser) }), 'success');
  };

  const previewText = normContent ? capRunes(td(normContent), 140) : '';

  return createPortal(
    <div
      className="fixed inset-0 z-[60] flex items-end sm:items-center justify-center bg-black/45 backdrop-blur-xs p-0 sm:p-4"
      onClick={(e) => {
        e.stopPropagation();
        onClose();
      }}
    >
      <div
        className="w-full sm:max-w-md rounded-t-[26px] sm:rounded-[26px] p-5 sm:p-6 space-y-4 liquid-tinted-surface animate-[liquidSlideUp_0.28s_cubic-bezier(0.26,1.55,0.52,1)]"
        onClick={(e) => e.stopPropagation()}
      >
        <div className="flex items-center justify-between gap-3">
          <h3 className="text-[16px] font-semibold tracking-tight">
            {target.isReply ? t('comment.blockReplyModalTitle') : t('comment.blockModalTitle')}
          </h3>
          <button
            type="button"
            onClick={onClose}
            className="w-8 h-8 rounded-full flex items-center justify-center cursor-pointer liquid-tactile"
            style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        <p className="text-[12.5px] leading-relaxed" style={{ color: 'var(--liquid-muted)' }}>
          {t('comment.blockModalDesc')}
        </p>

        {(cleanUser || previewText) && (
          <div
            className="rounded-[14px] px-3.5 py-2.5 space-y-1 text-[12.5px] break-words"
            style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
          >
            {cleanUser && (
              <div className="font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                {td(cleanUser)}
              </div>
            )}
            {previewText && (
              <div className="line-clamp-3 leading-relaxed" style={{ color: 'var(--liquid-ink)' }}>
                {previewText}
              </div>
            )}
          </div>
        )}

        <div className="space-y-3">
          {normContent && (
            <button
              type="button"
              onClick={handleBlockContent}
              className="w-full min-h-[42px] rounded-full px-4 text-[13.5px] font-semibold text-white cursor-pointer liquid-tactile"
              style={{ backgroundColor: 'var(--liquid-danger)' }}
            >
              {t('comment.blockContentBtn')}
            </button>
          )}

          {normContent && (
            <form onSubmit={handleBlockCustom} className="space-y-1.5">
              <label className="block text-[11.5px] font-medium" style={{ color: 'var(--liquid-muted)' }}>
                {t('comment.blockCustomLabel')}
              </label>
              <div className="flex items-center gap-2">
                <input
                  type="text"
                  value={customKeyword}
                  onChange={(e) => setCustomKeyword(e.target.value)}
                  className="flex-1 min-h-[38px] rounded-full px-3.5 py-1.5 text-[13px] outline-none liquid-focus-ring"
                  style={{
                    backgroundColor: 'var(--liquid-fill-soft)',
                    border: '1px solid var(--liquid-separator)',
                  }}
                />
                <button
                  type="submit"
                  disabled={!normalizeHalfWidth(customKeyword)}
                  className="min-h-[38px] px-4 rounded-full text-[12.5px] font-semibold text-white cursor-pointer disabled:opacity-40 liquid-tactile shrink-0"
                  style={{ backgroundColor: 'var(--liquid-scene)' }}
                >
                  {t('comment.blockCustomSubmit')}
                </button>
              </div>
            </form>
          )}

          {cleanUser && (
            <button
              type="button"
              onClick={handleBlockUser}
              className="w-full min-h-[38px] rounded-full px-4 text-[12.5px] font-medium cursor-pointer liquid-tactile truncate"
              style={{
                backgroundColor: 'var(--liquid-fill-soft)',
                color: 'var(--liquid-ink)',
                border: '1px solid var(--liquid-separator)',
              }}
            >
              {t('comment.blockUserBtn', { user: td(cleanUser) })}
            </button>
          )}
        </div>
      </div>
    </div>,
    document.body
  );
}

export function CommentCard({
  item,
  onReply,
  onOpenAlbum,
}: {
  item: CommentItem;
  onReply?: (comment: CommentItem) => void;
  onOpenAlbum?: (albumId: string) => void;
}) {
  const { t, td } = useI18n();
  const commentBlockedKeywords = useAppStore((s) => s.commentBlockedKeywords);
  const removeCommentBlockedKeyword = useAppStore((s) => s.removeCommentBlockedKeyword);
  const showToast = useAppStore((s) => s.showToast);
  const [revealed, setRevealed] = useState(false);
  const [revealedReplies, setRevealedReplies] = useState<Set<string>>(() => new Set());
  const [blockTarget, setBlockTarget] = useState<CommentBlockTarget | null>(null);

  useEffect(() => {
    setRevealed(false);
    setRevealedReplies(new Set());
    setBlockTarget(null);
  }, [item.cid]);

  const rawContent = cleanHtmlText(item.content);
  const matchedKeyword = matchCommentBlockedKeyword(
    rawContent,
    commentBlockedKeywords,
    item.username || ''
  );

  if (matchedKeyword && !revealed) {
    return (
      <div className="liquid-solid-card px-4 py-3 flex items-center justify-between gap-3">
        <div className="flex items-center gap-2 min-w-0" style={{ color: 'var(--liquid-muted)' }}>
          <EyeOff className="w-4 h-4 shrink-0" />
          <span className="text-[12.5px] truncate">
            {t('comment.blockedBanner', { keyword: formatCommentBlockRuleLabel(matchedKeyword) })}
          </span>
        </div>
        <button
          type="button"
          onClick={() => setRevealed(true)}
          className="px-3 py-1 rounded-full text-[11.5px] font-semibold shrink-0 cursor-pointer liquid-tactile"
          style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
        >
          {t('comment.blockedReveal')}
        </button>
      </div>
    );
  }

  const cleanContent = td(rawContent);
  const name = item.username ? td(item.username) : t('common.anonymousReader');

  const handleBlocked = (replyKey?: string) => {
    if (replyKey) {
      setRevealedReplies((prev) => {
        if (!prev.has(replyKey)) return prev;
        const next = new Set(prev);
        next.delete(replyKey);
        return next;
      });
    } else {
      setRevealed(false);
    }
  };

  return (
    <>
      <div className="liquid-solid-card p-5 space-y-2.5 flex flex-col justify-between">
        <div className="space-y-2.5">
          {matchedKeyword && revealed && (
            <div
              className="rounded-[12px] px-3 py-1.5 flex items-center justify-between gap-2 text-[11.5px]"
              style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
            >
              <span className="flex items-center gap-1.5 min-w-0 truncate">
                <EyeOff className="w-3.5 h-3.5 shrink-0" />
                <span className="truncate">
                  {t('comment.revealedHint', {
                    keyword: formatCommentBlockRuleLabel(matchedKeyword, 18),
                  })}
                </span>
              </span>
              <div className="flex items-center gap-2.5 shrink-0">
                <button
                  type="button"
                  onClick={() => setRevealed(false)}
                  className="font-semibold cursor-pointer hover:underline"
                  style={{ color: 'var(--liquid-muted)' }}
                >
                  {t('comment.rehide')}
                </button>
                <button
                  type="button"
                  onClick={() => {
                    removeCommentBlockedKeyword(matchedKeyword);
                    setRevealed(false);
                    showToast(
                      t('comment.toastUnblocked', {
                        keyword: formatCommentBlockRuleLabel(matchedKeyword, 18),
                      }),
                      'success'
                    );
                  }}
                  className="font-semibold cursor-pointer hover:underline"
                  style={{ color: 'var(--liquid-accent)' }}
                >
                  {t('comment.unblock')}
                </button>
              </div>
            </div>
          )}

          <div className="flex items-center justify-between gap-3">
            <div className="flex items-center gap-2.5 min-w-0">
              <div
                className="w-8 h-8 rounded-full flex items-center justify-center text-[12px] font-semibold text-white shrink-0"
                style={{ backgroundColor: avatarBg(name) }}
              >
                {name.slice(0, 1).toUpperCase()}
              </div>
              <div className="min-w-0">
                <div className="flex items-center gap-1.5 flex-wrap">
                  <span className="text-[13.5px] font-semibold truncate">{name}</span>
                  {item.level_name && (
                    <span
                      className="px-2 py-0.5 rounded-full text-[10.5px] font-medium"
                      style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                    >
                      {td(item.level_name)}
                    </span>
                  )}
                  {item.spoiler && (
                    <span
                      className="px-2 py-0.5 rounded-full text-[10.5px] font-medium"
                      style={{ backgroundColor: 'rgba(181, 117, 28, 0.14)', color: 'var(--liquid-warning)' }}
                    >
                      {t('comment.spoiler')}
                    </span>
                  )}
                </div>
                <div className="text-[11px]" style={{ color: 'var(--liquid-subtle)' }}>
                  {item.addtime}
                </div>
              </div>
            </div>

            <div className="flex items-center gap-1.5 shrink-0">
              {Number(item.likes || 0) > 0 && (
                <span
                  className="inline-flex items-center gap-1 px-2.5 py-0.5 rounded-full text-[11.5px] tabular-nums shrink-0"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
                >
                  <ThumbsUp className="w-3 h-3" /> {item.likes}
                </span>
              )}
              {(rawContent.trim() || item.username?.trim()) && (
                <button
                  type="button"
                  title={t('comment.blockBtn')}
                  aria-label={t('comment.blockBtn')}
                  onClick={() =>
                    setBlockTarget({
                      content: rawContent,
                      username: item.username || '',
                      isReply: false,
                    })
                  }
                  className="w-7 h-7 rounded-full inline-flex items-center justify-center cursor-pointer opacity-70 hover:opacity-100 liquid-tactile"
                  style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
                >
                  <EyeOff className="w-3.5 h-3.5" />
                </button>
              )}
            </div>
          </div>

          <p className="text-[14px] whitespace-pre-wrap leading-relaxed break-words">
            {cleanContent || t('comment.empty')}
          </p>

          {item.replies.length > 0 && (
            <div
              className="mt-2 rounded-[14px] p-3.5 space-y-2"
              style={{ backgroundColor: 'var(--liquid-fill-soft)' }}
            >
              {item.replies.map((rep, idx) => {
                const repKey = rep.cid || String(idx);
                const repRaw = cleanHtmlText(rep.content);
                const repMatch = matchCommentBlockedKeyword(
                  repRaw,
                  commentBlockedKeywords,
                  rep.username || ''
                );
                if (repMatch && !revealedReplies.has(repKey)) {
                  return (
                    <button
                      key={repKey}
                      type="button"
                      onClick={() =>
                        setRevealedReplies((prev) => {
                          const next = new Set(prev);
                          next.add(repKey);
                          return next;
                        })
                      }
                      className="block text-left text-[12px] italic cursor-pointer hover:underline"
                      style={{ color: 'var(--liquid-muted)' }}
                    >
                      {t('comment.replyBlocked', {
                        keyword: formatCommentBlockRuleLabel(repMatch),
                      })}
                    </button>
                  );
                }
                const repRevealed = Boolean(repMatch && revealedReplies.has(repKey));
                return (
                  <div key={repKey} className="space-y-0.5 group">
                    <div className="flex items-start justify-between gap-2">
                      <div className="text-[12.5px] leading-relaxed break-words min-w-0 flex-1">
                        <span className="font-semibold" style={{ color: 'var(--liquid-accent)' }}>
                          {rep.username ? td(rep.username) : t('common.anonymous')}：
                        </span>
                        <span style={{ color: 'var(--liquid-ink)' }}>{td(repRaw)}</span>
                      </div>
                      {(repRaw.trim() || rep.username?.trim()) && (
                        <button
                          type="button"
                          title={t('comment.blockReplyBtn')}
                          aria-label={t('comment.blockReplyBtn')}
                          onClick={() =>
                            setBlockTarget({
                              content: repRaw,
                              username: rep.username || '',
                              isReply: true,
                              replyKey: repKey,
                            })
                          }
                          className="shrink-0 mt-0.5 p-1 rounded-full cursor-pointer opacity-60 sm:opacity-0 sm:group-hover:opacity-100 sm:focus-within:opacity-100 hover:opacity-100 transition-opacity"
                          style={{ color: 'var(--liquid-muted)' }}
                        >
                          <EyeOff className="w-3 h-3" />
                        </button>
                      )}
                    </div>
                    {repRevealed && repMatch && (
                      <div className="flex items-center gap-3 text-[11px]">
                        <button
                          type="button"
                          onClick={() =>
                            setRevealedReplies((prev) => {
                              const next = new Set(prev);
                              next.delete(repKey);
                              return next;
                            })
                          }
                          className="cursor-pointer hover:underline"
                          style={{ color: 'var(--liquid-muted)' }}
                        >
                          {t('comment.rehide')}
                        </button>
                        <button
                          type="button"
                          onClick={() => {
                            removeCommentBlockedKeyword(repMatch);
                            handleBlocked(repKey);
                            showToast(
                              t('comment.toastUnblocked', {
                                keyword: formatCommentBlockRuleLabel(repMatch, 18),
                              }),
                              'success'
                            );
                          }}
                          className="font-semibold cursor-pointer hover:underline"
                          style={{ color: 'var(--liquid-accent)' }}
                        >
                          {t('comment.unblock')}
                        </button>
                      </div>
                    )}
                  </div>
                );
              })}
            </div>
          )}
        </div>

        {(onReply || (onOpenAlbum && item.album_id)) && (
          <div className="flex items-center justify-end gap-2 pt-1">
            {onOpenAlbum && item.album_id && (
              <button
                type="button"
                onClick={() => onOpenAlbum(item.album_id!)}
                className="min-h-[30px] inline-flex items-center gap-1 px-3 py-1 rounded-full text-[12px] font-semibold cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
              >
                {t('comment.viewAlbum', { id: item.album_id })} <ArrowUpRight className="w-3.5 h-3.5" />
              </button>
            )}
            {onReply && (
              <button
                type="button"
                onClick={() => onReply(item)}
                className="min-h-[30px] inline-flex items-center gap-1 px-3 py-1 rounded-full text-[12px] font-medium cursor-pointer liquid-tactile"
                style={{ backgroundColor: 'var(--liquid-fill-soft)', color: 'var(--liquid-muted)' }}
              >
                <MessageSquareReply className="w-3.5 h-3.5" /> {t('comment.reply')}
              </button>
            )}
          </div>
        )}
      </div>

      {blockTarget && (
        <CommentBlockModal
          target={blockTarget}
          onClose={() => setBlockTarget(null)}
          onBlocked={handleBlocked}
        />
      )}
    </>
  );
}
