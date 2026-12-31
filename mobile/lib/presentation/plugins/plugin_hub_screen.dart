import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import 'plugin_aggregate_search_screen.dart';
import 'plugin_browse_screen.dart';
import 'plugin_manager_screen.dart';
import 'plugin_ui_primitives.dart';
import 'plugin_widgets.dart';

/// Hub entry for all external plugins (`全部 / 漫画 / 小说 / 视频`).
class PluginHubScreen extends ConsumerStatefulWidget {
  const PluginHubScreen({super.key});

  @override
  ConsumerState<PluginHubScreen> createState() => _PluginHubScreenState();
}

class _PluginHubScreenState extends ConsumerState<PluginHubScreen> {
  String _filter = 'all'; // all | comic | novel | video
  String _categoryFilter = '';
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ref.read(pluginControllerProvider.notifier).ensureInitialized());
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(pluginControllerProvider);
    final desktop = isDesktopLayout(context);

    final visiblePlugins =
        state.plugins.where((p) => p.enabled).toList(growable: false);
    final showHubSearch = visiblePlugins.length > 4;
    final typeFiltered = visiblePlugins.where((p) {
      return p.manifest.matchesFilter(_filter);
    }).toList(growable: false);
    final categories = <String>{
      for (final p in typeFiltered)
        if (p.manifest.category.trim().isNotEmpty) p.manifest.category.trim(),
    }.toList(growable: false);
    final effectiveCategory =
        showHubSearch && categories.contains(_categoryFilter) ? _categoryFilter : '';
    final normalizedQuery = showHubSearch ? _searchQuery.trim().toLowerCase() : '';
    final filtered = typeFiltered.where((p) {
      if (effectiveCategory.isNotEmpty && p.manifest.category.trim() != effectiveCategory) {
        return false;
      }
      if (normalizedQuery.isEmpty) return true;
      final m = p.manifest;
      return m.name.toLowerCase().contains(normalizedQuery) ||
          m.key.toLowerCase().contains(normalizedQuery) ||
          m.description.toLowerCase().contains(normalizedQuery) ||
          m.category.toLowerCase().contains(normalizedQuery) ||
          pluginCategoryLabel(m.category.trim()).toLowerCase().contains(normalizedQuery) ||
          m.domains.any((d) => d.toLowerCase().contains(normalizedQuery));
    }).toList(growable: false);

    void openManager() {
      Navigator.of(context).push(
        CupertinoPageRoute(builder: (_) => const PluginManagerScreen()),
      );
    }

    void openAggregateSearch() {
      Navigator.of(context).push(
        CupertinoPageRoute(builder: (_) => const PluginAggregateSearchScreen()),
      );
    }

    final headerActions = [
      if (desktop) ...[
        DesktopHoverButton(
          label: '跨源搜索',
          icon: CupertinoIcons.search,
          variant: DesktopButtonVariant.secondary,
          onTap: openAggregateSearch,
        ),
        const SizedBox(width: 8),
        DesktopHoverButton(
          label: '仓库与插件管理',
          icon: CupertinoIcons.square_stack_3d_up,
          variant: DesktopButtonVariant.secondary,
          onTap: openManager,
        ),
      ] else
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              minimumSize: Size.zero,
              onPressed: openAggregateSearch,
              child: Icon(CupertinoIcons.search, size: 18, color: LiquidTokens.accentStrong(context)),
            ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              onPressed: openManager,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.settings, size: 17, color: LiquidTokens.accentStrong(context)),
                  const SizedBox(width: 4),
                  Text(
                    '管理',
                    style: TextStyle(fontSize: 13.5, color: LiquidTokens.accentStrong(context)),
                  ),
                ],
              ),
            ),
          ],
        ),
    ];

    final filterBar = Padding(
      padding: EdgeInsets.fromLTRB(desktop ? 0 : 16, 12, desktop ? 0 : 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LiquidSegmentedPill<String>(
            value: _filter,
            items: const [
              (value: 'all', label: '全部'),
              (value: 'comic', label: '漫画'),
              (value: 'novel', label: '小说'),
              (value: 'video', label: '视频'),
            ],
            onChanged: (v) => setState(() {
              _filter = v;
              _categoryFilter = '';
            }),
          ),
          if (showHubSearch) ...[
            const SizedBox(height: 10),
            CupertinoSearchTextField(
              key: const ValueKey('plugin_hub_search_field'),
              controller: _searchCtrl,
              placeholder: '搜索插件名称、分类或域名',
              onChanged: (value) => setState(() => _searchQuery = value),
              onSuffixTap: () {
                _searchCtrl.clear();
                setState(() => _searchQuery = '');
              },
            ),
            if (categories.isNotEmpty) ...[
              const SizedBox(height: 8),
              LiquidSoftTagScrollRow(
                height: 30,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: CupertinoButton(
                        key: const ValueKey('plugin_hub_cat_all'),
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                        minimumSize: Size.zero,
                        color: effectiveCategory.isEmpty
                            ? LiquidTokens.accentSoft(context)
                            : LiquidTokens.solid(context),
                        borderRadius: BorderRadius.circular(999),
                        onPressed: () => setState(() => _categoryFilter = ''),
                        child: Text(
                          '全部分类',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: effectiveCategory.isEmpty
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: effectiveCategory.isEmpty
                                ? LiquidTokens.accentStrong(context)
                                : LiquidTokens.muted(context),
                          ),
                        ),
                      ),
                    ),
                  ),
                  for (final cat in categories)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: CupertinoButton(
                          key: ValueKey('plugin_hub_cat_$cat'),
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                          minimumSize: Size.zero,
                          color: effectiveCategory == cat
                              ? LiquidTokens.accentSoft(context)
                              : LiquidTokens.solid(context),
                          borderRadius: BorderRadius.circular(999),
                          onPressed: () => setState(() {
                            _categoryFilter = effectiveCategory == cat ? '' : cat;
                          }),
                          child: Text(
                            pluginCategoryLabel(cat),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: effectiveCategory == cat
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: effectiveCategory == cat
                                  ? LiquidTokens.accentStrong(context)
                                  : LiquidTokens.muted(context),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );

    Widget body;
    if (!state.initialized) {
      body = const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: CupertinoActivityIndicator(radius: 12)),
      );
    } else if (filtered.isEmpty) {
      body = SliverFillRemaining(
        hasScrollBody: false,
        child: PluginEmptyStateView(
          icon: CupertinoIcons.cube_box,
          title: state.plugins.isEmpty
              ? '尚未安装任何扩展源插件'
              : visiblePlugins.isEmpty
                  ? '当前暂无已启用的插件'
                  : (normalizedQuery.isNotEmpty || effectiveCategory.isNotEmpty)
                      ? '未找到匹配的插件'
                      : '该分类下暂无插件',
          description: state.plugins.isNotEmpty && visiblePlugins.isEmpty
              ? '已安装的插件均已停用，可在插件与仓库管理页重新启用。'
              : '订阅独立的 GitHub 插件仓库或挂载本地开发插件，即可接入漫画、小说与视频扩展源。',
          padding: EdgeInsets.fromLTRB(28, 28, 28, desktop ? 28 : 112),
          action: CupertinoButton.filled(
            borderRadius: BorderRadius.circular(12),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            onPressed: openManager,
            child: Text(
              state.plugins.isNotEmpty && visiblePlugins.isEmpty
                  ? '前往插件管理'
                  : '前往添加仓库 / 安装插件',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      );
    } else {
      body = SliverPadding(
        padding: EdgeInsets.fromLTRB(desktop ? 0 : 16, 4, desktop ? 0 : 16, desktop ? 40 : 112),
        sliver: SliverGrid(
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: desktop ? 360 : 480,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            mainAxisExtent: 128,
          ),
          delegate: SliverChildBuilderDelegate(
            (ctx, idx) {
              final plugin = filtered[idx];
              return _PluginCard(
                plugin: plugin,
                accountStatus: state.accountStatuses[plugin.key],
                onTap: () {
                  if (!plugin.isRunnable) {
                    openManager();
                    return;
                  }
                  Navigator.of(ctx).push(
                    CupertinoPageRoute(
                      builder: (_) => PluginBrowseScreen(pluginKey: plugin.key),
                    ),
                  );
                },
              );
            },
            childCount: filtered.length,
          ),
        ),
      );
    }

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: CustomScrollView(
        slivers: [
          if (desktop)
            DesktopPageHeader(
              title: '插件',
              subtitle: '漫画 · 小说 · 视频扩展源中心',
              badge: visiblePlugins.isNotEmpty
                  ? PluginBadgePill(
                      label: '${visiblePlugins.length} 个源',
                      compact: true,
                      tint: LiquidTokens.accentStrong(context),
                    )
                  : null,
              actions: headerActions,
            )
          else
            CupertinoSliverNavigationBar(
              largeTitle: const Text('插件'),
              trailing: headerActions.first,
              backgroundColor: LiquidTokens.tintedGlassFill(context),
              border: Border(
                bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.5),
              ),
            ),
          if (desktop)
            DesktopSliverContentFrame(
              sliver: SliverToBoxAdapter(child: filterBar),
            )
          else
            SliverToBoxAdapter(child: filterBar),
          if (desktop)
            DesktopSliverContentFrame(sliver: body)
          else
            body,
        ],
      ),
    );
  }
}

