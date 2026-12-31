# JMlis 插件协议扩展与多形态布局交互开发计划

> 适用项目：JMlis（Unified Flutter Windows x64 + Android 客户端 `e:\Yang\JMComic-Web-Panel`）与官方插件仓库 `E:\Yang\JMlis-Plugin`  
> 目标协议：`JMlis Plugin Contract v1` 向后兼容扩展（保持 `apiVersion: 1`，客户端目标版本 `3.2.0`）  
> 文档状态：待审阅定稿（尚未修改业务代码）  
> 关联基准文档：[PLUGIN_ARCHITECTURE_PLAN.md](./PLUGIN_ARCHITECTURE_PLAN.md)

---

## 1. 文档定位与背景痛点诊断

### 1.1 现有插件生态分类盘点（共 73 个插件）

经对 `E:\Yang\JMlis-Plugin\index.json` 与 `plugins/*/main.js` 的全量梳理，当前 73 个插件已覆盖 6 类差异极大的内容媒介：

| 内容形态 | `type / category` | 数量 | 代表插件 |
| --- | --- | --- | --- |
| 漫画 / 同人 / 图集 | `comic / doujin`、`comic / gallery`、`mixed / doujin` | 10 | `ehentai`、`nhentai`、`pica`、`wnacg`、`cosplaytele`、`nudecosplay`、`pixibb`、`pornpics`、`xiuren`、`acfan` |
| 插画图站 | `comic / illustration`、`comic / other` | 4 | `danbooru`、`gelbooru`、`yandere`、`pixiv` |
| 社交 / 吃瓜图文混合源 | `mixed / feed`、`mixed / other` | 6 | `twitter`、`reddit`、`myfans`、`feed51cg`、`feedheiliao`、`feedmrds` |
| 竖屏短视频 | `video / shortvideo` | 8 | `tikporn`、`redgifs`、`shorties`、`fyptt`、`fansly`、`popkontv_shortvideo`、`soop_shortvideo`、`swag_shortvideo` |
| 长视频 / 番剧 / JAV / AI 短剧 / 录播 / 直播 / ASMR | `video / adult`、`jav`、`anime`、`aiDrama`、`recording`、`live`、`asmr` | 37 | `pornhub`、`jable`、`missav`、`hanime1`、`iwara`、`drama91`、`soop`、`jasmr` 等 |
| 小说 | `novel / novel` | 8 | `alicesw`、`book18`、`canovel`、`cool18`、`literotica`、`lushstories`、`storiesonline`、`story69` |

### 1.2 现有协议与 UI 的 4 大结构性痛点

1. **浏览布局过于单一，强绑定传统页码翻页**：
   `jmlis.d.ts` 与 `plugin_models.dart` 中 `browseLayout` / `feeds[].layout` 仅支持 `'grid' | 'list'`，且 `PluginBrowseScreen` 强依赖底部 `LiquidPaginationBar`（每次翻页清空列表并跳回顶部），刷社交媒体和短视频时割裂感极强。
2. **列表与详情模型过度“漫画书架中心化”**：
   `PluginWorkItem` 仅有单张 `cover`、单行 `title`、`subtitle` 与基础计数，缺少**作者头像/Handle（`author`）**、**正文摘要（`content`）**、**发布时间（`publishedAt`）**、**社区/频道标识（`community`）**、**多图/视频内联附件数组（`media[]`）**、**结构化互动计数（`stats`）** 以及 **点赞状态（`isLiked`）**。导致 `twitter`、`reddit`、`myfans`、`feed51cg` 被迫把一条富媒体动态压成小封面方块，点进详情又套用漫画章节页模板。
3. **短视频消费链路冗余**：
   8 个 `shortvideo` 源及 X 视频集目前必须走「**网格挑片 → 进入详情页 → 点击播放 → 退出回网格**」4 步流程，缺少竖屏上下滑自动播放 + 右侧互动/评论抽屉体验。
4. **两处现网协议缺口已存在**：
   `twitter/main.js` 已经实现了原站点赞 `interaction(workId, { type: 'like', value })` 与游标评论分页 `CommentPage.cursor`，但客户端 `plugin_models.dart` 与 `plugin_controller.dart` 尚未解析和透传 `liked` 状态与评论 `cursor`。

---

## 2. 核心设计理念与架构取舍

### 2.1 黄金分层原则（不变）

> **插件只声明语义化布局原型 + 输出结构化富数据，绝不编写 UI/HTML/CSS；所有原生界面渲染、Liquid Glass / 暖纸主题、`CoverPrivacyMode` 隐私保护、Windows / Android 适配、代理与安全边界 100% 由 Flutter 本体统一接管。**

### 2.2 3 项关键架构取舍（克制与高 ROI）

| 决策项 | 本方案选择 | 放弃的重型做法 | 原因 |
| --- | --- | --- | --- |
| **布局配置粒度** | **5 种高内聚内容原型（约定优于配置）**：在 `grid / list` 外新增 `timeline`、`shortVideo`、`masonry` | 暴露 `PluginPresentation` 8 个正交 UI 开关 | 避免插件作者（及 AI 生成插件）配出矛盾组合（如 `grid` 配 `post` 详情配 `shortVideo` 打开方式），协议心智成本减半 |
| **协议版本策略** | **保持 `apiVersion: 1` 渐进式可选扩展** | 升级至 `apiVersion: 2` | `PluginRepositoryManager.supportedApiVersion` 仍为 `1`，`index.json` 零破坏；老客户端（`<= 3.1.2`）自动忽略新字段并平滑回退 `browseLayout: 'grid' | 'list'` |
| **看图与媒体查看器** | **卡片内多图左右滑 + 轻量全屏灯箱** | 全屏跨帖二维视频/图文混排查看器 | 避开“双指缩放 vs 左右滑切图 vs 上下滑切帖 vs 视频进度条”多重手势打架；更贴近 X.com 真实消费心智（时间线纵刷 + 帖内横滑 + 单帖灯箱/视频直播） |

### 2.3 整体分层架构图

