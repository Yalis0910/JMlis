# JMlis v3.x 插件化多源架构详细实施计划

> 适用项目：JMlis（Unified Flutter Windows x64 + Android 客户端）  
> 目标范围：**内置 JM 深度引擎 + 外部 JS 插件生态（漫画 `comic` · 小说 `novel` · 视频 `video`）**  
> 明确排除：游戏（`game`）、酒馆（`tavern`）以及高维护成本的直播/图片反搜模块（协议层保留扩展位，不纳入本计划开发范围）  
> 文档状态：定稿（待按 Phase 1 → Phase 2 → Phase 3 分期推进）

---

## 1. 目标定位与核心架构原则

### 1.1 为什么采用这套架构（对标业界成熟方案的取舍）

JMlis v3.0.0 已将 PC 端重构为 **原生 Flutter Windows 桌面客户端**，与 Android 共享同一套 `mobile/` 代码库，并内置纯 Dart `DesktopLanServer` 实现 PC ↔ 手机局域网直连同步。结合 `Hentai-Park`（参考源码与 `docs/source-docs/` 102 个源文档）、`Venera`、`Mangayomi` 等跨端项目的实战经验，确立以下核心取舍：

| 维度 | Hentai-Park 做法 | JMlis v3.x 最优落地策略 | 原因 |
| --- | --- | --- | --- |
| 客户端技术栈 | Android / Apple / WinUI3 / GTK / Web 5 套原生 UI + 7 个 Rust Crate | **统一 Flutter 代码库（`mobile/`）一套覆盖 Windows + Android** | 零重复开发，直接复用现有 Liquid Glass、暖纸阅读器、OpenCC 与 `DesktopLanServer` |
| 插件运行时 | Rust `rquickjs`（移动端）+ 离屏 WebView2（Windows）+ 共享 `park_runtime.js` | **共享 `jmlis_runtime.js` + 双端统一 QuickJS 沙箱（抽象 `JsEngine` 接口）** | Windows 与 Android 行为 100% 一致；同一份 `jmlis_runtime.js` 可直接在 Node.js CLI 中测活 |
| 视频流传输 | Rust `axum` 本地回环媒体代理 + 校验域/头/代理 | **纯 Dart `HttpServer` 本地回环代理（`LocalMediaProxyServer`）** | 彻底根治 `media_kit`/FFmpeg HLS 子分片丢 `Referer`/`Cookie` 及不认 `AppProxyManager` 代理的通病 |
| Cloudflare 过盾 | 隔离 WebView/WebView2 人工交互确认 + 同步 Cookie/UA + 仅重读一次 GET | **复用该最佳实践：`flutter_inappwebview` 持久化环境 + 可见交互过盾弹窗** | 避开纯 Headless WebView2 验证码死循环和重启丢 Cookie 问题，且合规稳定 |
| 插件分发与校验 | 单仓库集中维护多插件 + `index.json` + `sha256` + `node:vm` 离线校验 | **1 个主集合仓库维护多插件 + App 支持多仓库订阅 + 单文件/本地目录热重载** | 无需一插件一仓库；用户贴 1 条链接即可管理全部插件，并兼容第三方社区仓库 |
| 与现有 JM 的关系 | JM 作为普通站点插件 | **既有 JM 保留为内置一等公民，插件系统作为独立并行模块** | 保证已打磨好的 JM 双通道、节点测速、轻小说、创作者专栏、Skia 解码、LAN 同步零退化 |

### 1.2 核心分工原则

> **插件只是一段“数据翻译脚本”，绝不绘制任何界面；所有 UI 渲染、主题、阅读器、播放器、缓存、安全边界与跨端同步，100% 由 JMlis Flutter 本体统一实现。**

| 归「插件（JS 脚本）」负责（易变、站点差异） | 归「JMlis（Flutter 本体）」负责（稳定、体验与安全） |
| --- | --- |
| 站点域名列表与镜像切换策略 | **全部 UI 界面**：卡片网格、列表、详情页、搜索框、动态筛选弹窗、登录表单、设置页 |
| URL 拼接、分页游标、请求参数、API 签名 | **全部内容消费端**：漫画阅读器、小说阅读器、视频播放器 |
| HTML/JSON 解析为标准领域模型 JSON | **全部个性化体验**：暖纸/深海主题、Liquid Glass、精装封面隐藏、OpenCC 繁简、多维黑名单、桌面快捷键与老板键 |
| 声明分类、筛选项、设置项、账号方式与域名权限 | **全部底层设施**：代理、SSRF 防护、Cookie 隔离、加密存储、磁盘缓存、Skia 图片反混淆、HLS 代理、书架与 LAN 同步 |

### 1.3 系统分层架构图

