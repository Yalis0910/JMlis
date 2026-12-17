import type { AlbumSummary } from '../api/client';
import { convertTraditionalCharsToSimplified, convertTraditionalToSimplified } from './opencc';

export type BlockRuleScope = 'all' | 'tag' | 'author' | 'title';

export interface ParsedBlockRule {
  raw: string;
  scope: BlockRuleScope;
  exact: boolean;
  term: string;
  variants: Array<{
    lower: string;
    wordRegex: RegExp | null;
  }>;
}

const SCOPE_PREFIX_RE = /^(?:(tag|tags|标签|標籤)\s*[:：]|(author|作者)\s*[:：]|(title|标题|標題|作品)\s*[:：])/i;
const SHORT_ASCII_RE = /^[a-z0-9]{1,3}$/;

export function normalizeHalfWidth(text?: string | null): string {
  if (!text) return '';
  let out = '';
  let changed = false;
  for (let i = 0; i < text.length; i += 1) {
    const code = text.charCodeAt(i);
    if (code === 0x3000) {
      out += ' ';
      changed = true;
    } else if (code >= 0xff01 && code <= 0xff5e) {
      out += String.fromCharCode(code - 0xfee0);
      changed = true;
    } else {
      out += text[i];
    }
  }
  return (changed ? out : text).replace(/\s+/g, ' ').trim();
}

