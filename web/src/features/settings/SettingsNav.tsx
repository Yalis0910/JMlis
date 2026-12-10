import React from 'react';
import { EditorialTabBar } from '../../components/liquid/LiquidControls';
import { useI18n } from '../../i18n/useI18n';

export type SettingsSectionId = 'general' | 'server' | 'network' | 'security' | 'data';

export interface SettingsSectionItem {
  id: SettingsSectionId;
  label: string;
  desc: string;
  icon: React.ComponentType<{ className?: string }>;
  badgeActive?: boolean;
}

export function SettingsNav({
  sections,
  activeSection,
  onChange,
}: {
  sections: SettingsSectionItem[];
  activeSection: SettingsSectionId;
  onChange: (next: SettingsSectionId) => void;
}) {
  const { t } = useI18n();

  return (
    <>
      <div className="md:hidden">
        <EditorialTabBar<SettingsSectionId>
          value={activeSection}
          onChange={onChange}
          options={sections.map((s) => ({ value: s.id, label: s.label }))}
        />
      </div>

      <aside className="hidden md:block w-60 shrink-0 sticky top-24">
        <nav aria-label={t('settings.navAria')} className="liquid-solid-card p-2 space-y-1">
          {sections.map((item) => {
            const active = item.id === activeSection;
            const Icon = item.icon;
            return (
              <button
                key={item.id}
                type="button"
                aria-current={active ? 'page' : undefined}
                onClick={() => onChange(item.id)}
                className="w-full flex items-center gap-3 px-3.5 py-2.5 rounded-[16px] text-left cursor-pointer transition-colors liquid-tactile liquid-focus-ring"
                style={{
                  backgroundColor: active ? 'var(--liquid-focus-soft)' : 'transparent',
                  color: active ? 'var(--liquid-accent)' : 'var(--liquid-ink)',
                }}
              >
                <div
                  className="w-8 h-8 rounded-[10px] flex items-center justify-center shrink-0"
                  style={{
                    backgroundColor: active ? 'var(--liquid-solid-elevated)' : 'var(--liquid-fill-soft)',
                    color: active ? 'var(--liquid-accent)' : 'var(--liquid-muted)',
                  }}
                >
                  <Icon className="w-4 h-4" />
                </div>
                <div className="min-w-0 flex-1">
                  <div className="text-[13.5px] font-semibold truncate">{item.label}</div>
                  <div className="text-[11px] truncate" style={{ color: 'var(--liquid-muted)' }}>
                    {item.desc}
                  </div>
                </div>
                {item.badgeActive && (
                  <span
                    aria-hidden="true"
                    className="w-2 h-2 rounded-full shrink-0"
                    style={{ backgroundColor: 'var(--liquid-success)' }}
                  />
                )}
              </button>
            );
          })}
        </nav>
      </aside>
    </>
  );
}