```mermaid
flowchart TB
    subgraph UI["表现层（复用 Liquid Glass / 暖纸主题 / 精装封面隐藏 / OpenCC / 多维黑名单）"]
        Nav["DesktopNavRail / Mobile 底部胶囊栏"]
        Hub["PluginHubScreen（全部 / 漫画 / 小说 / 视频 插件入口）"]
        Browse["PluginBrowseScreen（Feed / 榜单 / 动态级联筛选 / 搜索）"]
        Detail["PluginDetailScreen（详情 / 命名空间标签 / 评论 / 推荐）"]
        Mgr["PluginManagerScreen（多仓库订阅 / 安装升级 / 账号与权限 / 导出 / 本地热重载）"]
    end

    subgraph Consumers["三大内容消费端"]
        ComicC["漫画：复用 ReaderScreen + PluginImageProvider"]
        NovelC["小说：复用 NovelReaderScreen + 本地 OpenCC 简繁切换"]
        VideoC["视频：新增 VideoPlayerScreen (media_kit) ← LocalMediaProxyServer"]
    end

    subgraph Runtime["插件引擎层 (mobile/lib/plugins/)"]
        RepoMgr["PluginRepositoryManager\n(多仓库订阅 / 镜像加速 / SHA-256 / 事务安装回滚 / 脱敏导出)"]
        Reg["PluginRegistry\n(Manifest 校验 / apiVersion & 版本区间 / 能力自动推导)"]
        Pool["PluginRuntimePool\n(按插件隔离 QuickJS 实例 / 上限 4-6 / 15s 超时 / invocationId 取消)"]
        Bridge["JmlisHostBridge\n(HTTP+Proxy+SSRF / Cookie隔离 / Dart HTML / Crypto / KV Store)"]
        WebBridge["BrowserTransport (Phase 2)\n(WebView2 / Android WebView 可见过盾 + 年龄确认 + 网页登录)"]
        MediaProxy["LocalMediaProxyServer (Phase 2)\n(127.0.0.1:0 一次性 Token / HLS 改写 / 自动走 AppProxyManager)"]
    end

    subgraph Storage["数据与同步层"]
        LibStore["PluginLibraryStore（sourceKey::workId 收藏/历史/进度/书签）"]
        Cache["MediaDiskCache（按 pluginKey 分桶，卸载即清空）"]
        SecStore["SecureCredentialStore（加密保存 Cookie / 账号密码 / Token）"]
        LAN["DesktopLanServer（PC ↔ 手机 LWW 同步订阅仓库与多源进度）"]
    end

    subgraph Builtin["既有 JM 核心（零侵入保留）"]
        JM["DirectJmSource / LanServerSource / HybridController"]
    end

    Nav --> Hub & Mgr & JM
    Hub --> Browse --> Detail
    Detail --> ComicC & NovelC & VideoC
    Browse & Detail --> Reg --> Pool --> Bridge
    Bridge --> WebBridge
    Bridge --> SecStore
    VideoC --> MediaProxy --> Bridge
    Mgr --> RepoMgr --> Reg
    Detail & ComicC & NovelC & VideoC --> LibStore
    ComicC & Browse --> Cache
    LibStore & RepoMgr -.-> LAN
```

---

## 2. 仓库组织与插件分发体系

### 2.1 「一仓多插件 + 多仓库订阅」标准结构

**不需要为每个插件单独建仓库。** 行业标准（Mihon / Venera / Mangayomi / Hentai-Park）是 **1 个主集合仓库维护全部官方/个人插件 + 客户端支持订阅任意多个仓库**：

- **主程序仓库（`JMlis`）**：干净的客户端壳子 + 既有 JM 引擎 + 插件运行时，不内置任何第三方站点规则。
- **插件集合仓库（如 `github.com/<owner>/jmlis-plugins`）**：集中存放所有漫画/小说/视频插件，根目录维护总索引 `index.json`。用户只需在 App 内粘贴 1 条仓库链接，即可按分类浏览、勾选安装和一键检查更新。
- **多仓库与本地调试**：App 同时支持添加多个第三方社区仓库、导入单文件 `.js` 链接，以及在桌面端直接挂载本机目录进行「一键热重载」。

```text
jmlis-plugins/                       # 独立 GitHub 插件集合仓库
├── index.json                       # 仓库总索引（由 publish CLI 自动校验并生成 sha256）
├── .github/workflows/
│   └── verify-and-publish.yml       # PR 自动离线校验 + 推送自动刷新校验索引
├── tools/
│   ├── jmlis_runtime.js             # 与 App 端完全一致的运行时脚本（单一事实源）
│   ├── publish_plugins.mjs          # 零依赖 Node 脚本：vm 探针校验 + 计算 sha256 + 生成 index.json
│   └── test_plugin.mjs              # 命令行真网联调工具：一键测首页/分页/搜索/详情/章节/视频
└── plugins/
    ├── wnacg/
    │   └── main.js                  # 自包含单文件 IIFE 插件（漫画）
    ├── book18/
    │   └── main.js                  # 自包含单文件 IIFE 插件（小说）
    ├── hanime1/
    │   └── main.js                  # 自包含单文件 IIFE 插件（视频）
    └── ...
```

### 2.2 `index.json` 索引契约

```json
{
  "apiVersion": 1,
  "repoId": "jmlis-official-plugins",
  "name": "JMlis 扩展源仓库",
  "description": "JMlis 漫画、小说与视频扩展插件集合",
  "homepage": "https://github.com/owner/jmlis-plugins",
  "updatedAt": "2026-12-25T10:00:00Z",
  "plugins": [
    {
      "key": "wnacg",
      "name": "绅士漫画",
      "version": "1.0.0",
      "minAppVersion": "3.1.0",
      "maxAppVersion": null,
      "type": "comic",
      "category": "doujin",
      "language": "multi",
      "description": "汉化漫画与图集，支持多话合集和自动切换线路",
      "file": "plugins/wnacg/main.js",
      "sha256": "<64-char-hex>",
      "domains": ["wnacg.com", "wnacg.ru"],
      "networkMode": "native",
      "vpnHint": false,
      "accountType": null
    }
  ]
}
```

### 2.3 安装、更新、回滚与安全治理规则

1. **严格标识规范（防止 Windows 大小写冲突）**
   - `key` 必须严格匹配 `^[a-z0-9][a-z0-9_-]{1,31}$`（纯小写字母、数字、短横线、下划线），并禁止保留名（`jm`、`local`、`system`、`con`、`prn`、`aux`、`nul` 等）。彻底避免 Windows 文件系统不区分大小写导致两个插件共享 Cookie 或存储目录。
2. **双版本兼容门控（`apiVersion` + App 版本区间）**
   - 协议版本：`apiVersion` 为整数（当前为 `1`）。若远端 `index.json` 的 `apiVersion` 高于客户端支持上限，拒绝解析该新索引，**保留已安装插件继续运行**。
   - 客户端版本区间：仅加载满足 `minAppVersion <= appVersion < maxAppVersion` 的插件（未声明 `maxAppVersion` 则无上限）。若 App 升级后某旧插件超界，将其标为「版本不兼容（已暂停）」，**绝不删除用户的设置、Cookie 和书架数据**。
3. **来源绑定与防劫持升级**
   - 每个已安装插件记录其安装来源 `originRepoUrl`。检查更新时**只接受同一来源仓库的同 `key` 且更高版本**（使用 `pub_semver` 严格比较），禁止不同仓库静默覆盖同名插件，防止第三方仓库劫持；版本号不得静默降级。
