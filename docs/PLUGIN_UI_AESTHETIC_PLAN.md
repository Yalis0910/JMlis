# JMlis 插件多形态 UI 布局与组件面板审美升级计划

> 适用项目：JMlis（Unified Flutter Windows x64 + Android 客户端 `e:\Yang\JMComic-Web-Panel\mobile`）  
> 优化范围：插件表现层全量页面、五大浏览视口、四大详情模板、全屏媒体视口与全部交互面板/弹窗（`mobile/lib/presentation/plugins/`）  
> 关联基准文档：[PLUGIN_LAYOUT_AND_PROTOCOL_PLAN.md](./PLUGIN_LAYOUT_AND_PROTOCOL_PLAN.md) · [liquid_glass_theme.dart](../mobile/lib/presentation/theme/liquid_glass_theme.dart)  
> 文档状态：已实施验收（Stage 1–4 全部落地并通过静态分析与全量测试）

---

## 1. 目标与现状诊断（Goal Description）

JMlis 插件生态在快速迭代中已完成协议扩展与多形态页面落地（5 种浏览布局 + 4 种详情模板 + 中心/管理/聚合搜索/灯箱/短视频），但在视觉审美、信息层级、桌面端质感、微交互细节及组件一致性上存在明显的“快开发粗糙感”：

1. **未充分复用主工程已打磨的视觉原语**：主工程已在 `mobile/lib/presentation/widgets/liquid_glass.dart` 与 `desktop_ui.dart` 中沉淀了 `LiquidEditorialTabBar`、`LiquidGlassDock`、`LiquidSlidingRail`、`LiquidSoftTag`、`DesktopPageHeader`、`DesktopIconButton`、`DesktopHorizontalShelf`、`DesktopKeycapBadge` 等精品组件，但插件各页面仍大量手写裸 `CupertinoButton` 胶囊、`CupertinoNavigationBar` 与平铺 `LiquidSolidCard`，整体割裂。
2. **交互质感偏硬，缺少呼吸感与视觉层次**：卡片普遍只有裸 `GestureDetector`（桌面端无 Hover 抬升、无边框提亮、无封面微缩放），加载态全是孤立转圈（无对应布局骨架屏），封面叠字/角标缺乏暗角护底，Emoji（如 `👍`、`♥`）与极简 Cupertino 图标混用。
3. **关键面板与特殊视口存在功能/视觉半成品与已知 Bug**：
   - `PluginInlineMediaCarousel`（`plugin_timeline_view.dart`）切页停播存在状态顺序 Bug：先执行 `setState(() => _page = idx)` 再取 `attachments[_page]`，导致实际检查的是**新页**而非**滑走的旧页**，滑走正在播放的视频不会自动停播；且内联视频进度条不可拖动；
   - `PluginShortVideoFeedView`（`plugin_short_video_screen.dart`）桌面剧场侧栏仅显示纯文本标题与简介、未内嵌评论线程，两侧背景纯死黑无氛围光，右侧 6 枚操作按钮堆叠过长，左侧翻页按钮用了突兀的 `0x66FFFFFF` 亮灰圆；
   - `PluginDetailScreen`（`plugin_detail_screen.dart`）桌面端仍用 `CupertinoNavigationBar` 而非 `DesktopPageHeader`，`standard` 无封面氛围衬底，`gallery` 宽屏未做双栏策展，`post` 正文套边框卡片与下方裸视频割裂，`article` 缺编辑部阅读韵律，长篇章节无折叠/正倒序，系列横滑卡片固定 `172×176` 会将竖版漫画封面裁切变形；
   - `showPluginLayoutPickerSheet` 与 `showPluginCommentsSheet`（`plugin_widgets.dart`）误用 `isDesktopLayout(ctx)` 而非 `isAdaptiveDialogPresentation(ctx)`，移动态缺少顶部拖拽指示条，且与详情页评论组件存在两套重复实现（甚至点赞图标一边用 `heart`、一边用 `hand_thumbsup`）；
   - `PluginAggregateSearchScreen`（`plugin_aggregate_search_screen.dart`）桌面端无限宽居中、无检索进度摘要与「隐藏空结果」开关，无结果卡片挤占首屏，也缺少「查看该源全部」跳转入口。

**本次升级的核心审美方向**：延续并深化 JMlis 原生 **「暖纸深海 × Liquid Glass（Warm Paper & Deep Sea Editorial Glass）」** 设计语言——以**克制的留白、清晰的排版字阶、柔和的材质层次、有弹性的微交互、双端各自原生的空间编排**取代边框堆砌与默认控件。

---

## 2. User Review Required & Open Questions

