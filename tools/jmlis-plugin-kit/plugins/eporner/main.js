(() => {
  const BASE = 'https://www.eporner.com';
  const API = `${BASE}/api/v2/video`;
  const ID_RE = /^[A-Za-z0-9]{1,32}$/;
  const SORTS = ['top-weekly', 'top-rated', 'latest', 'most-popular'];

  function validId(value) {
    const id = String(value || '').trim();
    if (!ID_RE.test(id)) throw Jmlis.error('NOT_FOUND', '视频编号无效');
    return id;
  }

  function safeHttps(raw) {
    const u = Jmlis.url.parse(String(raw || '').trim(), BASE);
    return u && u.protocol === 'https:' ? u.href : '';
  }

  async function apiGet(ctx, path, params = {}) {
    const res = await ctx.http.get(`${API}${path}`, {
      timeout: 30000,
      params: { ...params, format: 'json' },
    });
    if (res.status < 200 || res.status >= 300) {
      throw Jmlis.error('HTTP', `Eporner 请求失败 (HTTP ${res.status})`, { statusCode: res.status });
    }
    try {
      return JSON.parse(String(res.body || ''));
    } catch (_) {
      throw Jmlis.error('PARSE', 'Eporner 返回的数据无效');
    }
  }

  function toItem(v) {
    if (!v || !ID_RE.test(String(v.id || ''))) return null;
    const title = String(v.title || '').trim();
    if (!title) return null;
    const thumb = v.default_thumb && v.default_thumb.src ? v.default_thumb.src : v.thumb;
    return {
      id: String(v.id),
      title,
      cover: safeHttps(thumb),
      duration: String(v.length_min || ''),
      mediaKind: 'video',
    };
  }

  async function listing(ctx, req = {}, keyword = undefined) {
    const page = Math.max(1, Number(req.page) || 1);
    const rawSort = (req.options && req.options.sort) || (req.filters && req.filters.sort) || 'top-weekly';
    const sort = SORTS.includes(rawSort) ? rawSort : 'top-weekly';
    const query = keyword === undefined ? 'all' : String(keyword).trim().slice(0, 100);
    const data = await apiGet(ctx, '/search/', {
      query,
      per_page: 20,
      page,
      order: sort,
    });
    const rows = Array.isArray(data && data.videos) ? data.videos : [];
    const items = rows.map(toItem).filter(Boolean);
    const totalPages = Number(data && data.total_pages) || (Number(data && data.total_count) ? Math.ceil(Number(data.total_count) / 20) : 0);
    return {
      items,
      page,
      hasNext: totalPages > 0 ? page < totalPages : rows.length >= 20,
    };
  }

  function transformHash(hex32) {
    let out = '';
    for (let i = 0; i < 32; i += 8) {
      out += parseInt(hex32.slice(i, i + 8), 16).toString(36);
    }
    return out;
  }

  Jmlis.register({
    apiVersion: 1,
    key: 'eporner',
    name: 'Eporner',
    version: '1.0.0',
    minAppVersion: '3.0.0',
    type: 'video',
    category: 'adult',
    language: 'en',
    color: '#E84B39',
    description: '公开目录 API 视频源，支持搜索与多清晰度 MP4 在线播放',
    homepage: BASE,
    domains: ['eporner.com', 'www.eporner.com'],
    network: { mode: 'native', vpnHint: true },
    imageHeaders: { Referer: `${BASE}/` },
    idPattern: '^[A-Za-z0-9]{1,32}$',
    defaultFeed: 'recommended',
    feeds: [
      {
        key: 'recommended',
        label: '推荐',
        options: [
          {
            key: 'sort',
            label: '排序',
            default: 'top-weekly',
            options: [
              { value: 'top-weekly', label: '本周热门' },
              { value: 'top-rated', label: '最高评分' },
              { value: 'latest', label: '最新' },
              { value: 'most-popular', label: '最多观看' },
            ],
          },
        ],
      },
    ],
    searchHint: '搜索视频关键词',
    searchFilters: [
      {
        key: 'sort',
        label: '排序',
        default: 'top-weekly',
        options: [
          { value: 'top-weekly', label: '本周热门' },
          { value: 'top-rated', label: '最高评分' },
          { value: 'latest', label: '最新' },
          { value: 'most-popular', label: '最多观看' },
        ],
      },
    ],

    async feed(feedKey, req = {}) {
      if (feedKey !== 'recommended') throw Jmlis.error('CONFIG', '未知推荐列表');
      return listing(this, req, undefined);
    },

    async search(req = {}) {
      const kw = String(req.keyword || '').trim();
      if (!kw) return { items: [], page: Math.max(1, Number(req.page) || 1), hasNext: false };
      return listing(this, req, kw);
    },

    async detail(value) {
      const id = validId(value);
      const data = await apiGet(this, '/id/', { id });
      const v = (data && data.video) || data;
      const item = toItem(v);
      if (!item) throw Jmlis.error('NOT_FOUND', '视频不存在');
      const kw = String(v.keywords || '');
      const tags = kw
        ? kw.split(',').map((t) => t.trim()).filter(Boolean).map((name) => ({ name, keyword: name }))
        : [];
      return {
        ...item,
        url: safeHttps(v.url) || `${BASE}/video-${id}/`,
        description: String(v.title || ''),
        authors: [],
        chapters: null,
        singleChapterId: id,
        tags,
      };
    },

    async videos(value) {
      const id = validId(value);
      const data = await apiGet(this, '/id/', { id });
      const v = (data && data.video) || data;
      let hash = v && typeof v.hash === 'string' && /^[a-f0-9]{32}$/i.test(v.hash) ? v.hash : '';
      if (!hash) {
        const pageUrl = safeHttps(v && v.url) || `${BASE}/video-${id}/`;
        const html = await this.http.text(pageUrl);
        const m = html.match(/EP\.video\.player\.hash\s*=\s*['"]([a-f0-9]{32})['"]/i);
        if (m) hash = m[1];
      }
      if (!hash) throw Jmlis.error('UNSUPPORTED', '此视频没有可用的 MP4 源');

      const mediaRes = await this.http.get(`${BASE}/xhr/video/${id}`, {
        params: {
          hash: transformHash(hash.toLowerCase()),
          device: 'generic',
          domain: 'www.eporner.com',
          fallback: 'false',
        },
      });
      if (mediaRes.status < 200 || mediaRes.status >= 300) {
        throw Jmlis.error('HTTP', `Eporner 媒体请求失败 (HTTP ${mediaRes.status})`, { statusCode: mediaRes.status });
      }
      let mediaData;
      try {
        mediaData = JSON.parse(String(mediaRes.body || ''));
      } catch (_) {
        throw Jmlis.error('PARSE', 'Eporner 返回的媒体无效');
      }
      const mp4Map = (mediaData && mediaData.sources && (mediaData.sources.mp4 || mediaData.sources)) || {};
      const sources = [];
      for (const [label, entry] of Object.entries(mp4Map)) {
        const rawUrl = typeof entry === 'string' ? entry : (entry && entry.src);
        const url = safeHttps(rawUrl);
        if (!url) continue;
        const qMatch = String(label).match(/(\d{3,4})/);
        const q = qMatch ? Number(qMatch[1]) : 0;
        sources.push({
          quality: String(q || label),
          label: q ? `${q}P` : String(label),
          url,
          format: 'mp4',
          headers: { Referer: `${BASE}/` },
          _qNum: q,
        });
      }
      sources.sort((a, b) => b._qNum - a._qNum);
      if (!sources.length) throw Jmlis.error('UNSUPPORTED', '此视频没有可用的 MP4 源');
      return sources.map(({ _qNum, ...rest }) => rest);
    },
  });
})();