4. **事务化安装与崩溃自动回滚**
   - 每个插件安装/更新独立写入临时事务日志 `plugin_install_<key>.json`：
     1. 下载脚本并强制校验 `sha256`（不匹配立刻中止）；
     2. 在空白隔离沙箱中试执行注册（不触发 `init()` 与网络），核对脚本内 `key` / `version` / `minAppVersion` / `type` / `apiVersion` 与索引一致；
     3. 原子替换目标脚本并标记事务完成，保留用户原有启用/停用开关；
     4. 若任一步失败或进程异常中断，下次启动先扫描未提交事务并自动回滚到旧版本。
5. **仓库导入、镜像加速与脱敏导出体验**
   - 支持粘贴 `owner/repo`、`owner/repo@branch`、完整 GitHub URL 或直链 `index.json`。
   - 内置全局可配置 **GitHub Raw 加速镜像前缀**（解决国内直连超时）。
   - 首次导入仓库时展示**按分类（漫画 / 小说 / 视频）筛选 + 搜索 + 勾选安装界面**，同时透明展示所选插件声明访问的 `domains`、网络模式与是否需要登录；已安装项不自动覆盖。
   - 支持将「已订阅仓库 + 已启用插件清单 + 非敏感设置」导出为 JSON 文件或 `jmlis://plugins?...` 二维码，**强制剥离所有 Cookie、账号密码与本地路径**。

---

## 3. 统一插件协议规范（`JMlis Plugin Contract v1`）

> 设计目标：保持协议极简、自包含，同时与 `E:\Yang\Hentai\Hentai-Park\docs\source-docs\framework.md` 的概念高度对齐，使 AI 按现有源文档编写 JMlis 插件时转换成本最低。

### 3.1 共享运行时与最小宿主桥接（`jmlis_runtime.js`）

宿主在评估任何插件脚本前，先注入极简的 6 原语 `Jmlis.__native` 桥接对象，再加载同一份 `jmlis_runtime.js`：

```js
// 宿主注入（Flutter QuickJS 与 Node.js CLI 均实现这 6 个接口）
Jmlis.__native = {
  request(opts)                       // -> Promise<{ status, headers, body, bodyBase64?, url }>
  html(op, args)                      // -> Promise<any>  (parse/select/text/paragraphs，Dart package:html 执行)
  crypto(op, args)                    // -> Promise<any>  (md5/sha256/hmacSha256/aesEcb/aesCbc/aesGcm/xor/base64)
  cookies(op, args)                   // -> Promise<any>  (按 pluginKey 隔离的 get/set/clear)
  store(op, args)                     // -> Promise<any>  (按 pluginKey 隔离的 get/set/remove/flush)
  log(level, payload)                 // -> void          (白名单结构化诊断日志)
};
```

`jmlis_runtime.js` 在其上封装出统一的开发者 API：
- `Jmlis.register(definition)`：注册站点插件并自动按实现的方法推导 `capabilities`；
- `Jmlis.error(code, message, extra?)`：标准错误构造器；
- `Jmlis.html` / `Jmlis.crypto` / `Jmlis.url` / `Jmlis.utils`（`lruMap`、`mapLimit`、`rateLimiter`、`parseCount`）；
- 每次调用绑定独立的 `invocationId`（页面退出、切换筛选、取消请求时宿主立即中止在途 HTTP 并丢弃迟到结果）。

### 3.2 插件注册 Schema 与三大内容类型接口

```js
(() => {
  Jmlis.register({
    // ===== 1. 身份与元数据（必填） =====
    apiVersion: 1,
    key: 'wnacg',                    // ^[a-z0-9][a-z0-9_-]{1,31}$
    name: '绅士漫画',
    version: '1.0.0',
    minAppVersion: '3.1.0',
    // maxAppVersion: '4.0.0',       // 可选（排他上限）
    type: 'comic',                   // 'comic' | 'novel' | 'video'
    category: 'doujin',              // 'doujin' | 'gallery' | 'illustration' | 'novel' | 'anime' | 'jav' | 'adult' | 'shortvideo' | 'other'
    description: '汉化漫画与图集',
    language: 'multi',               // 'zh' | 'ja' | 'en' | 'multi'
    color: '#E86F9C',
    homepage: 'https://www.wnacg.com',
    domains: ['wnacg.com', 'wnacg.ru'],

    // ===== 2. 网络 / 媒体 / 账号 / 设置声明 =====
    network: {
      mode: 'native',                // 'native' | 'auto' | 'browser'
      origin: 'https://www.wnacg.com',
      vpnHint: false,
      headers: {},                   // 静态公开请求头（禁止放认证凭据）
      // confirmation: { selector, readySelector, requiredCookies, message }
    },
    imageHeaders: { Referer: 'https://www.wnacg.com/' },
    // imageNetwork: { mode: 'browser', origin: '...', domains: [...] },
    // imageDecrypt: { type: 'aes-cbc' | 'xor', ... },   // 声明式参数，由原生 Dart 执行
    // media: { mode: 'native' | 'browser', origin: '...', domains: [...], referrerDomains: [...] },
    // account: { ... },                                 // 详见第 4 节账号与登录态规范
    settings: [
      // { key: 'quality', type: 'select' | 'switch' | 'text', label: '默认清晰度', default: '1080', options: [...] }
    ],

    // ===== 3. 发现入口与筛选声明 =====
    defaultFeed: 'ranking',
    feeds: [
      { key: 'ranking', label: '排行榜', options: [/* period */] },
      { key: 'latest', label: '最新' },
    ],
    searchHint: '搜索作品名、作者或编号',
    searchFilters: [],
    browseLayout: 'grid',            // 'grid' | 'list'（小说默认 'list'，漫画/视频默认 'grid'）
    linkPatterns: [],                // 分享链接/编号识别正则，第 1 捕获组为 workId
    idPattern: '',

    // ===== 4. 通用能力方法（按需实现，运行时自动推导 capabilities） =====
    async init() {},
    async onSettingsChanged() {},
    async feed(feedKey, { page, cursor, options }) { /* -> WorkPage */ },
    async search({ keyword, page, cursor, filters }) { /* -> WorkPage */ },
    async filterOptions({ scope, feed, filter, values, keyword }) { /* -> FilterOption[] */ },
    async searchSuggestions(keyword) { /* -> Suggestion[] (可选) */ },
    async detail(workId) { /* -> WorkDetail */ },
    async comments(workId, { page, cursor, parentId, context }) { /* -> CommentPage (可选) */ },
    async related(workId, { page, cursor }) { /* -> WorkPage (可选) */ },

    // ===== 5. 按 type 实现对应消费接口 =====
    // [type === 'comic']
    async chapter(workId, chapterId) {
      // -> { pages: [{ url?, token?, headers?, width?, height?, transform?: { type: 'unscramble-strips', segments: N }, decrypt?: {...} }] }
    },
    async resolveImage({ workId, chapterId, index, token, retry }) {
      // -> { url, headers?, width?, height?, cacheKey? }  (仅延迟解析站点实现，如 ehentai / wnacg)
    },

    // [type === 'novel']
    async textChapter(workId, chapterId) {
      // -> { title: string, paragraphs: string[] }
    },

    // [type === 'video']
    async videos(workId, episodeId) {
      // 注意：每次播放实时调用，绝不写入磁盘缓存！
      // -> [{ quality: '1080', label: '1080P', url: 'https://...', format: 'mp4' | 'hls', headers?: {}, fallbackHosts?: [] }]
    },
    async webVideo(workId, episodeId) {
      // 仅当站点无原生可播流时实现
      // -> { url: 'https://...', navigationDomains?: [] }
    },

    // ===== 6. 可选原站账号与互动接口（见第 4 节） =====
    // async login({ username, password }) {}
    // async logout() {}
    // async checkAccount() {}
    // async favorites({ folder, page, cursor }) {}
    // async favoriteFolders() {}
    // async interaction(workId, { type, value }) {}
  });
})();
```