```mermaid
flowchart TB
    subgraph Protocol["协议层（apiVersion: 1 渐进向后兼容）"]
        P1["manifest.layout / feeds[].layout\ngrid | list | timeline | shortVideo | masonry"]
        P2["可选覆盖：pagination / detailLayout\n（含 Item / Detail 级 detailLayout 混排路由）"]
        P3["富数据字段：WorkItem & WorkDetail\nauthor / content / publishedAt / community / communitySearch / media[] / stats / isLiked / topComment / locked"]
        P4["缺口补齐：CommentPage.cursor\ninteraction(type: 'like')"]
    end

    subgraph Resolver["客户端视图解析器（初始默认 + 自由切换 + 偏好记忆）"]
        R1["浏览优先级：用户偏好(SharedPreferences) >\nfeed.layout > manifest.layout >\nbrowseLayout > category 智能默认"]
        R2["详情优先级：detail.detailLayout >\npreview.detailLayout > feed 约定 >\nmanifest 约定 > 'standard'"]
        R3["旧插件按 category 自动增强\nshortvideo→shortVideo | illustration→masonry | feed→timeline"]
        R4["老客户端(<=3.1.2)自动忽略新字段\n平滑回退 browseLayout: grid / list"]
    end

    subgraph SharedPlayer["共享单实例播放器底座"]
        SP["PluginFeedPlayerController\n(唯一活跃 media_kit.Player + 25s 内存预解析 + 代理 Token 即时吊销)"]
    end

    subgraph Views["客户端五大原生视口（Windows + Android 自适应）"]
        V1["timeline 社交图文流（皮皮虾/X 4 大热区）\n无限滚动 + 帖内多图横滑/视频原地播放 + 轻量灯箱 + post 边播边刷评论"]
        V2["shortVideo 竖屏沉浸流\n上下滑自动循环播放 + 顶栏级联筛选 + 右侧互动/评论抽屉 + 一键切回网格"]
        V3["masonry 插画/图集瀑布流\n保留真实 coverAspect + 轻量大图看图器 + gallery 详情"]
        V4["grid / list 经典视图\n漫画 / 长视频 / 小说 / 直播 零退化保留"]
    end

    Protocol --> Resolver --> Views
    SP --> V1
    SP --> V2
```

---

## 3. 插件协议扩展规范（双仓单一事实源，`apiVersion: 1` 兼容）

### 3.1 布局与分页声明（TypeScript 契约）

```ts
export type PluginBrowseLayout = 'grid' | 'list' | 'timeline' | 'shortVideo' | 'masonry';
export type PluginPaginationMode = 'paged' | 'infinite';
export type PluginDetailLayout = 'standard' | 'post' | 'gallery';

export interface PluginFeedDef {
  key: string;
  label: string;
  mediaType?: PluginConcreteMediaType;
  /** Legacy alias for `mediaType`. */
  mediaKind?: PluginConcreteMediaType;
  /** 初始默认布局（新运行时支持全部 5 种；推荐老插件仍保持 grid/list 或显式配合 browseLayout 回退） */
  layout?: PluginBrowseLayout;
  /** 可选覆盖分页模式，缺省跟随 layout 约定 */
  pagination?: PluginPaginationMode;
  /** 可选覆盖详情页模板，缺省跟随 layout 约定 */
  detailLayout?: PluginDetailLayout;
  options?: PluginFilterDef[];
}

export interface JmlisPluginDefinition {
  // ...既有 apiVersion: 1 全部字段保持不变...

  /**
   * 新版语义化初始默认布局（可选）。
   * 推荐同时保留旧字段 `browseLayout: 'grid' | 'list'` 作为老客户端回退值。
   */
  layout?: PluginBrowseLayout;
  /** 老客户端兼容字段：保持 'grid' | 'list'；新运行时若未声明 `layout` 也会兼容读取 5 种值 */
  browseLayout?: PluginBrowseLayout;
  /** 可选覆盖分页方式；缺省按 layout 自动推导 */
  pagination?: PluginPaginationMode;
  /** 可选覆盖详情页模板；缺省按 layout 自动推导 */
  detailLayout?: PluginDetailLayout;
}
```

#### 约定默认联动表（约定优于配置）

| `layout` | 默认 `pagination` | 默认 `detailLayout` | 默认点击行为 |
| --- | --- | --- | --- |
| `'timeline'` | `'infinite'` | `'post'` | 卡片内多图左右滑 / 视频直接播放；点击媒体进轻量灯箱，点击正文/评论进帖子式详情 |
| `'shortVideo'` | `'infinite'` | `'standard'`（按需从浮层打开） | 直接进入全屏竖屏上下滑自动播放流；右侧抽屉看评论与互动 |
| `'masonry'` | `'infinite'` | `'gallery'` | 点击卡片进轻量大图看图器左右滑切相邻作品/图集，可一键进详情看标签与评论 |
| `'grid'` | `'paged'` | `'standard'` | 保持现有体验零变化 |
| `'list'` | `'paged'` | `'standard'` | 保持现有体验零变化 |

### 3.2 富数据模型扩展（`PluginWorkItem` & `PluginWorkDetail`）

```ts
export interface PluginAuthorProfile {
  name: string;
  /** 例如 "@elonmusk"、"u/artist" */
  handle?: string;
  /** 须为公网 HTTPS（443 端口、非 IP），由 PluginUrlGuard 统一校验 */
  avatar?: string;
  /** 点击头像或作者/UP主名直接跳站内作者流（如 acfan 传 { filters: { userId } }，twitter 传 { keyword: '@handle' }） */
  search?: PluginSearchTarget;
}

export interface PluginMediaAttachment {
  type: 'image' | 'video';
  /** 原图 URL（image 常用；video 播放时优先走 videos(workId, chapterId) 现取签名地址） */
  url?: string;
  /** 缩略图 / 视频首帧封面 URL */
  preview?: string;
  /** 宽/高比，限定 (0.2, 5.0) */
  aspect?: number;
  width?: number;
  height?: number;
  /** 视频时长文本，如 "0:45" */
  duration?: string;
  /** 关联 detail/videos/chapter 的分集或视频索引 ID（例如 twitter 的 "v:0"） */
  chapterId?: string;
  /** 无障碍/图片说明文本 */
  alt?: string;
  /** 源站付费或锁定模糊预览标记（例如 myfans） */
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
```

在 `PluginWorkItem` 与 `PluginWorkDetail` 上新增以下**全部可选**字段（旧字段 `cover`、`authors`、`subtitle`、`description`、`views`、`likes`、`uploaded`、`authorSearch` 完全兼容并作为回退源）：

