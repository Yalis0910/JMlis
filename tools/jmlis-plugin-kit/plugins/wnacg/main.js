(() => {
  const ORIGINS = [
    'https://www.wn001.cfd',
    'https://www.wn002.cfd',
    'https://www.wn10.cfd',
    'https://www.wnacg.com',
    'https://www.wnacg.ru',
  ];
  const LOGIN_ORIGIN = 'https://www.wnacg.com';
  const PUBLISH_PAGES = ['https://wnacg01.link/', 'https://wnacg02.link/'];
  const CATEGORIES = [
    { value: '5', label: '同人志' },
    { value: '1', label: '同人志（汉化）' },
    { value: '12', label: '同人志（日文）' },
    { value: '16', label: '同人志（英文）' },
    { value: '6', label: '单行本' },
    { value: '9', label: '单行本（汉化）' },
    { value: '13', label: '单行本（日文）' },
    { value: '17', label: '单行本（英文）' },
    { value: '7', label: '短篇' },
    { value: '10', label: '短篇（汉化）' },
    { value: '14', label: '短篇（日文）' },
    { value: '18', label: '短篇（英文）' },
    { value: '19', label: '韩漫' },
    { value: '38', label: '韩漫合集' },
    { value: '2', label: 'CG画集' },
    { value: '37', label: 'AI图集' },
    { value: '22', label: '3D漫画' },
    { value: '3', label: 'Cosplay' },
  ];
  const CATEGORY_MAP = Object.fromEntries(CATEGORIES.map((c) => [c.value, c.label]));
  const PERIODS = ['day', 'week', 'month', 'year'];
  const SORTS = ['create_time_DESC', 'heat_day_DESC', 'heat_week_DESC', 'heat_month_DESC', 'heat_year_DESC'];

  function idOf(value) {
    const id = String(value || '').trim();
    if (!/^\d{1,9}$/.test(id)) throw Jmlis.error('NOT_FOUND', '内容不存在');
    return id;
  }

  const ALLOWED_ORIGIN_HOSTS = new Set([
    'wnacg.com',
    'wnacg.ru',
    'wn001.cfd',
    'wn002.cfd',
    'wn10.cfd',
  ]);

  function isDeclaredOrigin(urlStr) {
    try {
      const host = new URL(String(urlStr || '')).hostname.toLowerCase();
      for (const d of ALLOWED_ORIGIN_HOSTS) {
        if (host === d || host.endsWith('.' + d)) return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  function originOf(value) {
    try {
      const u = new URL(String(value || ''));
      if (u.protocol !== 'https:' && u.protocol !== 'http:') return null;
      if (!/^(?:www\.)?(?:wn\d+\.cfd|wnacg\.(?:com|ru))$/.test(u.hostname)) return null;
      if (u.port || u.username || u.password) return null;
      const normalized = `https://${u.hostname}`;
      return isDeclaredOrigin(normalized) ? normalized : null;
    } catch (_) {
      return null;
    }
  }

  function imageUrl(value, origin) {
    const raw = String(value || '').trim();
    if (!raw) return '';
    try {
      const u = new URL(raw, origin);
      if (u.protocol !== 'https:' && u.protocol !== 'http:') return '';
      u.protocol = 'https:';
      return u.href;
    } catch (_) {
      return '';
    }
  }

  function languageOf(category) {
    if (/漢化|汉化/.test(category)) return 'chinese';
    if (/日語|日文/.test(category)) return 'japanese';
    if (/English|英文/i.test(category)) return 'english';
    return '';
  }

  function pageNumberFromUrl(rawUrl) {
    try {
      const u = new URL(rawUrl, 'https://www.wnacg.com');
      const m = u.pathname.match(/-page-(\d+)/);
      if (m) return Number(m[1]) || 1;
      const p = u.searchParams.get('p') || u.searchParams.get('page');
      return p ? (Number(p) || 1) : 1;
    } catch (_) {
      return 1;
    }
  }

  function pageInfo(doc, origin, page) {
    for (const a of doc.select('.paginator a[href]')) {
      const href = a.attr('href');
      if (!href) continue;
      try {
        const next = new URL(href, origin);
        if (pageNumberFromUrl(next.href) === page + 1 && originOf(next.href)) {
          return { hasNext: true, cursor: next.pathname + next.search };
        }
      } catch (_) {}
    }
    return { hasNext: false, cursor: '' };
  }

  function parseList(doc, origin, page) {
    const seen = new Set();
    const items = [];
    for (const card of doc.select('.gallary_item')) {
      const link = card.selectFirst('.title a[href]');
      if (!link) continue;
      const m = (link.attr('href') || '').match(/\/photos-index-aid-(\d+)\.html/);
      if (!m) continue;
      const id = m[1];
      if (seen.has(id)) continue;
      seen.add(id);

      const img = card.selectFirst('.pic_box img');
      const rawCover = img ? (img.attr('data-original') || img.attr('src')) : '';
      const infoEl = card.selectFirst('.info_col');
      const infoText = infoEl ? infoEl.text() : '';
      const pagesMatch = infoText.match(/(\d+)\s*[張张][圖图]片/);
      const dateMatch = infoText.match(/\d{4}-\d{2}-\d{2}/);
      const picBox = card.selectFirst('.pic_box');
      const cateMatch = picBox ? (picBox.attr('class') || '').match(/\bcate-(\d+)\b/) : null;
      const category = cateMatch ? (CATEGORY_MAP[cateMatch[1]] || '') : '';
      const badgeEl = card.selectFirst('.sr_ctag');

      items.push({
        id,
        title: Jmlis.utils.collapseWhitespace(link.text()),
        cover: imageUrl(rawCover, origin),
        pages: pagesMatch ? Number(pagesMatch[1]) : undefined,
        uploaded: dateMatch ? dateMatch[0] : '',
        category,
        language: languageOf(category),
        badge: badgeEl ? badgeEl.text() : '',
      });
    }
    const pi = pageInfo(doc, origin, page);
    return { items, page, hasNext: pi.hasNext, cursor: pi.cursor || undefined };
  }

  function extractInitData(body) {
    const match = /\bmReader\.initData\(\s*\{/.exec(body);
    if (!match) throw Jmlis.error('PARSE', '站点返回了无效结果');
    const start = body.indexOf('{', match.index);
    let depth = 0;
    let inStr = false;
    let esc = false;
    let end = -1;
    for (let i = start; i < body.length; i++) {
      const c = body[i];
      if (inStr) {
        if (esc) esc = false;
        else if (c === '\\') esc = true;
        else if (c === '"') inStr = false;
        continue;
      }
      if (c === '"') { inStr = true; continue; }
      if (c === '{') depth++;
      else if (c === '}') {
        depth--;
        if (depth === 0) { end = i + 1; break; }
      }
    }
    if (end < 0) throw Jmlis.error('PARSE', '站点返回了无效结果');
    const raw = body.slice(start, end)
      .replace(/"(?:[^"\\]|\\.)*"|,\s*(?=[}\]])/g, (tok) => (tok.startsWith('"') ? tok : ''));
    try {
      return JSON.parse(raw);
    } catch (_) {
      throw Jmlis.error('PARSE', '图片清单解析失败');
    }
  }

  function decodeBase64Bytes(input) {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    const clean = String(input || '')
      .replace(/-/g, '+')
      .replace(/_/g, '/')
      .replace(/[^A-Za-z0-9+/]/g, '');
    const out = [];
    let buffer = 0;
    let bits = 0;
    for (let i = 0; i < clean.length; i++) {
      buffer = (buffer << 6) | chars.indexOf(clean[i]);
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        out.push((buffer >> bits) & 255);
      }
    }
    return out;
  }

  function decodeUtf8Bytes(bytes) {
    let out = '';
    for (let i = 0; i < bytes.length;) {
      const b = bytes[i++];
      if (b < 0x80) {
        out += String.fromCharCode(b);
      } else if (b >= 0xc2 && b < 0xe0 && i < bytes.length) {
        const b2 = bytes[i];
        if ((b2 & 0xc0) !== 0x80) {
          out += '\ufffd';
          continue;
        }
        i++;
        out += String.fromCharCode(((b & 0x1f) << 6) | (b2 & 0x3f));
      } else if (b >= 0xe0 && b < 0xf0 && i + 1 < bytes.length) {
        const b2 = bytes[i];
        const b3 = bytes[i + 1];
        if ((b2 & 0xc0) !== 0x80 || (b3 & 0xc0) !== 0x80) {
          out += '\ufffd';
          continue;
        }
        const cp = ((b & 0x0f) << 12) | ((b2 & 0x3f) << 6) | (b3 & 0x3f);
        if (cp < 0x0800 || (cp >= 0xd800 && cp <= 0xdfff)) {
          out += '\ufffd';
          i += 2;
          continue;
        }
        i += 2;
        out += String.fromCharCode(cp);
      } else if (b >= 0xf0 && b < 0xf5 && i + 2 < bytes.length) {
        const b2 = bytes[i];
        const b3 = bytes[i + 1];
        const b4 = bytes[i + 2];
        if ((b2 & 0xc0) !== 0x80 || (b3 & 0xc0) !== 0x80 || (b4 & 0xc0) !== 0x80) {
          out += '\ufffd';
          continue;
        }
        let cp = ((b & 0x07) << 18) | ((b2 & 0x3f) << 12) | ((b3 & 0x3f) << 6) | (b4 & 0x3f);
        i += 3;
        if (cp < 0x10000 || cp > 0x10ffff) {
          out += '\ufffd';
          continue;
        }
        cp -= 0x10000;
        out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
      } else {
        out += '\ufffd';
      }
    }
    return out;
  }

  function fnv1a32(text) {
    let hash = 2166136261 >>> 0;
    const str = String(text || '');
    for (let i = 0; i < str.length; i++) {
      hash ^= str.charCodeAt(i);
      hash = Math.imul(hash, 16777619) >>> 0;
    }
    return hash >>> 0;
  }

  function normalizedHostname(value) {
    let host = String(value || '').toLowerCase().trim().replace(/:\d+$/, '').replace(/\.+$/, '');
    if (host.indexOf('www.') === 0) host = host.slice(4);
    return host;
  }

  function decodePagePath(encoded, key, index) {
    const bytes = decodeBase64Bytes(encoded);
    let x = (key ^ (Math.imul(index | 0, 2654435761) >>> 0)) >>> 0;
    if (x === 0) x = 0x9e3779b9;
    for (let i = 0; i < bytes.length; i++) {
      x = (x ^ ((x << 13) >>> 0)) >>> 0;
      x = (x ^ (x >>> 17)) >>> 0;
      x = (x ^ ((x << 5) >>> 0)) >>> 0;
      bytes[i] = (bytes[i] ^ (x & 255)) & 255;
    }
    return decodeUtf8Bytes(bytes);
  }

  function decodeEncryptedPages(data, origin) {
    if (!data || !Array.isArray(data.p_enc) || data.p_enc.length === 0) return [];
    if (!data.h_sig) return null;
    let hostname = '';
    try {
      hostname = normalizedHostname(new URL(origin).hostname);
    } catch (_) {
      return null;
    }
    const key = fnv1a32(hostname + '|rM9#kL2$vP7!qX4');
    const signature = (fnv1a32(hostname + '|wN5@cG8^tB3&zH6') >>> 0).toString(16).padStart(8, '0');
    if (signature !== String(data.h_sig)) return null;
    const hosts = Array.isArray(data.h_map) ? data.h_map : [];
    const base = Array.isArray(data.page_url) ? data.page_url.length : 0;
    const out = [];
    for (let j = 0; j < data.p_enc.length; j++) {
      const pair = data.p_enc[j];
      const hostIndex = Array.isArray(pair) ? (pair[0] | 0) : 0;
      const encoded = Array.isArray(pair) ? pair[1] : '';
      const path = decodePagePath(encoded, key, base + j);
      if (!path) continue;
      const full = String(hosts[hostIndex] || '') + path;
      out.push({
        url: full.replace(/^http:\/\//i, 'https://').replace(/^\/\//, 'https://'),
        index: base + j,
      });
    }
    return out;
  }

  function assertLoggedIn(body, resUrl) {
    const html = String(body || '');
    const urlStr = String(resUrl || '');
    if (
      /users-login/i.test(urlStr) ||
      /id=["']login_form["']|用戶登錄|您沒有權限|需要登錄|點擊這裡登錄|请先登录|需要登录/i.test(html)
    ) {
      throw Jmlis.error('LOGIN_REQUIRED', '请先登录绅士漫画账号');
    }
  }

  function stripHtmlText(html) {
    return String(html || '')
      .replace(/<script[\s\S]*?<\/script>/gi, '')
      .replace(/<[^>]+>/g, ' ')
      .replace(/&nbsp;/gi, ' ')
      .replace(/&amp;/gi, '&')
      .replace(/&lt;/gi, '<')
      .replace(/&gt;/gi, '>')
      .replace(/&quot;/gi, '"')
      .replace(/&#39;|&#x27;/gi, "'")
      .replace(/\s+/g, ' ')
      .trim();
  }

  function parseFavResponse(body) {
    const raw = String(body || '').trim();
    let parsed = null;
    try { parsed = JSON.parse(raw); } catch (_) {}
    if (parsed && typeof parsed === 'object') {
      return {
        ret: parsed.ret === true ? true : (parsed.ret === false ? false : null),
        message: stripHtmlText(parsed.html != null ? parsed.html : ''),
      };
    }
    const message = stripHtmlText(raw);
    return { ret: /成功/.test(message) ? true : null, message };
  }

  function favErrorFromMessage(message, fallback) {
    const text = String(message || '').trim();
    if (/需要登[錄录]|沒有權限|没有权限|登[錄录]/.test(text)) {
      return Jmlis.error('LOGIN_REQUIRED', '请先登录绅士漫画账号');
    }
    return Jmlis.error('HTTP', text || fallback);
  }

  async function parseSlideFavInfo(body) {
    const text = String(body || '');
    const info = { logged: false, fav: false, folders: [] };
    const cfgMatch = text.match(/window\.mReader\.cfg\s*=\s*\{([\s\S]*?)\}\s*;/);
    if (cfgMatch) {
      const src = cfgMatch[1];
      const loggedMatch = src.match(/\blogged\s*:\s*'?(\d+)/);
      const favMatch = src.match(/\bfav\s*:\s*'?(\d+)/);
      info.logged = Boolean(loggedMatch && Number(loggedMatch[1]) === 1);
      info.fav = info.logged && Boolean(favMatch && Number(favMatch[1]) === 1);
    }
    const seen = new Set();
    try {
      const doc = await Jmlis.html.parse(text);
      for (const el of doc.select('.rb-item[data-favcid], [data-favcid]')) {
        const id = String(el.attr('data-favcid') || '').trim();
        if (!id || seen.has(id)) continue;
        seen.add(id);
        const name = Jmlis.utils.collapseWhitespace(el.text());
        info.folders.push({ id, name: name || `收藏夹 ${id}` });
      }
    } catch (_) {}
    if (!info.folders.length) {
      const altRe = /data-favcid="([^"]+)"[^>]*>([\s\S]*?)<\/(?:div|li|a|button)>/g;
      let m;
      while ((m = altRe.exec(text))) {
        const id = String(m[1] || '').trim();
        if (!id || seen.has(id)) continue;
        seen.add(id);
        const name = stripHtmlText(m[2]);
        info.folders.push({ id, name: name || `收藏夹 ${id}` });
      }
    }
    return info;
  }

  function parseFavFoldersFromUserDoc(doc) {
    const seen = new Set();
    const folders = [];
    for (const el of doc.select('a[href*="users-users_fav-page-1-c-"], a[href*="users-users_fav"][href*="-c-"], select[name="favc_id"] option, select[name="c"] option')) {
      const href = String(el.attr('href') || '');
      let id = '';
      if (href) {
        const m = href.match(/-c-(\d+)/);
        if (m) id = m[1];
      } else {
        const val = String(el.attr('value') || '').trim();
        if (/^\d+$/.test(val)) id = val;
      }
      if (!id || id === '0' || seen.has(id)) continue;
      seen.add(id);
      const name = Jmlis.utils.collapseWhitespace(el.text());
      if (name) folders.push({ id, name });
    }
    return folders;
  }

  function maxPageFromPaginator(doc) {
    let max = 0;
    for (const a of doc.select('.paginator a[href]')) {
      const n = Number(String(a.text() || '').trim());
      if (Number.isInteger(n) && n > max) max = n;
    }
    return max > 0 ? max : null;
  }

  Jmlis.register({
    apiVersion: 1,
    key: 'wnacg',
    name: '绅士漫画',
    version: '1.1.3',
    minAppVersion: '3.0.0',
    type: 'comic',
    category: 'doujin',
    language: 'multi',
    color: '#E86F9C',
    description: '汉化漫画与图集，支持 18 分类、多话合集、自动切换线路与原站书架收藏',
    homepage: 'https://www.wnacg.com',
    domains: ['wnacg.com', 'wnacg.ru', 'wn001.cfd', 'wn002.cfd', 'wn10.cfd', 'wnacg01.link', 'wnacg02.link'],
    account: {
      type: 'cookies',
      title: '站点账号（可选，登录后可访问原站书架与收藏）',
      required: false,
      loginUrl: 'https://www.wnacg.com/users-login.html',
      cookieUrl: 'https://www.wnacg.com/',
      requiredCookies: [],
    },
    network: {
      mode: 'native',
      vpnHint: false,
      headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36',
      },
    },
    imageHeaders: { Referer: 'https://www.wnacg.com/' },
    linkPatterns: [
      '(?:^|[\\s:：（(【<])https?://(?:www\\.)?(?:wn\\d+\\.cfd|wnacg\\.(?:com|ru))/photos-(?:index|slide|list)-(?:page-\\d+-)?aid-(\\d+)(?:-sid-\\d+)?(?:-page-\\d+)?\\.html(?=$|[\\s）)】>,;，；。?#])',
      '(?:^|[\\s:：（(【<])(?:[Ww][Nn][Aa][Cc][Gg]|[Ww][Nn])\\s*[-_:：#]?\\s*(\\d{1,9})(?!\\d)',
    ],
    idPattern: '^(?:(?:[Ww][Nn][Aa][Cc][Gg]|[Ww][Nn])\\s*)?(\\d{1,9})$',
    defaultFeed: 'ranking',
    feeds: [
      { key: 'latest', label: '最新' },
      {
        key: 'ranking',
        label: '排行榜',
        options: [
          {
            key: 'period',
            label: '周期',
            default: 'week',
            options: [
              { value: 'day', label: '今日' },
              { value: 'week', label: '本周' },
              { value: 'month', label: '本月' },
              { value: 'year', label: '今年' },
            ],
          },
        ],
      },
      {
        key: 'category',
        label: '分类',
        options: [
          { key: 'category', label: '类别', default: '1', options: CATEGORIES },
        ],
      },
    ],
    searchHint: '搜索作品名、作者，或 tag:标签 / WNACG 编号',
    searchFilters: [
      {
        key: 'sort',
        label: '排序',
        default: 'create_time_DESC',
        options: [
          { value: 'create_time_DESC', label: '最新' },
          { value: 'heat_day_DESC', label: '今日热门' },
          { value: 'heat_week_DESC', label: '本周热门' },
          { value: 'heat_month_DESC', label: '本月热门' },
          { value: 'heat_year_DESC', label: '今年' },
        ],
      },
    ],

    async init() {
      const savedOrigin = originOf(await this.store.get('origin'));
      const savedList = await this.store.get('origins');
      const merged = [];
      const seen = new Set();
      for (const candidate of [savedOrigin, ...(Array.isArray(savedList) ? savedList : []), ...ORIGINS]) {
        const norm = originOf(candidate);
        if (norm && !seen.has(norm)) {
          seen.add(norm);
          merged.push(norm);
        }
      }
      this.origins = merged;
      this.pageCache = new Map();
      this.pageRequests = new Map();
    },

    async refreshOrigins() {
      if (this.originRefresh) return this.originRefresh;
      this.originRefresh = (async () => {
        try {
          for (const pub of PUBLISH_PAGES) {
            try {
              const text = await this.http.text(pub, { timeout: 4500, retries: 1 });
              const found = [];
              const re = /(?:https?:\/\/)?(?:www\.)?(?:wn\d+\.cfd|wnacg\.(?:com|ru))\b/g;
              let m;
              while ((m = re.exec(text))) {
                const norm = originOf(m[0].startsWith('http') ? m[0] : `https://${m[0]}`);
                if (norm && !found.includes(norm)) found.push(norm);
              }
              if (found.length > 0) {
                const extras = [...new Set([...found, ...(this.origins || ORIGINS)])]
                  .filter((o) => o && !ORIGINS.includes(o))
                  .slice(0, Math.max(0, 10 - ORIGINS.length));
                const next = [...new Set([...found, ...(this.origins || ORIGINS), ...ORIGINS])]
                  .filter((o) => ORIGINS.includes(o) || extras.includes(o));
                this.origins = next;
                try { await this.store.set('origins', next); } catch (_) {}
                return;
              }
            } catch (_) {}
          }
        } finally {
          this.originRefresh = null;
        }
      })();
      return this.originRefresh;
    },

    async _hasCookiesFor(origin) {
      try {
        if (!this.cookies || typeof this.cookies.get !== 'function') return true;
        const header = await this.cookies.get(origin + '/');
        return Boolean(header && String(header).trim());
      } catch (_) {
        return true;
      }
    },

    _candidateOrigins(preferLogin) {
      const base = preferLogin
        ? [LOGIN_ORIGIN, ...(this.origins || ORIGINS), ...ORIGINS]
        : [...(this.origins || ORIGINS)];
      return base.filter((origin, index, list) => origin && list.indexOf(origin) === index);
    },

    async request(path, parse, reqOpts) {
      if (!String(path).startsWith('/') || String(path).startsWith('//')) {
        throw Jmlis.error('PARSE', '站点返回了无效结果');
      }
      const options = reqOpts && typeof reqOpts === 'object' ? reqOpts : {};
      const method = String(options.method || 'get').toLowerCase();
      const isWrite = method !== 'get' && method !== 'head';
      const isAuth = Boolean(options.auth);
      const tried = new Set();
      let lastError = null;
      let loginError = null;
      let loginOriginNetError = null;
      const maxRounds = (isWrite || isAuth) ? 1 : 2;
      for (let round = 0; round < maxRounds; round++) {
        const snapshot = this._candidateOrigins(isAuth);
        for (const origin of snapshot) {
          if (tried.has(origin)) continue;
          tried.add(origin);
          if (isAuth && !(await this._hasCookiesFor(origin))) continue;
          try {
            const headers = Object.assign({ Referer: origin + '/' }, options.headers || {});
            const httpOpts = {
              timeout: isWrite ? 12000 : 5500,
              retries: 1,
              headers,
            };
            if (options.body !== undefined) httpOpts.body = options.body;
            const res = await this.http[method](origin + path, httpOpts);
            this.http.ensureOk(res);
            if (!originOf(res.url || origin)) {
              throw Jmlis.error('PARSE', '镜像跳转异常');
            }
            const value = await parse(String(res.body || ''), origin, res.url || origin);
            this.origins = [origin, ...(this.origins || ORIGINS).filter((o) => o !== origin)];
            try { await this.store.set('origin', origin); } catch (_) {}
            return value;
          } catch (err) {
            if (err && (err.code === 'NOT_FOUND' || err.code === 'BLOCKED' || err.code === 'CLOUDFLARE' || err.code === 'CONFIRM_REQUIRED')) {
              throw err;
            }
            if (err && err.code === 'LOGIN_REQUIRED') {
              if (!isAuth) throw err;
              loginError = err;
              continue;
            }
            if (isAuth && origin === LOGIN_ORIGIN) {
              loginOriginNetError = err;
            }
            lastError = err;
            if (isWrite) throw err;
          }
        }
        if (round === 0 && !isWrite && !isAuth) await this.refreshOrigins();
      }
      if (isAuth && loginOriginNetError) throw loginOriginNetError;
      if (loginError) throw loginError;
      if (isAuth && !lastError) {
        throw Jmlis.error('LOGIN_REQUIRED', '请先登录绅士漫画账号');
      }
      throw lastError || Jmlis.error('NETWORK', '全部镜像节点不可用');
    },

    async document(path) {
      return this.request(path, async (body, origin) => {
        const doc = await Jmlis.html.parse(body);
        const detailMatch = String(path).match(/^\/photos-index-.*?aid-(\d+)/);
        if (detailMatch) {
          const aid = detailMatch[1];
          const heading = doc.selectFirst('.userwrap h2');
          const labels = doc.select('.uwconn label').map((el) => el.text()).join(' ');
          if (!heading || !new RegExp(`\\bwnacg${aid}(?!\\d)`, 'i').test(labels)) {
            throw Jmlis.error('NOT_FOUND', '内容不存在');
          }
        }
        if (!doc.selectFirst('.gallary_wrap') && !doc.selectFirst('.userwrap') && !doc.selectFirst('.sr_compact')) {
          throw Jmlis.error('PARSE', '站点返回了无效结果');
        }
        return { doc, origin };
      });
    },

    async feed(feedKey, req = {}) {
      const page = Math.max(1, Number(req.page) || 1);
      const options = req.options || {};
      let path;
      if (req.cursor && page > 1) {
        path = String(req.cursor);
      } else if (feedKey === 'ranking') {
        const period = PERIODS.includes(options.period) ? options.period : 'week';
        path = `/albums-favorite_ranking-page-${page}-type-${period}.html`;
      } else if (feedKey === 'category') {
        const cat = CATEGORY_MAP[options.category] ? options.category : '1';
        path = page === 1 ? `/albums-index-cate-${cat}.html` : `/albums-index-page-${page}-cate-${cat}.html`;
      } else {
        path = page === 1 ? '/albums.html' : `/albums-index-page-${page}.html`;
      }
      const { doc, origin } = await this.document(path);
      return parseList(doc, origin, page);
    },

    async search(req = {}) {
      const query = String(req.keyword || '').trim();
      const page = Math.max(1, Number(req.page) || 1);
      if (!query) return this.feed('latest', { page, cursor: req.cursor });
      const sort = SORTS.includes((req.filters || {}).sort) ? req.filters.sort : 'create_time_DESC';
      let path;
      if (req.cursor && page > 1) {
        path = String(req.cursor);
      } else {
        const terms = query.split(/\s+/).filter(Boolean);
        if (terms.length > 1 && terms.every((t) => /^tag:[^\s,"，]+$/iu.test(t))) {
          const tags = terms.map((t) => t.slice(4)).join(',');
          path = `/search/index.php?q=*&f=_all&s=${sort}&syn=yes&tag=${encodeURIComponent(tags)}&p=${page}`;
        } else if (/^tag:/i.test(query)) {
          const tag = query.slice(4).trim().replace(/^"(.*)"$/, '$1');
          if (!tag) return { items: [], page, hasNext: false };
          path = `/albums-index-page-${page}-tag-${encodeURIComponent(tag)}.html`;
        } else {
          path = `/search/?q=${encodeURIComponent(query)}&f=_all&s=${sort}&syn=yes&p=${page}`;
        }
      }
      const { doc, origin } = await this.document(path);
      return parseList(doc, origin, page);
    },

    async detail(value) {
      const id = idOf(value);
      let current = await this.document(`/photos-index-aid-${id}.html?order=asc&mode=list`);
      const { doc, origin } = current;
      const heading = doc.selectFirst('.userwrap h2');
      const labels = doc.select('.uwconn label').map((el) => el.text());
      const categoryLabel = labels.find((l) => l.startsWith('分類：')) || '';
      const category = categoryLabel.replace(/^分類：/, '').trim();
      const joinedLabels = labels.join(' ');
      const pagesMatch = joinedLabels.match(/頁數：(\d+)/);
      const totalChMatch = joinedLabels.match(/章節：(\d+)/);
      const totalChapters = totalChMatch ? Number(totalChMatch[1]) : 0;

      let chapters = null;
      if (doc.selectFirst('#sr_pub')) {
        const collected = new Map();
        const visited = new Set();
        let page = 1;
        while (true) {
          const before = collected.size;
          for (const a of current.doc.select('a[data-chid]')) {
            const chId = idOf(a.attr('data-chid'));
            collected.set(chId, { id: chId, title: a.text() });
          }
          if (collected.size === before) throw Jmlis.error('PARSE', '章节目录解析异常');
          const pi = pageInfo(current.doc, current.origin, page);
          if (!pi.hasNext || !pi.cursor) break;
          if (visited.has(pi.cursor)) throw Jmlis.error('PARSE', '章节翻页循环');
          visited.add(pi.cursor);
          const nextUrl = new URL(pi.cursor, current.origin);
          nextUrl.searchParams.set('order', 'asc');
          nextUrl.searchParams.set('mode', 'list');
          current = await this.document(nextUrl.pathname + nextUrl.search);
          page++;
        }
        chapters = [...collected.values()];
        if (totalChapters > 0 && chapters.length !== totalChapters) {
          throw Jmlis.error('PARSE', '章节数量不一致');
        }
      }

      const tagEls = doc.select('.addtags a.tagshow[href]');
      const tags = tagEls.length
        ? [{
            namespace: 'tag',
            label: '标签',
            tags: tagEls.map((a) => {
              const name = a.text();
              const kw = `tag:${name}`;
              return { name, keyword: kw, searchTerm: /^[^\s,"，]+$/u.test(name) ? kw : undefined };
            }),
          }]
        : [];

      const coverEl = doc.selectFirst('.uwthumb img');
      const descEl = doc.selectFirst('.uwconn p');
      const uploaderEl = doc.selectFirst('.uwuinfo a[href*="albums-user"]');

      let isFavorited = null;
      let favoriteFolderId = null;
      try {
        let authOrigin = null;
        for (const candidate of this._candidateOrigins(true)) {
          if (await this._hasCookiesFor(candidate)) {
            authOrigin = candidate;
            break;
          }
        }
        if (authOrigin) {
          const slideRes = await this.http.get(`${authOrigin}/photos-slide-aid-${id}.html`, {
            timeout: 3500,
            retries: 1,
            headers: { Referer: `${authOrigin}/photos-index-aid-${id}.html` },
          });
          if (slideRes && slideRes.status >= 200 && slideRes.status < 300) {
            const info = await parseSlideFavInfo(String(slideRes.body || ''));
            if (info.logged === true) {
              isFavorited = info.fav;
              if (info.fav && info.folders.length === 1) {
                favoriteFolderId = info.folders[0].id;
              }
            }
          }
        }
      } catch (_) {}

      return {
        id,
        title: heading ? heading.text() : id,
        url: `${origin}/photos-index-aid-${id}.html`,
        cover: coverEl ? imageUrl(coverEl.attr('src'), origin) : '',
        category,
        language: languageOf(category),
        pages: pagesMatch ? Number(pagesMatch[1]) : undefined,
        chapters,
        singleChapterId: chapters ? null : id,
        authors: [],
        description: descEl ? descEl.text().replace(/^簡介：/, '').trim() : '',
        uploader: uploaderEl ? uploaderEl.text() : '',
        tags,
        isFavorited,
        favoriteFolderId,
      };
    },

    async imagePages(value, refresh = false) {
      const id = idOf(value);
      this.pageCache = this.pageCache || new Map();
      this.pageRequests = this.pageRequests || new Map();
      const cached = this.pageCache.get(id);
      if (!refresh && cached && Date.now() - cached.at < 5 * 60 * 1000) {
        return cached.pages;
      }
      if (!refresh && this.pageRequests.has(id)) return this.pageRequests.get(id);
      const task = (async () => {
        const pages = await this.request(`/photos-item-aid-${id}.html`, async (body, origin, resUrl) => {
          const effectiveOrigin = originOf(resUrl) || origin;
          const data = extractInitData(body);
          const rawPages = Array.isArray(data.page_url) ? data.page_url : [];
          const entries = rawPages.map((rawUrl, index) => ({ url: rawUrl, index }));
          const extra = decodeEncryptedPages(data, effectiveOrigin);
          if (extra === null) throw Jmlis.error('PARSE', '图片清单校验失败');
          for (const item of extra) entries.push(item);
          if (entries.length === 0) {
            throw Jmlis.error('NOT_FOUND', '内容不存在');
          }
          return entries.map((item) => {
            const url = imageUrl(item.url, effectiveOrigin);
            if (!url) throw Jmlis.error('PARSE', '无效的图片地址');
            const size = data.page_size && data.page_size[item.index];
            return {
              url,
              headers: { Referer: effectiveOrigin + '/' },
              width: Number(size && size[0]) || undefined,
              height: Number(size && size[1]) || undefined,
              cacheKey: `wnacg:${id}:${item.index}`,
            };
          });
        });
        this.pageCache.set(id, { at: Date.now(), pages });
        if (this.pageCache.size > 8) {
          this.pageCache.delete(this.pageCache.keys().next().value);
        }
        return pages;
      })();
      this.pageRequests.set(id, task);
      try {
        return await task;
      } finally {
        if (this.pageRequests.get(id) === task) {
          this.pageRequests.delete(id);
        }
      }
    },

    async chapter(workId, chapterId) {
      const aid = idOf(chapterId || workId);
      const pages = await this.imagePages(aid, false);
      return {
        pages: pages.map((p, index) => ({
          token: String(index),
          width: p.width,
          height: p.height,
          cacheKey: p.cacheKey,
        })),
      };
    },

    async resolveImage(req = {}) {
      const pageIdx = Number(req.token !== undefined ? req.token : req.index);
      if (!Number.isInteger(pageIdx) || pageIdx < 0) {
        throw Jmlis.error('NOT_FOUND', '内容不存在');
      }
      const pages = await this.imagePages(req.chapterId || req.workId, Number(req.retry) > 0);
      if (pageIdx >= pages.length) throw Jmlis.error('NOT_FOUND', '内容不存在');
      return pages[pageIdx];
    },

    async comments(value, req = {}) {
      const id = idOf(value);
      const page = Math.max(1, Math.floor(Number(req.page) || 1));
      if (req.parentId) throw Jmlis.error('UNSUPPORTED', '此内容暂不支持评论');
      const sort = req.sort === 'new' ? 'new' : 'hot';
      return this.request(`/?ctl=comment&act=frag&aid=${id}&sort=${sort}&page=${page}`, async (body) => {
        const doc = await Jmlis.html.parse(body);
        const rows = doc.select('.plItem');
        if (!rows.length && !doc.selectFirst('.plEmpty')) {
          throw Jmlis.error('PARSE', '评论数据无效');
        }
        const items = [];
        for (const row of rows) {
          const cid = row.attr('data-id');
          const textEl = row.selectFirst('.plText');
          if (!/^\d+$/.test(cid) || !textEl) throw Jmlis.error('PARSE', '评论数据无效');
          const nameEl = row.selectFirst('.plName');
          const timeEl = row.selectFirst('.plTime');
          const upEl = row.selectFirst('.plUp i');
          const replyEls = row.select('.plReplies .plRe');
          const replies = replyEls.map((re) => ({
            id: re.attr('data-id') || '',
            author: { name: (re.selectFirst('.plName') || { text: () => '' }).text() },
            body: (re.selectFirst('.plText') || { text: () => '' }).text(),
            date: (re.selectFirst('.plTime') || { text: () => '' }).text(),
            likes: 0,
            replies: [],
          }));
          items.push({
            id: cid,
            author: { name: nameEl ? nameEl.text() : '' },
            body: textEl.text(),
            date: timeEl ? timeEl.text() : '',
            likes: upEl ? (Number(upEl.text()) || 0) : 0,
            replies,
          });
        }
        return { items, hasNext: rows.length === 10 };
      });
    },

    async checkAccount() {
      const candidates = this._candidateOrigins(true);
      const started = Date.now();
      let lastError = null;
      let sawGuest = false;
      let checkedAny = false;
      for (const origin of candidates) {
        if (Date.now() - started > 10000) break;
        if (!(await this._hasCookiesFor(origin))) continue;
        checkedAny = true;
        try {
          const res = await this.http.get(origin + '/users-users_fav.html', {
            timeout: 3500,
            retries: 1,
            headers: { Referer: origin + '/' },
          });
          this.http.ensureOk(res);
          const resUrl = res.url || origin;
          if (!originOf(resUrl)) throw Jmlis.error('PARSE', '镜像跳转异常');
          const body = String(res.body || '');
          assertLoggedIn(body, resUrl);
          const doc = await Jmlis.html.parse(body);
          const nameEl = doc.selectFirst('.user_name, #settings_person a[href*="users"]');
          const authMarker = nameEl || doc.selectFirst('a[href*="logout"], #settings_person, div.asTB, .u_menu');
          if (!authMarker) throw Jmlis.error('PARSE', '无法确认登录状态');
          const username = nameEl ? Jmlis.utils.collapseWhitespace(nameEl.text()) : '';
          this.origins = [origin, ...(this.origins || ORIGINS).filter((o) => o !== origin)];
          try { await this.store.set('origin', origin); } catch (_) {}
          return { loggedIn: true, username: username || '已登录' };
        } catch (err) {
          if (err && err.code === 'LOGIN_REQUIRED') {
            sawGuest = true;
            continue;
          }
          lastError = err;
        }
      }
      if (!checkedAny) return { loggedIn: false };
      if (lastError && !sawGuest) throw lastError;
      return { loggedIn: false };
    },

    async favoriteFolders() {
      const candidates = this._candidateOrigins(true);
      const started = Date.now();
      let lastError = null;
      let loginError = null;
      let loginOriginNetError = null;
      let checkedAny = false;
      for (const origin of candidates) {
        if (Date.now() - started > 10000) break;
        if (!(await this._hasCookiesFor(origin))) continue;
        checkedAny = true;
        try {
          const favRes = await this.http.get(`${origin}/users-users_fav.html`, {
            timeout: 4500,
            retries: 1,
            headers: { Referer: `${origin}/` },
          });
          this.http.ensureOk(favRes);
          const favUrl = favRes.url || origin;
          if (!originOf(favUrl)) throw Jmlis.error('PARSE', '镜像跳转异常');
          const favBody = String(favRes.body || '');
          assertLoggedIn(favBody, favUrl);
          const favDoc = await Jmlis.html.parse(favBody);
          let folders = parseFavFoldersFromUserDoc(favDoc);
          if (!folders.length && Date.now() - started <= 10000) {
            try {
              const res = await this.http.get(`${origin}/photos-slide-aid-210814.html`, {
                timeout: 4500,
                retries: 1,
                headers: { Referer: `${origin}/` },
              });
              this.http.ensureOk(res);
              const slideUrl = res.url || origin;
              if (!originOf(slideUrl)) throw Jmlis.error('PARSE', '镜像跳转异常');
              const info = await parseSlideFavInfo(String(res.body || ''));
              if (info.logged) folders = info.folders;
            } catch (_) {}
          }
          this.origins = [origin, ...(this.origins || ORIGINS).filter((o) => o !== origin)];
          try { await this.store.set('origin', origin); } catch (_) {}
          return folders;
        } catch (err) {
          if (err && err.code === 'LOGIN_REQUIRED') {
            loginError = err;
            continue;
          }
          if (origin === LOGIN_ORIGIN) {
            loginOriginNetError = err;
          }
          lastError = err;
        }
      }
      if (loginOriginNetError) throw loginOriginNetError;
      if (loginError) throw loginError;
      if (lastError) throw lastError;
      if (!checkedAny) throw Jmlis.error('LOGIN_REQUIRED', '请先登录绅士漫画账号');
      return [];
    },

    async favorites(req = {}) {
      const page = Math.max(1, Math.floor(Number(req && req.page) || 1));
      const folder = req && req.folder != null ? String(req.folder).trim() : '';
      const path = `/users-users_fav-page-${page}-c-${encodeURIComponent(folder || '0')}.html`;
      return this.request(path, async (body, origin, resUrl) => {
        assertLoggedIn(body, resUrl);
        const doc = await Jmlis.html.parse(body);
        const items = [];
        for (const card of doc.select('div.asTB')) {
          const link = card.selectFirst('p.l_title a[href]');
          if (!link) continue;
          const m = String(link.attr('href') || '').match(/-aid-(\d+)/);
          if (!m) continue;
          const aid = m[1];
          const img = card.selectFirst('div.thumb img');
          const rawCover = img ? (img.attr('data-original') || img.attr('src')) : '';
          const timeEl = card.selectFirst('p.l_catg span');
          const uploaded = timeEl
            ? Jmlis.utils.collapseWhitespace(timeEl.text().replace(/創建時間[：:]|创建时间[：:]/, ''))
            : '';
          items.push({
            id: aid,
            title: Jmlis.utils.collapseWhitespace(link.text()),
            cover: imageUrl(rawCover, origin),
            uploaded,
          });
        }
        const maxPage = maxPageFromPaginator(doc);
        const totalPages = maxPage ? Math.max(maxPage, page) : null;
        const pi = pageInfo(doc, origin, page);
        const out = {
          items,
          page,
          hasNext: pi.hasNext || (totalPages !== null && page < totalPages),
        };
        if (totalPages) out.totalPages = totalPages;
        return out;
      }, { auth: true });
    },

    async interaction(workId, req = {}) {
      if (!req || req.type !== 'favorite') {
        throw Jmlis.error('UNSUPPORTED', '暂不支持该互动操作');
      }
      const aid = idOf(workId);
      if (req.value === true) {
        let favcId = req.folder != null ? String(req.folder).trim() : '';
        if (!favcId) {
          const folders = await this.favoriteFolders();
          if (!folders.length) {
            return {
              ok: false,
              message: '原站没有可用书架，请先在绅士漫画原站创建一个书架后再收藏',
            };
          }
          favcId = folders[0].id;
        }
        return this.request(
          `/users-save_fav-id-${aid}.html`,
          async (body, origin, resUrl) => {
            assertLoggedIn(body, resUrl);
            const out = parseFavResponse(body);
            if (out.ret === true) {
              return { ok: true, favorited: true };
            }
            if (out.ret === false) throw favErrorFromMessage(out.message, '加入原站书架失败');
            if (/需要登[錄录]|沒有權限|没有权限|登[錄录]/.test(out.message || '')) {
              throw Jmlis.error('LOGIN_REQUIRED', '请先登录绅士漫画账号');
            }
            throw Jmlis.error('PARSE', out.message || '站点返回了无效结果');
          },
          {
            method: 'post',
            auth: true,
            headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
            body: `favc_id=${encodeURIComponent(favcId)}`,
          }
        );
      }

      return this.request(
        `/users-fav_del-aid-${aid}.html?ajax=true`,
        async (body, origin, resUrl) => {
          assertLoggedIn(body, resUrl);
          const out = parseFavResponse(body);
          if (out.ret === true) {
            return { ok: true, favorited: false };
          }
          throw favErrorFromMessage(out.message, '取消原站收藏失败');
        },
        { auth: true }
      );
    },
  });
})();