> [!IMPORTANT]
> 本计划严格**零破坏**现有插件 JS 协议（`apiVersion: 1`）与现有 14 个插件单元测试文件的全部 `ValueKey` 与文案断言；仅重塑 Flutter UI 表现层、修复已知交互 Bug 并补全组件面板能力。

> [!NOTE]
> 以下 2 项审美偏好已预设推荐方案，如您有不同倾向请在审批时告知：
> 1. **瀑布流（`masonry`）卡片形态**：默认升级为 **「无界画廊风（轻圆角大图 + 柔和投影 + 极简外置两行底注 + 桌面悬停玻璃快操浮层）」**，去掉厚重外框；还是希望保留现有实心边框卡片？
> 2. **时间线（`timeline`）2~4 张纯图展示**：默认升级为 **「自适应社交拼图网格（2 图双列 / 3 图左大右双 / 4 图 2×2，点击任意格直开对应索引灯箱）」**（图视混排或 `>= 5` 张仍用精美轮播）；还是全部统一为单框横向轮播？

---

## 3. 整体视觉架构与组件治理蓝图

```mermaid
flowchart TB
    subgraph Tokens["统一审美基座（Warm Paper & Deep Sea + Liquid Glass）"]
        T1["材质层次：Canvas画布 → Solid卡片 → Elevated微凹 → Tinted Glass控制坞"]
        T2["排版字阶：Editorial大标题 / 清晰副标题 / tabularFigures等宽数字 / 零Emoji统一Cupertino图标"]
        T3["统一微交互：PluginInteractiveCard(Hover抬升+边框提亮+1.03x封面缩放) + LiquidSpringControl"]
        T4["统一反馈层：对应布局Shimmer骨架屏 + 精致徽章空状态 + 液态毛玻璃Toast"]
    end

    subgraph SharedPanels["共享组件与面板重构（plugin_ui_primitives.dart + plugin_widgets.dart）"]
        S1["PluginSheetScaffold（统一拖拽柄 / 标题栏 / 键盘避让 / 桌面Dialog规范）"]
        S2["PluginCommentThreadView（唯一事实源：详情页 / 评论抽屉 / 短视频桌面侧栏 3处共用）"]
        S3["PluginLayoutPickerSheet（可视化微缩布局线框示意 + 一句话适用说明）"]
        S4["PluginMediaScrimOverlay（封面底部渐隐暗角护底 + 统一风格徽标体系）"]
    end

    subgraph Pages["九大页面精细雕琢"]
        P1["PluginHubScreen\n插件中心（顶部控制坞 + 主色微光卡片 + 源数徽章）"]
        P2["PluginBrowseScreen\n浏览控制坞（LiquidEditorialTabBar + 筛选收纳 + 上下文横幅 + 回到顶部）"]
        P3["Grid & List 经典视口\n封面护底淡入 / 桌面Hover缩放 / 精炼排版卡片"]
        P4["Timeline & Lightbox\n拼图网格 / 修复切页停播+可拖进度条 / 双击定点缩放+胶片条"]
        P5["Masonry 瀑布流\n无界画廊质感 + 桌面Hover快操浮层"]
        P6["ShortVideo 短视频\n毛玻璃顶栏 + 桌面氛围光剧场 + 真评论侧栏 + 飘心动画"]
        P7["Detail 4态详情页\nStandard氛围Hero / Gallery双栏策展 / Post一体化 / Article杂志排版 / 章节工具栏"]
        P8["AggregateSearch & Manager\n聚合摘要+隐藏空源 / 图标化管理工作台 / 仓库升级全选"]
    end

    Tokens --> SharedPanels --> Pages
```

### 3.1 跨全模块强制视觉规范