```ts
// 新增可选字段（适用于 PluginWorkItem 与 PluginWorkDetail）
detailLayout?: PluginDetailLayout;   // Item / Detail 级详情模板覆写（混排搜索/本地书架精准路由）
author?: PluginAuthorProfile;        // 作者/UP主资料（含头像、@handle 与站内跳转 search）
content?: string;                    // 完整或摘要动态正文，用于 timeline 内联排版
publishedAt?: string;                // ISO 8601 或相对时间字符串
community?: string;                  // 社区/圈子/话题/板块名，如 "cos"、"吃瓜"、"r/art"
communitySearch?: PluginSearchTarget;// 与 authorSearch 对称，点击圈子/话题胶囊跳站内筛选流
media?: PluginMediaAttachment[];     // 内联 1~N 个图片/视频混排附件（同帖内可同时包含 image 与 video）
stats?: PluginWorkStats;             // 结构化互动统计
isLiked?: boolean | null;            // 原站点赞状态
isFavorited?: boolean | null;        // 原站收藏/书签状态（WorkItem 新增，WorkDetail 已有）
topComment?: PluginComment;          // 可选热评/神评外露（供皮皮虾风格 timeline 卡片底部展示一行浅灰热评）
locked?: boolean;                    // 付费/试看锁定提示角标
```

| 新增字段 | 适用模型 | 作用说明 |
| --- | --- | --- |
| `detailLayout` | `WorkItem` / `WorkDetail` | 覆盖 Feed/Manifest 级详情模板（如 `acfan` 全局搜索同时返回 `comic`、`video`、`post` 时精准进对应详情页） |
| `author` | `WorkItem` / `WorkDetail` | 结构化作者/UP 主信息，`author.search` 支持点击头像直达作者作品/动态流 |
| `content` | `WorkItem` / `WorkDetail` | 信息流卡片正文内容（缺失时回退 `subtitle` / `description`） |
| `publishedAt` | `WorkItem` / `WorkDetail` | 发布时间（缺失时回退 `uploaded`） |
| `community` | `WorkItem` / `WorkDetail` | 所属社区 / 圈子 / 话题名称 |
| `communitySearch` | `WorkItem` / `WorkDetail` | 与 `authorSearch` 对称；点击 `#圈子` 胶囊直接复用 `PluginBrowseScreen(initialFilters: ...)` 跳进对应话题流 |
| `media` | `WorkItem` / `WorkDetail` | 原生支持单帖内 `image` + `video` 混排数组：卡片内横向滑动，点图进灯箱放大，点视频原地播放 |
| `stats` | `WorkItem` / `WorkDetail` | 结构化 `views` / `likes` / `comments` / `reposts` / `bookmarks` 互动计数 |
| `isLiked` / `isFavorited` | `WorkItem` / `WorkDetail` | 原站点赞与收藏状态 |
| `topComment` | `WorkItem` / `WorkDetail` | 可选热评/神评预览；若站点列表接口自带热评，卡片底部外露一行浅灰神评卡片，点击直进评论区 |
| `locked` | `WorkItem` / `WorkDetail` | 付费 / 试看锁定角标提示 |

### 3.3 补齐两处现网协议缺口

1. **评论游标分页**：
   - `PluginCommentPage` 新增 `cursor?: string | null` 与 `total?: number`。
   - `comments(workId, req)` 入参正式支持 `req.cursor`：`{ page?: number; cursor?: string; parentId?: string }`。
   - `PluginController.fetchComments()` 透传 `cursor`，修复 `twitter` 等游标评论源翻页失败问题。
2. **原生点赞互动**：
   - `PluginInteractionResult` 新增 `liked?: boolean | null`（解析兼容 `json['liked'] ?? json['isLiked']`）。
   - `interaction(workId, { type: 'like' | 'favorite' | 'subscribe', value, folder? })` 成为客户端一等公民，直接驱动 `timeline`、`shortVideo` 与 `post` 详情页的点赞按钮乐观更新与失败回滚。

### 3.4 「初始默认 + 按能力自由切换 + 偏好记忆」机制

**核心承诺：插件声明的 `layout` 只是初始默认布局，绝不固定死。**

#### 优先级解析链（`resolvePluginViewConfig`）

1. **用户手动偏好**（持久化于 `SharedPreferences`，键为 `pluginKey::feedKey`，缺省回退 `pluginKey`；仅当该值仍在当前插件允许的 `supportedLayouts` 集合内时生效）；
2. **`feed.layout`**（单个 Feed 显式声明，例如 X 的「视频集」默认 `shortVideo`）；
3. **`manifest.layout`**（插件全局新字段）；
4. **`manifest.browseLayout`**（兼容旧字段）；
5. **`category` 智能默认**（零改动赋能存量 64 个旧插件）：
   - `shortvideo` → `shortVideo`
   - `illustration` → `masonry`
   - `feed` → `timeline`
   - `novel` → `list`
   - 其余类别 → `grid`

#### 按能力约束的可切换布局矩阵

避免把无意义的布局强塞给不匹配的插件（如纯小说切短视频流）：

| 插件形态 / 判定条件 | 初始默认布局 | 右上角可自由切换的布局集合 | 切换控件形式 |
| --- | --- | --- | --- |
| **短视频源**（`layout == 'shortVideo'` 或 `category == 'shortvideo'`，且具备 `videos`） | `shortVideo` | `shortVideo` ↔ `grid` ↔ `list` | 沉浸态顶栏悬浮网格图标秒切；菜单可切 `list` / 恢复默认 |
| **社交图文源**（`layout == 'timeline'` 或 `category == 'feed'`） | `timeline` | `timeline` ↔ `masonry` ↔ `grid` ↔ `list`（若该 Feed 标为 `mediaType: 'video'` 且有 `videos`，额外包含 `shortVideo`） | 弹出紧凑布局选择器（含「恢复插件默认」） |
| **插画 / 图集源**（`layout == 'masonry'` 或 `category == 'illustration'`） | `masonry` | `masonry` ↔ `grid` ↔ `list` | 弹出紧凑布局选择器（含「恢复插件默认」） |
| **传统漫画 / 长视频 / 小说 / 直播** | 沿用 `grid` 或 `list` | `grid` ↔ `list` | 保持现有点击图标一键直切，零额外负担 |

**关键体验保障**：
- **数据零重拉**：在同一 Feed 下切换任何布局时，直接复用内存中已加载的 `_items`、`_page`、`_pageCursors`、`_hasNext` 状态，**不重新发网络请求**。
- **分页模式联动**：若从 `grid (paged)` 切换到 `timeline (infinite)`，后续自动改为触底追加；若从 `infinite` 切回 `paged`，保留当前已加载数据并展示翻页栏（切换页码正常跳页）。

### 3.5 混合多形态大站与社区帖子生态闭环（以 `acfan` 为标杆）

像 `acfan` 这样同时包含**漫画 + 动漫 + 视频 + 社区动态 + 全局混排搜索**的大型综合站点，无需拆分成多个插件，通过「**Feed 级默认布局 + Item 级详情形态 + 社区双向跳转钩子**」即可完整闭环：

