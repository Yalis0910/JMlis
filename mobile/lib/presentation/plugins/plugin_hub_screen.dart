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
import 'plugin_widgets.dart';

/// Hub entry for all external plugins (`全部 / 漫画 / 小说 / 视频`).
class PluginHubScreen extends ConsumerStatefulWidget {
  const PluginHubScreen({super.key});

  @override
  ConsumerState<PluginHubScreen> createState() => _PluginHubScreenState();
}

class _PluginHubScreenState extends ConsumerState<PluginHubScreen> {
  String _filter = 'all'; // all | comic | novel | video

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ref.read(pluginControllerProvider.notifier).ensureInitialized());
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(pluginControllerProvider);
    final desktop = isDesktopLayout(context);

    final visiblePlugins =
        state.plugins.where((p) => p.enabled).toList(growable: false);
    final filtered = visiblePlugins.where((p) {
      return p.manifest.matchesFilter(_filter);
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
      child: LiquidSegmentedPill<String>(
        value: _filter,
        items: const [
          (value: 'all', label: '全部'),
          (value: 'comic', label: '漫画'),
          (value: 'novel', label: '小说'),
          (value: 'video', label: '视频'),
        ],
        onChanged: (v) => setState(() => _filter = v),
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
        child: Center(
          child: Padding(
            padding: EdgeInsets.fromLTRB(28, 28, 28, desktop ? 28 : 112),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  CupertinoIcons.cube_box,
                  size: 46,
                  color: LiquidTokens.muted(context).withValues(alpha: 0.55),
                ),
                const SizedBox(height: 12),
                Text(
                  state.plugins.isEmpty
                      ? '尚未安装任何扩展源插件'
                      : visiblePlugins.isEmpty
                          ? '当前暂无已启用的插件'
                          : '该分类下暂无插件',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: LiquidTokens.ink(context),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  state.plugins.isNotEmpty && visiblePlugins.isEmpty
                      ? '已安装的插件均已停用，可在插件与仓库管理页重新启用。'
                      : '订阅独立的 GitHub 插件仓库或挂载本地开发插件，即可接入漫画、小说与视频扩展源。',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                ),
                const SizedBox(height: 18),
                CupertinoButton.filled(
                  onPressed: openManager,
                  child: Text(
                    state.plugins.isNotEmpty && visiblePlugins.isEmpty
                        ? '前往插件管理'
                        : '前往添加仓库 / 安装插件',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      body = SliverPadding(
        padding: EdgeInsets.fromLTRB(desktop ? 0 : 16, 4, desktop ? 0 : 16, desktop ? 40 : 112),
        sliver: SliverGrid(
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: desktop ? 340 : 480,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            mainAxisExtent: 118,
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
    final pausedReason =
        plugin.compatStatus != PluginCompatStatus.compatible ? '版本不兼容' : null;

    return GestureDetector(
      onTap: onTap,
      child: LiquidSolidCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(14),
              ),
              alignment: Alignment.center,
              child: Icon(pluginMediaTypeIcon(m.type), size: 24, color: tint),
            ),
            const SizedBox(width: 12),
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
                            color: LiquidTokens.ink(context),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: tint.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          pluginMediaTypeLabel(m.type),
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: tint,
                          ),
                        ),
                      ),
                      if (pausedReason != null) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: CupertinoColors.destructiveRed.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            pausedReason,
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: CupertinoColors.destructiveRed,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    m.description.isNotEmpty ? m.description : m.domains.join(', '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'v${plugin.version}'
                    '${m.type == PluginMediaType.mixed ? ' · ${m.effectiveMediaTypes.map(pluginMediaTypeLabel).join('/')}' : ''}'
                    '${plugin.localDevDir != null ? ' · 本地调试' : ''}'
                    '${accountStatus?.loggedIn == true ? ' · 已登录' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: LiquidTokens.muted(context)),
                  ),
                ],
              ),
            ),
            Icon(
              CupertinoIcons.chevron_right,
              size: 16,
              color: LiquidTokens.muted(context).withValues(alpha: 0.6),
            ),
          ],
        ),
      ),
    );
  }
}
