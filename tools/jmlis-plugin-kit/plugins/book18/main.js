(() => {
  const HOME = 'https://www.book18.org';
  const WORK_ID_RE = /^(?:[1-9]\d{0,12}|chapters\/[^/?#\r\n]{1,250})$/;
  const AUTHOR_RE = /\s*作\s*者[：:]\s*([^\s()[\]【】（）]+)/;

  function urlOf(id) {
    if (!WORK_ID_RE.test(id)) {
      throw Jmlis.error('NOT_FOUND', '作品编号无效');
    }
    return id.startsWith('chapters/')
      ? `${HOME}/chapters/${encodeURIComponent(id.slice(9))}`
      : `${HOME}/${id}`;
  }

  function splitTitleAndAuthor(raw) {
    const text = (raw || '').trim();
    const match = text.match(AUTHOR_RE);
    if (!match) return { title: text, authors: [] };
    const title = text.slice(0, match.index).replace(/[（([\【]+$/, '').trim() || text;
    return { title, authors: [match[1].trim()] };
  }

  async function fetchDoc(ctx, url, params) {
    const res = await ctx.http.get(url, { params });
    ctx.http.ensureOk(res);
    return Jmlis.html.parse(res.body);
  }

  function parseEntries(doc) {
    const seen = new Set();
    const items = [];
    for (const a of doc.select('.list-group-item a[href]')) {
      const href = (a.attr('href') || '').trim();
      const m = href.match(/^\/(chapters\/[^?#]+|(?:article\/)?([1-9]\d*))$/);
      if (!m) continue;
      let id = m[2] || m[1];
      if (!m[2] && id.startsWith('chapters/')) {
        let decodedSlug = id.slice(9);
        try {
          decodedSlug = decodeURIComponent(decodedSlug);
        } catch (_) {}
        id = `chapters/${decodedSlug}`;
      }
      if (seen.has(id) || !WORK_ID_RE.test(id)) continue;
      seen.add(id);
      const { title, authors } = splitTitleAndAuthor(a.text());
      items.push({ id, title, authors, cover: '', language: 'zh', mediaKind: 'novel' });
    }
    return items;
  }

  async function fetchList(ctx, path, req, extraParams = {}) {
    const page = Math.max(1, Number((req && req.page) || 1));
    const doc = await fetchDoc(ctx, `${HOME}${path}`, { ...extraParams, page });
    return {
      items: parseEntries(doc),
      page,
      hasNext: doc.select('.next:not(.disabled) a[href]').length > 0,
    };
  }

  Jmlis.register({
    apiVersion: 1,
    key: 'book18',
    name: '色文网',
    version: '1.0.0',
    minAppVersion: '3.0.0',
    type: 'novel',
    category: 'novel',
    language: 'zh',
    color: '#D99A36',
    description: '中文长篇与短篇小说，支持推荐、搜索、目录和正文阅读',
    homepage: HOME,
    domains: ['www.book18.org'],
    network: { mode: 'native', vpnHint: true },
    browseLayout: 'list',
    defaultFeed: 'recommend',
    feeds: [
      { key: 'recommend', label: '推荐' },
      { key: 'popular', label: '热门' },
      { key: 'latest', label: '最新' },
      { key: 'short', label: '短篇' },
    ],
    searchHint: '搜索小说书名或作者',

    async feed(feedKey, req) {
      switch (feedKey) {
        case 'recommend': return fetchList(this, '/', req, { sort: 'score' });
        case 'popular': return fetchList(this, '/', req, { sort: 'views' });
        case 'latest': return fetchList(this, '/', req, { sort: 'modified' });
        case 'short': return fetchList(this, '/article/index', req);
        default: throw Jmlis.error('CONFIG', '未知列表入口');
      }
    },

    async search(req) {
      return fetchList(this, '/', req, { q: ((req && req.keyword) || '').trim() });
    },

    async detail(workId) {
      const url = urlOf(String(workId || ''));
      const doc = await fetchDoc(this, url);
      const heading = doc.selectFirst('h1');
      const { title, authors } = splitTitleAndAuthor(heading ? heading.text() : workId);
      const isSeries = String(workId).startsWith('chapters/');
      const chapters = isSeries
        ? parseEntries(doc)
            .filter((item) => /^\d+$/.test(item.id))
            .map((item) => ({ id: item.id, title: item.title }))
        : null;
      if (isSeries && chapters.length === 0) {
        throw Jmlis.error('PARSE', '小说目录为空或受限');
      }
      return {
        id: String(workId),
        title,
        authors,
        cover: '',
        url,
        language: 'zh',
        mediaKind: 'novel',
        chapters,
        singleChapterId: isSeries ? null : String(workId),
        tags: [],
      };
    },

    async textChapter(workId, chapterId) {
      const targetId = String(chapterId || workId || '');
      if (!/^\d+$/.test(targetId)) {
        throw Jmlis.error('NOT_FOUND', '章节编号无效');
      }
      const doc = await fetchDoc(this, urlOf(targetId));
      const paragraphs = Jmlis.html.paragraphs(doc, '#content.reader');
      if (!paragraphs.length) {
        throw Jmlis.error('PARSE', '小说正文为空或受限');
      }
      const heading = doc.selectFirst('h1');
      const { title } = splitTitleAndAuthor(heading ? heading.text() : '');
      return { title, paragraphs };
    },
  });
})();