| 规范维度 | 改造前（粗糙现状） | 改造后（目标审美） |
| --- | --- | --- |
| **图标与符号** | 混用 `👍`、`♥` 等系统 Emoji 与图标，不同平台字重错乱 | **100% 替换为语义化 Cupertino 图标**（`hand_thumbsup` / `heart_fill` / `eye` / `clock`）配合 `FontFeature.tabularFigures()` 等宽计数 |
| **桌面端导航栏** | Detail / AggregateSearch / Manager 仍用 iOS `CupertinoNavigationBar` | 全部统一为 **`DesktopPageHeader`**（非弹跳固定顶栏 + `DesktopIconButton` + Tooltip + 清晰副标题） |
| **桌面端悬停反馈** | 卡片与按钮无 Hover 响应，纯静态 | 抽出 `PluginInteractiveCard`：Hover 时边框柔和提亮（`accent 0.35`）、阴影轻抬（`140ms easeOut`）、封面可选 `1.03x` 顺滑缩放 |
| **封面与角标叠加** | 白字徽标直接压在亮色封面图上，加载满屏小菊花 | `PluginCoverImage` 加载完成 `180ms` 平滑淡入（缓存命中直出零闪烁）；底部叠字区加 `36px` 柔和暗角护底；角标统一圆角（`6px`）与深海墨底（`0xA80F1920`） |
| **加载与空状态** | 孤立 `CupertinoActivityIndicator` 与纯文字提示 | 按布局提供轻量零依赖脉动骨架屏（Grid / List / Timeline / Masonry / Detail），空状态升级为双环柔光图标徽章引导面板 |
| **弹窗与底部抽屉** | 有的缺拖拽条，有的用 `isDesktopLayout`，有的缺键盘避让 | 全部收口至共享 **`PluginSheetScaffold`**，严格统一 `isAdaptiveDialogPresentation(context)`、顶部 `40×4` 拖拽柄、标题栏关闭钮与内边距 |

---

## 4. Proposed Changes（按组件精细化改造方案）

---

### 模块 A：共享视觉底座与通用面板重构

#### [NEW] `mobile/lib/presentation/plugins/plugin_ui_primitives.dart`
新增轻量、零外部依赖的插件专用美学原语库，防止 `plugin_widgets.dart`（已 2299 行）继续膨胀：

1. **`PluginInteractiveCard`**：统一卡片交互外壳（支持 `LiquidSolidCard` 或无框画廊模式），桌面端提供 `MouseRegion` Hover 态（柔和阴影抬升 + 主题色细边提亮 + 封面缩放因子传递），移动端自动结合 `LiquidSpringControl` 微按压弹性。
2. **`PluginSheetScaffold`**：统一移动端底部毛玻璃抽屉 + 桌面端居中对话框结构（拖拽柄、标题/副标题、右上角关闭按钮、发丝分割线、底部固定动作栏插槽、键盘安全避让）。
3. **`PluginShimmerBox` & 布局骨架屏**（`PluginBrowseSkeletonSliver`、`PluginDetailSkeleton`、`PluginHubSkeletonSliver`）：单一 `AnimationController` 驱动的暖纸/深海柔和脉动骨架，仅在加载态挂载、就绪即卸载（不干扰 `pumpAndSettle()`）。
4. **`PluginEmptyStateView`**：统一优雅空状态面板（双环柔光图标徽章 + 标题 + 居中说明 + 可选主/次操作按钮）。
5. **`PluginMetaStatRow`**：用精致 Cupertino 微图标 + 等宽数字渲染 `观看 / 点赞 / 评论 / 时长 / 页数`，彻底消灭字符串拼接里的 `👍`、`♥` Emoji。
6. **`PluginFloatingToast`**：替代详情页底部纯黑胶囊，改用 `LiquidGlassSurface(variant: LiquidGlassVariant.tinted, onDarkScene: true)` + 状态图标 + 淡入上浮动画。
7. **`PluginCommentThreadView`**（**评论列表单一事实源**）：供 `showPluginCommentsSheet`、`PluginDetailScreen` 与 `PluginShortVideoFeedView` 桌面右侧栏三处共用：
   - 头像缺失时自动生成柔和主题色首字母圆标；
   - 楼中楼采用 **2px 柔和竖向引导轨（Thread Guide Line）** + 微凹圆角底色容器；
   - 统一赞数图标（`CupertinoIcons.heart`）与相对时间（`formatPluginRelativeTime`）；
   - 支持游标分页 `cursor`、楼中楼回复展开/失败重试与骨架加载态。

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_widgets.dart`
- **`PluginCoverImage`**：
  - 增加加载完成平滑淡入（首次非同步缓存命中时 `AnimatedOpacity` 180ms 淡入；同步命中缓存直出零闪烁）；
  - 加载占位从刺眼小菊花升级为柔和占位色块 + 极淡中心图标，减少滚动时“满屏转圈”视觉噪点。
- **`PluginErrorView`**：重构为卡片化错误面板——按 `PluginErrorCode` 映射专属色环图标（`cloudflare` 盾牌、`loginRequired` 人像锁、`network` 断网图标），主次按钮层次分明。
- **`showPluginLayoutPickerSheet`**：
  - 迁入 `PluginSheetScaffold`（修复移动态漏拖拽条与 `isAdaptiveDialogPresentation` 错用）；
  - 每个布局选项升级为 **「左侧微型布局线框示意图 + 右侧名称、默认角标与一句话适用说明」**（如：信息流“图文动态与视频原地播放”、瀑布流“保留原图比例错落画廊”、短视频“全屏上下滑沉浸播放”）。
- **`_PluginAccountSheet` & `_PluginSettingsSheet`**：
  - 迁入 `PluginSheetScaffold`；
  - 账号页顶部升级为**状态仪表卡**（绿/灰状态呼吸点 + 用户名 + 已存 Cookie 键胶囊列表 + 隔离域名微标），把「一键网页登录」提拔为带图标的主视觉入口，「手动导入 Cookie」收纳进清晰次级分区；
  - 设置页废弃默认 `CupertinoListTile`，改用圆角分组卡片 + 统一样式输入框 + 带边框与 Hover 反馈的选项胶囊。
- **`_PluginSingleFilterSheet` & `_PluginMultiFilterSheet`**：迁入 `PluginSheetScaffold`，选中胶囊增加微勾选图标与过渡动画，分组标题右侧以柔底胶囊展示当前已选值。
- **`showPluginCommentsSheet`**：底层直接委托共享 `PluginCommentThreadView`，删除重复渲染代码。

---

### 模块 B：插件中心与插件仓库管理页

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_hub_screen.dart`
1. **顶部整合为「控制坞（Control Dock）」**：
   - 降低搜索与分类筛选门槛（`visiblePlugins.length > 4` 即启用，桌面端支持在 `DesktopPageHeader` 展示已启用源计数徽章）；
   - 分类横条复用 `LiquidSoftTagScrollRow` + `LiquidSoftTag`（自带右边缘渐变渐隐与弹簧触感）。