### 3.3 标准错误码表（禁止用空列表掩盖失败）

| 错误码 | 语义 | 客户端统一处理行为 |
| --- | --- | --- |
| `CLOUDFLARE` | 命中 Cloudflare / 站点安全质询 | 若为无请求体只读 GET/HEAD，弹出「去验证」交互入口（Phase 2 `BrowserTransport`） |
| `CONFIRM_REQUIRED` | 命中站点年龄/访问确认页 | 展示确认提示并引导进入隔离页面完成确认后自动重试一次 |
| `LOGIN_REQUIRED` | 需要登录或 Cookie 已过期 | 展示「去登录 / 导入 Cookie」按钮，不盲目重放 |
| `NOT_FOUND` | 作品或章节不存在 | 明确提示未找到，不重试 |
| `BLOCKED` | 区域封锁或频率限制 | 展示限流/代理提示（结合 `vpnHint`），不死循环重试 |
| `NETWORK` / `TIMEOUT` | 连接超时、DNS 或代理失败 | 展示网络诊断提示与重试按钮（对只读 GET 最多自动重试 2 次） |
| `HTTP` | 非 2xx 服务端错误 | 展示状态码与重试入口 |
| `PARSE` | 站点改版导致页面结构变化 | 明确提示「插件解析失败，可能需要更新插件」 |
| `CONFIG` / `UNSUPPORTED` | 参数非法或功能不支持 | 友好降级，记录结构化诊断日志 |

### 3.4 参考插件示例（`book18` 小说类完整蓝本）

以下示例对应 `E:\Yang\Hentai\Hentai-Park\docs\source-docs\sources\book18.md`，完整展示插件如何仅输出标准化 JSON、零 UI 侵入：

```js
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
    return Jmlis.html.parse(res.body);
  }

  function parseEntries(doc) {
    const seen = new Set();
    const items = [];
    for (const a of doc.select('.list-group-item a[href]')) {
      const href = (a.attr('href') || '').trim();
      const m = href.match(/^\/(chapters\/[^?#]+|(?:article\/)?([1-9]\d*))$/);
      if (!m) continue;
      const id = m[2] || m[1];
      if (seen.has(id) || !WORK_ID_RE.test(id)) continue;
      seen.add(id);
      const { title, authors } = splitTitleAndAuthor(a.text());
      items.push({ id, title, authors, cover: '', language: 'zh', mediaKind: 'novel' });
    }
    return items;
  }

  async function fetchList(ctx, path, req, extraParams = {}) {
    const page = Math.max(1, Number(req.page) || 1);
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
    minAppVersion: '3.1.0',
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
      return fetchList(this, '/', req, { q: (req.keyword || '').trim() });
    },

    async detail(workId) {
      const url = urlOf(workId);
      const doc = await fetchDoc(this, url);
      const { title, authors } = splitTitleAndAuthor(doc.selectFirst('h1')?.text() || workId);
      const isSeries = workId.startsWith('chapters/');
      const chapters = isSeries
        ? parseEntries(doc)
            .filter(item => /^\d+$/.test(item.id))
            .map(item => ({ id: item.id, title: item.title }))
        : null;
      if (isSeries && chapters.length === 0) {
        throw Jmlis.error('PARSE', '小说目录为空或受限');
      }
      return {
        id: workId, title, authors, cover: '', url,
        language: 'zh', mediaKind: 'novel', chapters,
        singleChapterId: isSeries ? null : workId, tags: [],
      };
    },

    async textChapter(workId, chapterId) {
      const targetId = chapterId || workId;
      if (!/^\d+$/.test(targetId)) {
        throw Jmlis.error('NOT_FOUND', '章节编号无效');
      }
      const doc = await fetchDoc(this, urlOf(targetId));
      const paragraphs = Jmlis.html.paragraphs(doc, '#content.reader');
      if (!paragraphs.length) {
        throw Jmlis.error('PARSE', '小说正文为空或受限');
      }
      const { title } = splitTitleAndAuthor(doc.selectFirst('h1')?.text() || '');
      return { title, paragraphs };
    },
  });
})();
```

漫画与视频插件结构完全一致，仅将末尾消费方法替换为：

