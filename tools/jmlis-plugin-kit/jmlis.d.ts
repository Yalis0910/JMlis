/**
 * JMlis Plugin Host Contract v1 (`apiVersion: 1`)
 *
 * Single source of truth mirrored directly from the JMlis Flutter client:
 * - mobile/lib/plugins/models/plugin_models.dart
 * - mobile/lib/plugins/runtime/plugin_host_bridge.dart
 * - mobile/lib/plugins/security/plugin_url_guard.dart
 * - mobile/assets/plugins/jmlis_runtime.js
 *
 * Runtime environment: QuickJS (NO global `fetch`, `window`, or `document`).
 * `URL` and `URLSearchParams` are provided via `jmlis_runtime.js` polyfill.
 */

export type PluginConcreteMediaType = 'comic' | 'novel' | 'video';
export type PluginMediaType = PluginConcreteMediaType | 'mixed';
export type PluginBrowseLayout = 'grid' | 'list' | 'timeline' | 'shortVideo' | 'masonry';
export type PluginPaginationMode = 'paged' | 'infinite';
export type PluginDetailLayout = 'standard' | 'post' | 'gallery' | 'article';

/**
 * The 14 category values explicitly recognized by the JMlis Flutter client UI.
 * Any other string falls through and is displayed raw.
 *
 * Special UI behaviors:
 * - `live`: Detail button says "进入直播间", download hidden; player enters LIVE mode.
 * - `asmr`: Detail button says "开始收听 / 继续收听", chapter heading says "音轨 / 分集".
 * - `feed`: Long/multi-line descriptions render as selectable/copyable rich text cards.
 */
export type PluginCategory =
  | 'doujin'
  | 'gallery'
  | 'illustration'
  | 'novel'
  | 'anime'
  | 'jav'
  | 'adult'
  | 'shortvideo'
  | 'aiDrama'
  | 'recording'
  | 'live'
  | 'asmr'
  | 'feed'
  | 'other';

/**
 * Network mode parsed by Flutter `PluginNetworkMode`:
 * - `native`: Standard Dart Dio HTTP client.
 * - `auto` / `browser`: Metadata flag for Cloudflare/WAF sites.
 *
 * IMPORTANT: The Flutter client does NOT route `this.http.*` through a WebView.
 * All `this.http.*` calls always execute via Dart Dio, automatically injecting
 * Cookie + User-Agent synced from the visible interactive WebView challenge sheet
 * (which opens `manifest.homepage`, falling back to `https://${domains[0]}`).
 */
export type PluginNetworkMode = 'native' | 'auto' | 'browser';

export type PluginErrorCode =
  | 'CLOUDFLARE'
  | 'CONFIRM_REQUIRED'
  | 'LOGIN_REQUIRED'
  | 'NOT_FOUND'
  | 'BLOCKED'
  | 'NETWORK'
  | 'TIMEOUT'
  | 'HTTP'
  | 'PARSE'
  | 'CONFIG'
  | 'UNSUPPORTED'
  | 'INTERNAL';

export interface PluginError extends Error {
  name: 'PluginError';
  code: PluginErrorCode;
  statusCode?: number;
  extra?: unknown;
}

export interface PluginOptionChoice {
  value: string;
  label: string;
}

/**
 * Plugin settings definition (`manifest.settings[]`).
 * Unlike filters, settings DO support `type: 'select' | 'switch' | 'text'`.
 */
export interface PluginSettingDef {
  key: string;
  type: 'select' | 'switch' | 'text';
  label: string;
  description?: string;
  default?: string | boolean | number;
  options?: PluginOptionChoice[];
  secret?: boolean;
}

/**
 * Filter definition for `feeds[].options[]` and `searchFilters[]`.
 *
 * IMPORTANT: Flutter `PluginFilterDef` does NOT parse `type` and does NOT render
 * free-text (`type: 'text'`) or slider inputs. Only discrete `options` (static or
 * loaded dynamically via `filterOptions`) are rendered.
 */
export interface PluginFilterDef {
  key: string;
  label: string;
  default?: string;
  dynamic?: boolean;
  /** Parent filter keys; when any parent changes, this filter resets and refetches. */
  dependsOn?: string[];
  options?: Array<PluginOptionChoice | string>;
  /** Legacy alias for `options`. */
  values?: Array<PluginOptionChoice | string>;
}