1. **同插件内多 Feed 分化布局**：
   以 `acfan` 的 4 个 Feed 为例：
   - `comics`（漫画）→ `layout: 'grid'`（竖版书架网格 + 排序/状态/标签筛选 + 翻页条）
   - `anime`（动漫）→ `layout: 'grid'`（横版视频网格 + 分类/排序筛选 + 翻页条）
   - `videos`（视频）→ `layout: 'grid'`（横版视频网格 + 排序筛选 + 翻页条）
   - `community`（动态社区）→ `layout: 'timeline'`（皮皮虾/X 风格社区信息流 + 分类/话题/UP主动态筛选 + 无限滚动 + 帖内多图横滑 + 视频原地播放 + 评论）
2. **混排搜索与本地书架的 Item 级详情路由优先级**：
   当 `acfan` 全局搜索「全部」或打开本地书架时，同一列表可能混合返回 `comic:1`、`video:2`、`post:3`。客户端按以下优先级决定详情模板：
   > **`detail.detailLayout` > `preview.detailLayout` > `feed` 约定 > `manifest` 约定 > `'standard'`**
   - `comic:*` → 默认 `'standard'`（标准漫画详情 + 章节目录 + 漫画阅读器）
   - `video:*` → 默认 `'standard'`（标准视频详情 + 分集 + 视频播放器）
   - `post:*` → 声明 `detailLayout: 'post'`（无论从「动态」Tab、全局混排搜索还是本地收藏点入，永远打开帖子式详情页）
3. **社区生态双向闭环**：
   - **圈子 / 话题 / 板块直达**：`community` + `communitySearch`（与 `authorSearch` 对称），例如 `acfan` 传 `{ keyword: '', filters: { coterie: '64a7c4e9...' } }`、`reddit` 传 `r/art`；信息流卡片与帖子详情渲染为可点击 `#圈子` 胶囊，直接复用 `PluginBrowseScreen(initialFilters: ...)` 跳进对应圈子流。
   - **作者 / UP 主头像直达**：`author.search`，例如 `acfan` 传 `{ keyword: '', filters: { userId: '12345' } }`、`twitter` 传 `{ keyword: '@handle' }`；点击卡片头部头像或昵称直接看该 UP 主全部动态。
   - **图文 + 视频混排帖原生支持**：同一帖子的 `media[]` 可同时携带 `image` 和 `video` 附件，卡片内横向滑动，滑到图片点开灯箱缩放，滑到视频直接原地播放。
   - **热评外露**：若列表接口自带精选/热门评论，通过可选 `topComment` 在卡片底部外露一行浅灰神评，点击直达评论区。

---

## 4. 客户端五大视口与交互详细设计（Windows + Android 双端适配）

### 4.1 浏览页双分页引擎与既有筛选/功能 100% 保留（`PluginBrowseScreen`）

- **既有能力零损失保留**：
  - 在 `timeline`、`masonry`、`grid`、`list` 四种滚动布局下，顶部整套控制区（**搜索框、联想词、Feed 标签栏、单选/多选动态级联筛选 `dependsOn`/`filterOptions`、本地书架、原站收藏夹与文件夹、账号与插件设置、黑名单规则**）**100% 原封不动保留**；切换布局只替换下方 `contentSliver`，不打断任何筛选状态。
  - 在 `shortVideo` 全屏沉浸模式下，顶部悬浮半透明胶囊条集成：**返回 + Feed 切换 + 筛选按钮**（当当前 Feed 声明了 `options` 时显示；点击直接弹出原有的 `showPluginMultiFilterSheet` / 单选筛选弹窗，例如 `redgifs` 的 4 层级联筛选 `tagGroup → tagRange → tag → sort`，确认后立即刷新短视频流）**+ 搜索入口 + 一键切回网格图标**。
- **`paged` 模式**：完全保留现有 `LiquidPaginationBar` 与单页替换逻辑，确保既有测试与漫画/长视频用户习惯零退化。
- **`infinite` 模式**：
  - `_items` 改为累计列表并按 `item.id` 去重追加；
  - 集成 `CupertinoSliverRefreshControl` 下拉刷新（刷新时重置 `_pageCursors` 并清库重拉第 1 页）；
  - 监听 `_scrollCtrl`：当 `extentAfter < 600` 且 `!_loading && !_loadingMore && _hasNext` 时自动静默触发 `_loadMore()`；
  - 底部状态条支持 3 态：`加载中…` / `加载失败，点击重试` / `已加载全部`。

### 4.2 `timeline` 社交图文流（皮皮虾 / X 风格 4 大热区）+ 轻量大图灯箱 + `post` 详情页

- **容器排版**：Android 端全宽流式卡片（留适当边距与分隔线）；Windows 桌面端自动居中于 `maxWidth: 680` 阅读列，兼顾舒适行宽与 Liquid Glass 质感。
- **单条 `PluginTimelineCard` 的 4 个清晰热区**：