```js
// 漫画插件（type: 'comic'）：交给 ReaderScreen + PluginImageProvider
async chapter(workId, chapterId) {
  return {
    pages: [
      { url: 'https://img.example.com/001.webp', headers: { Referer: 'https://www.wnacg.com/' } },
      { url: 'https://img.example.com/002.webp', transform: { type: 'unscramble-strips', segments: 10 } },
    ],
  };
}

// 视频插件（type: 'video'）：交给 LocalMediaProxyServer + media_kit VideoPlayerScreen
async videos(workId, episodeId) {
  return [
    { quality: '1080', label: '1080P', format: 'mp4', url: 'https://cdn.example.com/v1080.mp4', headers: { Referer: 'https://hanime1.me/' } },
    { quality: '720', label: '720P', format: 'hls', url: 'https://cdn.example.com/v720.m3u8' },
  ];
}
```

---

## 4. 账号与登录态托管机制

参考站点中绝大多数可匿名访问，但主力站点（如 E-Hentai、Pixiv、MissAV、Pica、Cool18 等）依赖登录态。JMlis 统一支持以下两种标准认证模式，均遵循「插件声明规则、宿主统一渲染界面并加密托管凭据」。

### 4.1 模式一：网页 Cookie 登录（覆盖绝大多数需登录站点）

插件声明 `account.type = 'cookies'`：

```js
account: {
  type: 'cookies',
  loginUrl: 'https://e-hentai.org/bounce_login.php',
  cookieUrl: 'https://e-hentai.org',
  requiredCookies: ['ipb_member_id', 'ipb_pass_hash'],
}
```

- **一键内置网页登录（Phase 2 接入 `flutter_inappwebview` 后启用）**：用户点击「网页登录」→ 弹出隔离 WebView / WebView2 窗口打开 `loginUrl` → 用户自行登录/扫码/过验证码 → 检测到 `requiredCookies` 齐全且稳定后，自动提取 Cookie 与匹配 User-Agent 并加密存入该插件专属 CookieJar。
- **手动粘贴导入 Cookie（Phase 1 即刻支持）**：在「插件管理 → 站点账号」提供 Cookie 导入框，供风控极严或习惯从浏览器复制 Cookie 的用户作为兜底方案。
- 后续请求由 `JmlisHostBridge` 自动附加对应域名的 Cookie；失效时插件抛出 `LOGIN_REQUIRED`，宿主提示重新登录。

### 4.2 模式二：账号密码 API 登录（纯接口认证站点，如 Pica）

插件声明 `account.type = 'password'` 并实现标准账号方法：

```js
account: {
  type: 'password',
  fields: ['username', 'password'],
},
async login({ username, password }) { /* 请求登录接口并持久化 token，返回 { username } */ },
async logout() { /* 清理 token */ },
async checkAccount() { /* 返回 { loggedIn, username? } */ }
```

JMlis 自动渲染统一的 Liquid Glass 登录弹窗，账号凭据/Token 统一写入既有 `SecureCredentialStore`（Android Keystore / Windows DPAPI 加密存储，绝不明文落盘）。

### 4.3 两层能力解锁策略

- **第一层（核心必备）**：解锁受限内容（如里站）、更高画质及降低游客频率限制。
- **第二层（可选进阶）**：插件若额外实现 `favorites()` / `favoriteFolders()` / `interaction()`，JMlis 自动点亮「原站收藏夹 / 原站互动」入口；未实现则自动隐藏，仅使用本地书架。

### 4.4 登录态四条安全底线

1. **按插件物理隔离与跨域剥离**：每个插件拥有独立 CookieJar，仅向 `manifest.domains` 声明域注入 Cookie；遇到跨源重定向时宿主自动剥离 `Authorization` 与站点 Cookie。
2. **退出即彻底清零**：点击「退出登录」时，同步清空该插件的 CookieJar、WebView 对应域 Cookie、Token 与账号状态缓存（账号状态默认缓存 10 分钟，退出时立即置空）。
3. **写操作零盲目重试**：登录、退出、点赞、收藏、评论等带副作用的请求遇到网络抖动绝不自动重放，避免触发站点风控或重复提交。
4. **导出与 LAN 同步强制脱敏**：导出配置 JSON / 二维码或 PC ↔ 手机 LAN 同步插件清单时，**强制剥离所有 Cookie、账号密码与 Token**。

---

## 5. 核心运行时、安全护栏与媒体专项架构

### 5.1 JS 引擎抽象与资源控制

- **先探针、后封装**：Phase 1 第一步先在真实环境（Dart `>=3.14.0` + Windows Release 构建 + Android `arm64-v8a` APK 构建）实测 `quickjs_engine`（QuickJS-NG，原生支持 Android 16KB ELF 页对齐）与 `flutter_js`，选出双端编译零报错、包体最优的包封装在单一 `JsEngine` 接口后，业务层零耦合。
- **实例池与并发上限**：`PluginRuntimePool` 最多保留 **4–6 个** 活跃插件实例，按插件严格隔离 Context，闲置超 5 分钟自动回收；单次 JS 调用强制 **15 秒超时熔断**，并支持通过 `invocationId` 提前取消。
- **绝不阻塞 UI 渲染帧**：HTTP 请求、HTML 解析、加解密与图片解码全部异步在 Dart 事件循环 / `BackgroundWorkerPool` Isolate 中执行。

### 5.2 安全与 SSRF 防护红线（`PluginUrlGuard`）

1. **公网 HTTPS 与 SSRF 硬拦截**：
   - 封面、正文图片、视频与接口请求默认仅允许公网 `https://`（拒绝 `file://`、`ftp://`、带 `user:pass@` 的 URL、非 443/80 的可疑端口）。
   - 坚决拦截 `localhost`、`.localhost`、`.local`、`.internal`、IPv4 环回 `127.0.0.0/8`、私网 `10.0.0.0/8` / `172.16.0.0/12` / `192.168.0.0/16`、链路本地 `169.254.0.0/16` 及 IPv6 `::1`/`fc00::/7`——防止恶意第三方插件探测本机 `DesktopLanServer`（`127.0.0.1:8800`）或内网 NAS。
   - **Clash / mihomo TUN Fake-IP 兼容例外**：当未配置显式应用内代理、且目标是合法公网 HTTPS **域名**（绝不允许直接 IP 字面量）时，允许系统 DNS 返回 `198.18.0.0/15`（TUN Fake-IP 网段），避免透明代理用户被误杀。
2. **存储与执行边界**：
   - 插件 KV 存储上限 **2 MiB / 插件**，禁止路径穿越，无任何任意文件读写 API。