export interface PluginFeedDef {
  key: string;
  label: string;
  mediaType?: PluginConcreteMediaType;
  /** Legacy alias for `mediaType`. */
  mediaKind?: PluginConcreteMediaType;
  /** Initial default layout (users can still switch layouts in-app). */
  layout?: PluginBrowseLayout;
  /** Optional pagination override (`'paged'` or `'infinite'`). Defaults based on `layout`. */
  pagination?: PluginPaginationMode;
  /** Optional detail template override (`'standard' | 'post' | 'gallery' | 'article'`). */
  detailLayout?: PluginDetailLayout;
  options?: PluginFilterDef[];
}

export interface PluginNetworkConfig {
  mode?: PluginNetworkMode;
  vpnHint?: boolean;
  /** Default headers merged into `this.http.*` (overridden by synced WebView UA and explicit headers). */
  headers?: Record<string, string>;
  // NOTE: `network.origin` is NOT read or used by the Flutter client.
}

export interface PluginImageDecrypt {
  type: 'xor' | 'aes-cbc';
  /** Base64-encoded key bytes (16/24/32 bytes for `aes-cbc`; non-empty for `xor`). */
  keyBase64: string;
  /** Base64-encoded 16-byte IV (required for `aes-cbc`). */
  ivBase64?: string;
  /** Optional byte offset to leave unencrypted at start of file. */
  offset?: number;
  /** Optional max bytes after `offset` to decrypt (`0` = entire remaining payload). */
  maxBytes?: number;
}

export interface PluginCookiesAccountConfig {
  type: 'cookies';
  /** HTTPS URL matching `manifest.domains` opened by the interactive WebView login sheet. */
  loginUrl?: string;
  cookieUrl?: string;
  requiredCookies?: string[];
  // NOTE: `title` and `required` are NOT read by the Flutter client.
}

export interface PluginPasswordAccountConfig {
  type: 'password';
  /**
   * Optional field key list (`string[]`).
   * IMPORTANT: The Flutter client UI currently renders two hardcoded inputs
   * (`username` and `password`) and ALWAYS calls `login({ username, password })`.
   * Do NOT pass object arrays like `{ key, label }[]`.
   */
  fields?: string[];
  loginUrl?: string;
  cookieUrl?: string;
  requiredCookies?: string[];
}

export type PluginAccountConfig =
  | PluginCookiesAccountConfig
  | PluginPasswordAccountConfig;

export interface PluginAuthorProfile {
  name: string;
  handle?: string;
  /** Public HTTPS avatar URL on standard port 443 (non-IP). */
  avatar?: string;
  /** Optional search target when tapping the author avatar or name. */
  search?: PluginSearchTarget;
}

export interface PluginMediaAttachment {
  type: 'image' | 'video';
  /** Original image URL (for videos, playback resolves fresh URLs via `videos(workId, chapterId)`). */
  url?: string;
  /** Thumbnail or video poster HTTPS URL. */
  preview?: string;
  /** Aspect ratio (width / height) in `(0.2, 5.0)`. */
  aspect?: number;
  width?: number;
  height?: number;
  duration?: string;
  /** Optional chapter/episode ID passed to `videos(workId, chapterId)` or `chapter(workId, chapterId)`. */
  chapterId?: string;
  alt?: string;
  /** Set true when the upstream source returns a blurred/paywalled preview. */
  blurred?: boolean;
  headers?: Record<string, string>;
}

export interface PluginWorkStats {
  views?: number;
  likes?: number | string;
  comments?: number;
  reposts?: number;
  bookmarks?: number;
}

export interface PluginContentBlock {
  type: 'text' | 'image' | 'video';
  text?: string;
  heading?: boolean;
  /** Original image URL (for videos, playback resolves fresh URLs via `videos(workId, chapterId)`). */
  url?: string;
  /** Thumbnail or video poster HTTPS URL. */
  preview?: string;
  /** Aspect ratio (width / height) in `(0.2, 5.0)`. */
  aspect?: number;
  caption?: string;
  duration?: string;
  chapterId?: string;
  title?: string;
}