```text
┌──────────────────────────────────────────────┐
│ [头像] 作者名 · @handle · 2小时前   [#圈子]  │ ← 热区①：点头像/作者进作者流；点 #圈子 进社区/话题流
├──────────────────────────────────────────────┤
│ 这里是帖子正文内容，超长自动折叠，可展开……     │ ← 热区②：点正文/空白进帖子详情（完整正文 + 评论）
├──────────────────────────────────────────────┤
│ ┌──────────────────────────────────────────┐ │
│ │  [图片] 1/4（卡片内可左右滑，点图全屏放大）│ │ ← 热区③：点媒体不跳页直接消费
│ │  或 [视频] ▶ 原地直接起播 [🔊静音][⛶全屏] │ │
│ └──────────────────────────────────────────┘ │
├──────────────────────────────────────────────┤
│  ♡ 1.2k     💬 86     ☆ 收藏       ↗ 原链接  │ ← 热区④：点赞/收藏就地生效；点💬弹半屏评论抽屉
├──────────────────────────────────────────────┤
│  [热评] 某网友：这条神评直接外露…（可选）     │ ← 可选：存在 topComment 时展示，点击直达评论区
└──────────────────────────────────────────────┘
```

  1. **热区① 头部作者 / 圈子栏**：圆形 `PluginCoverImage` 头像（回退首字母/图标）+ 作者名 + `@handle` + 相对时间（`publishedAt`）+ 右上角可点击 `#圈子` 胶囊（`community` / `communitySearch`）与锁定/类型角标。点击头像或昵称通过 `author.search` 跳站内作者流，点击 `#圈子` 通过 `communitySearch` 跳话题筛选流。
  2. **热区② 正文区**：当 `title` 与 `content` 不同（如 Reddit / 吃瓜）时加粗展示标题 + 正文最多 5 行（超长可点「展开全文」）；当为推文形态（无独立标题）时直接排版正文，高亮 `#hashtag` 与 `@mention`（点击触发站内搜索）。点击正文或卡片空白处进入 `post` 详情页。
  3. **热区③ 内联媒体区（不跳页直接消费）**：
     - **单图 / 多图**：按真实 `aspect`（夹逼至 `[0.62, 1.9]`）渲染圆角卡片；多图或图视混排（`media.length >= 2`）提供**水平可滑动 `PageView` 轮播 + 右上角 `1/N` 页码胶囊 + 底部圆点指示 + 桌面端左右悬浮切换箭头**。点击任意图片**直接打开轻量全屏大图灯箱**并定位到对应索引，退出仍在原滚动位置。
     - **视频原地播放（皮皮虾式核心体验）**：默认**点击封面上的 ▶ 才原地起播**（不强行自动播，省流量且天然兼容隐私模式与桌面体验），通过共享的 `PluginFeedPlayerController` 在卡片内展示细进度条与静音开关；点右下角 `[⛶ 全屏]` 时携带当前 `positionSeconds` **无缝接力**进入完整 `VideoPlayerScreen`，无需从 `00:00` 重看；`blurred`/`locked` 叠加磨砂锁徽标。
  4. **热区④ 底部互动栏**：
     - **点赞 / 收藏**：外层就地乐观更新并调用 `interaction()` 同步原站（失败自动回滚）；
     - **评论（💬）**：直接弹出**半屏评论抽屉**（支持游标分页与楼中楼），下滑关闭后外层信息流滚动位置和正在播放的视频均不丢失；
     - **原链接**：系统浏览器打开或复制原站链接；
     - **热评外露（可选）**：若 `topComment` 存在，卡片底部展示一行浅灰热评摘要，点击直达评论区。
- **轻量全屏大图灯箱（`PluginLightboxViewer`）**：
  - 聚焦纯图片浏览，支持当前帖子多图（或瀑布流相邻插画）左右滑动切换；
  - 支持双击放大 / 双指缩放（`InteractiveViewer`），**缩放比例 `> 1.01` 时自动锁定外层 `PageView` 滑动**，彻底杜绝手势冲突；
  - 悬浮极简顶/底栏：返回、`2/4` 页码、保存原图/系统分享（如需要）、打开完整详情页；
  - Windows 桌面端快捷键：`←` / `→` 切图，`Esc` 退出。
- **`post` 帖子式详情页（`PluginDetailScreen` 新分支）**：
  - 头部作者头像 + `@handle` + 发布时间 + `#圈子` 胶囊 + 关注/订阅按钮；
  - 完整可选择/可复制正文；
  - 内联多图/视频横向轮播区（**若帖子包含视频，直接在详情页顶部通过共享 `PluginFeedPlayerController` 原地播放**；点击图片进灯箱缩放）；
  - 标签胶囊 + 统一互动栏（点赞、原站收藏、本地收藏、下载、原链接）；
  - 下方紧跟游标分页评论线程（支持 `cursor` 加载更多与楼中楼回复展开），实现皮皮虾式「**上面视频照播、下面刷神评**」的连贯体验。

### 4.3 共享单实例播放器底座（`PluginFeedPlayerController`）

为避免 `timeline` 卡片原地播放、`shortVideo` 竖屏沉浸流、`post` 帖子详情页重复造轮子并杜绝多 `mpv` 实例爆内存或串音，三处视口**统一共用 `PluginFeedPlayerController`**：

| 调用场景 | 播放触发与交互策略 | 资源回收时机 |
| --- | --- | --- |
| **`timeline` 卡片原地播放** | 默认**点击 ▶ 起播**；点 B 视频时自动停 A 并回退封面；底部配细进度条、静音开关与 `[⛶ 全屏]` 带 `positionSeconds` 无缝接力至 `VideoPlayerScreen` | 切换到另一条、视频卡片划出屏幕可见区超过阈值、切走页面、触发老板键或进入 `blur`/`hide` 隐私模式 |
| **`shortVideo` 竖屏沉浸流** | 滑入活跃页并经隐私校验后**自动循环起播**；后台静默预解析 `index + 1` 视频地址与下两条封面 | 滑动切页、切走页面、触发老板键或 `dispose()` |
| **`post` 帖子详情页** | 详情页顶部视频原地播放，下方自由滚动刷评论与楼中楼（支持从卡片播到一半点击 `[⛶ 全屏]` 或进详情延续进度） | 离开详情页、触发老板键或 `dispose()` |

**内存与安全铁律**：
- 全栈同一时刻维持 **唯一 1 个活跃 `media_kit.Player` + `VideoController`**，切换活跃目标时立即 `CancelToken.cancel()` 取消旧解析并调用 `LocalMediaProxyServer.instance.revokeSession()` 吊销旧代理 Token；
- `PluginController` 内存级视频源预解析缓存设定 **TTL 25 秒、上限 6 条、退出页面或切换插件即清空，绝对禁止落盘**；
- 自动接入现有 `VideoPlayerErrorHelper`、`fallbackHosts` 容错、Android `hwdec=mediacodec-copy`、桌面老板键（Boss Key 立刻静音暂停并吊销代理 Token）与 `CoverPrivacyMode` 拦截。

### 4.4 `shortVideo` 竖屏短视频沉浸流（TikTok / Reels 风格）

#### 单活跃播放器与代理会话复用时序图

```mermaid
sequenceDiagram
    actor User as 用户
    participant Pager as 垂直 PageView
    participant Screen as PluginShortVideoScreen
    participant FeedPlayer as PluginFeedPlayerController
    participant Ctrl as PluginController(25s 内存缓存)
    participant Proxy as LocalMediaProxyServer

    User->>Pager: 上滑切换 index → index+1
    Pager->>Screen: onPageChanged(index+1)
    Screen->>FeedPlayer: activate(index+1)
    FeedPlayer->>Ctrl: 取消旧页 CancelToken
    FeedPlayer->>Proxy: revokeSession(oldProxyToken)
    FeedPlayer->>FeedPlayer: pause() / 清空旧源
    alt 隐私模式为 blur/hide 且未解锁本条
        Screen-->>User: 显示模糊/隐藏遮罩与「预览当前视频」按钮
    else 可直接播放
        FeedPlayer->>Ctrl: fetchVideoSources(workId, epId) (优先命中内存缓存)
        Ctrl-->>FeedPlayer: 返回视频源列表 (不落盘)
        FeedPlayer->>Proxy: registerSession(url, headers, fallbackHosts)
        Proxy-->>FeedPlayer: 返回 loopback URI + token
        FeedPlayer->>FeedPlayer: open(loopbackURI) 并自动循环播放
    end
    Screen-)Ctrl: 后台静默 prefetchVideoSources(index+2)
    opt 距末尾 <= 3 条且 hasNext
        Screen-)Pager: 调用 onLoadMore() 续拉下一批短视频
    end
```

