import React, { useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { Check, Plus } from 'lucide-react';
import { api } from '../../api/client';
import { BottomSheet, InsetGroup, InsetRow } from './LiquidControls';
import { useI18n } from '../../i18n/useI18n';

interface LocalShelfSheetProps {
  open: boolean;
  onClose: () => void;
  albumId: string;
  title: string;
  author?: string;
  coverUrl?: string;
  tags?: string[];
  albumShelfIds: string[];
  showToast: (message: string, tone?: 'default' | 'error' | 'success') => void;
}

export const LocalShelfSheet: React.FC<LocalShelfSheetProps> = ({
  open,
  onClose,
  albumId,
  title,
  author = '',
  coverUrl = '',
  tags = [],
  albumShelfIds,
  showToast,
}) => {
  const { t } = useI18n();
  const queryClient = useQueryClient();
  const [newShelfName, setNewShelfName] = useState('');

  const { data: shelves = [] } = useQuery({
    queryKey: ['shelves'],
    queryFn: api.listShelves,
    enabled: open,
  });

  const toggleShelfMutation = useMutation({
    mutationFn: async ({ shelfId, inShelf }: { shelfId: string; inShelf: boolean }) => {
      if (inShelf) {
        await api.removeShelfItem(shelfId, albumId);
      } else {
        await api.addShelfItem(shelfId, {
          album_id: albumId,
          title,
          author,
          cover_url: coverUrl,
          tags,
        });
      }
    },
    onSuccess: (_, vars) => {
      showToast(vars.inShelf ? t('album.toastShelfRemoved') : t('album.toastShelfAdded'), 'success');
      queryClient.invalidateQueries({ queryKey: ['albumShelves', albumId] });
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
      queryClient.invalidateQueries({ queryKey: ['shelfItems'] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  const createShelfMutation = useMutation({
    mutationFn: async () => {
      const created = await api.saveShelf({ name: newShelfName.trim() });
      await api.addShelfItem(created.shelf_id, {
        album_id: albumId,
        title,
        author,
        cover_url: coverUrl,
        tags,
      });
      return created;
    },
    onSuccess: (created) => {
      setNewShelfName('');
      showToast(t('album.toastShelfCreated', { name: created.name }), 'success');
      queryClient.invalidateQueries({ queryKey: ['shelves'] });
      queryClient.invalidateQueries({ queryKey: ['shelfItems'] });
      queryClient.invalidateQueries({ queryKey: ['albumShelves', albumId] });
    },
    onError: (err: Error) => showToast(err.message, 'error'),
  });

  return (
    <BottomSheet open={open} onClose={onClose} title={t('album.shelfSheetTitle')}>
      <div className="space-y-4">
        <form
          onSubmit={(e) => {
            e.preventDefault();
            if (newShelfName.trim()) createShelfMutation.mutate();
          }}
          className="flex items-center gap-2"
        >
          <input
            type="text"
            value={newShelfName}
            onChange={(e) => setNewShelfName(e.target.value)}
            placeholder={t('album.newShelfPlaceholder')}
            className="flex-1 min-h-[40px] rounded-full px-4 py-1.5 text-[14px] outline-none liquid-focus-ring"
            style={{ backgroundColor: 'var(--liquid-fill-soft, var(--liquid-solid))', border: '1px solid var(--liquid-separator)' }}
          />
          <button
            type="submit"
            disabled={!newShelfName.trim() || createShelfMutation.isPending}
            className="min-h-[40px] inline-flex items-center gap-1 px-4 py-1.5 rounded-full text-[13.5px] font-semibold text-white cursor-pointer disabled:opacity-50 liquid-tactile shrink-0"
            style={{ backgroundColor: 'var(--liquid-scene)' }}
          >
            <Plus className="w-4 h-4" /> {t('album.createAndAdd')}
          </button>
        </form>
        {shelves.length === 0 ? (
          <div className="py-6 text-center text-[13px]" style={{ color: 'var(--liquid-muted)' }}>
            {t('album.noShelvesYet')}
          </div>
        ) : (
          <InsetGroup>
            {shelves.map((s, idx) => {
              const inShelf = albumShelfIds.includes(s.shelf_id);
              return (
                <InsetRow
                  key={s.shelf_id}
                  label={s.name}
                  sublabel={t('common.worksCount', { count: s.item_count })}
                  isLast={idx === shelves.length - 1}
                  onClick={() => toggleShelfMutation.mutate({ shelfId: s.shelf_id, inShelf })}
                  right={
                    inShelf ? (
                      <span
                        className="inline-flex items-center gap-1 px-2.5 py-0.5 rounded-full text-[12px] font-semibold"
                        style={{ backgroundColor: 'var(--liquid-focus-soft)', color: 'var(--liquid-accent)' }}
                      >
                        <Check className="w-3.5 h-3.5" /> {t('album.joined')}
                      </span>
                    ) : (
                      <span className="text-[12.5px]" style={{ color: 'var(--liquid-muted)' }}>
                        {t('album.join')}
                      </span>
                    )
                  }
                />
              );
            })}
          </InsetGroup>
        )}
      </div>
    </BottomSheet>
  );
};