export interface PluginWorkItem {
  id: string;
  title: string;
  subtitle?: string;
  /** Must be public HTTPS on port 443 (non-IP). Covers upgrade `http://` -> `https://` automatically. */
  cover?: string;
  /** Aspect ratio (width / height) in `(0.2, 5.0)`. Values `> 1.15` use landscape layout. */
  coverAspect?: number;
  authors?: string[];
  tags?: Array<string | { name: string }>;
  pages?: number;
  uploaded?: string;
  category?: string;
  language?: string;
  badge?: string;
  duration?: string;
  mediaType?: PluginConcreteMediaType;
  /** Legacy alias for `mediaType`. */
  mediaKind?: PluginConcreteMediaType;
  views?: number;
  likes?: string | number;
  /** Optional per-item detail template override (critical for mixed search results). */
  detailLayout?: PluginDetailLayout;
  author?: PluginAuthorProfile;
  /** Post body text for `timeline` cards (falls back to `subtitle`). */
  content?: string;
  /** ISO 8601 or relative timestamp string (falls back to `uploaded`). */
  publishedAt?: string;
  /** Community / topic / subreddit / channel label. */
  community?: string;
  /** Click target for the `community` pill (symmetric to `authorSearch`). */
  communitySearch?: PluginSearchTarget | null;
  /** Inline 1..N mixed photo/video attachments rendered in `timeline` carousels and lightboxes. */
  media?: PluginMediaAttachment[];
  stats?: PluginWorkStats;
  isLiked?: boolean | null;
  isFavorited?: boolean | null;
  /** Optional featured/top comment preview shown beneath `timeline` cards. */
  topComment?: PluginComment | null;
  locked?: boolean;
  /** Set true for live-streaming rooms to display a LIVE indicator pill. */
  isLive?: boolean;
}

export interface PluginWorkPage {
  items: PluginWorkItem[];
  page?: number;
  totalPages?: number;
  hasNext: boolean;
  cursor?: string | null;
}

export interface PluginSearchTarget {
  keyword?: string;
  filters?: Record<string, unknown>;
}

export interface PluginTagItem {
  name: string;
  keyword?: string;
  searchTerm?: string;
  filters?: Record<string, unknown>;
}

export interface PluginTagGroup {
  namespace: string;
  label: string;
  tags: PluginTagItem[];
}

export interface PluginChapter {
  id: string;
  title: string;
  mediaType?: PluginConcreteMediaType;
  /** Legacy alias for `mediaType`. */
  mediaKind?: PluginConcreteMediaType;
}

export interface PluginWorkDetail {
  id: string;
  title: string;
  subtitle?: string;
  url?: string;
  cover?: string;
  coverAspect?: number;
  authors?: string[];
  uploader?: string;
  description?: string;
  category?: string;
  language?: string;
  pages?: number;
  views?: number;
  uploaded?: string;
  likes?: string;
  mediaType?: PluginConcreteMediaType;
  /** Legacy alias for `mediaType`. */
  mediaKind?: PluginConcreteMediaType;
  chapters?: PluginChapter[] | null;
  singleChapterId?: string | null;
  /** Accepts grouped `{ namespace, label, tags }`, flat `{ name, keyword }`, or plain `string[]`. */
  tags?: Array<PluginTagGroup | PluginTagItem | string>;
  authorSearch?: PluginSearchTarget | null;
  seriesTitle?: string;
  series?: PluginWorkItem[];
  related?: PluginWorkItem[];
  isLiked?: boolean | null;
  isFavorited?: boolean | null;
  favoriteFolderId?: string | null;
  isSubscribed?: boolean | null;
  detailLayout?: PluginDetailLayout;
  author?: PluginAuthorProfile;
  content?: string;
  publishedAt?: string;
  community?: string;
  communitySearch?: PluginSearchTarget | null;
  media?: PluginMediaAttachment[];
  /** Ordered rich article blocks (`text | image | video`) rendered natively in `article` detail layout. */
  blocks?: PluginContentBlock[];
  stats?: PluginWorkStats;
  topComment?: PluginComment | null;
  locked?: boolean;
  isLive?: boolean;
}

export interface PluginImageTransform {
  type: 'unscramble-strips';
  segments: number;
}

export interface PluginPageImage {
  /** Direct HTTPS image URL (port 443, non-IP). If omitted, `token` is passed to `resolveImage`. */
  url?: string;
  token?: string;
  headers?: Record<string, string>;
  width?: number;
  height?: number;
  cacheKey?: string;
  transform?: PluginImageTransform | null;
  decrypt?: PluginImageDecrypt | null;
}