- **手势与浮层**：
  - **单击**：暂停/继续（居中图标反馈）；
  - **双击**：快速点赞（支持 `interaction` 时）或本地收藏（带心形动效）；
  - **长按**：2.0x 倍速快进（复用 `VideoLongPressBoostHelper`）；
  - **底部细进度条**：可拖动定位，带当前/总时长气泡；
  - **右侧垂直浮层**：作者头像（点进作者流）、点赞、收藏（本地/原站）、评论按钮（弹出半屏评论 BottomSheet / 桌面右侧面板）、清晰度或跳转完整 `VideoPlayerScreen`、详情/下载入口；
  - **顶部悬浮胶囊栏**：返回、Feed 切换、**筛选按钮（透传既有 `showPluginMultiFilterSheet` / 动态级联筛选）**、搜索、**一键切回网格视图（网格图标）**。
- **隐私模式适配**：
  - `CoverPrivacyMode.blur` / `hide` 下默认遮罩并暂停自动起播，单次点击「预览当前视频」才解除遮罩并开始播放，滑动到下一条立即恢复隐私保护。
- **Windows 桌面端剧场模式**：
  - 居中 9:16 视频画布 + 左侧/底侧上下条快捷按钮 + 右侧可折叠评论与信息侧栏；
  - 支持鼠标滚轮切视频（带 `350ms` 防抖）以及快捷键：`↑`/`↓` 或 `J`/`K` 切换上下条、`Space` 播停、`M` 静音、`Esc` 返回。

### 4.5 `masonry` 插画/图集瀑布流 + `gallery` 详情页

- **零外部依赖纯 Flutter 最短列分配算法**：
  - 根据窗口宽度与全局 `hybrid_grid_columns` 设置动态计算列数（手机 2~3 列，桌面 3~6 列）；
  - 每张卡片按 `coverAspect` 计算图片高度，并将极端比例夹逼在 `[0.45, 2.2]` 区间（缺省回退 `0.75`），避免单张超长条破坏列平衡；
  - 兼容 `CustomScrollView` 无限滚动与下拉刷新。
- **卡片与详情**：
  - 瀑布流卡片弱化文字边框，角标精简展示多图页数（如 `4P`）、视频时长与分级/媒体徽标，底部仅留 1~2 行标题与画师/点赞数；
  - 点击卡片默认打开轻量看图器，支持左右滑浏览当前页瀑布流相邻插画（单作品多页时优先展开多页）；右上角随时可进入 `gallery` 大图画廊详情查看完整命名空间标签、作者系列与评论。

### 4.6 `grid` / `list` 经典视图

- 完全保持现有视觉与交互零改动、零退化。

---

## 5. 双仓文件级分阶段实施计划（Phase 1 → Phase 6）

### Phase 1：双仓共享协议层与运行时
- `[MODIFY]` `e:\Yang\JMComic-Web-Panel\mobile\assets\plugins\jmlis_runtime.js`
- `[MODIFY]` `E:\Yang\JMlis-Plugin\tools\jmlis_runtime.js`（两份文件必须保持 SHA-256 100% 一致）
  - 在 `Jmlis.register()` 与 `normalizeRegisteredFeeds()` 中解析、校验并透传 `layout`（5 枚举）、`pagination`、`detailLayout`；兼容旧 `browseLayout` 与 `feeds[].layout`。
- `[MODIFY]` `e:\Yang\JMComic-Web-Panel\mobile\lib\plugins\models\plugin_models.dart`
  - 新增枚举：`PluginBrowseLayout`、`PluginPaginationMode`、`PluginDetailLayout`；
  - 新增数据类：`PluginAuthorProfile`、`PluginMediaAttachment`、`PluginWorkStats`、`ResolvedPluginViewConfig` 与 `resolvePluginViewConfig(...)`；
  - 扩展 `PluginManifest`、`PluginFeedDef`、`PluginWorkItem`、`PluginWorkDetail`（新增 Item/Detail 级 `detailLayout`、`communitySearch`、`topComment`、`author`、`content`、`publishedAt`、`community`、`media`、`stats`、`isLiked`、`isFavorited`、`locked`）、`PluginCommentPage`（`cursor` / `total`）、`PluginInteractionResult`（`liked`）。
- `[MODIFY]` `e:\Yang\JMComic-Web-Panel\mobile\lib\plugins\providers\plugin_controller.dart`
  - `fetchComments()` 增加可选参数 `String? cursor` 并透传给插件；
  - 新增内存级视频源预解析缓存（TTL 25s、上限 6 条、退出即清、永不落盘）。
- `[MODIFY]` `e:\Yang\JMComic-Web-Panel\mobile\pubspec.yaml`、`mobile\lib\core\network\app_updater.dart`
  - 客户端版本号升级为 `3.2.0`（保留 `PluginRepositoryManager.supportedApiVersion = 1`）。

### Phase 2：浏览页多布局引擎、无限流与偏好记忆
- `[MODIFY]` `e:\Yang\JMComic-Web-Panel\mobile\lib\presentation\plugins\plugin_browse_screen.dart`
  - 支持 `paged` 与 `infinite` 双分页状态机（下拉刷新、按 `id` 去重追加、距底 `< 600px` 自动续拉、失败重试条）；
  - 顶部布局切换按钮升级为「按能力集合切换 + 内存数据零重拉 + `SharedPreferences` 偏好记忆」；
  - 当活跃布局为 `shortVideo` 时直接渲染沉浸短视频流并悬浮胶囊栏；
  - 统一根据当前布局分派卡片点击路由。
- `[MODIFY]` `e:\Yang\JMComic-Web-Panel\mobile\lib\presentation\plugins\plugin_widgets.dart`
  - 新增布局中文标签/图标映射与紧凑布局选择弹窗（含「恢复插件默认」）。

