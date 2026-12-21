<div align="center">

<img src="assets/logo.png" width="96" height="96" alt="JMlis Logo" />

# JMlis

**顺手、耐看、随时随地都能接着看的双端漫画阅读与管理站**

PC 暖纸阅读面板 · 手机局域网 / 外出直连双模式 · 轻小说 & 创作者专栏 · 双向 OpenCC 繁简转换 · Liquid Glass 液态玻璃浮层 · SQLite 跨端同步

[**快速上手**](#-三分钟跑起来) · [**PC 与 App 预览**](#-界面预览) · [**技术细节**](#-工程架构与技术细节) · [**下载发行版 (Releases)**](https://github.com/Yalis0910/JMlis/releases) · [**问题反馈 (Issues)**](https://github.com/Yalis0910/JMlis/issues)

<p>
  <a href="https://github.com/Yalis0910/JMlis/releases"><img src="https://img.shields.io/github/v/release/Yalis0910/JMlis?style=flat-square&color=25414A&label=Release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/Version-2.8.4-25414A?style=flat-square" alt="Version 2.8.4" />
  <img src="https://img.shields.io/badge/Web-React%2019%20%2B%20TS-0f172a?style=flat-square" alt="Web: React 19 + TS" />
  <img src="https://img.shields.io/badge/Mobile-Flutter%20Android-1e293b?style=flat-square" alt="Mobile: Flutter Android" />
  <img src="https://img.shields.io/badge/Server-FastAPI%20%2B%20SQLite-2a7b62?style=flat-square" alt="Server: FastAPI + SQLite" />
  <a href="https://github.com/Yalis0910/JMlis/actions/workflows/build-app.yml"><img src="https://img.shields.io/github/actions/workflow/status/Yalis0910/JMlis/build-app.yml?branch=master&style=flat-square&label=CI" alt="CI Status" /></a>
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-Noncommercial%20(%E7%A6%81%E6%AD%A2%E5%95%86%E7%94%A8)-c53d43?style=flat-square" alt="License: PolyForm Noncommercial 1.0.0" /></a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/hero-dark.webp" />
  <source media="(prefers-color-scheme: light)" srcset="assets/screenshots/hero-light.webp" />
  <img src="assets/screenshots/hero-light.webp" width="100%" alt="JMlis PC 端与 App 端界面预览（已关闭漫画封面显示）" />
</picture>

<sub>以上预览由本地构建的 Web 前端与移动端界面规范合图生成，演示全程开启「关闭漫画封面显示」隐私状态，榜单与书名仅作展示用途。</sub>

</div>

> **为什么折腾 JMlis？**
>
> 在浏览器里直接翻漫画经常遇到两件烦心事：要么页面杂、加载慢，条漫反混淆图片刷半天还容易裂图；要么在电脑上下好想躺床上用手机继续看，进度却不同步，出了门连不上家里的服务又彻底看不了。
>
> **JMlis** 就是为了把这两件事一次理顺：电脑上跑一个安静的本地服务端 + 暖纸风 Web 面板，手机上装一个能自动切换**「在家连内网 / 出门切直连」**的 Flutter App，顺便把**封面隐私隐藏**和**阅读进度同步**也一并做了。

---

## 用起来怎么样（核心亮点）

- **操作层用玻璃，看漫画留在暖纸上**：没有花哨乱闪的特效，白天的 **暖纸白 (`#F3F2ED`)** 和晚上的 **深海夜读 (`#0E1619`)** 都是专门调过的低刺激底色，只有顶栏、搜框、悬浮按钮这些控件层才用 Liquid Glass 液态玻璃。
- **在家飞快，出门不断档**：手机连上家里 Wi-Fi 自动走电脑局域网服务端，直接读硬盘里的本地书库和双上限缓存，支持从 Web 设置页生成 **局域网配对串 / 二维码** 一键配对；出门切流量后自动转为手机端直连解密，支持章节/归档离线缓存，回家连上内网自动双向 LWW 合并进度（含删除 Tombstone 与路径脱敏）。
- **漫画、轻小说与创作者一站浏览**：除漫画阅读外，Web 与 App 均已内置**轻小说（Novel）阅读与收藏体系**（支持简/繁本地瞬时切换与章节评论）及**创作者（Creator）专栏与作品浏览**，满足多体裁阅读需求。
- **三语界面、双向 OpenCC 与多维屏蔽规则**：双端原生支持**简体中文 / 繁體中文 / English** 三语切换，内置离线 OpenCC 词库（繁转简 `tw2sp` + 简转繁 `s2twp`）自动转换远端标题/标签/正文；支持**「显示漫画封面」隐私开关**、**标签 / 作者 / 标题多维黑名单（精确/包含）**与**自动列表标签补全**，同时支持**云端收藏标签 + 本地常用标签**跨端同步。
- **双端四模式沉浸阅读与书签**：PC 端与手机端均支持**纵向条漫、单页左→右、单页日漫右→左、双页跨页**四种模式；支持 `Ctrl + K`（`⌘ + K`）全局玻璃检索、首页专题**「查看更多」完整分页**、网格列数密度调节、**双指/滚轮缩放与平移**、**背景切换 / 自动滚动**、**长按复制作品 ID**，以及**带备注的阅读书签**。
- **追漫追踪、本地书库刮削与多格式下载**：服务端自动扫描本地文件夹、`.zip` / `.cbz` 与 `.pdf`，支持**格式/进度/来源筛选排序**、**在线元信息一键刮削与手动编辑**、**云端连载追踪一键导入与更新检测**、**多选章节/整单批量下载**（支持 `文件夹 / ZIP / CBZ / PDF / 长图` 及**按章节独立打包**、去重、失败自动重试与桌面通知），以及**全量阅读数据 JSON 备份与恢复**。
- **节点测速调度与安全防护**：Web 与手机直连均支持 **API / HTML / 图床 CDN 节点测速与一键置顶**；图片与媒体代理采用后台并发池 + 磁盘双上限 LRU 与 **ETag `304` 协商缓存**，内置严格 SSRF 防护、Cookie 隔离及 PIN 锁防暴力枚举与令牌吊销机制；移动端采用**前台优先加载队列**与有限并发 Isolate 解码，支持 **Android 应用内自动检查更新与分 ABI APK 安装**。

---

## 界面预览

### 1. PC 端：暖纸实体画布 × 着色玻璃浮层

<p align="center">
  <img src="assets/screenshots/pc-showcase.webp" width="100%" alt="JMlis PC Web 端界面与 Ctrl+K 快捷搜索演示" />
</p>

- **顶部悬浮胶囊导航栏与 PWA 支持**：集成在「探索 / 排行分类 / 轻小说 / 创作者 / 本地书库 / 下载队列 / 我的收藏」等核心入口之间，切换时有阻尼弹簧滑动指示器；支持 PWA (`manifest.webmanifest`) 安装为桌面/主屏独立应用。
- **`Ctrl + K` 着色玻璃全局检索与标签协同**：随时按下快捷键呼出全局检索（支持车号直达、作者、标签与 `+包含 -排除` 组合词），首页推荐专题支持**「查看更多」**完整分页；集成热门标签、云端收藏标签与本地常用标签管理面板。
- **Chromium 实时边缘折光与三语 OpenCC**：在 Chrome / Edge 等 Chromium 内核浏览器里启用基于解析圆角法线的 SVG `<feDisplacementMap>` 边缘折光与 `1px` 定向高光（Firefox / Safari 平滑降级）；内置三语界面与 `opencc-js` 双向繁简转换。
- **漫画与轻小说双阅读器**：漫画阅读器采用上下悬浮双胶囊 HUD，支持纵向/单页/双页跨页、曜石/纯黑/暖纸背景切换、自动滚动、缩放平移、带备注书签与正倒序切换；轻小说阅读器支持字体调节、背景切换、章节目录/评论与本地简繁瞬时切换。
- **一站式管理台**：集成书库格式/进度/来源筛选、**单章或整本导出（ZIP / CBZ / PDF）**、**在线刮削 / 元信息编辑**、**批量下载（含按章节独立打包与桌面通知）**、**云端追踪导入与更新检测**、**节点测速与置顶**、**多维黑名单**、**数据 JSON 备份恢复**以及**手机配对二维码生成**。

### 2. App 端：在家连内网，出门切直连

<p align="center">
  <img src="assets/screenshots/app-showcase.webp" width="100%" alt="JMlis Flutter App 局域网模式与外出直连模式双主题演示" />
</p>

- **局域网模式（LAN Server）**：连接家里电脑的 `server/`，右上角亮起绿色 `● 局域网` 状态胶囊，直接读取本地已下载书库、控制电脑端后台下载任务（含 CBZ / 按章节打包）并复用磁盘缓存；支持扫码或粘贴 Web 端生成的 **`jmlis://` 配对串**一键导入地址与 PIN Token。
- **外出直连模式（Direct JM）**：离开家连不上内网时自动（或手动）切为手机直连禁漫，右上角切换为 `● 直连`，内置 Dart 版 `JmCrypto`（Token 签名 + AES-ECB 解密）与并发限流 `JmImageDecoder`（Isolate 条带还原），支持**API / 图床 CDN 节点并发测速与置顶**、章节及外部 ZIP/CBZ 导入离线缓存与双向 LWW 同步（含删除 Tombstone）。
- **移动全能阅读与标签黑名单体系**：支持漫画四模式缩放阅读、轻小说沉浸阅读（悬浮胶囊 HUD + 本地 OpenCC 简繁瞬时切换）、创作者专栏与作品大图浏览、探索页标签聚合中心（云端/本地常用标签 + 分类标签块）、Settings 独立「黑名单与标签」页（标签/作者/标题多维规则），以及**应用内检查 GitHub Releases 更新并直接下载安装**。
- **为单手操作打磨的手感**：底部悬浮 `LiquidCapsuleNavBar` 支持左右滑动切换页面，配合 `SpringSimulation` 按压缩放、拖拽拉伸与 `420ms` 弹性回弹；支持网格列数密度调节与动态封面格式（GIF/WebP）原样透传。

<details>
<summary><strong>技术细节：服务端架构、缓存策略、同步与安全边界（点击展开）</strong></summary>

- **统一本地服务端 (`server/`)**：基于 **FastAPI + aiosqlite + Pydantic** 构建 API v2（默认监听 `0.0.0.0:8800`）。封装并扩展标准 `jmcomic`（`jm_adapter.py` + `jm_extra.py`，支持 `api` APP 端与 `html` 网页端双通道切换、401/301 自动重试及节点测速置顶），覆盖漫画发现、搜索、详情/推荐/评论、**轻小说全套接口 (`/novel/*`)**、**创作者专栏 (`/creator/*`)**、**标签收藏与热门标签 (`/user/favorite-tags`, `/discovery/hot-tags`)**、**云端追踪导入 (`/sync/tracked/import-cloud`)**、账号登录与每日签到日历。
- **非阻塞图片与媒体代理、SSRF 防护与双上限 LRU 缓存**：封面拉取、漫画分片反混淆（`/media/image`）与通用媒体代理（`/media/asset`）均在异步单飞去重 + 受控线程池中执行，附带 `ETag` 支持 `304 Not Modified`。代理链路强制剥离会话 Cookie、禁用自动重定向并逐跳校验目标 IP/Magic Bytes/响应大小，严防 SSRF 与凭证泄露；磁盘缓存受 `image_cache_max_files`（默认 `5000`）与 `image_cache_max_size_mb`（默认 `2048 MB`）约束按 LRU 清理。
- **SQLite 持久化、本地书库刮削与批量下载**：下载队列、阅读历史、书签、本地书单、追漫列表、偏好同步与专辑标签元数据缓存（`AlbumMetaCacheRepository`）持久化存储于 `server/data/jm_panel.db`；支持单本/按章节独立打包下载（`folder` / `zip` / `cbz` / `pdf` / `long_img`）、任务去重、失败指数退避自动重试与 SSE (`/api/v2/download/events`) 实时推送；本地书库支持文件夹、多归档 ZIP/CBZ、多 PDF 扫描、单章导出与 `.jmlis-meta.json` 伴生元信息刮削编辑。
- **跨端进度与偏好同步、追漫检测与全量备份**：Web 与 App 阅读历史、书签、本地书单（含删除 Tombstone）、连载追踪及偏好（`quick_tags`、`blocked_tags`）均按 `updated_at` 执行 Last-Write-Wins (LWW) 增量合并；同步持久化层自动对内网封面 URL 与 `token` 参数脱敏；支持 `/sync/tracked*` 批量检测更新与 `/sync/backup` / `/sync/restore` 全量备份恢复。
- **局域网配对与强化 PIN 保护**：可在 Web 设置页开启 PIN 码锁，接口与受保护本地资源自动校验 `X-Panel-Token` / `token`（密钥存于 `server/data/.secret.key`）；内置 **IP 级 PIN 解锁限流（429 锁定）** 与 **`pin_token_version` 令牌版本吊销**（修改或关闭 PIN 立即作废旧令牌）；`/system/network-info` 自动探测局域网 IPv4 并生成 `jmlis://connect?...` 配对串与二维码。

</details>

---

## 三分钟跑起来

### 1. 启动 PC 服务端与 Web 面板

需要 **Python 3.10+** 与 **Node.js 20+**（首次构建前端后，日常启动只依赖 Python）。

**Windows 用户（最省事）**：直接双击根目录的 [`start-panel.bat`](./start-panel.bat)，脚本会自动检查并构建 `web/dist`，然后拉起服务。

**命令行手动启动（Windows / macOS / Linux 通用）**：

```bash
# 1. 安装服务端依赖
pip install -e "./server[dev]"

# 2. 构建 Web 前端（首次运行或更新前端代码后执行）
cd web
npm install
npm run build
cd ..

# 3. 启动服务（默认监听 http://0.0.0.0:8800）
# Windows CMD: set PYTHONPATH=server && python -m app.main
# PowerShell:  $env:PYTHONPATH="server"; python -m app.main
# Linux/macOS: PYTHONPATH=server python -m app.main
```

启动后在浏览器打开 `http://127.0.0.1:8800` 即可。手机或平板在同一 Wi-Fi 下，访问 `http://<你的电脑局域网IP>:8800` 也能直接用 Web 版或给 App 填入服务地址。

### 2. 获取或构建 Android App

- **不想自己配 Flutter 环境（推荐）**：直接前往 [GitHub Releases](https://github.com/Yalis0910/JMlis/releases) 下载已发布的 `JMlis-v<version>.apk`，或在 [GitHub Actions · CI & Build](https://github.com/Yalis0910/JMlis/actions/workflows/build-app.yml) 最新一次成功运行的产物中获取安装包；已安装旧版 App 可直接在「我的与设置 → 检查应用更新」中下载安装新版。
- **本机已安装 Flutter SDK**：

```bash
cd mobile
flutter create . --platforms=android --project-name jmlis --org com.jmlis.app
flutter pub get
dart run flutter_launcher_icons
flutter analyze
flutter test
flutter build apk --release
```

### 3. 本地开发测试命令

```bash
# 后端单元测试
python -m pytest server/tests -v

# Web 前端类型检查与生产构建
cd web && npm run build
```

---

## 可能会遇到的小问题 (FAQ)

- **怎么彻底隐藏漫画封面，防止在公共场合社死？**
  打开 **系统设置（Web 右上角齿轮 / App「我的」页）→ 关闭「显示漫画封面」**。设置会即时生效，列表、继续阅读、本地书库和详情页背景图都会立刻收起，只保留安全占位图标。
- **手机 App 怎么连上电脑的服务端？**
  确保电脑防火墙放行了 `8800` 端口。可在电脑 Web 设置页的「手机 App 局域网配对」中查看本机内网地址、扫描二维码或复制 `jmlis://connect?...` 配对串，再在手机 App「我的与设置」里点击「粘贴配对串快速导入」一键完成连接（也可手动填写 `http://<电脑内网IP>:8800` 与 PIN Token）。连不上内网时 App 会自动切回「直连」模式。
- **图片加载慢或偶尔失败怎么办？**
  可以在 Web 设置页切换协议通道（`APP 端` 接口信息更全，`HTML 端` 支持副分类检索）、调整图片并发线程数，或者直接在漫画页面点击「重试」。本地缓存目录和下载目录也都能在设置页里自定义修改。

<details>
<summary><strong>工程目录一览（点击展开）</strong></summary>

```text
JMlis/
├── assets/                   # README 品牌图标与双端展示配图
├── server/                   # FastAPI + SQLite 异步本地服务端 (API v2 + SSE + 本地书库 + LRU 缓存)
│   ├── app/
│   │   ├── api/v2/           # 发现、搜索、详情、轻小说、创作者、媒体代理、下载队列、同步、系统与用户接口
│   │   ├── core/             # 配置管理、线程池执行器、PIN 锁与限流鉴权
│   │   ├── db/               # SQLite 连接与仓储层（含元数据缓存与同步脱敏）
│   │   └── services/         # jmcomic 适配/扩展 (jm_extra)、图片/媒体代理解码、下载调度、本地书库扫描
│   └── tests/                # 后端自动化测试套件
├── web/                      # React 19 + TypeScript + Vite + Tailwind CSS v4 (Liquid Glass 面板)
│   └── src/
│       ├── components/liquid/ # LiquidGlass 光学容器、ComicCard、NovelCard、TagCollectSheet、Capsule Dock
│       ├── features/         # 探索、排行分类、轻小说、创作者、本地书库、下载队列、收藏历史、阅读器、设置
│       ├── i18n/ & utils/    # 三语词条、OpenCC 双向简繁转换、多维黑名单与标签同步工具
│       └── stores/           # Zustand 本地状态持久化（主题、阅读模式、封面开关、屏蔽词等）
├── mobile/                   # Flutter Liquid Glass + Cupertino 混合双模式 App
│   ├── assets/               # 应用图标与 OpenCC 离线词库（tw2sp / s2twp）
│   ├── lib/
│   │   ├── core/             # 三语 i18n、OpenCC 引擎、HTML 清洗、Dart 版 JmCrypto 与 Isolate 图片解码
│   │   ├── data/             # LAN Server 与 Direct JM 双数据源及混合控制调度
│   │   └── presentation/     # 探索、排行、轻小说、创作者、书架、详情、阅读器、设置与液态玻璃组件
│   └── test/                 # Flutter 单元测试套件
├── .github/workflows/        # GitHub Actions CI & Android APK 自动打包
└── start-panel.bat           # Windows 一键启动脚本
```

</details>

---

## 许可协议与非商用声明

- 本项目（`Copyright (c) 2026 Yalis0910`）采用 **[PolyForm Noncommercial License 1.0.0](./LICENSE)** 发布，**明确禁止任何商业用途**。
- **允许范围**：仅限个人学习、技术研究、实验测试与个人/家庭非营利自托管使用；在遵守本协议的前提下进行非商业二次修改或分发时，须完整保留原项目链接（[`Yalis0910/JMlis`](https://github.com/Yalis0910/JMlis)）及 [`LICENSE`](./LICENSE) 许可条款。
- **禁止范围**：严禁将本项目代码、构建产物（Web 面板 / 服务端 / Android APK）或衍生修改版本用于任何商业销售、收费部署、付费合集打包、商业引流、内置广告或其他营利性用途。
- **上游致谢**：协议底层依赖 [`jmcomic`](https://github.com/hect0x7/JMComic-Crawler-Python) 仍遵循其上游 MIT License；界面视觉与动效遵循 Liquid Glass 分层材质规范设计。
- 如果这个小项目刚好帮到了你，欢迎点个 Star，或者在 [Issues](https://github.com/Yalis0910/JMlis/issues) 里聊聊你的使用体验和想法。
