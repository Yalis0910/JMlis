(() => {
  const BASE = 'https://hanime1.me';
  const GENRES = ['全部', '裏番', '泡麵番', 'Motion Anime', '3DCG', '2.5D', '2D動畫', 'AI生成', 'MMD', 'Cosplay'];
  const GENRE_OPTIONS = [
    { value: '@setting', label: '跟随设置' },
    ...GENRES.map((g) => ({ value: g, label: g })),
  ];
  const SORTS = [
    { value: '', label: '相关度' },
    { value: '最新上市', label: '最新上市' },
    { value: '最新上傳', label: '最新上传' },
    { value: '本日排行', label: '今日热门' },
    { value: '本週排行', label: '本周热门' },
    { value: '本月排行', label: '本月热门' },
    { value: '觀看次數', label: '观看最多' },
    { value: '讚好比例', label: '好评最多' },
    { value: '時長最長', label: '时长最长' },
  ];
  const BROWSE_FILTERS = [
    {
      key: 'genre',
      label: '类型',
      default: '全部',
      options: GENRE_OPTIONS,
    },
    {
      key: 'sort',
      label: '排序',
      default: '',
      options: SORTS,
    },
  ];

  function watchId(href) {
    try {
      const u = new URL(String(href || ''), BASE);
      if (u.origin !== BASE || u.pathname !== '/watch' || u.username || u.password) return '';
      const v = u.searchParams.get('v') || '';
      return /^\d{1,8}$/.test(v) ? v : '';
    } catch (_) {
      return '';
    }
  }

  function safeHttps(raw) {
    const u = Jmlis.url.parse(String(raw || '').trim(), BASE);
    return u && u.protocol === 'https:' && !u.username && !u.password ? u.href : '';
  }

  function mediaUrl(value) {
    try {
      const u = new URL(String(value || '').trim(), BASE);
      if (u.protocol !== 'https:' || u.username || u.password) return '';
      if (!/\.mp4$/i.test(u.pathname)) return '';
      return u.href;
    } catch (_) {
      return '';
    }
  }

  function resolveGenre(settings, value) {
    const fallback = (settings && settings.genre) || '裏番';
    const g = value === '@setting' || value === undefined ? fallback : value;
    return g === '全部' ? '' : (g || '');
  }

  const CARD_TIME_RE = /^(?:\d+\s*(?:秒|分鐘|分钟|小時|小时|天|日|週|周|個月|个月|年)前|\d{4}-\d{2}-\d{2}|\d+\s*(?:sec|min|hour|day|week|month|year)s?\s*ago)$/i;
  const GENRE_SET = new Set(GENRES.filter((g) => g !== '全部'));

  function decodeQueryComponent(raw) {
    try {
      return decodeURIComponent(String(raw || '').replace(/\+/g, ' '));
    } catch (_) {
      return String(raw || '');
    }
  }

  function astHasClass(node, cls) {
    if (!node || typeof node === 'string' || !node.a) return false;
    const raw = ` ${String(node.a['class'] || '').replace(/\s+/g, ' ').trim()} `;
    return raw.includes(` ${cls} `);
  }

  function astText(node, preserveBr = false) {
    const out = [];
    function walk(n) {
      if (!n) return;
      if (typeof n === 'string') {
        out.push(n);
        return;
      }
      const tag = n.t || '';
      if (tag === 'script' || tag === 'style' || tag === 'noscript' || tag === 'template' || tag === 'svg') {
        return;
      }
      if (preserveBr && tag === 'br') {
        out.push('\n');
        return;
      }
      const ch = n.c;
      if (!ch) return;
      for (const c of ch) walk(c);
    }
    walk(node);
    if (!preserveBr) return Jmlis.utils.collapseWhitespace(out.join(''));
    return out
      .join('')
      .replace(/\r\n?/g, '\n')
      .split('\n')
      .map((line) => line.replace(/[ \t\f\v]+/g, ' ').trim())
      .join('\n')
      .replace(/\n{3,}/g, '\n\n')
      .trim();
  }

  function astTextWithoutTag(node, skipTag) {
    const out = [];
    const skip = String(skipTag || '').toLowerCase();
    function walk(n) {
      if (!n) return;
      if (typeof n === 'string') {
        out.push(n);
        return;
      }
      const tag = n.t || '';
      if (tag === skip || tag === 'script' || tag === 'style' || tag === 'noscript' || tag === 'template' || tag === 'svg') {
        return;
      }
      const ch = n.c;
      if (!ch) return;
      for (const c of ch) walk(c);
    }
    walk(node);
    return Jmlis.utils.collapseWhitespace(out.join(''));
  }

  function astFindFirst(node, pred) {
    if (!node || typeof node === 'string') return null;
    if (pred(node)) return node;
    const ch = node.c;
    if (!ch) return null;
    for (const c of ch) {
      const found = astFindFirst(c, pred);
      if (found) return found;
    }
    return null;
  }

  function astFindAll(node, pred, out = []) {
    if (!node || typeof node === 'string') return out;
    if (pred(node)) out.push(node);
    const ch = node.c;
    if (!ch) return out;
    for (const c of ch) astFindAll(c, pred, out);
    return out;
  }

  function collectCommentRows(rootRaw) {
    const rows = [];
    function walk(node) {
      if (!node || typeof node === 'string') return;
      const ch = node.c;
      if (!ch || !ch.length) return;
      const elements = ch.filter((c) => c && typeof c === 'object' && c.t && c.t !== '#root');
      for (let i = 0; i < elements.length; i++) {
        const el = elements[i];
        if (astHasClass(el, 'report-btn-wrapper')) {
          rows.push({
            row: el,
            prevEl: i > 0 ? elements[i - 1] : null,
            nextEl: i + 1 < elements.length ? elements[i + 1] : null,
          });
        }
        walk(el);
      }
    }
    walk(rootRaw);
    return rows;
  }

  function parseCardMeta(card) {
    let category = '';
    const genreEl = card.selectFirst('.card-mobile-genre, .video-genre');
    if (genreEl) {
      const g = Jmlis.utils.collapseWhitespace(genreEl.text());
      if (g && g !== '全部') category = g;
    }

    let author = '';
    let uploaded = '';
    const userEl = card.selectFirst('.card-mobile-user, .video-card-user, a[href*="/search?query="]');
    if (userEl) {
      const raw = Jmlis.utils.collapseWhitespace(userEl.text());
      if (raw) {
        const parts = raw.split(/\s*[·•]\s*/).map((s) => s.trim()).filter(Boolean);
        for (const part of parts) {
          if (CARD_TIME_RE.test(part)) {
            if (!uploaded) uploaded = part;
          } else if (GENRE_SET.has(part)) {
            if (!category) category = part;
          } else if (!author && !/^(?:\d+:)?\d{1,2}:\d{2}$/.test(part)) {
            author = part;
          }
        }
      }
    }
    return { author, category, uploaded };
  }

  function parseCards(doc, playlist = false) {
    const titles = new Map();
    if (playlist) {
      for (const a of doc.select('a[href*="watch?"]')) {
        const id = watchId(a.attr('href'));
        if (!id || a.selectFirst('img')) continue;
        const t = Jmlis.utils.collapseWhitespace(a.text());
        if (t) titles.set(id, t);
      }
    }

    const seen = new Set();
    const items = [];
    const selector = 'div[class^="horizontal-card"], div[class^="video-item-container"], .home-rows-videos-div, .video-card-inner, .card-mobile-panel, .related-watch-wrap, .playlist-hover-wrap[data-href], a.playlist-show-links[href*="watch?"], a[href*="watch?"]';
    for (const card of doc.select(selector)) {
      const watchLinks = card.select('a[href*="watch?"]');
      if (watchLinks.length > 1) {
        const distinctIds = new Set();
        for (const wl of watchLinks) {
          const wid = watchId(wl.attr('href'));
          if (wid) distinctIds.add(wid);
        }
        if (distinctIds.size > 1) continue;
      }
      const nestedLink = card.selectFirst('a.playlist-show-links[href*="watch?"], a[href*="watch?"]');
      const href = card.attr('data-href') || card.attr('href') || (nestedLink ? nestedLink.attr('href') : '');
      const id = watchId(href);
      if (!id || seen.has(id)) continue;

      const imgs = card.select('img');
      const img = card.selectFirst('img.main-thumb, img[class^="main-thumb"]') ||
        (playlist && imgs.length > 1 ? imgs[1] : imgs[0]);
      if (!img) continue;

      let cover = '';
      for (const attrName of ['data-src', 'data-original', 'src']) {
        const candidate = safeHttps(img.attr(attrName));
        if (candidate) {
          cover = candidate;
          break;
        }
      }
      if (!cover) continue;

      const titleSel = '.home-rows-videos-title, .card-mobile-title, h4.video-title, h4, .title';
      const titleEl = card.selectFirst(titleSel);
      const title = Jmlis.utils.collapseWhitespace(
        titles.get(id) ||
        (titleEl ? titleEl.text() : '') ||
        card.attr('title') ||
        img.attr('alt') ||
        img.attr('title') ||
        (playlist ? `#${id}` : '')
      );
      if (!title) continue;

      seen.add(id);
      let duration = '';
      let likes = '';
      let views = 0;
      const statEls = card.select('.card-mobile-duration, .duration, div[class^="duration"], .card-mobile-views, .video-views, .card-mobile-stats');
      for (const el of statEls) {
        const txt = Jmlis.utils.collapseWhitespace(el.text());
        if (!txt) continue;
        if (!duration) {
          const dm = txt.match(/(?:\d+:)?\d{1,2}:\d{2}/);
          if (dm) duration = dm[0];
        }
        if (!likes) {
          const lm = txt.match(/(?:^|\D)(\d{1,3}%)(?!\d)/);
          if (lm) likes = lm[1];
        }
        if (!views) {
          const vm = txt.match(/([\d.,]+\s*[萬万億亿kKmMwW]?)\s*(?:次|views?)/i);
          if (vm) {
            const parsedViews = Jmlis.utils.parseCount(vm[1]);
            if (Number.isFinite(parsedViews) && parsedViews > 0) views = parsedViews;
          }
        }
      }
      const meta = parseCardMeta(card);
      const portrait = /\/image\/cover\//.test(cover);
      const item = {
        id,
        title,
        cover,
        coverAspect: portrait ? 268 / 394 : 16 / 9,
        duration,
        mediaKind: 'video',
      };
      if (meta.author) item.authors = [meta.author];
      if (meta.category) item.category = meta.category;
      if (meta.uploaded) item.uploaded = meta.uploaded;
      if (views > 0) item.views = views;
      if (likes) item.likes = likes;
      items.push(item);
    }
    return items;
  }

  function maxPage(doc) {
    let max = 0;
    const skip = doc.selectFirst('input#skip-page-input');
    if (skip) {
      const m = (skip.attr('oninput') || '').match(/validateNumberInput\s*\(\s*this\s*,\s*\d+\s*,\s*(\d+)\s*\)/);
      if (m) max = Math.max(max, Number(m[1]) || 0);
      max = Math.max(max, Number(skip.attr('max')) || 0);
    }
    for (const a of doc.select('a.page-link, ul.pagination a[href]')) {
      const m = (a.attr('href') || '').match(/[?&]page=(\d+)/);
      if (m) max = Math.max(max, Number(m[1]) || 0);
    }
    return max || null;
  }

  function parseSources(doc, download = false) {
    const found = new Map();
    function add(rawUrl, label = '') {
      const url = mediaUrl(rawUrl);
      if (!url) return;
      const named = String(label || '').match(/(?:^|\D)(\d{3,4})\s*p?(?:$|\s)/i);
      const pathM = url.split('?')[0].match(/[-_](\d{3,4})p\.mp4$/i);
      const q = /\b4k\b/i.test(label) ? 2160 : Number((named && named[1]) || (pathM && pathM[1]) || 0);
      const quality = q >= 144 && q <= 4320 ? q : 0;
      if (!found.has(quality)) found.set(quality, url);
    }

    const player = doc.selectFirst('#player-div-wrapper');
    const root = player || doc;
    for (const s of root.select('video source[src], video[src]')) {
      add(s.attr('src'), s.attr('size') || s.attr('label'));
    }

    if (player || download || !found.size) {
      const scope = download ? doc : root;
      for (const el of scope.select('[data-url*=".mp4"], a[href*=".mp4"]')) {
        const rawUrl = el.attr('data-url') || el.attr('href');
        const hasQualityAttr = Boolean(el.attr('data-quality') || el.attr('size'));
        if (!player && !/[-_]\d{3,4}p\.mp4(?:[?#]|$)/i.test(rawUrl) && !(download && hasQualityAttr)) {
          continue;
        }
        add(rawUrl, el.attr('size') || el.attr('data-quality') || el.text());
      }
    }

    if (player && !found.size) {
      for (const scriptEl of player.select('script')) {
        const code = scriptEl.rawText ? scriptEl.rawText() : scriptEl.text();
        const sm = String(code || '').match(/\b(?:const|let|var)\s+source\s*=\s*['"](https:\/\/[^'"\s]+\.mp4(?:\?[^'"\s]*)?)['"]/i);
        if (sm) add(sm[1], '');
      }
    }

    return [...found.entries()]
      .sort((a, b) => b[0] - a[0])
      .map(([quality, url]) => ({
        quality,
        url,
      }));
  }

  function isChallengeHtml(body) {
    const s = String(body || '');
    return /just a moment|cf-browser-verification|challenge-running/i.test(s);
  }

  async function getDoc(ctx, path, params = {}, opts = {}) {
    const res = await ctx.http.get(`${BASE}${path}`, { params });
    const body = String(res.body || '');
    if (res.status === 403 && isChallengeHtml(body)) {
      throw Jmlis.error('CLOUDFLARE', '需要完成 Cloudflare 安全验证');
    }
    if (res.status === 401 || (opts.requireAuth && /\/login(?:[?#]|$)/i.test(String(res.url || '')))) {
      throw Jmlis.error('LOGIN_REQUIRED', '请先登录 Hanime1 账号');
    }
    if (res.status === 404) throw Jmlis.error('NOT_FOUND', '影片不存在');
    if (res.status < 200 || res.status >= 300) {
      throw Jmlis.error('HTTP', `Hanime1 返回 HTTP ${res.status}`, { statusCode: res.status });
    }
    if (opts.requireAuth && /action=["'][^"']*\/login["']/i.test(body)) {
      throw Jmlis.error('LOGIN_REQUIRED', '请先登录 Hanime1 账号');
    }
    return Jmlis.html.parse(body);
  }

  async function searchPage(ctx, params, page) {
    const p = Math.max(1, Number(page) || 1);
    const query = {};
    for (const [k, v] of Object.entries(params || {})) {
      if (v) query[k] = v;
    }
    if (p > 1) query.page = String(p);

    const tags = Array.isArray(query.tags) ? query.tags.filter(Boolean) : [];
    delete query.tags;
    let path = '/search';
    if (tags.length) {
      path += '?' + tags.map((t) => `tags%5B%5D=${encodeURIComponent(String(t))}`).join('&');
    }

    const doc = await getDoc(ctx, path, query);
    const items = parseCards(doc);
    const mp = maxPage(doc);
    const totalPages = items.length ? Math.max(mp || 1, p) : mp;
    return {
      items,
      page: p,
      totalPages,
      hasNext: Boolean(totalPages && p < totalPages),
    };
  }

  Jmlis.register({
    apiVersion: 1,
    key: 'hanime1',
    name: 'Hanime1',
    version: '1.3.0',
    minAppVersion: '3.0.0',
    type: 'video',
    category: 'anime',
    language: 'zh',
    color: '#E5355F',
    description: '里番、泡面番与 3D 动画，支持多清晰度在线播放、评论、相关推荐、订阅内容、喜欢/稍后观看与播放清单（需过盾）',
    homepage: BASE,
    domains: ['hanime1.me'],
    network: { mode: 'browser', origin: BASE, vpnHint: true },
    media: { mode: 'native', scope: 'session', origin: BASE },
    imageHeaders: { Referer: `${BASE}/` },
    account: {
      type: 'cookies',
      title: '站点账号（登录后可访问喜欢、稍后观看与播放清单）',
      required: false,
      loginUrl: `${BASE}/login`,
      cookieUrl: `${BASE}/`,
      requiredCookies: [],
    },
    linkPatterns: ['hanime1\\.(?:me|com)/watch\\?v=(\\d+)'],
    idPattern: '^(\\d{1,8})$',
    settings: [
      {
        key: 'genre',
        type: 'select',
        label: '默认类型',
        default: '裏番',
        options: GENRES.map((g) => ({ value: g, label: g })),
      },
      {
        key: 'quality',
        type: 'select',
        label: '默认清晰度',
        default: '1080',
        options: [
          { value: '1080', label: '1080P' },
          { value: '720', label: '720P' },
          { value: '480', label: '480P' },
        ],
      },
    ],
    defaultFeed: 'ranking',
    feeds: [
      {
        key: 'ranking',
        label: '排行榜',
        options: [
          {
            key: 'period',
            label: '周期',
            default: '本週排行',
            options: [
              { value: '本日排行', label: '日榜' },
              { value: '本週排行', label: '周榜' },
              { value: '本月排行', label: '月榜' },
              { value: '觀看次數', label: '总榜' },
            ],
          },
        ],
      },
      { key: 'category', label: '分类', options: BROWSE_FILTERS },
      { key: 'latest', label: '最新上市' },
      { key: 'uploads', label: '最新上传' },
      { key: 'subscriptions', label: '订阅内容' },
    ],
    searchHint: '搜索作品名、标签或作者',
    searchFilters: BROWSE_FILTERS,

    async feed(feedKey, req = {}) {
      if (feedKey === 'category') {
        return this.search({
          keyword: '',
          page: req.page,
          cursor: req.cursor,
          filters: req.options || {},
        });
      }
      const g = resolveGenre(this.settings, undefined);
      const page = Math.max(1, Number(req.page) || 1);
      if (feedKey === 'subscriptions') {
        const params = page > 1 ? { page: String(page) } : {};
        const doc = await getDoc(this, '/subscriptions', params, { requireAuth: true });
        const items = parseCards(doc);
        const mp = maxPage(doc);
        const totalPages = items.length ? Math.max(mp || 1, page) : mp;
        return {
          items,
          page,
          totalPages,
          hasNext: Boolean(totalPages && page < totalPages),
        };
      }
      if (feedKey === 'ranking') {
        return searchPage(this, { genre: g, sort: (req.options && req.options.period) || '本週排行' }, page);
      }
      if (feedKey === 'uploads') {
        return searchPage(this, { genre: g, sort: '最新上傳' }, page);
      }
      return searchPage(this, { genre: g, sort: '最新上市' }, page);
    },

    async search(req = {}) {
      const f = req.filters || {};
      const tags = Array.isArray(f.tags) ? f.tags : (f.tags ? [f.tags] : []);
      return searchPage(this, {
        query: String(req.keyword || '').trim(),
        genre: resolveGenre(this.settings, f.genre),
        sort: f.sort || '',
        tags,
      }, req.page || 1);
    },

    async detail(value) {
      const id = String(value || '').trim();
      if (!/^\d{1,8}$/.test(id)) throw Jmlis.error('NOT_FOUND', '影片编号无效');
      const doc = await getDoc(this, '/watch', { v: id });
      const titleEl = doc.selectFirst('#shareBtn-title');
      const ogTitle = doc.selectFirst('meta[property="og:title"]');
      const title = Jmlis.utils.collapseWhitespace(
        (titleEl ? titleEl.text() : '') ||
        (ogTitle ? ogTitle.attr('content').replace(/\s*-\s*Hanime1\.me\s*$/i, '') : '')
      );
      if (!title) throw Jmlis.error('NOT_FOUND', `Hanime1 影片 ${id} 不存在或需要登录`);

      const panelEl = doc.selectFirst('.video-description-panel');
      const panelText = panelEl ? panelEl.text() : '';
      const vd = panelText.match(/(?:觀看次數|观看次数)：\s*([\d.,]+\s*[萬万億亿]?)次\s*(\d{4}-\d{2}-\d{2})?/);
      const views = vd ? Jmlis.utils.parseCount(vd[1]) : null;
      const uploaded = vd && vd[2] ? vd[2] : '';

      const subEl = doc.selectFirst('.video-description-panel div:not(.hidden-xs)');
      const videoEl = doc.selectFirst('video');
      const ogImg = doc.selectFirst('meta[property="og:image"]');
      const descEl = doc.selectFirst('.video-caption-text');
      const ogDesc = doc.selectFirst('meta[property="og:description"]');
      const artistEl = doc.selectFirst('#video-artist-name') ||
        doc.selectFirst('.video-details-wrapper a[href*="/search?query="]');
      const artist = artistEl ? Jmlis.utils.collapseWhitespace(artistEl.text()) : '';

      let category = '';
      const genreLinkEl = doc.selectFirst('.video-details-wrapper a[href*="genre="], .video-artist-genre, a.video-genre-link');
      if (genreLinkEl) {
        const gText = Jmlis.utils.collapseWhitespace(genreLinkEl.text());
        if (gText && gText !== '全部') {
          category = gText;
        } else {
          const gm = String(genreLinkEl.attr('href') || '').match(/[?&]genre=([^&#]+)/);
          if (gm) {
            try {
              const decoded = decodeQueryComponent(gm[1]).trim();
              if (decoded && decoded !== '全部') category = decoded;
            } catch (_) {}
          }
        }
      }
      if (!category) {
        const detailWrap = doc.selectFirst('.video-details-wrapper');
        if (detailWrap) {
          for (const g of GENRE_SET) {
            if (detailWrap.text().includes(g)) {
              category = g;
              break;
            }
          }
        }
      }

      const uploaderEl = doc.selectFirst('.video-uploader-name, .video-description-panel a[href*="/channel/"], .video-description-panel a[href*="/user/"]');
      const rawUploader = uploaderEl ? Jmlis.utils.collapseWhitespace(uploaderEl.text()) : '';
      const uploader = rawUploader && rawUploader !== artist ? rawUploader : '';

      let likes = '';
      const likeEl = doc.selectFirst('#video-like-btn, #like-btn, .video-like-btn, button[id*="like"]');
      if (likeEl) {
        const lm = Jmlis.utils.collapseWhitespace(likeEl.text()).match(/\d{1,3}%\s*\([^)]+\)|\d{1,3}%/);
        if (lm) likes = lm[0];
      }

      const seenTags = new Set();
      const tagItems = [];
      for (const a of doc.select('.single-video-tag a')) {
        const href = a.attr('href') || '';
        const name = Jmlis.utils.collapseWhitespace(a.text().replace(/\u00a0/g, ' '));
        if (!name || seenTags.has(name)) continue;
        const tm = href.match(/tags%5B%5D=([^&]+)|tags\[\]=([^&]+)/);
        const qm = !tm ? href.match(/[?&]query=([^&]+)/) : null;
        if (tm) {
          seenTags.add(name);
          const rawTag = decodeQueryComponent(tm[1] || tm[2]);
          tagItems.push({
            name,
            keyword: '',
            filters: { tags: [rawTag], genre: '全部' },
          });
        } else if (qm) {
          seenTags.add(name);
          const q = decodeQueryComponent(qm[1]);
          tagItems.push({
            name,
            keyword: q,
            filters: { genre: '全部' },
          });
        }
      }

      const playlistEl = doc.selectFirst('#playlist-scroll');
      const series = playlistEl ? parseCards(playlistEl, true) : [];
      const seriesIds = new Set(series.map((s) => s.id));
      const seriesTitleEl = doc.selectFirst('#video-playlist-wrapper h4, .video-playlist-top h4, #video-playlist-wrapper .playlist-title, .video-playlist-top');
      let seriesTitle = '';
      if (seriesTitleEl) {
        const lines = astText(seriesTitleEl.__raw, true)
          .split('\n')
          .map((l) => l.trim())
          .filter(Boolean);
        seriesTitle = lines[0] || '';
      }

      const relatedRoot = doc.selectFirst('#related-tabcontent') || doc;
      const related = parseCards(relatedRoot)
        .filter((item) => item.id !== id && !seriesIds.has(item.id))
        .slice(0, 24);

      const likeUserEl = doc.selectFirst('input[name="like-user-id"]');
      const likeStatusEl = doc.selectFirst('input[name="like-status"]');
      const likeUserId = likeUserEl ? String(likeUserEl.attr('value') || '').trim() : '';
      const likeStatusVal = likeStatusEl ? String(likeStatusEl.attr('value') || '').trim() : '';
      const isFavorited = likeUserId
        ? (likeStatusVal === '1' ? true : (likeStatusVal === '0' || likeStatusVal === '' ? false : null))
        : null;
      const subscribeForm = doc.selectFirst('form[action*="subscribe"], #video-subscribe-form');
      let isSubscribed = null;
      if (subscribeForm) {
        const subUserEl = subscribeForm.selectFirst('input[name="subscribe-user-id"]') ||
          doc.selectFirst('input[name="subscribe-user-id"]');
        const subStatusEl = subscribeForm.selectFirst('input[name="subscribe-status"]') ||
          doc.selectFirst('input[name="subscribe-status"]');
        const subUserId = subUserEl ? String(subUserEl.attr('value') || '').trim() : '';
        const subStatusVal = subStatusEl ? String(subStatusEl.attr('value') || '').trim() : '';
        isSubscribed = subUserId ? subStatusVal === '1' : false;
      }
      return {
        id,
        title,
        subtitle: subEl ? Jmlis.utils.collapseWhitespace(subEl.text()) : '',
        cover: safeHttps((videoEl && videoEl.attr('poster')) || (ogImg && ogImg.attr('content'))),
        coverAspect: 16 / 9,
        url: `${BASE}/watch?v=${id}`,
        authors: artist ? [artist] : [],
        uploader,
        category,
        views,
        uploaded,
        likes,
        description: (descEl ? descEl.text() : '') || (ogDesc ? ogDesc.attr('content') : ''),
        chapters: null,
        singleChapterId: id,
        mediaKind: 'video',
        tags: tagItems.length ? [{ namespace: 'tag', label: '标签', tags: tagItems }] : [],
        authorSearch: artist ? { keyword: artist, filters: { genre: '全部' } } : null,
        seriesTitle,
        series,
        related,
        isFavorited,
        favoriteFolderId: isFavorited === true ? 'LL' : null,
        isSubscribed,
      };
    },

    async comments(value, req = {}) {
      const work = String(value || '').trim();
      const parent = req && req.parentId != null && String(req.parentId).trim() !== ''
        ? String(req.parentId).trim()
        : null;
      const page = Math.max(1, Math.floor(Number(req && req.page) || 1));
      if (!/^\d{1,8}$/.test(work) || (parent !== null && !/^\d+$/.test(parent))) {
        throw Jmlis.error('CONFIG', '评论参数无效');
      }
      if (page > 1) return { items: [], page, hasNext: false };

      let path = '/loadReplies';
      let params = { id: parent };
      if (!parent) {
        const detailDoc = await getDoc(this, '/watch', { v: work });
        const tab = detailDoc.selectFirst('#comment-tablink');
        const foreign = tab ? String(tab.attr('data-foreignid') || '').trim() : '';
        const type = tab ? String(tab.attr('data-type') || '').trim() : '';
        if (!/^\d+$/.test(foreign) || !/^[a-zA-Z]+$/.test(type)) {
          return { items: [], page, hasNext: false };
        }
        path = '/loadComment';
        params = { id: foreign, type, content: 'comment-tablink' };
      }

      // Do not pass custom headers so Windows keeps using browser transport.
      const res = await this.http.get(`${BASE}${path}`, { params });
      const bodyText = String(res.body || '');
      if (res.status === 403 && isChallengeHtml(bodyText)) {
        throw Jmlis.error('CLOUDFLARE', '需要完成 Cloudflare 安全验证');
      }
      this.http.ensureOk(res);

      let data;
      try {
        data = JSON.parse(bodyText);
      } catch (_) {
        throw Jmlis.error('PARSE', '评论数据无效');
      }
      const html = parent ? data.replies : data.comments;
      if (typeof html !== 'string' || !html.trim()) {
        return { items: [], page, hasNext: false };
      }

      const doc = await Jmlis.html.parse(html);
      const rows = collectCommentRows(doc.__raw);
      const items = [];
      const seen = new Set();

      for (let i = 0; i < rows.length; i++) {
        const { row, prevEl, nextEl } = rows[i];
        const lines = astFindAll(row, (n) => astHasClass(n, 'comment-index-text'));
        const body = lines.length > 1 ? astText(lines[1], true) : '';
        if (!body) continue;

        let cid = '';
        if (parent) {
          const repNode = astFindFirst(row, (n) => Boolean(n.a && n.a['data-reportable-id']));
          cid = repNode ? String(repNode.a['data-reportable-id']).trim() : '';
          if (!cid) cid = `r_${parent}_${i}`;
        } else {
          const btnNode = nextEl ? astFindFirst(nextEl, (n) => astHasClass(n, 'load-replies-btn')) : null;
          cid = btnNode && btnNode.a ? String(btnNode.a['data-commentid'] || '').trim() : '';
          if (!cid) {
            const repNode = astFindFirst(row, (n) => Boolean(n.a && n.a['data-reportable-id']));
            cid = repNode ? String(repNode.a['data-reportable-id']).trim() : '';
          }
          if (!cid) cid = `c_${i}`;
        }
        if (!cid || seen.has(cid)) continue;
        seen.add(cid);

        const authorLink = lines.length > 0 ? astFindFirst(lines[0], (n) => n.t === 'a') : null;
        const dateSpan = authorLink ? astFindFirst(authorLink, (n) => n.t === 'span') : null;
        const date = dateSpan ? astText(dateSpan, false) : '';
        const authorName = authorLink
          ? astTextWithoutTag(authorLink, 'span')
          : (lines.length > 0 ? astText(lines[0], false) : '');

        const imgNode = astFindFirst(row, (n) => n.t === 'img') ||
          (prevEl ? astFindFirst(prevEl, (n) => n.t === 'img') : null);
        const avatar = imgNode && imgNode.a ? safeHttps(imgNode.a.src || '') : '';

        const replyBtn = nextEl ? astFindFirst(nextEl, (n) => astHasClass(n, 'load-replies-btn')) : null;
        const replyText = replyBtn ? astText(replyBtn, false) : '';
        const rm = replyText.match(/(\d+)/);
        const replyCount = rm ? Number(rm[1]) || 0 : 0;

        let likes = 0;
        if (nextEl && Array.isArray(nextEl.c)) {
          for (const child of nextEl.c) {
            if (!child || typeof child !== 'object' || child.t !== 'div') continue;
            const spans = (child.c || []).filter((s) => s && typeof s === 'object' && s.t === 'span');
            if (spans.length > 0) {
              const lastText = astText(spans[spans.length - 1], false);
              const parsed = Jmlis.utils.parseCount(lastText);
              likes = Number.isFinite(parsed) ? parsed : 0;
              break;
            }
          }
        }

        const entry = {
          id: cid,
          author: { name: authorName || '匿名', avatar },
          body,
          date,
          likes,
          replyCount,
          repliesAvailable: !parent && replyCount > 0,
          replies: [],
        };
        if (parent) entry.parentId = parent;
        items.push(entry);
      }

      return { items, page, hasNext: false };
    },

    async videos(value) {
      const id = String(value || '').trim();
      if (!/^\d{1,8}$/.test(id)) throw Jmlis.error('NOT_FOUND', '影片编号无效');
      const [watchDoc, dlDoc] = await Promise.all([
        getDoc(this, '/watch', { v: id }),
        getDoc(this, '/download', { v: id }).catch(() => null),
      ]);
      const merged = new Map();
      for (const s of [...parseSources(watchDoc, false), ...(dlDoc ? parseSources(dlDoc, true) : [])]) {
        if (!merged.has(s.quality)) merged.set(s.quality, s.url);
      }
      if (merged.size > 1) merged.delete(0);
      const list = [...merged.entries()]
        .sort((a, b) => b[0] - a[0])
        .map(([q, url]) => ({
          quality: String(q || 0),
          label: q ? `${q}P` : '原画',
          url,
          format: 'mp4',
          headers: { Referer: `${BASE}/` },
        }));
      if (!list.length) {
        throw Jmlis.error('NOT_FOUND', '没有找到可用的视频源（可能需要登录或过盾）');
      }
      const preferred = Number(this.settings && this.settings.quality) || 1080;
      const best = list.find((s) => Number(s.quality) <= preferred) || list[list.length - 1];
      best.preferred = true;
      return list;
    },

    async checkAccount() {
      try {
        await getDoc(this, '/playlists', {}, { requireAuth: true });
        return { loggedIn: true, username: '已登录' };
      } catch (err) {
        if (err && err.code === 'LOGIN_REQUIRED') return { loggedIn: false };
        throw err;
      }
    },

    async favoriteFolders() {
      const doc = await getDoc(this, '/playlists', {}, { requireAuth: true });
      const folders = [
        { id: 'LL', name: '喜欢的影片' },
        { id: 'WL', name: '稍后观看' },
      ];
      const seen = new Set(['LL', 'WL']);
      for (const el of doc.select('div[class*="single-user-playlist"]')) {
        const a = el.selectFirst('a[href*="list="]');
        if (!a) continue;
        const href = String(a.attr('href') || '');
        const lm = href.match(/[?&]list=([^&#]+)/);
        const listCode = lm ? decodeQueryComponent(lm[1]).trim() : '';
        if (!listCode || seen.has(listCode)) continue;
        const titleEl = el.selectFirst('.card-mobile-title');
        const name = titleEl ? Jmlis.utils.collapseWhitespace(titleEl.text()) : listCode;
        const countEl = el.selectFirst('div[style]');
        const countNum = countEl ? Number(String(countEl.text() || '').trim()) : NaN;
        const entry = { id: listCode, name };
        if (Number.isFinite(countNum) && countNum >= 0) entry.count = Math.floor(countNum);
        seen.add(listCode);
        folders.push(entry);
      }
      return folders;
    },

    async favorites(req = {}) {
      const listCode = String((req && req.folder) || '').trim() || 'LL';
      const page = Math.max(1, Math.floor(Number(req && req.page) || 1));
      const params = { list: listCode };
      if (page > 1) params.page = String(page);
      const doc = await getDoc(this, '/playlist', params, { requireAuth: true });
      const wrapper = doc.selectFirst('.home-rows-videos-wrapper') || doc;
      const items = parseCards(wrapper, true);
      const mp = maxPage(doc);
      const totalPages = items.length ? Math.max(mp || 1, page) : mp;
      return {
        items,
        page,
        totalPages,
        hasNext: Boolean(totalPages && page < totalPages),
      };
    },

    async interaction(workId, req = {}) {
      const actionType = req && req.type ? String(req.type) : '';
      if (actionType !== 'favorite' && actionType !== 'subscribe') {
        throw Jmlis.error('UNSUPPORTED', '暂不支持该互动操作');
      }
      const id = String(workId || '').trim();
      if (!/^\d{1,8}$/.test(id)) throw Jmlis.error('NOT_FOUND', '影片编号无效');
      const doc = await getDoc(this, '/watch', { v: id });
      const tokenEl = doc.selectFirst('input[name="_token"]');
      const csrfToken = tokenEl ? String(tokenEl.attr('value') || '').trim() : '';

      if (actionType === 'subscribe') {
        const form = doc.selectFirst('form[action*="subscribe"], #video-subscribe-form');
        if (!form) {
          throw Jmlis.error('UNSUPPORTED', '当前页面不支持订阅操作');
        }
        const actionUrl = safeHttps(form.attr('action') || '');
        if (!actionUrl) {
          throw Jmlis.error('UNSUPPORTED', '订阅表单地址无效');
        }
        try {
          if (new URL(actionUrl).origin !== BASE) {
            throw Jmlis.error('UNSUPPORTED', '订阅表单域名不受信任');
          }
        } catch (err) {
          if (err && err.code) throw err;
          throw Jmlis.error('UNSUPPORTED', '订阅表单地址无效');
        }
        const payload = {};
        for (const input of form.select('input[name]')) {
          const name = String(input.attr('name') || '').trim();
          if (!name) continue;
          payload[name] = String(input.attr('value') || '');
        }
        const subUserId = String(payload['subscribe-user-id'] || '').trim();
        if (!subUserId) {
          throw Jmlis.error('LOGIN_REQUIRED', '请先登录 Hanime1 账号');
        }
        const wantSub = Boolean(req.value);
        const formToken = String(payload._token || csrfToken || '').trim();
        if (formToken) payload._token = formToken;
        payload['subscribe-status'] = wantSub ? '' : '1';
        const subHeaders = {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Referer': `${BASE}/watch?v=${id}`,
        };
        if (formToken) subHeaders['X-CSRF-TOKEN'] = formToken;
        const subRes = await this.http.post(actionUrl, {
          headers: subHeaders,
          body: Jmlis.url.buildQuery(payload),
          timeout: 15000,
        });
        if (subRes.status === 403 && isChallengeHtml(subRes.body)) {
          throw Jmlis.error('CLOUDFLARE', '需要完成 Cloudflare 安全验证');
        }
        if (subRes.status === 401 || /\/login(?:[?#]|$)/i.test(String(subRes.url || ''))) {
          throw Jmlis.error('LOGIN_REQUIRED', '登录已过期，请重新登录 Hanime1 账号');
        }
        if (subRes.status < 200 || subRes.status >= 300) {
          throw Jmlis.error('HTTP', `操作失败 (HTTP ${subRes.status})`, { statusCode: subRes.status });
        }
        return { ok: true, subscribed: wantSub, favorited: wantSub };
      }

      const userEl = doc.selectFirst('input[name="like-user-id"]');
      const userId = userEl ? String(userEl.attr('value') || '').trim() : '';
      if (!userId) {
        throw Jmlis.error('LOGIN_REQUIRED', '请先登录 Hanime1 账号');
      }
      const folder = req.folder != null ? String(req.folder).trim() : '';
      const wantFav = Boolean(req.value);
      const headers = {
        'Content-Type': 'application/x-www-form-urlencoded',
        'Referer': `${BASE}/watch?v=${id}`,
      };
      if (csrfToken) headers['X-CSRF-TOKEN'] = csrfToken;

      let res;
      if (folder && folder !== 'LL') {
        const body = Jmlis.url.buildQuery({
          _token: csrfToken,
          input_id: folder,
          video_id: id,
          is_checked: wantFav ? 'true' : 'false',
          user_id: userId,
        });
        res = await this.http.post(`${BASE}/save`, { headers, body, timeout: 15000 });
      } else {
        // Hanime1 /like expects like-status='' to add and '1' to remove.
        const body = Jmlis.url.buildQuery({
          'like-foreign-id': id,
          'like-status': wantFav ? '' : '1',
          '_token': csrfToken,
          'like-user-id': userId,
          'like-is-positive': '1',
        });
        res = await this.http.post(`${BASE}/like`, { headers, body, timeout: 15000 });
      }
      if (res.status === 403 && isChallengeHtml(res.body)) {
        throw Jmlis.error('CLOUDFLARE', '需要完成 Cloudflare 安全验证');
      }
      if (res.status === 401 || /\/login(?:[?#]|$)/i.test(String(res.url || ''))) {
        throw Jmlis.error('LOGIN_REQUIRED', '登录已过期，请重新登录 Hanime1 账号');
      }
      if (res.status < 200 || res.status >= 300) {
        throw Jmlis.error('HTTP', `操作失败 (HTTP ${res.status})`, { statusCode: res.status });
      }
      return { ok: true, favorited: wantFav };
    },
  });
})();