3. **图片与媒体解码安全**：
   - 单张远程图片大小上限 **20 MiB**，落盘前校验魔数（JPEG / PNG / WebP / GIF / AVIF）。
   - 图片条带还原（`unscramble-strips`）与加密解密（`aes-cbc` / `xor`）仅由插件返回声明参数，由原生 Dart Isolate + 现有 `JmSkiaImageProvider` 执行，**禁止在 JS 中逐像素操作图片**。

### 5.3 视频播放与本地回环媒体代理（`LocalMediaProxyServer`）

为彻底解决 `media_kit`（libmpv/FFmpeg）在 Windows 和 Android 上 **HLS 子分片丢 Header** 与 **不识别 Dart `AppProxyManager`（SOCKS5/HTTP 账密代理）** 两大通病，引入纯 Dart 本地回环代理：

```mermaid
sequenceDiagram
    participant UI as VideoPlayerScreen (media_kit)
    participant Proxy as LocalMediaProxyServer (127.0.0.1:0)
    participant Plugin as QuickJS Plugin
    participant Net as Dio + AppProxyManager + CookieJar

    UI->>Plugin: videos(workId, episodeId) [实时解析，绝不磁盘缓存]
    Plugin-->>UI: [{ quality: "1080", url, format: "hls", headers }]
    UI->>Proxy: registerSession(url, headers, pluginKey, allowedDomains)
    Proxy-->>UI: http://127.0.0.1:<port>/s/<randomToken>/master.m3u8
    UI->>Proxy: GET /s/<token>/master.m3u8 (media_kit 发起)
    Proxy->>Net: 校验 SSRF + 走 AppProxyManager + 附带插件 Cookie/Referer/UA
    Net-->>Proxy: 原始 m3u8 文本
    Proxy-->>UI: 改写所有分片 .ts 与 EXT-X-KEY URI 指向 /s/<token>/seg?...
    UI->>Proxy: GET /s/<token>/seg?... (逐片拉取，Range 透传)
    Note over UI,Proxy: 退出播放器 / 切分集 / 触发老板键时立即 revokeSession(token)，取消全部在途请求
```

- **关键细节**：
  - 仅绑定 `InternetAddress.loopbackIPv4` 随机端口，URL 必须携带 128-bit 随机一次性 `sessionToken`，拒绝非本机或无效 Token 请求。
  - 完整支持 MP4 `Range` 拖动与 HLS（`.m3u8` / `#EXT-X-KEY` / 子播放列表）相对/绝对 URI 改写。
  - 视频播放地址每次打开实时向插件解析，**绝不写入元数据磁盘缓存**（避免临时签名失效）。
  - 退出播放页、切源或触发桌面老板键时，立即吊销 `sessionToken`、静音并取消所有上游请求。
  - Android 端默认采用 `hwdec: mediacodec-copy` 安全回退，规避弱网/代理下硬件解码器 FD 泄露风险。

### 5.4 浏览器过盾与人工验证层（`BrowserTransport`）

借鉴 `Hentai-Park` 在 Windows WebView2 与 Android WebView 上的真机经验：

1. **持久化隔离环境**：Windows 端为 `flutter_inappwebview` 显式创建持久 `WebViewEnvironment(userDataFolder: <appSupportDir>/plugins/webview_env)`，并与 `CookieManager` 绑定同一环境，防止重启丢 `HttpOnly` 的 `cf_clearance` Cookie。
2. **不做脆弱的无头破解，采用「可见交互过盾 + 同步 Cookie/UA + 单次安全重试」**：
   - 仅对**无请求体的只读 `GET`/`HEAD`** 在返回 `CLOUDFLARE` 或 `CONFIRM_REQUIRED` 时触发；登录、评论、点赞等写操作绝不自动重放。
   - 弹出隔离验证窗口：主框架仅允许该插件声明的 HTTPS origin，子框架额外放行 `https://challenges.cloudflare.com`，**彻底禁用插件 JS 桥、下载与新窗口**。
   - 检测到挑战消失 + 目标就绪元素/必要 Cookie 出现并稳定 500ms 后，将本次域名 Cookie 与**同一份真实 WebView User-Agent** 同步回该插件的 `HostBridge`，关闭窗口并自动重读原请求一次。

---

## 6. 数据隔离、UI 融合与 PC ↔ 手机 LAN 同步

### 6.1 复合身份与本地书库隔离

- **复合主键**：全部插件内容统一采用 `ContentKey(sourceKey, workId)` → 序列化键 `'$sourceKey::$workId'`（如 `wnacg::395071`），彻底避免与 JM 纯数字车号冲突。
- **独立持久化仓库（`PluginLibraryStore`）**：存储插件源的本地收藏、阅读/观看进度（漫画章节+页码、小说章节+滚动位置、视频分集+秒数）、书签与删除 Tombstone，**零改动现有 JM 存储文件**。
- **磁盘缓存分桶**：在 `MediaDiskCache` 下新增 `plugins/<pluginKey>/` 子目录，支持按插件统计缓存体积与卸载时彻底清空。

### 6.2 UI 导航与既有组件复用（方案 A：无打扰平滑融入）

- **主导航**：保持现有 JM 主页、探索、书架、轻小说、创作者体验不变；在 `mobile/lib/presentation/widgets/desktop_nav_rail.dart` 专区（快捷键 `Ctrl+7`）与移动端入口新增 **「多源 / 插件」**（`PluginHubScreen`），并在 `mobile/lib/presentation/settings/settings_screen.dart` 增加 **「插件与仓库」** 管理分区。
- **既有能力 100% 自动继承**：
  - `CoverPrivacyMode`（正常 / 模糊 / 精装书脊隐藏 / 自定义占位图）自动作用于所有插件的漫画、小说与视频封面；
  - `OpenCcManager` 自动作用于插件标题、简介、标签与小说正文；
  - 多维屏蔽词自动在展示层过滤插件列表（不污染原始缓存）；
  - 漫画阅读器（`mobile/lib/presentation/reader/reader_screen.dart`）与小说阅读器（`mobile/lib/presentation/novel/novel_reader_screen.dart`）通过轻量 Adapter 接口直接复用，零重复造轮子。

### 6.3 PC ↔ 手机 LAN 同步扩展