2. **`_PluginCard` 视觉精雕**：
   - 改用 `PluginInteractiveCard`（Hover 抬升 + 图标区柔和主题色光晕）；
   - 放宽卡片高度（`mainAxisExtent: 126`），重构三层信息排版：
     - 顶行：48×48 **渐层主色徽标盒**（1px 高光描边）+ 粗体插件名 + 登录绿点/本地调试标识（避免类型徽标挤压标题）；
     - 中行：2 行高可读简介（`height: 1.38`）；
     - 底行：精致微胶囊区（类型胶囊 + 分类胶囊 + 等宽版本号 `v1.x` + 不兼容警示角标）；
   - 空状态升级为 `PluginEmptyStateView`。

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_manager_screen.dart`
1. **桌面端独立页接入 `DesktopPageHeader`**（保留 `embedded: true` 嵌入设置页零回归）。
2. **顶部工作台动作条重构**：将 5 个纯文字 `Wrap` 按钮升级为带图标的主次分组动作条（主按钮「订阅仓库」+ 次按钮组「检查更新」「导出」「导入」+ 桌面专属「本地热重载目录」）。
3. **仓库卡片 & 已安装插件卡片精修**：
   - 仓库列表项改为定制行布局（仓库图标 + 名称 + 插件数量胶囊 + URL 副标题 + 带 Hover 的刷新/浏览/删除 `DesktopIconButton`）；
   - 已安装插件卡片采用与 `PluginHubScreen` 统一的主色图标盒，拆离「名称」「`key` 徽标」「`v1.x` 等宽标签」，元信息以图标化小标展示（域名 / 缓存体积 / 登录状态），底部操作条改为带微图标的分组按钮（账号、设置、日志、清缓存、热重载、右对齐警示卸载）。
4. **`_RepoInstallSheet` 批量体验增强**：
   - 迁入 `PluginSheetScaffold`；
   - 列表项升级为带主色类型标、域名与登录需求徽标、版本跃迁标签（`v1.0 → v1.2`）的清爽条目；
   - 底部操作栏左侧新增 **「全选可升级 / 取消全选」** 快捷按钮。
5. **`_PluginLogsSheet` 诊断体验升级**：等宽字体（`Consolas` / `Menlo` / `monospace`）+ 按日志级别着色（`ERROR` 红、`WARN` 琥珀、`INFO` 冰蓝）+ 级别快速筛选胶囊（全部 / 警告与错误）。

---

### 模块 C：浏览页控制坞与 Grid / List 经典视口

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_browse_screen.dart`
1. **顶部操作栏瘦身与桌面/移动双态分级**：
   - **桌面端**：`DesktopPageHeader` 操作按钮全部升级为带中文 `tooltip` 与 `active` 柔底高亮的 `DesktopIconButton`（本地书架 / 原站收藏 / 布局切换 / 刷新 / 账号 / 设置）；
   - **移动端**：优化图标间距与紧凑胶囊高亮态，避免窄屏挤压标题，同时确保全部测试 `ValueKey` 在默认视口稳定可点击；
   - **模式上下文横幅（Context Banner）**：进入「本地书架」或「原站收藏」时，在顶栏下方展示柔和的主题色玻璃提示条（如“正在浏览本地书架 · 共 18 项” + 右侧一键“返回常规浏览”）。