function escapeRegExp(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function buildTextVariants(text: string): string[] {
  const norm = normalizeHalfWidth(text);
  if (!norm) return [];
  const rawLower = norm.toLowerCase();
  const charCn = normalizeHalfWidth(convertTraditionalCharsToSimplified(norm)).toLowerCase();
  const twpCn = normalizeHalfWidth(convertTraditionalToSimplified(norm)).toLowerCase();
  const seen = new Set<string>();
  const out: string[] = [];
  for (const v of [rawLower, charCn, twpCn]) {
    if (v && !seen.has(v)) {
      seen.add(v);
      out.push(v);
    }
  }
  return out;
}

export function stripLeadingHashes(text: string): string {
  return normalizeHalfWidth(text).replace(/^[#＃]+\s*/, '').trim();
}

export function buildCanonicalVariants(text?: string | null): string[] {
  return buildTextVariants(stripLeadingHashes(text || ''));
}

export function isSameCanonicalTag(a?: string | null, b?: string | null): boolean {
  const va = buildCanonicalVariants(a);
  const vb = buildCanonicalVariants(b);
  if (va.length === 0 || vb.length === 0) return false;
  const setB = new Set(vb);
  return va.some((v) => setB.has(v));
}

export function findMatchingBlockRule(
  blockedTags: string[],
  term: string,
  scope: BlockRuleScope
): string | null {
  const termVariants = buildCanonicalVariants(term);
  if (termVariants.length === 0) return null;
  const termSet = new Set(termVariants);
  for (const raw of blockedTags) {
    const parsed = parseBlockRule(raw);
    if (!parsed) continue;
    if (parsed.scope !== 'all' && parsed.scope !== scope) continue;
    if (parsed.variants.some((v) => termSet.has(v.lower))) {
      return raw;
    }
  }
  return null;
}

export function parseBlockRule(rawInput: string): ParsedBlockRule | null {
  let work = normalizeHalfWidth(rawInput);
  if (!work) return null;

  let exact = false;
  let scope: BlockRuleScope = 'all';

  if (work.startsWith('=')) {
    exact = true;
    work = work.slice(1).trim();
  }

  const scopeMatch = work.match(SCOPE_PREFIX_RE);
  if (scopeMatch) {
    if (scopeMatch[1]) scope = 'tag';
    else if (scopeMatch[2]) scope = 'author';
    else if (scopeMatch[3]) scope = 'title';
    work = work.slice(scopeMatch[0].length).trim();
  }

  if (work.startsWith('=')) {
    exact = true;
    work = work.slice(1).trim();
  }

  work = stripLeadingHashes(work);
  if (!work) return null;

  const variants = buildTextVariants(work).map((lower) => ({
    lower,
    wordRegex:
      !exact && SHORT_ASCII_RE.test(lower)
        ? new RegExp(`(?:^|[^a-z0-9])${escapeRegExp(lower)}(?:$|[^a-z0-9])`, 'i')
        : null,
  }));

  if (variants.length === 0) return null;
  return {
    raw: rawInput.trim(),
    scope,
    exact,
    term: work,
    variants,
  };
}

export function formatScopedBlockRule(
  rawInput: string,
  scope: BlockRuleScope = 'all',
  exact = false
): string {
  const parsed = parseBlockRule(rawInput);
  if (!parsed) return '';
  const finalScope = scope !== 'all' ? scope : parsed.scope;
  const finalExact = exact || parsed.exact;
  const term = parsed.term;
  const prefix = finalScope === 'all' ? '' : `${finalScope}:`;
  return `${prefix}${finalExact ? '=' : ''}${term}`;
}

export function compileBlockRules(blockedTags: string[]): ParsedBlockRule[] {
  if (!blockedTags || blockedTags.length === 0) return [];
  const rules: ParsedBlockRule[] = [];
  for (const raw of blockedTags) {
    const parsed = parseBlockRule(raw);
    if (parsed) rules.push(parsed);
  }
  return rules;
}

function fieldMatchesRule(values: string[], rule: ParsedBlockRule, isTokenList: boolean): boolean {
  if (values.length === 0) return false;
  for (const rawVal of values) {
    const candidateVariants = buildTextVariants(rawVal);
    if (candidateVariants.length === 0) continue;
    for (const rv of rule.variants) {
      for (const cv of candidateVariants) {
        if (rule.exact) {
          if (cv === rv.lower) return true;
        } else if (rv.wordRegex) {
          if (isTokenList ? cv === rv.lower || rv.wordRegex.test(cv) : rv.wordRegex.test(cv)) {
            return true;
          }
        } else if (cv.includes(rv.lower)) {
          return true;
        }
      }
    }
  }
  return false;
}

export type BlockableAlbum = Pick<AlbumSummary, 'title' | 'author' | 'tags'> & {
  category?: string;
  authors?: string[];
};

export function matchAlbumWithCompiledRules(
  album: BlockableAlbum,
  rules: ParsedBlockRule[]
): ParsedBlockRule | null {
  if (rules.length === 0) return null;

  const titleValues = album.title ? [album.title] : [];
  const authorValues: string[] = [];
  if (Array.isArray(album.authors) && album.authors.length > 0) {
    for (const a of album.authors) {
      if (a && a.trim()) authorValues.push(a.trim());
    }
  } else if (album.author && album.author.trim()) {
    for (const part of album.author.split(/[,，、/]+/)) {
      const clean = part.trim();
      if (clean) authorValues.push(clean);
    }
    authorValues.push(album.author.trim());
  }
  const tagValues = (album.tags || []).map((t) => stripLeadingHashes(t)).filter(Boolean);
  const categoryValues = album.category && album.category.trim() ? [album.category.trim()] : [];

  for (const rule of rules) {
    if (rule.scope === 'title') {
      if (fieldMatchesRule(titleValues, rule, false)) return rule;
    } else if (rule.scope === 'author') {
      if (fieldMatchesRule(authorValues, rule, true)) return rule;
    } else if (rule.scope === 'tag') {
      if (fieldMatchesRule(tagValues, rule, true)) return rule;
    } else {
      if (
        fieldMatchesRule(tagValues, rule, true) ||
        fieldMatchesRule(titleValues, rule, false) ||
        fieldMatchesRule(authorValues, rule, true) ||
        fieldMatchesRule(categoryValues, rule, true)
      ) {
        return rule;
      }
    }
  }
  return null;
}

export function matchBlockedAlbum(album: BlockableAlbum, blockedTags: string[]): ParsedBlockRule | null {
  const rules = compileBlockRules(blockedTags);
  return matchAlbumWithCompiledRules(album, rules);
}

export function filterBlockedAlbums<T extends BlockableAlbum>(
  albums: T[],
  blockedTags: string[]
): { visible: T[]; hiddenCount: number } {
  if (!blockedTags || blockedTags.length === 0 || albums.length === 0) {
    return { visible: albums, hiddenCount: 0 };
  }
  const rules = compileBlockRules(blockedTags);
  if (rules.length === 0) {
    return { visible: albums, hiddenCount: 0 };
  }
  const visible: T[] = [];
  let hiddenCount = 0;
  for (const album of albums) {
    if (matchAlbumWithCompiledRules(album, rules)) {
      hiddenCount += 1;
    } else {
      visible.push(album);
    }
  }
  return { visible, hiddenCount };
}

export function filterBlockedNovels<
  T extends { title?: string; name?: string; author?: string; tags?: string[] },
>(
  novels: T[],
  blockedTags: string[]
): { visible: T[]; hiddenCount: number } {
  if (!blockedTags || blockedTags.length === 0 || novels.length === 0) {
    return { visible: novels, hiddenCount: 0 };
  }
  const rules = compileBlockRules(blockedTags);
  if (rules.length === 0) {
    return { visible: novels, hiddenCount: 0 };
  }
  const visible: T[] = [];
  let hiddenCount = 0;
  for (const novel of novels) {
    if (
      matchAlbumWithCompiledRules(
        {
          title: novel.title || novel.name || '',
          author: novel.author || '',
          tags: novel.tags || [],
        },
        rules
      )
    ) {
      hiddenCount += 1;
    } else {
      visible.push(novel);
    }
  }
  return { visible, hiddenCount };
}