class _PluginCard extends StatelessWidget {
  final InstalledPluginRecord plugin;
  final PluginAccountStatus? accountStatus;
  final VoidCallback onTap;

  const _PluginCard({
    required this.plugin,
    required this.accountStatus,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final m = plugin.manifest;
    final tint = parsePluginColor(m.color, LiquidTokens.scene(context));
    final typeLabel = pluginMediaTypeLabel(m.type);
    final categoryLabel = pluginCategoryLabel(m.category.trim());
    final showCategoryBadge = categoryLabel.isNotEmpty && categoryLabel != typeLabel;
    final pausedReason =
        plugin.compatStatus != PluginCompatStatus.compatible ? '版本不兼容' : null;
    final isLoggedIn = accountStatus?.loggedIn == true;
    final isDark = LiquidTokens.isDark(context);

    return PluginInteractiveCard(
      onTap: onTap,
      borderRadius: isDesktopLayout(context) ? 16 : 18,
      padding: const EdgeInsets.all(14),
      accentGlowColor: tint,
      builder: (ctx, hovered) => Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  tint.withValues(alpha: isDark ? 0.28 : 0.20),
                  tint.withValues(alpha: isDark ? 0.14 : 0.10),
                ],
              ),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: tint.withValues(alpha: hovered ? 0.34 : (isDark ? 0.24 : 0.16)),
                width: 0.9,
              ),
              boxShadow: hovered
                  ? [
                      BoxShadow(
                        color: tint.withValues(alpha: 0.22),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            alignment: Alignment.center,
            child: Icon(pluginMediaTypeIcon(m.type), size: 24, color: tint),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        m.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: LiquidTokens.ink(ctx),
                        ),
                      ),
                    ),
                    if (isLoggedIn) ...[
                      const SizedBox(width: 6),
                      Container(
                        width: 6.5,
                        height: 6.5,
                        decoration: BoxDecoration(
                          color: isDark ? LiquidTokens.successDark : LiquidTokens.successLight,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                    if (plugin.localDevDir != null) ...[
                      const SizedBox(width: 6),
                      const PluginBadgePill(label: '本地', compact: true),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  m.description.isNotEmpty ? m.description : m.domains.join(', '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.38,
                    color: LiquidTokens.muted(ctx),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    PluginBadgePill(label: typeLabel, tint: tint, compact: true),
                    if (showCategoryBadge)
                      PluginBadgePill(label: categoryLabel, compact: true),
                    if (pausedReason != null)
                      PluginBadgePill(
                        label: pausedReason,
                        tint: isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight,
                        compact: true,
                      ),
                    Text(
                      'v${plugin.version}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontFamily: 'Consolas',
                        fontFamilyFallback: const ['Menlo', 'monospace'],
                        color: LiquidTokens.muted(ctx).withValues(alpha: 0.78),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          AnimatedSlide(
            duration: const Duration(milliseconds: 160),
            offset: hovered ? const Offset(0.16, 0) : Offset.zero,
            child: Icon(
              CupertinoIcons.chevron_right,
              size: 15,
              color: hovered
                  ? tint
                  : LiquidTokens.muted(ctx).withValues(alpha: 0.45),
            ),
          ),
        ],
      ),
    );
  }
}