2. **Feed 栏与筛选区升级为统一 `LiquidGlassDock` 控制坞**：
   - 将裸 `CupertinoButton` 横排 Feed 升级为 **`LiquidEditorialTabBar`**（无边框编辑部排版 + 底部弹性渐变滑块 + 右边缘渐隐）；
   - 单维短筛选复用 **`LiquidSoftTagScrollRow`** + `LiquidSoftTag`；
   - 多维级联筛选（如 `redgifs`、`ehentai`）使用紧凑横向可滚动过滤条 + 固定置顶「筛选(N)」胶囊，避免多行 `Wrap` 过度压缩内容区；
   - 搜索联想词 `_suggestions` 装入轻阴影 `LiquidSolidCard` 下拉面板（带微妙分隔与关闭按钮），消除内容跳动感。
3. **Grid 卡片美学升级**：
   - 使用 `PluginInteractiveCard` 实现桌面端 Hover 轻抬 + 封面 `1.03x` 缓动缩放；
   - 封面底部叠加 `36px` 线性暗角护底（存在时长/在线人数等底部角标时显示），确保浅色封面下白字 100% 清晰；
   - `LIVE` 徽标增加柔和呼吸红点与细描边，`ASMR` 耳机标升级为毛玻璃微章；
   - 底部元数据彻底替换 `👍` Emoji 为 `PluginMetaStatRow`。
4. **List（Editorial）卡片美学升级**：
   - 无封面（小说类）左侧色条升级为精致的**微圆角书脊卡标**（含柔和底色书籍图标装饰）；
   - 有封面固定高度卡片改用 `LayoutBuilder` 合理分配标题/摘要/单行标签空间，杜绝 `ClipRect` 硬切半行标签；
   - 去除 `👍` Emoji，统一图标化元数据行。
5. **加载骨架与回到顶部**：
   - `_loading` 态按当前 `activeLayout` 渲染对应骨架屏（`grid` / `list` / `timeline` / `masonry`）；
   - 滚动超过 2 屏后，右下角浮现半透明 `LiquidGlassSurface` 圆形「回到顶部」按钮；无限流页脚增加柔和发丝装饰线。

---

### 模块 D：社交图文流（Timeline）与全屏灯箱（Lightbox）

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_timeline_view.dart`
1. **修复内联轮播切页停播 Bug**：
   ```dart
   onPageChanged: (idx) {
     final oldIdx = _page;
     setState(() => _page = idx);
     if (oldIdx >= 0 && oldIdx < attachments.length) {
       final prev = attachments[oldIdx];
       if (prev.isVideo) {
         final slot = _slotIdFor(oldIdx, prev);
         if (widget.playerController.isSlotActive(slot)) {
           unawaited(widget.playerController.stop());
         }
       }
     }
   }
   ```
2. **内联视频播放栏升级**：
   - 底部静态 `FractionallySizedBox` 升级为**可拖拽细进度条** + 等宽 `00:12 / 01:45` 时间读数 + 暗角渐隐护底；
   - 中央播放键采用深色毛玻璃圆形播放钮 + `1px` 亮环。
3. **2~4 张纯图自适应拼图网格（Collage Grid）**：
   - 当 `attachments` 全为图片且数量为 `2 / 3 / 4` 时，渲染现代社交拼图（2 图并排、3 图左主右双、4 图 2×2，`3px` 缝隙），点击任意格直开对应索引的 `PluginLightboxViewer`；
   - 图视混排或 `>= 5` 张时使用精致轮播，桌面端左右切换箭头升级为 **Hover 才平滑显现**（不常驻遮挡画面）。
4. **`PluginTimelineCard` 排版节奏与互动栏精修**：
   - 卡片内边距调整为 `EdgeInsets.fromLTRB(16, 14, 16, 12)`，作者头像加 1px 柔和描边；
   - 正文超长折叠改用 `TextPainter` 结合实际布局宽度精准判断是否超 5 行，消灭 `length > 160` 误判；
   - 底部互动栏上方加 `0.5px` 发丝分割线，4 个操作均匀分布并加入 `LiquidSpringControl` 微弹跳缩放；
   - `topComment` 热评区升级为带左侧 `2.5px` 主题色竖线 + “热评”软胶囊的质感引用块。

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_lightbox_viewer.dart`
1. **动效与定点双击缩放**：
   - 顶栏、底栏与左右箭头改用 `AnimatedOpacity` + `AnimatedSlide`（`200ms easeOutCubic`）平滑显隐；
   - 双击记录 `TapDownDetails.localPosition`，通过 `AnimationController` + `Matrix4Tween`（`240ms easeOutCubic`）平滑向双击落点放大至 `2.2x`，再次双击平滑复原 `1.0x`。