### Phase 3：共享播放器底座 + 社交图文流 + 轻量大图灯箱 + 帖子式详情页
- `[NEW]` `e:\Yang\JMComic-Web-Panel\mobile\lib\presentation\plugins\plugin_feed_player_controller.dart`
  - 共享单实例播放器底座（供 `timeline` 卡片原地播放、`shortVideo` 竖屏沉浸流、`post` 详情页顶部边播边刷评论三处共用）：管理唯一活跃 `media_kit.Player`、切换/划出视口即停并吊销 `LocalMediaProxyServer` Token、`[⛶ 全屏]` 带 `positionSeconds` 接力至 `VideoPlayerScreen`、老板键与 `CoverPrivacyMode` 联动。
- `[NEW]` `e:\Yang\JMComic-Web-Panel\mobile\lib\presentation\plugins\plugin_timeline_view.dart`
  - 皮皮虾 / X 风格社交信息流卡片 4 大热区与 Sliver（桌面 680px 居中阅读列、作者与 `#圈子` 跳转、折叠正文与 `#tag` 点击、内联多图横向轮播、视频原地播放与全屏接力、点赞乐观更新与回滚、💬 半屏评论抽屉、可选 `topComment` 热评外露）。
- `[NEW]` `e:\Yang\JMComic-Web-Panel\mobile\lib\presentation\plugins\plugin_lightbox_viewer.dart`
  - 轻量全屏纯图片灯箱（左右切图、双击/双指缩放并锁定外层滑动、`← →`/`Esc` 快捷键、`CoverPrivacyMode` 适配）。
- `[MODIFY]` `e:\Yang\JMComic-Web-Panel\mobile\lib\presentation\plugins\plugin_detail_screen.dart`
  - 按 `detail.detailLayout > preview.detailLayout > feed > manifest` 支持 `'post'`（帖子式详情，视频顶部原地播放 + 下方游标评论线程）、`'gallery'`（大图画廊详情）与 `'standard'`（现有零退化）；
  - 补齐 `_originLiked` 点赞交互与评论 `_commentCursor` 游标分页。

### Phase 4：竖屏短视频沉浸流
- `[NEW]` `e:\Yang\JMComic-Web-Panel\mobile\lib\presentation\plugins\plugin_short_video_screen.dart`
  - 可独立 Push 打开或内嵌于 `PluginBrowseScreen`；
  - 复用 `PluginFeedPlayerController` + 邻项预热 + 代理 Token 即时吊销 + 顶栏级联筛选按钮 + 半屏评论抽屉 + 隐私遮罩 + 桌面 9:16 剧场与键盘/滚轮/老板键适配。

### Phase 5：插画/图集瀑布流
- `[NEW]` `e:\Yang\JMComic-Web-Panel\mobile\lib\presentation\plugins\plugin_masonry_view.dart`
  - 纯 Flutter 最短列分配瀑布流组件，兼容全局 `gridColumns` 与无限滚动，点击进轻量大图看图器。

### Phase 6：`E:\Yang\JMlis-Plugin` 契约、工具链、模板与 10 个代表插件深度适配
- `[MODIFY]` `E:\Yang\JMlis-Plugin\jmlis.d.ts`、`PLUGIN_DEV_GUIDE.md`
  - 同步新枚举与可选富数据字段契约（含 `detailLayout`、`communitySearch`、`topComment`）及向后兼容写法规范。
- `[MODIFY]` `E:\Yang\JMlis-Plugin\tools\publish_plugins.mjs`、`tools\test_plugin.mjs`
  - 校验 `layout`、`pagination`、`detailLayout` 枚举值；
  - 校验 `WorkItem.media[]`、`WorkDetail.media[]`、`author.avatar` 的 HTTPS/443/非 IP/SSRF 安全规则及 `aspect` 范围。
- `[NEW]` `E:\Yang\JMlis-Plugin\templates\social_template.js`、`templates\shortvideo_template.js`
  - 社交图文流模板与竖屏短视频模板（纳入 `--check-templates` 强校验）。
- `[MODIFY]` 首批深度适配 **10 个代表插件**（均保留旧版 `browseLayout: 'grid' | 'list'` 回退值）：

| 类别 | 插件路径 | 核心适配要点 |
| --- | --- | --- |
| 全混合 + 社区生态 | `plugins/acfan/main.js` | `comics` / `anime` / `videos` 保持 `grid` + 分页，`community` 声明 `layout: 'timeline'`；`post:*` 返回 `detailLayout: 'post'`、`author.search`（`userId`）、`community`/`communitySearch`（`coterie`）与图文视频混排 `media[]` |
| 社交图文流 | `plugins/twitter/main.js` | `推荐`→`timeline`、`图集`→`masonry`、`视频集`→`shortVideo`；全量输出 `author`、`content`、`publishedAt`、`media[]`（含 `chapterId: 'v:0'`）、`stats`、`isLiked`、`isFavorited` |
| 社交图文流 | `plugins/reddit/main.js` | 默认 `timeline` + `infinite` + `post`；输出 `community: 'r/...'`、`communitySearch`、`author`、`content`、`media[]`（gallery 多图与视频）、`stats` |
| 社交图文流 | `plugins/myfans/main.js` | 默认 `timeline`；输出 `author`、`content`、`publishedAt`、`media[]`（保留 `blurred: true` 付费模糊标记）、`locked` |
| 社交图文流 | `plugins/feed51cg/main.js` | 默认 `timeline`；复用已有 `coverImagesOfCard()` 输出多图 `media[]` 预览与 `publishedAt`、`community` |
| 竖屏短视频 | `plugins/tikporn/main.js` | 默认 `shortVideo` + `infinite`；补齐 `author`、`stats` |
| 竖屏短视频 | `plugins/redgifs/main.js` | 默认 `shortVideo` + `infinite`；补齐 `author`、`stats` 与精确 `coverAspect` |
| 竖屏短视频 | `plugins/shorties/main.js` | 默认 `shortVideo` + `infinite`；补齐 `author`、`stats` |
| 插画瀑布流 | `plugins/danbooru/main.js` | 默认 `masonry` + `infinite` + `gallery`；输出 `media: [{ type: 'image', url, preview, aspect }]` |
| 插画瀑布流 | `plugins/pixiv/main.js` | 默认 `masonry` + `infinite` + `gallery`；补齐 `author`（画师/头像）、`stats`、精确 `coverAspect` |

- `[UPDATE]` `E:\Yang\JMlis-Plugin\index.json`（由 `publish_plugins.mjs --check-templates` 重新生成并校验，确保向后兼容）。

---

## 6. 关键工程风险与防护约束