在 `mobile/lib/core/desktop/desktop_lan_server.dart` 现有 LWW 同步基础上新增 `/api/v2/sync/plugins`：
- 双向合并「已订阅插件仓库列表」、「已安装插件与启用状态」（对端收到后自动按仓库拉取并验签安装）以及 `PluginLibraryStore` 中的收藏、历史与进度。
- **默认绝不同步 Cookie、账号密码与 Token**，保持极简安全边界。

---

## 7. 面向 AI 协作的独立插件仓库工具链（`tools/jmlis-plugin-kit/`）

为方便后续基于 `E:\Yang\Hentai\Hentai-Park\docs\source-docs\sources\*.md` 批量让 AI 生成并维护插件，配套一套**零外部依赖的 Node.js 工具链**（仅依赖 Node 内置模块）：

1. **`jmlis_runtime.js`**：与 Flutter 端共用，保证 CLI 测通的插件在 App 里一致运行。
2. **`publish_plugins.mjs`**：
   - 使用 `node:vm` 无权限沙箱逐个探针评估 `plugins/*/main.js`；
   - 静态校验 `apiVersion`、`key` 小写合规、版本号递增、`minAppVersion`、`domains` 公网域名合法性、`media` / `account` 权限完整性；
   - 自动计算每个脚本的 `sha256` 并输出规范化的 `index.json`。
3. **`test_plugin.mjs <key>`**：
   - 发起真实请求依次验证：`init → defaultFeed(第1页 & 第2页) → search → detail → chapter/textChapter/videos`；
   - 输出结构化通过/失败报告，AI 写完插件后跑一条命令即可自检修复，全部变绿后再提交到独立插件 GitHub 仓库。

---

## 8. 三阶段详细执行清单（File-Level Roadmap）

### Phase 1：插件内核 + 仓库管理 + 漫画 & 小说闭环（MVP）

#### 1.1 前置依赖探针与打包配置
- **[MODIFY]** `mobile/pubspec.yaml`
  - 实测并引入双端兼容的 QuickJS 绑定（优先评估 `quickjs_engine`，备选 `flutter_js`）
  - 新增 `html: ^0.15.4`（Dart HTML5 解析与 CSS 选择器）
  - 新增 `pub_semver: ^2.2.1`（规范化 `minAppVersion` / `maxAppVersion` 与插件升级版本比较）
- **[MODIFY]** `mobile/packaging/windows/jmlis.iss` & `.github/workflows/build-app.yml`
  - 确认 QuickJS 动态库（Windows `.dll` / Android 分 ABI `.so`）正确打包进安装包与便携包。

#### 1.2 核心引擎模块（`mobile/lib/plugins/`）
- **[NEW]** `mobile/assets/plugins/jmlis_runtime.js`（共享运行时脚本，注册进 `pubspec.yaml` assets）
- **[NEW]** `mobile/lib/plugins/models/plugin_models.dart`（`PluginMediaType`、`PluginManifest`、`PluginCapabilities`、`PluginAccountConfig`、`PluginRepoIndex`、`InstalledPluginRecord`、`PluginWorkItem`/`Detail`、`PluginPageImage`、`PluginTextChapter`、`PluginVideoSource`、`PluginException`）
- **[NEW]** `mobile/lib/plugins/security/plugin_url_guard.dart`（公网 HTTPS 校验、SSRF 内网/环回拦截、Clash TUN Fake-IP 域名例外、Windows 大小写安全 `key` 校验）
- **[NEW]** `mobile/lib/plugins/runtime/js_engine.dart` & `quickjs_engine_impl.dart`（可替换 JS 引擎抽象 + 实例池 + 15s 超时 + `invocationId` 取消）
- **[NEW]** `mobile/lib/plugins/runtime/plugin_host_bridge.dart`（隔离 `Dio` + `AppProxyManager` + 独立 CookieJar + 手动 Cookie 导入 + `password` 账号加密托管 + Dart `html` DOM + `crypto`/`encrypt` + 2MB KV 存储 + 白名单日志）
- **[NEW]** `mobile/lib/plugins/repository/plugin_repository_manager.dart`（多仓库订阅、GitHub 镜像前缀、SHA-256 验签、空白沙箱预检、事务安装与回滚、来源锁定防劫持、本地目录热重载、脱敏导出导入）
- **[NEW]** `mobile/lib/plugins/media/plugin_image_provider.dart`（复用 `MediaDiskCache` 分桶 + 20MB/魔数校验 + 声明式 `unscramble-strips`/`aes-cbc`/`xor` 原生解码）
- **[NEW]** `mobile/lib/plugins/providers/plugin_controller.dart`（Riverpod 状态管理）

#### 1.3 表现层与现有阅读器复用（`mobile/lib/presentation/plugins/`）
- **[NEW]** `mobile/lib/presentation/plugins/plugin_hub_screen.dart`（按 `全部 / 漫画 / 小说 / 视频` 分类浏览已安装插件）
- **[NEW]** `mobile/lib/presentation/plugins/plugin_browse_screen.dart`（通用 Feed / 榜单 / 动态级联筛选 / 搜索，复用 `CoverPrivacyMode`、OpenCC、黑名单与桌面 5–6 列布局）
- **[NEW]** `mobile/lib/presentation/plugins/plugin_detail_screen.dart`（封面、标题、命名空间标签联动搜索、简介、章节/分集、评论、关联推荐）
- **[NEW]** `mobile/lib/presentation/plugins/plugin_manager_screen.dart`（添加仓库、按分类勾选安装、一键检查更新、单插件设置表单、账号密码登录与手动 Cookie 导入/清理、日志查看、脱敏导出/二维码、桌面本地热重载）
- **[MODIFY]** `mobile/lib/presentation/reader/reader_screen.dart`（抽出轻量 `ComicReaderAdapter`，兼容 JM 与 `comic` 插件）
- **[MODIFY]** `mobile/lib/presentation/novel/novel_reader_screen.dart`（抽出轻量 `NovelReaderAdapter`，兼容 JM 与 `novel` 插件）
- **[MODIFY]** `mobile/lib/main.dart`、`mobile/lib/presentation/widgets/desktop_nav_rail.dart`、`mobile/lib/presentation/settings/settings_screen.dart`（接入导航入口 `Ctrl+7` 与设置分区）