2. **缩放倍率胶囊与多图胶片条（Filmstrip）**：
   - `_isZoomed` 时顶部浮现可点击复原的倍率胶囊（如 `2.2x · 复原`）；
   - `items.length > 1` 且 `_chromeVisible` 时，底部呈现轻量横向缩略图胶片条（高 `44px`，当前张白框高亮），点击直跳对应图；
   - 未缩放态支持移动端竖直下拉带背景渐隐的阻尼关闭手势。

---

### 模块 E：瀑布流画廊（Masonry）

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_masonry_view.dart`
1. **无界画廊美学重构**：
   - 剥离沉重实心边框与多余内边距，改用轻量圆角大图主体（1px 极淡分隔边 + 柔和投影）+ 外置清爽底注（1~2 行标题 + 图标化画师/点赞数，替换 `♥` Unicode 符号）；
   - 底部存在 `duration` 或多图 `4P` 徽标时自动叠加柔和渐隐暗角护底。
2. **桌面端悬停浮层快捷操作**：
   - 鼠标移入某张画作时，图片轻柔放大 `1.03x`，右上角平滑浮现半透明毛玻璃**快速本地收藏按钮**，左下角浮现「进入详情」微胶囊。
3. **列高均衡微调**：保持纯 Flutter 零依赖最短列分配算法，同步更新底注高度权重。

---

### 模块 F：竖屏短视频沉浸流（ShortVideo）

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_short_video_screen.dart`
1. **顶部悬浮栏液态毛玻璃化**：Feed 胶囊与右侧工具按钮（筛选带计数角标、搜索、网格切换、更多布局）升级为深色毛玻璃胶囊（`0x4D0F1920` + `1px` 低透白边），Feed 列表带边缘渐隐。
2. **右侧互动栏重排与双击飘心动画**：
   - 按钮圆环升级为深色磨砂玻璃 + `0.8px` 亮边，自适应矮屏紧凑间距；
   - 双击屏幕在落点触发**弹性缩放淡出爱心微动画**。
3. **底部元信息区精修**：
   - `#tag` 升级为可点击毛玻璃微胶囊，直通 `onOpenSearchTarget`；
   - 拖动进度条时底部浮现清晰放大的等宽时间气泡。
4. **Windows 桌面端「剧场模式」彻底打磨**：
   - **环境氛围光衬底（Ambient Glow）**：在 9:16 视频画布外侧，当且仅当 `CoverPrivacyMode.show` 时渲染当前视频封面的强模糊（`sigma: 48`）+ 82% 深黑压暗衬底，消除两侧死黑空洞；
   - **左侧切换导轨**：替换为深海磨砂胶囊组（上条 / 页码 `3 / 20` / 下条）+ 底部柔和 `DesktopKeycapBadge` 快捷键提示（`↑↓` `Space` `M`）；
   - **右侧真评论剧场侧栏**：将 `_desktopSidePanelOpen` 侧栏升级为 `360px` 完整信息与评论面板——上方紧凑展示作者头像、标题、可点标签与「完整详情/下载」入口，下方直接嵌入共享 **`PluginCommentThreadView`**。

---

### 模块 G：四态作品详情页与富图文阅读（Detail & Article）

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_detail_screen.dart`
1. **桌面端全面接入 `DesktopPageHeader`**：宽屏使用非弹跳 `DesktopPageHeader`（返回 + 标题 + 媒体类型徽标 + 右侧「原网页/复制链接」按钮），移动端保留液态磨砂 `CupertinoNavigationBar`。
2. **`standard` 标准详情页：氛围感 Hero 头图区**：
   - 顶部增加柔和的**封面模糊渐变氛围背景层**（仅在 `CoverPrivacyMode.show` 且有封面时启用，平滑融进画布）；封面主体增加精致阴影与细描边；
   - 元数据去除 `👍` Emoji，改用图标化信息条；
   - 移动端次级按钮网格优化为规整均宽布局，消除 3+2 不等宽拉伸感。
3. **`gallery` 画廊详情页：桌面端双栏策展布局**：
   - **宽屏桌面端（`>= 980px`）**：左 60% **中性画廊展台**（高清画作 + 多图微缩切换条 + 右下角“点击全屏赏析”毛玻璃角标）+ 右 40% **信息/互动/标签策展面板**，下方通栏系列与评论；
   - **移动端**：顶部展台增加柔和圆角画框背景与多图计数胶囊。
4. **`post` 帖子详情页：去割裂一体化**：
   - 去掉正文外层突兀的带框卡片，改为流畅的编辑部画布排版（头像作者栏 + `#圈子` 胶囊 → 舒适行距可选择正文 → 内联多图/视频组件 → 发丝分割互动栏 → 共享 `PluginCommentThreadView`）。