1. **双仓运行时一致性风险**：`mobile/assets/plugins/jmlis_runtime.js` 与 `JMlis-Plugin/tools/jmlis_runtime.js` 每次改动必须做 SHA-256 校验，防止模拟器与真机行为漂移。
2. **`media_kit` 多实例与代理 Token 泄漏风险**：短视频流严格禁止为非活跃项创建 `Player`；切页、后台挂起、老板键隐藏、`dispose()` 四条路径均须无条件取消 `CancelToken` 并吊销 `LocalMediaProxyServer` 会话。
3. **新增 URL 安全校验面**：`media[].url`、`media[].preview`、`author.avatar` 必须统一经 `PluginUrlGuard` 校验（强制 HTTPS、443 端口、禁裸 IP 与内网 SSRF）；Cookie/UA 仅向命中 `manifest.domains` 的域名注入。
4. **隐私保护全视口一致性**：`timeline`、`masonry`、轻量灯箱、`shortVideo` 均须遵循 `CoverPrivacyMode`（`show` / `blur` / `hide`）；短视频在模糊/隐藏模式下不得自动起播曝光画面。
5. **手势冲突防护**：灯箱内 `InteractiveViewer` 放大态锁定外层 `PageView` 横滑；`shortVideo` 模式禁用水平滑动切 Feed（仅顶栏点击切换），防止与进度条/系统侧滑返回打架。
6. **存量回归防护**：现有 40+ 个 Flutter 测试文件（特别是 `plugin_browse_pagination_test.dart`、`plugin_mixed_media_test.dart`、`plugin_cover_blur_preview_test.dart`、`video_player_controls_test.dart`）必须保持 100% 通过。

---

## 7. 验证与验收计划

### 7.1 Flutter 自动化测试与静态分析

在 `e:\Yang\JMComic-Web-Panel\mobile` 下新增 3 组测试文件：
- `test/plugin_presentation_protocol_test.dart`：验证 `layout` / `pagination` / `detailLayout` 解析、浏览与详情双优先级链（含 Item/Detail 级 `detailLayout` 覆写）、旧 JSON 零破坏兼容、`author` / `media[]` / `stats` / `isLiked` / `communitySearch` / `topComment` / `CommentPage.cursor` 解析。
- `test/plugin_timeline_and_masonry_test.dart`：验证 `timeline` 无限滚动触底续加载、多图轮播指示器、卡片原地视频播放互斥与划出视口自动停播/全屏接力、💬 半屏评论抽屉、点赞乐观更新与失败回滚、`timeline`/`shortVideo` 下既有动态级联筛选保留、`masonry` 最短列分列渲染、以及布局切换复用内存数据不发新请求与偏好持久化。
- `test/plugin_short_video_and_lightbox_test.dart`：验证 `shortVideo` 垂直切页取消前序请求与吊销旧代理会话、`CoverPrivacyMode.blur/hide` 拦截不自动起播、轻量灯箱缩放锁滑与切换。

执行命令：

```powershell
cd e:\Yang\JMComic-Web-Panel\mobile
flutter analyze
flutter test
```

### 7.2 插件仓库校验与模拟联调

```powershell
# 1. 确认双仓 jmlis_runtime.js 哈希完全一致
$h1 = (Get-FileHash 'e:\Yang\JMComic-Web-Panel\mobile\assets\plugins\jmlis_runtime.js').Hash
$h2 = (Get-FileHash 'E:\Yang\JMlis-Plugin\tools\jmlis_runtime.js').Hash
if ($h1 -ne $h2) { throw "jmlis_runtime.js mismatch!" } else { Write-Host "OK: $h1" }

# 2. 全仓 73 插件 + 新增模板校验并刷新 index.json
cd E:\Yang\JMlis-Plugin
node tools/publish_plugins.mjs --dry-run --check-templates
node tools/publish_plugins.mjs --check-templates
node tools/publish_plugins.mjs --check

# 3. 逐个严格校验 10 个代表插件
foreach ($p in @('acfan','twitter','reddit','myfans','feed51cg','tikporn','redgifs','shorties','danbooru','pixiv')) {
  node tools/publish_plugins.mjs --dry-run --strict --plugin $p
  node tools/test_plugin.mjs $p --dry-validate
}
```

### 7.3 手工验收清单（Android + Windows 桌面端）

- **全混合插件与社区生态（`acfan`）**：`comics` / `anime` / `videos` 保持经典网格与各自筛选，切到 `community` 自动变成无限信息流；全局搜索「全部」及本地收藏中分别点击 `comic:*`、`video:*`、`post:*` 精准进入对应详情模板；点击 `#圈子` 与 UP 主头像正确跳入对应筛选流。
- **社交图文流与皮皮虾式体验（`twitter` / `reddit` / `myfans` / `feed51cg`）**：默认进入无限时间线；卡片内点击图片直开轻量灯箱缩放与左右滑，点击视频**卡片内原地起播**且滑走自动停播、点 `[⛶ 全屏]` 延续当前进度进 `VideoPlayerScreen`；点 `💬` 弹半屏评论抽屉不丢滚动位置；进 `post` 详情可「上面视频照播、下面刷神评」并支持游标翻页；切换 `twitter` 顶部 Feed 分别呈现「推荐=信息流 / 图集=瀑布流 / 视频集=短视频流」。
- **竖屏短视频流与级联筛选（`tikporn` / `redgifs` / `shorties`）**：进入即全屏上下滑自动播放，切页无串音无闪烁，距末尾自动续加载；`redgifs` 在沉浸态顶栏打开筛选按钮可完整操作 4 层级联筛选并刷新视频流；右侧可打开半屏评论抽屉/点赞/收藏/切清晰度；点顶部网格图标秒切网格且不重拉请求。
- **插画瀑布流（`danbooru` / `pixiv`）**：竖图/方图/宽图按真实比例错落排列无裁切，点开轻量看图器流畅左右滑。
- **布局偏好记忆**：手动切换某个插件布局后退出重进，偏好正确保留；选择「恢复插件默认」后回到插件声明值。
- **隐私与桌面快捷键**：模糊/隐藏模式下各新视口均不暴露未打码画面；Windows 端 `↑↓`、`←→`、`Space`、`M`、`Esc`、滚轮防抖及老板键静音吊销会话均响应正常。

---

## 8. 后续演进预留（不在本期范围）

1. **其余 63 个插件渐进富化**：未改造前已自动通过 `category` 推导获得默认视图增强（如其余 5 个 `shortvideo` 源立即可上下滑、`gelbooru`/`yandere` 立即可看瀑布流）；后续可按需逐步补齐 `author`、`media[]`、`stats`。
2. **直播 / ASMR 专属卡片视觉微调**：如直播在线人数徽标、ASMR 专辑封面音频播放快捷入口，可作为下一轮轻量增量需求推进。