export interface PluginChapterResult {
  pages: PluginPageImage[];
}

export interface PluginTextChapter {
  title: string;
  paragraphs: string[];
}

export interface PluginHlsEnvelope {
  /** Must start with `#EXTM3U` and be <= 4 MiB UTF-8. */
  manifest: string;
  /** Map of key URI -> Base64-encoded key bytes (max 64 entries, each <= 4 KiB). */
  keys?: Record<string, string>;
}

export type PluginVideoFormat =
  | 'mp4'
  | 'hls'
  | 'mp3'
  | 'm4a'
  | 'wav'
  | 'flac'
  | 'ogg'
  | 'aac';

export interface PluginVideoSource {
  quality: string;
  label?: string;
  /** Public HTTPS URL on standard port 443 (non-IP). */
  url: string;
  format?: PluginVideoFormat | string;
  headers?: Record<string, string>;
  /**
   * Public fallback hostnames (`string[]`), e.g. `['cdn2.example.com']`.
   * Do NOT pass an object map (`Record<string, string[]>`).
   */
  fallbackHosts?: string[];
  preferred?: boolean;
  /** In-memory AES-128 HLS envelope served via loopback `/s/<token>/key` with `no-store`. */
  hls?: PluginHlsEnvelope | null;
}

export interface PluginWebVideoResult {
  /** Public HTTPS URL on port 443 (non-IP). Validated against `navigationDomains` (NOT `manifest.domains`). */
  url: string;
  navigationDomains?: string[];
}

export interface PluginCommentAuthor {
  name: string;
  avatar?: string;
}

export interface PluginComment {
  id: string;
  author?: PluginCommentAuthor;
  body: string;
  date?: string;
  likes?: number;
  replyCount?: number;
  repliesAvailable?: boolean;
  replies?: PluginComment[];
}

export interface PluginCommentPage {
  items: PluginComment[];
  page?: number;
  hasNext: boolean;
  cursor?: string | null;
  total?: number;
}

export interface PluginFavoriteFolder {
  id: string;
  name: string;
  count?: number;
}

export interface PluginInteractionResult {
  ok?: boolean;
  liked?: boolean | null;
  favorited?: boolean | null;
  subscribed?: boolean | null;
  message?: string;
}

export interface PluginAccountStatus {
  loggedIn: boolean;
  username?: string;
}

export interface PluginHttpResponse {
  status: number;
  headers: Record<string, string>;
  body: string;
  url: string;
}

export interface PluginHttpRequestOptions {
  params?: Record<string, string | number | boolean | null | undefined>;
  headers?: Record<string, string>;
  body?: unknown;
  timeout?: number;
  followRedirects?: boolean;
  retries?: number;
}

export interface PluginHttpClient {
  get(url: string, opts?: PluginHttpRequestOptions): Promise<PluginHttpResponse>;
  post(url: string, opts?: PluginHttpRequestOptions): Promise<PluginHttpResponse>;
  put(url: string, opts?: PluginHttpRequestOptions): Promise<PluginHttpResponse>;
  patch(url: string, opts?: PluginHttpRequestOptions): Promise<PluginHttpResponse>;
  delete(url: string, opts?: PluginHttpRequestOptions): Promise<PluginHttpResponse>;
  del(url: string, opts?: PluginHttpRequestOptions): Promise<PluginHttpResponse>;
  head(url: string, opts?: PluginHttpRequestOptions): Promise<PluginHttpResponse>;
  text(url: string, opts?: PluginHttpRequestOptions): Promise<string>;
  json<T = unknown>(url: string, opts?: PluginHttpRequestOptions): Promise<T>;
  ensureOk(res: PluginHttpResponse): PluginHttpResponse;
}

export interface PluginStore {
  /** Keys matching `/^__auth_[A-Za-z0-9_-]{1,64}$/` route to encrypted secure storage. */
  get<T = unknown>(key: string): Promise<T | null | undefined>;
  set(key: string, value: unknown): Promise<boolean>;
  remove(key: string): Promise<boolean>;
  flush(): Promise<boolean>;
}