5. **章节列表、系列作品与相关推荐面板升级**：
   - **章节工具栏**：`chapters.length > 10` 时提供「正序 / 倒序」切换与「列表 / 紧凑网格」切换；超过 24 话默认折叠展示前 24 话 +「展开全部 N 话」按钮；
   - **系列作品横滑区**：桌面端复用 `DesktopHorizontalShelf`；卡片宽高按作品实际封面比例自适应（竖版 `118×164`，横版 `184×104`），修复竖版漫画横裁变形问题；
   - **评论区**：直接复用共享 `PluginCommentThreadView`，删除重复代码。

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_article_view.dart`
- **杂志级编辑部阅读排版**：
  - 小标题 `b.heading` 左侧增加 `3px` 主题色圆角饰条 + 更大段前距（`22px`）；
  - 正文段采用舒适行高 `1.78` 与段落间距 `14px`；
  - 图片块未声明 `aspect` 时不再硬塞 `4/3` 灰色大框，改用自适应柔和圆角画框 + 轻阴影，多图时右下角显示 `1/N` 序号微标，图注居中淡色排版；
  - 文章头部下方增加极简阅读元信息行（约 N 字 · M 张图 · K 个视频）与细分割线。

---

### 模块 H：跨源聚合搜索与视频播放器视觉收口

#### [MODIFY] `mobile/lib/presentation/plugins/plugin_aggregate_search_screen.dart`
1. **桌面端接入 `DesktopPageHeader` + `DesktopSliverContentFrame` 居中限宽**（`maxWidth: 1320`）。
2. **新增聚合检索摘要控制条**：展示「已完成 `X / Y` 个源 · 命中 `N` 条」+ **「隐藏无结果源」切换胶囊**，自动将有结果源置顶、无结果/失败源沉底。
3. **源结果卡片升级**：头部采用主色图标盒 + 命中数徽标 + 右侧 **「查看全部 →」** 按钮（直达该源 `PluginBrowseScreen(initialQuery: ...)`）；桌面端横滑接入 `DesktopHorizontalShelf`；搜索前空态升级为 `PluginEmptyStateView`。

#### [MODIFY] `mobile/lib/presentation/plugins/video_player_screen.dart`
- 轻量统一 HUD 视觉细节（不动底层播放/代理/手势/全屏/亮度逻辑）：`_buildHudPillButton` 升级为微透深色毛玻璃胶囊（Hover 提亮），柔化顶底渐变与选集/清晰度弹窗样式，与短视频/灯箱视觉完全一致。

---

## 5. 分阶段实施路线图

| 阶段 | 核心交付文件 | 关键目标 |
| --- | --- | --- |
| **Stage 1：视觉底座与共享面板** | `[NEW] plugin_ui_primitives.dart`<br>`[MODIFY] plugin_widgets.dart` | 落地交互卡片、统一 Sheet 脚手架、共享评论线程、脉冲骨架屏、空状态、图标化元信息、可视化布局选择器、账号/设置/筛选面板升级 |
| **Stage 2：中心、管理与聚合搜索** | `[MODIFY] plugin_hub_screen.dart`<br>`[MODIFY] plugin_manager_screen.dart`<br>`[MODIFY] plugin_aggregate_search_screen.dart` | 插件中心控制坞与主色光晕卡、管理工作台与升级全选、聚合搜索摘要条+隐藏空源+直达源页、全面接入 `DesktopPageHeader` |
| **Stage 3：浏览控制坞与五大浏览视口** | `[MODIFY] plugin_browse_screen.dart`<br>`[MODIFY] plugin_timeline_view.dart`<br>`[MODIFY] plugin_masonry_view.dart`<br>`[MODIFY] plugin_short_video_screen.dart`<br>`[MODIFY] plugin_lightbox_viewer.dart` | `LiquidGlassDock` + `LiquidEditorialTabBar` 控制坞、Grid/List 精修、Timeline 拼图网格+切页停播修复+可拖进度条、Masonry 无界画廊+Hover快操、ShortVideo 氛围光剧场+真评论侧栏+飘心、Lightbox 定点缩放+胶片条 |
| **Stage 4：四态详情页、富文章与播放器收口** | `[MODIFY] plugin_detail_screen.dart`<br>`[MODIFY] plugin_article_view.dart`<br>`[MODIFY] video_player_screen.dart` | `standard` 氛围 Hero、`gallery` 桌面双栏策展、`post` 一体化、`article` 杂志排版、章节正倒序/网格折叠、系列横滑比例修复、播放器 HUD 胶囊统一 |

---

## 6. 兼容性与测试契约保护红线（Pitfalls & Invariants）

1. **绝不破坏既有 `ValueKey` 与测试文本断言**：完整保留 `plugin_hub_search_field`、`plugin_hub_cat_*`、`plugin_manager_*`、`repo_install_*`、`plugin_top_*`、`plugin_filter_*`、`plugin_layout_picker_reset_btn`、`plugin_multi_filter_sheet_*`、`timeline_*`、`masonry_card_*`、`short_video_*`、`plugin_lightbox_*`、`article_chapters_toggle`、`article_image_block_*`、`live_badge_*`、`plugin_detail_description_toggle` 等全部测试契约。
2. **严守 `CoverPrivacyMode`（`show` / `blur` / `hide`）安全红线**：`standard` 详情页氛围 Hero 背景与 `shortVideo` 桌面端 Ambient Glow 衬底在 `blur`/`hide` 模式下**必须彻底禁用封面渲染**（改用纯主题色渐变），杜绝任何原图轮廓或色块泄露；灯箱胶片条与拼图网格均走 `PluginCoverImage`。
3. **严防骨架动画阻塞 `pumpAndSettle()`**：`PluginShimmerBox` 仅在真实加载态挂载，数据就绪即卸载；常规 Hover/淡入动画均为有限时长（`140~240ms`）。
4. **Windows 桌面性能克制**：高密度列表卡片内部绝不使用 `BackdropFilter`（仅用精调半透明色 + 1px 高光描边），氛围光衬底仅在单屏静态 Hero/剧场层使用单层 `RepaintBoundary` + `ImageFiltered`。

---

## 7. Verification Plan（验证与验收方案）

### 7.1 自动化测试与静态分析

每个 Stage 完成后在 `e:\Yang\JMComic-Web-Panel\mobile` 下运行：

```powershell
cd e:\Yang\JMComic-Web-Panel\mobile
flutter analyze --no-fatal-infos
flutter test
```

并补充专项 Widget 回归测试（`test/plugin_ui_polish_test.dart` 或写入对应测试文件）：
- `PluginInlineMediaCarousel` 从视频页滑向图片页时旧视频 slot 立即触发 `stop()`；
- `PluginTimelineCard` 2~4 张纯图渲染拼图网格并精准打开对应索引灯箱；
- `PluginShortVideoFeedView` 桌面剧场侧栏渲染评论线程，且 `blur`/`hide` 隐私模式下关闭氛围光封面；
- `PluginDetailScreen` 长章节默认折叠（24 话）、展开、正倒序及网格切换；
- `PluginAggregateSearchScreen` 隐藏空结果源与「查看全部」跳转；
- 全主要页面在宽屏桌面（`1280×800`）与窄屏移动（`390×844`）、浅色/深色双主题下零 `RenderFlex overflow`。

### 7.2 人工双端视觉验收清单（Windows 桌面 + Android 手机，Warm Paper 浅色 + Deep Sea 深色）

- 插件中心与仓库管理：控制坞层次清晰，主色卡片 Hover 抬升与光晕克制，升级全选与彩色等宽日志流畅；
- 浏览页五大视口：`LiquidEditorialTabBar` 滑块顺滑，封面暗角护底自然，无 Emoji 混用，Timeline 拼图/内联可拖进度条/切页停播正常，Masonry 无界画廊与 Hover 快操自然，ShortVideo 剧场氛围光与真评论联动，Lightbox 定点缩放与胶片条流畅；
- 详情页四大模板：`standard` 氛围 Hero、`gallery` 桌面双栏策展、`post` 无割裂一体化、`article` 杂志排版、长章节折叠与系列横滑比例正确；
- 隐私模式全链路复检：`blur` 与 `hide` 模式下 9 大页面均无未保护画面或背景漏图。

---

## 8. Re-plan if（触发重新规划信号）

1. 某存量插件测试对旧版 Widget 树结构（如特定 `CupertinoNavigationBar` 或硬编码高度）存在强耦合断言且改写成本高；
2. Windows 桌面端 `ImageFiltered` 氛围光在低配核显上出现明显掉帧（立即降级为基于 `manifest.color` 的纯渐变氛围层）；
3. `PluginDetailScreen`（3491 行）或 `PluginBrowseScreen`（3018 行）改动时出现局部状态耦合过深，需先拆分子 Widget 文件再继续重构。
