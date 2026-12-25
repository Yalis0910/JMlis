<div align="center">

<img src="assets/logo.png" width="96" height="96" alt="JMlis Logo" />

# JMlis

**顺手、耐看、随时随地都能接着看的 Windows 桌面 + Android 跨端漫画阅读站**

原生 Windows 桌面客户端（秒开 · 全局老板键 · 自由视口 · 系统托盘 · 免 Python 内置局域网共享）· Android 桌面同步 / 局域网 / 外出直连三模式 · 轻小说 & 创作者专栏 · 双向 OpenCC 繁简转换 · Liquid Glass 液态玻璃浮层 · 可选无头 SQLite 同步服务端

[**快速上手**](#三分钟跑起来) · [**PC 与 App 预览**](#界面预览) · [**核心亮点**](#核心亮点) · [**下载发行版 (Releases)**](https://github.com/Yalis0910/JMlis/releases) · [**问题反馈 (Issues)**](https://github.com/Yalis0910/JMlis/issues)

<p>
  <a href="https://github.com/Yalis0910/JMlis/releases"><img src="https://img.shields.io/github/v/release/Yalis0910/JMlis?style=flat-square&color=25414A&label=Release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/Version-3.0.0-25414A?style=flat-square" alt="Version 3.0.0" />
  <img src="https://img.shields.io/badge/Desktop-Flutter%20Windows-0f172a?style=flat-square" alt="Desktop: Flutter Windows" />
  <img src="https://img.shields.io/badge/Mobile-Flutter%20Android-1e293b?style=flat-square" alt="Mobile: Flutter Android" />
  <img src="https://img.shields.io/badge/Server-FastAPI%20Headless%20(Optional)-2a7b62?style=flat-square" alt="Server: FastAPI Headless (Optional)" />
  <a href="https://github.com/Yalis0910/JMlis/actions/workflows/build-app.yml"><img src="https://img.shields.io/github/actions/workflow/status/Yalis0910/JMlis/build-app.yml?branch=master&style=flat-square&label=CI" alt="CI Status" /></a>
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-Noncommercial%20(%E7%A6%81%E6%AD%A2%E5%95%86%E7%94%A8)-c53d43?style=flat-square" alt="License: PolyForm Noncommercial 1.0.0" /></a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/hero-dark.webp" />
  <source media="(prefers-color-scheme: light)" srcset="assets/screenshots/hero-light.webp" />
  <img src="assets/screenshots/hero-light.webp" width="100%" alt="JMlis Windows 原生桌面端与 Android App 界面预览（已开启封面隐私隐藏）" />
</picture>

<sub>以上预览依据 JMlis 同源 Flutter Windows 桌面端与 Android 移动端界面规范绘制，演示全程开启「封面隐私隐藏」状态，榜单与书名仅作展示用途。</sub>

</div>

> **为什么折腾 JMlis？**
>
> 在浏览器里直接翻漫画经常遇到两件烦心事：要么页面杂、加载慢，条漫反混淆图片刷半天还容易裂图；要么在电脑上下好想躺床上用手机继续看，进度却不同步，出了门连不上家里的服务又彻底看不了。
>
> **JMlis** 就是为了把这两件事一次理顺：PC 端现已彻底告别浏览器与 Python 依赖，重构为**开箱即用的原生 Windows 桌面客户端**（秒开、可缩为侧边小窗、支持全局老板键与托盘常驻，并**内置纯 Dart 局域网同步与离线书库共享**），配合同源 **Android App** 实现**「在家扫码连电脑 / NAS，出门自动切直连」**，顺手把**封面隐私隐藏（含自定义占位图）**与**双向繁简转换**也一并做到位。

---

## 核心亮点

- **原生 Windows 桌面 × Android 同源构建，暖纸画布配液态玻璃**：白天采用低刺激暖纸底色（桌面 `#F5F6F4` / 移动 `#F3F2ED`），夜间切换深海夜读（桌面 `#0B1216` / 移动 `#0E1619`）。桌面端采用自定义无边框顶栏 + 响应式侧边导航栏，窗口可自由缩至 `360×560` 侧边小窗并自动切换底部悬浮胶囊栏，支持**全局唤醒 / 老板键（默认 `Alt + Shift + J`）**、**系统托盘常驻**、**窗口置顶**与**多显示器位置记忆**。
- **免装 Python 跨端同步：在家连电脑 / 内网，出门切直连**：Windows 客户端内置纯 Dart 局域网共享服务（自动识别物理网卡，过滤 Clash / WSL / Docker 等虚拟网卡），开启后在设置页自动生成**配对二维码与 `jmlis://` 配对串**，手机扫码即可双向 LWW 合并阅读历史、书签、追漫、本地书单与标签偏好，并直读电脑离线书库；出门切流量自动切回手机直连解密，也继续兼容可选无头 FastAPI + SQLite 服务端用于 NAS 长期归档。
- **漫画、轻小说与创作者一站浏览**：双端原生内置**轻小说（Novel）阅读、历史进度同步与收藏体系**（支持简/繁本地瞬时切换、字体/背景调节与章节评论）及**创作者（Creator）专栏与作品浏览**；桌面端在左侧「专区」栏提供 `Ctrl + 5 / 6` 一键直达。
- **三语界面、双向 OpenCC 与多维隐私/屏蔽体系**：支持**简体中文 / 繁體中文 / English** 三语切换，内置离线 OpenCC 词库（繁转简 `tw2sp` + 简转繁 `s2twp`）自动转换远端标题/标签/正文；支持**隐藏/模糊漫画封面**及**自定义本地隐私占位图**、**Android 生物识别应用锁**、**标签 / 作者 / 标题多维黑名单**与评论过滤，支持**云端收藏标签 + 本地常用标签**跨端同步。
- **双端四模式沉浸阅读与高性能引擎**：支持**纵向条漫、单页左→右、单页日漫右→左、双页跨页**四种模式与**带备注阅读书签**；桌面端针对宽屏自动居中约束条漫阅读宽度，支持 `Ctrl + K` 快速搜索、`Ctrl + 1~6` 切页、`F11` 全屏、`H` 藏浮层及 `WASD` / 方向键 / 滚轮操作；底层采用 **Skia GPU 条带反混淆解码**、受控并发池、磁盘媒体缓存与 **SWR 瞬时快照**，冷启动与弱网切换更顺滑。
- **离线目录无损迁移、节点测速与无感应用内更新**：桌面端支持**自定义离线下载目录与一键无损迁移**（校验文件完整性并原子重写索引），双端支持章节及外部 ZIP/CBZ 导入离线缓存与 **API / 图床 CDN 节点并发测速置顶**；Windows 提供免 UAC 的 Inno Setup 安装包（支持**应用内静默更新并自动重启**）与绿色便携 ZIP，Android 支持**分 ABI 断点续传更新与直接安装**。

---

## 界面预览

### 1. PC 端：原生 Windows 桌面客户端（自由视口 × 零依赖局域网共享）

<p align="center">
  <img src="assets/screenshots/pc-showcase.webp" width="100%" alt="JMlis Windows 原生桌面端局域网共享二维码、离线目录与快捷键托盘演示" />
</p>

- **自定义无边框顶栏与响应式双态布局**：顶部集成 `Ctrl + K` 快捷搜索胶囊、连接/局域网共享状态指示、一键切明暗主题、一键切换隐私隐藏封面、窗口置顶以及原生风格 Windows 窗口控制按钮；宽屏展示可折叠左侧导航栏（`探索 / 排行 / 书架` + 专区 `轻小说 / 创作者` + 账号卡），窄窗（`< 840px`，最小 `360×560`）自动切换为移动端风格底部悬浮胶囊栏，方便挂在屏幕一侧阅读。
- **内置纯 Dart 局域网共享与扫码配对**：在「我的与设置 → 局域网」一键开启本机局域网服务（无需安装 Python），自动过滤虚拟网卡并生成二维码与 `jmlis://connect?...` 配对串，支持自定义端口、可选 PIN 保护（SHA-256 派生令牌 + IP 限流），让手机直接同步进度并阅读电脑已缓存的离线漫画。
- **全局老板键、系统托盘与完整键鼠操作**：支持自定义系统级唤醒/隐藏热键（默认 `Alt + Shift + J`）与关闭最小化到托盘；托盘右键菜单可随时一键显示/隐藏、切换窗口置顶或切换隐藏封面；应用内支持 `Ctrl + 1~6` 切换主标签、`Esc` 返回或退出全屏，阅读器支持 `F11` 全屏、`H` 隐藏 HUD、`W/S/A/D` 与方向键/滚轮翻页。
- **自定义离线下载目录与隐私占位封面**：可在桌面设置中随时更改漫画离线存储目录，内置**一键无损迁移**（复制并校验文件大小后原子合并重写本地索引）、占用空间统计与一键打开文件夹；开启隐藏封面后，除默认安全占位外，还可自由指定本地图片作为自定义隐私占位封面。
- **两栏桌面设置台与免 UAC 静默自更新**：宽屏设置页采用左侧分类栏 + 右侧定宽视口；使用 Inno Setup 安装版时，应用内检测到 GitHub 新版本后支持断点续传下载并触发静默覆盖升级与自动重启。

### 2. App 端：在家连电脑 / 内网，出门切直连

<p align="center">
  <img src="assets/screenshots/app-showcase.webp" width="100%" alt="JMlis Flutter Android App 桌面同步模式与外出直连模式双主题演示" />
</p>

- **桌面同步（`● 已连电脑`）与局域网模式（`● 局域网`）**：扫码或粘贴电脑端（或无头服务端）生成的 `jmlis://` 配对串一键连接；连上 Windows 桌面端内置服务即可零配置双向同步阅读进度/书签/书单/追漫/标签偏好并直读电脑离线书库，连上可选无头 `server/` 还可远程调度后台批量下载与读取 NAS 本地归档。
- **外出直连模式（`● 直连`）**：离开内网时自动（或手动）切为手机直连，右上角切换为 `● 直连`，内置 Dart 版 `JmCrypto`（Token 签名 + AES-ECB 解密）、安全凭证静默续签与 **Skia GPU 反混淆解码**，支持 **API / 图床 CDN 节点并发测速置顶**、章节及外部 ZIP/CBZ 导入离线缓存，回家联网自动双向 LWW 合并进度（含删除 Tombstone）。
- **移动全能阅读与隐私安全**：支持漫画四模式缩放阅读、轻小说沉浸阅读（悬浮胶囊 HUD + 本地 OpenCC 简繁瞬时切换 + 进度同步）、创作者专栏与作品大图浏览、探索页标签聚合中心、独立「黑名单与标签」页（多维规则 + 评论过滤）、**生物识别应用锁**，以及**应用内检查 GitHub Releases 更新并按设备 ABI 断点续传安装**。
- **为单手操作打磨的手感**：底部悬浮 `LiquidCapsuleNavBar` 支持左右滑动切换页面，配合 `SpringSimulation` 按压缩放、拖拽拉伸与 `420ms` 弹性回弹；支持网格列数密度调节与动态封面格式（GIF/WebP）原样透传。

<details>
<summary><strong>技术细节：跨端客户端内核、内置局域网同步与可选无头服务端架构（点击展开）</strong></summary>

- **统一跨端客户端 (`mobile/`)**：基于 **Flutter + Riverpod + Dio** 统一构建 Windows 桌面端与 Android 手机端，通过 `platform_capabilities.dart` 隔离平台差异（Windows 窗口/托盘/热键/安装器自更新 vs Android 扫码/生物识别锁/分 ABI APK 自安装）。客户端内置 `JmCrypto`、**Skia GPU 条带还原 (`JmSkiaImageProvider`)**、前台优先队列、磁盘媒体缓存 (`MediaDiskCache`)、**SWR 本地快照 (`SwrSnapshotStore`)** 与安全凭证存储 (`flutter_secure_storage`)。
- **Windows 桌面内置局域网服务 (`DesktopLanServer`)**：纯 Dart 实现的嵌入式 `desktop_sync` HTTP 服务端，自动对本机 IPv4 网卡评分排序并排除 Clash/TUN/WSL/Hyper-V/Docker/Tailscale 等虚拟网段；提供 `/api/v2/system/*`、`/api/v2/sync/*` 与 `/api/v2/library/*` 兼容路由，支持可选 PIN 码（SHA-256 派生 Bearer Token + 恒定时间比对 + IP 级 429 限流）与 `qr` 原生二维码绘制。
- **离线目录安全迁移 (`offline_storage_helper.dart`)**：切换离线存储目录时拒绝同路径或嵌套路径并先做写权限探针，随后逐文件复制并校验字节长度、重写 `albums.json` / `index.json` 路径并原子合并 `folders.json` / `tasks.json`，确认落盘后再清理旧目录。
- **可选无头局域网服务端 (`server/`)**：基于 **FastAPI + aiosqlite + Pydantic** 构建 API v2（默认监听 `0.0.0.0:8800`，纯无头无网页前端，接口文档见 `/docs`）。封装扩展 `jmcomic`（`api`/`html` 双通道与节点测速置顶），支持本地文件夹 / `.zip` / `.cbz` / `.pdf` 书库扫描与元信息刮削、单本或按章节独立打包批量下载（`folder` / `zip` / `cbz` / `pdf` / `long_img` + SSE 进度推送）、全量 JSON 备份恢复，以及带严格 SSRF 防护、Cookie 剥离与双上限 LRU + ETag `304` 缓存的图片/媒体代理。

</details>

---

## 三分钟跑起来

> 原有 React Web 面板已正式退役并移除。现在 **Windows 桌面端与 Android 手机端统一由 `mobile/`（Flutter 原生跨端客户端）构建**，开箱即用直连免装 Python；`server/` 精简为**可选的无头局域网同步与归档服务端**（适合需要 24 小时 NAS 本地书库管理与服务端批量下载的用户）。

### 1. 直接使用发行版（推荐）

前往 [GitHub Releases](https://github.com/Yalis0910/JMlis/releases) 或 [GitHub Actions · CI & Build](https://github.com/Yalis0910/JMlis/actions/workflows/build-app.yml)：
- **Windows 桌面端**：
  - 推荐下载安装包 `JMlis-v<version>-windows-x64-setup.exe`（免管理员 UAC 弹窗、可选开机自启、支持应用内静默更新并自动重启）。
  - 亦提供绿色便携版 `JMlis-v<version>-windows-x64.zip` 解压即用（默认直连，支持全局老板键 `Alt + Shift + J`、系统托盘常驻、自由缩放至 `360×560` 小窗及内置局域网共享）。
- **Android 手机端**：
  - 推荐下载 `JMlis-v<version>-arm64-v8a.apk`（主流 64 位设备体积更小），或通用包 `JMlis-v<version>-universal.apk`。
  - 已安装旧版可在「我的与设置 → 检查应用更新」中直接断点续传下载并安装。

### 2. 从源码构建客户端（Windows / Android）

```bash
cd mobile

# Windows 桌面端（PowerShell）
flutter config --enable-windows-desktop
flutter create . --platforms=windows --project-name jmlis --org com.jmlis.app
Copy-Item -Force packaging/windows/runner/win32_window.h windows/runner/win32_window.h
Copy-Item -Force packaging/windows/runner/win32_window.cpp windows/runner/win32_window.cpp
Copy-Item -Force assets/icon/app_icon.ico windows/runner/resources/app_icon.ico
flutter pub get
flutter build windows --release

# Android 手机端
flutter create . --platforms=android --project-name jmlis --org com.jmlis.app
flutter pub get
dart run flutter_launcher_icons
flutter build apk --release
```

### 3. （可选）启动无头局域网同步服务端 (`server/`)

仅当你需要 NAS 长期挂机同步、服务端队列批量打包下载或扫描已有本地 `.zip`/`.cbz`/`.pdf` 归档时才需要部署（普通 PC ↔ 手机同步直接使用 Windows 客户端内置局域网共享即可）。

需要 **Python 3.10+**。Windows 下直接双击根目录的 [`start-panel.bat`](./start-panel.bat)，或手动执行：

```bash
pip install -e "./server[dev]"
# Windows PowerShell:
$env:PYTHONPATH="server"; python -m app.main
# Linux/macOS:
PYTHONPATH=server python -m app.main
```

启动后服务端监听 `http://0.0.0.0:8800`（无网页界面，接口文档见 `/docs`），在 JMlis 客户端设置页填入局域网地址或粘贴 `jmlis://connect?...` 配对串即可启用。

### 4. 本地开发测试命令

```bash
# 后端无头服务端单元测试
python -m pytest server/tests -v

# Flutter 客户端静态分析与单元测试
cd mobile && flutter analyze --no-fatal-infos && flutter test
```

---

## 可能会遇到的小问题 (FAQ)

- **怎么彻底隐藏漫画封面，防止在公共场合社死？**
  Windows 桌面端可直接点击**顶部标题栏的眼睛图标**，或右键**系统托盘图标 → 切换隐藏封面**；双端也可在 **我的与设置 → 外观与阅读 → 隐藏封面模式** 中选择「隐藏」或「模糊」，还能在「隐藏封面样式」中挑选一张本地图片作为自定义安全占位图。
- **手机 App 怎么和电脑同步进度与本地漫画？**
  - **推荐（免装 Python）**：在 Windows 客户端进入 **我的与设置 → 局域网**，打开「开启本机局域网服务」（确保 Windows 防火墙放行对应端口，默认 `8800`），用手机端扫码或粘贴生成的 `jmlis://connect?...` 配对串即可一键连上电脑。
  - **进阶（NAS / 无头服务端）**：启动 `server/` 后在手机端填写 `http://<服务器内网IP>:8800`（及 PIN Token）。离开内网连不上时，手机 App 会自动切回「直连」模式继续阅读。
- **全局老板键没反应，或外接显示器拔掉后窗口找不到了怎么办？**
  可在 **我的与设置 → 外观与阅读 → 桌面窗口与快捷键** 中重新录入自定义热键（若被其他软件占用换一组快捷键即可），也可以直接右键 Windows 系统托盘中的 JMlis 图标恢复窗口；若更换显示器后位置偏移，点击设置里的「重置窗口位置与大小」即可一键居中还原。
- **图片加载慢或偶尔失败怎么办？**
  在客户端 **我的与设置 → 代理 / 节点测速** 中执行 API 与图床 CDN 节点测速并一键置顶最快节点，或配置本地 HTTP / SOCKS5 代理；单页加载异常时可直接在阅读页点击「重试」。

<details>
<summary><strong>工程目录一览（点击展开）</strong></summary>

```text
JMlis/
├── assets/                   # README 品牌图标与双端展示配图
├── server/                   # 可选无头 FastAPI + SQLite 局域网同步与归档服务端 (API v2 + SSE + 本地书库)
│   ├── app/
│   │   ├── api/v2/           # 发现、搜索、详情、轻小说、创作者、媒体代理、下载队列、同步、系统与用户接口
│   │   ├── core/             # 配置管理、线程池执行器、PIN 锁与限流鉴权
│   │   ├── db/               # SQLite 连接与仓储层（含元数据缓存与同步脱敏）
│   │   └── services/         # jmcomic 适配/扩展 (jm_extra)、图片/媒体代理解码、下载调度、本地书库扫描
│   └── tests/                # 后端自动化测试套件
├── mobile/                   # Flutter 原生跨端客户端（Windows 桌面 + Android）
│   ├── assets/               # 应用图标（PNG/ICO）与 OpenCC 离线词库（tw2sp / s2twp）
│   ├── packaging/windows/    # Windows Inno Setup 安装包脚本、多语言与 Win32 Runner 补丁
│   ├── lib/
│   │   ├── core/             # 平台能力隔离、桌面窗口/托盘/热键/内置局域网服务、离线迁移、i18n、OpenCC、JmCrypto、Skia 解码
│   │   ├── data/             # ComicDataSource 抽象、LAN Server / Desktop Sync / Direct JM 数据源与混合控制器
│   │   └── presentation/     # 桌面顶栏/侧边栏/响应式控件、探索、排行、轻小说、创作者、书架、详情、阅读器、设置
│   └── test/                 # Flutter 单元测试套件
├── .github/workflows/        # GitHub Actions CI & Windows 安装包/ZIP、Android 分 ABI APK 自动打包
└── start-panel.bat           # Windows 一键启动可选无头局域网服务端脚本
```

</details>

---

## 许可协议与非商用声明

- 本项目（`Copyright (c) 2026 Yalis0910`）采用 **[PolyForm Noncommercial License 1.0.0](./LICENSE)** 发布，**明确禁止任何商业用途**。
- **允许范围**：仅限个人学习、技术研究、实验测试与个人/家庭非营利自托管使用；在遵守本协议的前提下进行非商业二次修改或分发时，须完整保留原项目链接（[`Yalis0910/JMlis`](https://github.com/Yalis0910/JMlis)）及 [`LICENSE`](./LICENSE) 许可条款。
- **禁止范围**：严禁将本项目代码、构建产物（Windows 桌面端 / Android APK / 服务端）或衍生修改版本用于任何商业销售、收费部署、付费合集打包、商业引流、内置广告或其他营利性用途。
- 如果这个小项目刚好帮到了你，欢迎点个 Star，或者在 [Issues](https://github.com/Yalis0910/JMlis/issues) 里聊聊你的使用体验和想法。