export interface PluginCookies {
  get(url: string): Promise<string>;
  set(url: string, cookie: string): Promise<boolean>;
  remove(url: string, name: string): Promise<boolean>;
  clear(): Promise<boolean>;
}

export interface PluginContext {
  readonly invocationId: string;
  readonly http: PluginHttpClient;
  readonly store: PluginStore;
  readonly cookies: PluginCookies;
  readonly settings: Record<string, unknown>;
  log(level: 'debug' | 'info' | 'warn' | 'error' | string, payload: unknown): void;
}

export interface PluginHtmlNode {
  readonly tag: string;
  readonly innerHTML: string;
  readonly __raw: { t: string; a?: Record<string, string>; c?: Array<string | PluginHtmlNode['__raw']> };
  attr(name: string): string;
  /**
   * NOTE: Skips `script`, `style`, `noscript`, `template`, and `svg` nodes (returns `""`).
   * To extract `<script>` contents, regex the raw HTML response string (`res.body`).
   */
  text(): string;
  /** Same `SKIP_TEXT_TAGS` behavior as `text()` — returns `""` for `<script>` nodes. */
  rawText(): string;
  innerHtml(): string;
  select(selector: string): PluginHtmlNode[];
  selectFirst(selector: string): PluginHtmlNode | null;
}

export interface JmlisPluginDefinition {
  apiVersion: 1;
  /** Must match `/^[a-z0-9][a-z0-9_-]{1,31}$/` and equal the plugin directory name. */
  key: string;
  name: string;
  /** SemVer string, e.g. `'1.0.0'`. */
  version: string;
  /** Minimum JMlis app version (SemVer). Use `>= '3.1.1'` for `type: 'mixed'`. */
  minAppVersion: string;
  maxAppVersion?: string | null;
  type: PluginMediaType;
  mediaTypes?: PluginConcreteMediaType[];
  category?: PluginCategory | string;
  description?: string;
  /** Arbitrary language string (client has no enum restriction; defaults to `'multi'`). */
  language?: string;
  /** Hex color, e.g. `'#2F585C'`. */
  color?: string;
  /** Public HTTPS URL matching `domains`; opened by interactive Cloudflare challenge WebView. */
  homepage?: string;
  /**
   * Public domain allowlist (parent-domain suffix match: `h === d || h.endsWith('.' + d)`).
   * Strictly enforced on all `this.http.*` calls and interactive WebView navigation.
   * Image/video loaders do NOT enforce `domains`, but still require HTTPS + port 443 + non-IP,
   * and only inject plugin Cookie/UA on hosts matching `domains`.
   */
  domains: string[];
  network?: PluginNetworkConfig;
  imageHeaders?: Record<string, string>;
  imageDecrypt?: PluginImageDecrypt | null;
  // NOTE: Top-level `media` is NOT read or used by the Flutter client.
  account?: PluginAccountConfig | null;
  settings?: PluginSettingDef[];
  defaultFeed?: string;
  feeds?: PluginFeedDef[];
  searchHint?: string;
  searchFilters?: PluginFilterDef[];
  /** Extended initial default layout (`'grid' | 'list' | 'timeline' | 'shortVideo' | 'masonry'`). */
  layout?: PluginBrowseLayout;
  /** Optional default pagination mode (`'paged' | 'infinite'`). */
  pagination?: PluginPaginationMode;
  /** Optional default detail template (`'standard' | 'post' | 'gallery'`). */
  detailLayout?: PluginDetailLayout;
  /** Legacy client fallback layout (`'grid' | 'list'`). Keep this set when using `layout`. */
  browseLayout?: PluginBrowseLayout;
  linkPatterns?: string[];
  idPattern?: string;

  init?(this: PluginContext): Promise<void> | void;
  onSettingsChanged?(this: PluginContext): Promise<void> | void;

  feed?(
    this: PluginContext,
    feedKey: string,
    req?: { page?: number; cursor?: string; options?: Record<string, string> },
  ): Promise<PluginWorkPage>;

  search?(
    this: PluginContext,
    req?: {
      keyword?: string;
      page?: number;
      cursor?: string;
      filters?: Record<string, unknown>;
      mediaType?: PluginConcreteMediaType;
    },
  ): Promise<PluginWorkPage>;