#### 1.4 独立插件仓库模板与标杆插件
- **[NEW]** `tools/jmlis-plugin-kit/`（含 `publish_plugins.mjs`、`test_plugin.mjs`、示例 `wnacg` 漫画插件与 `book18` 小说插件，可直接推送至独立 GitHub 仓库）

---

### Phase 2：视频播放器 + 本地回环媒体代理 + 浏览器过盾与网页登录

#### 2.1 依赖与打包同步
- **[MODIFY]** `mobile/pubspec.yaml`：新增 `media_kit`、`media_kit_video`、`media_kit_libs_video`、`flutter_inappwebview`
- **[MODIFY]** `mobile/packaging/windows/jmlis.iss` & `.github/workflows/build-app.yml`：同步 `libmpv` / `WebView2Loader.dll` 与 Android 分 ABI 打包验证

#### 2.2 本地回环媒体代理与视频播放
- **[NEW]** `mobile/lib/plugins/media/local_media_proxy_server.dart`（`127.0.0.1:0` 一次性 Token 会话代理、SSRF 防护、`AppProxyManager` 透传、HLS `.m3u8` 分片与 `EXT-X-KEY` URI 改写、Range 支持、退播即时撤销）
- **[NEW]** `mobile/lib/presentation/plugins/video_player_screen.dart`（Liquid Glass 跨端播放器：多清晰度切换、选集、倍速、进度记忆、桌面 `F11` 全屏/键鼠快捷键/老板键联动静音、移动端横竖屏与手势调节）

#### 2.3 浏览器过盾与一键网页 Cookie 登录
- **[NEW]** `mobile/lib/plugins/runtime/browser_transport.dart`（持久化 `WebViewEnvironment`、可见过盾/年龄确认隔离弹窗、同源/CF 白名单、Cookie + 真实 UA 同步回写、只读 GET 单次安全重试、一键内置网页登录抓 Cookie、以及 `webVideo` 回退容器）
- **[MODIFY]** `tools/jmlis-plugin-kit/`：补充 2 个视频标杆插件（原生源如 `rule34video`/`hanime` + 浏览器过盾源 `hanime1`）

---

### Phase 3：跨源聚合搜索 + 多源统一书架 + PC ↔ 手机 LAN 同步

- **[NEW]** `mobile/lib/plugins/storage/plugin_library_store.dart`（按 `sourceKey::workId` 持久化插件源收藏、漫画/小说/视频进度、书签与删除 Tombstone）
- **[NEW]** `mobile/lib/presentation/plugins/plugin_aggregate_search_screen.dart`（按 `漫画 / 小说 / 视频` 并发搜索已启用插件，单源失败不拖垮其他源）
- **[MODIFY]** `mobile/lib/presentation/library/library_screen.dart`（增加「全部 / JM / 插件源」筛选，统一展示收藏与继续看/继续读）
- **[MODIFY]** `mobile/lib/core/desktop/desktop_lan_server.dart` & `mobile/lib/data/repositories/hybrid_controller.dart`（扩展 `/api/v2/sync/plugins` LWW 双向同步订阅仓库、插件列表与多源书架进度，默认绝不同步 Cookie/凭据）

---

## 9. 质量保障与验收标准

### 9.1 自动化测试套件

每完成一个 Phase 必须全部通过以下命令（0 错误 / 0 警告，既有 Flutter 与 Server 测试零回归）：

```powershell
# 1. Flutter 静态分析
cd e:\Yang\JMComic-Web-Panel\mobile
flutter analyze --no-fatal-infos

# 2. 全量单元测试（含新增插件专项测试）
flutter test

# 3. Windows 原生构建验证（验证 QuickJS / libmpv / WebView2 链接与产物）
flutter build windows --release

# 4. 插件仓库 CLI 静态校验测试
node e:\Yang\JMComic-Web-Panel\tools\jmlis-plugin-kit\publish_plugins.mjs --dry-run
```

新增核心单元测试文件：
- `mobile/test/plugin_url_guard_test.dart`：验证公网校验、SSRF 内网/环回拦截、Clash TUN Fake-IP 域名例外、Windows 大小写 `key` 冲突拦截。
- `mobile/test/plugin_repository_manager_test.dart`：验证 `index.json` 解析、镜像归一化、`apiVersion` / `minAppVersion` 拦截、SHA-256 篡改拒绝、来源绑定防劫持、中断事务回滚与导出脱敏。
- `mobile/test/plugin_runtime_sandbox_test.dart`：验证 QuickJS 注册、HTML DOM 桥接、Crypto 桥接、跨插件 Cookie 隔离、15s 超时熔断与 `invocationId` 取消。
- `mobile/test/local_media_proxy_test.dart`（Phase 2）：验证一次性 Token 鉴权、HLS `.m3u8` 分片 URI 改写、Header/Cookie 透传与退播撤销。
- `mobile/test/plugin_library_sync_test.dart`（Phase 3）：验证 `sourceKey::workId` 隔离、LWW 合并、Tombstone 删除同步与凭据脱敏。

### 9.2 分阶段真机验收清单

- **Phase 1 验收**：Windows & Android 均能订阅测试插件仓库 → 安装 `wnacg`（漫画）与 `book18`（小说）→ 正常浏览、搜索、阅读（验证封面隐藏、OpenCC 简繁、桌面快捷键）→ 验证手动 Cookie 导入与退出清零 → 验证桌面本地热重载生效 → 导出脱敏配置在另一端导入成功。
- **Phase 2 验收**：安装 `hanime1`（CF 浏览器模式）与原生视频源 → 验证过盾弹窗与一键网页登录 Cookie/UA 同步 → 在开启 SOCKS5/HTTP 代理下通过 `LocalMediaProxyServer` 流畅播放 MP4/HLS、切换清晰度、全屏与老板键静音。
- **Phase 3 验收**：跨源搜索按分类并发返回且单源超时不卡死整体 → 开启 Windows 内置 `DesktopLanServer`，手机扫码双向同步仓库清单与多源进度（确认 Cookie 未同步）→ 验证既有 JM 全部功能零退化。
