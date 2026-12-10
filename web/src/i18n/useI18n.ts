import { useCallback } from 'react';
import { useAppStore } from '../stores/useAppStore';
import {
  convertTraditionalToSimplified,
  shouldConvertRemoteTraditional,
  type AppLanguage,
} from '../utils/opencc';
import { TRANSLATIONS, type TranslationKey } from './translations';

export function formatMessage(
  template: string,
  vars?: Record<string, string | number | undefined>
): string {
  if (!vars) return template;
  return template.replace(/\{(\w+)\}/g, (match, key) => {
    const val = vars[key];
    return val === undefined ? match : String(val);
  });
}

export function translateKey(
  language: AppLanguage,
  key: TranslationKey,
  vars?: Record<string, string | number | undefined>
): string {
  const dict = TRANSLATIONS[language] ?? TRANSLATIONS['zh-Hans'];
  const template = dict[key] ?? TRANSLATIONS['zh-Hans'][key] ?? key;
  return formatMessage(template, vars);
}

export function useI18n() {
  const language = useAppStore((s) => s.language);
  const setLanguage = useAppStore((s) => s.setLanguage);
  const remoteConversionMode = useAppStore((s) => s.remoteConversionMode);
  const setRemoteConversionMode = useAppStore((s) => s.setRemoteConversionMode);
  const convertRemote = shouldConvertRemoteTraditional(language, remoteConversionMode);

  const t = useCallback(
    (key: TranslationKey, vars?: Record<string, string | number | undefined>) =>
      translateKey(language, key, vars),
    [language]
  );

  const td = useCallback(
    (raw?: string | null) => {
      if (!raw) return '';
      return convertRemote ? convertTraditionalToSimplified(raw) : raw;
    },
    [convertRemote]
  );

  return {
    language,
    setLanguage,
    remoteConversionMode,
    setRemoteConversionMode,
    convertRemote,
    t,
    td,
  };
}