  filterOptions?(
    this: PluginContext,
    req?: {
      scope: 'feed' | 'search';
      feed?: string;
      filter: string;
      values?: Record<string, unknown>;
    },
  ): Promise<PluginOptionChoice[]>;

  searchSuggestions?(this: PluginContext, keyword: string): Promise<Array<string | { text?: string; keyword?: string; name?: string; label?: string }>>;

  /** Called with a single argument `[workId]` (the Flutter client never passes `preview`). */
  detail?(this: PluginContext, workId: string): Promise<PluginWorkDetail>;

  comments?(
    this: PluginContext,
    workId: string,
    req?: { page?: number; cursor?: string; parentId?: string },
  ): Promise<PluginCommentPage>;

  related?(
    this: PluginContext,
    workId: string,
    req?: { page?: number; cursor?: string },
  ): Promise<PluginWorkPage>;

  chapter?(this: PluginContext, workId: string, chapterId: string): Promise<PluginChapterResult>;

  resolveImage?(
    this: PluginContext,
    req: { workId: string; chapterId: string; index: number; token: string; retry?: number },
  ): Promise<PluginPageImage>;

  textChapter?(this: PluginContext, workId: string, chapterId: string): Promise<PluginTextChapter>;

  videos?(this: PluginContext, workId: string, episodeId: string): Promise<PluginVideoSource[]>;

  webVideo?(this: PluginContext, workId: string, episodeId: string): Promise<PluginWebVideoResult | null>;

  login?(
    this: PluginContext,
    values: { username: string; password: string },
  ): Promise<{ ok?: boolean; username?: string } | void>;

  logout?(this: PluginContext): Promise<{ ok?: boolean } | void>;

  checkAccount?(this: PluginContext): Promise<PluginAccountStatus>;

  favoriteFolders?(
    this: PluginContext,
  ): Promise<PluginFavoriteFolder[] | { folders?: PluginFavoriteFolder[]; items?: PluginFavoriteFolder[] }>;

  favorites?(
    this: PluginContext,
    req?: { folder?: string; page?: number; cursor?: string },
  ): Promise<PluginWorkPage>;

  interaction?(
    this: PluginContext,
    workId: string,
    req: { type: 'like' | 'favorite' | 'subscribe' | string; value?: unknown; folder?: string },
  ): Promise<PluginInteractionResult | boolean>;
}

export interface JmlisGlobal {
  readonly API_VERSION: 1;
  register(def: JmlisPluginDefinition): unknown;
  error(code: PluginErrorCode, message: string, extra?: unknown): PluginError;
  readonly html: {
    /** Async! Always `await Jmlis.html.parse(html)`. */
    parse(htmlString: string): Promise<PluginHtmlNode>;
    /** Synchronous when passed a parsed `PluginHtmlNode`; async when passed a raw HTML string. */
    paragraphs(docOrHtml: PluginHtmlNode, selector?: string): string[];
    paragraphs(docOrHtml: string, selector?: string): Promise<string[]>;
  };
  readonly crypto: {
    md5(input: string): Promise<string>;
    sha256(input: string): Promise<string>;
    hmacSha256(input: string, key: string): Promise<string>;
    aesEcbDecrypt(dataBase64: string, keyBase64: string): Promise<string>;
    aesCbcDecrypt(dataBase64: string, keyBase64: string, ivBase64: string): Promise<string>;
    aesCbcEncrypt(dataBase64: string, keyBase64: string, ivBase64: string): Promise<string>;
    xor(dataBase64: string, keyBase64: string): Promise<string>;
    base64Encode(input: string): Promise<string>;
    base64Decode(input: string): Promise<string>;
  };
  readonly url: {
    parse(raw: string, base?: string): URL | null;
    resolve(base: string, rel: string): string;
    buildQuery(params: Record<string, unknown>): string;
  };
  readonly utils: {
    lruMap<K = unknown, V = unknown>(maxSize?: number): {
      get(k: K): V | undefined;
      set(k: K, v: V): V;
      has(k: K): boolean;
      delete(k: K): boolean;
      clear(): void;
      readonly size: number;
    };
    mapLimit<T, R>(items: T[], limit: number, fn: (item: T, index: number) => Promise<R> | R): Promise<R[]>;
    parseCount(text: string | number): number;
    collapseWhitespace(text: string): string;
  };
}

declare global {
  const Jmlis: JmlisGlobal;
}
