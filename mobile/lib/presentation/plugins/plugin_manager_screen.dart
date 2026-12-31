import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pub_semver/pub_semver.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../../plugins/storage/plugin_library_store.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/qr_code_widget.dart';
import 'plugin_ui_primitives.dart';
import 'plugin_widgets.dart';

class PluginManagerScreen extends ConsumerStatefulWidget {
  final bool embedded;

  const PluginManagerScreen({super.key, this.embedded = false});

  @override
  ConsumerState<PluginManagerScreen> createState() => _PluginManagerScreenState();
}

class _PluginManagerScreenState extends ConsumerState<PluginManagerScreen> {
  String _installedTypeFilter = 'all';
  String _installedCategoryFilter = '';
  final TextEditingController _installedSearchCtrl = TextEditingController();
  String _installedQuery = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ref.read(pluginControllerProvider.notifier).ensureInitialized());
      unawaited(ref.read(pluginLibraryProvider.notifier).ensureLoaded());
    });
  }

  @override
  void dispose() {
    _installedSearchCtrl.dispose();
    super.dispose();
  }

  String _formatCounts(({int favorites, int progress, int bookmarks}) counts) {
    return [
      if (counts.favorites > 0) '${counts.favorites} 条本地收藏',
      if (counts.progress > 0) '${counts.progress} 条进度',
      if (counts.bookmarks > 0) '${counts.bookmarks} 个书签',
    ].join(' · ');
  }

  Future<void> _confirmUninstallPlugin(InstalledPluginRecord p) async {
    final libNotifier = ref.read(pluginLibraryProvider.notifier);
    await libNotifier.ensureLoaded();
    if (!mounted) return;
    final counts = ref.read(pluginLibraryProvider).countsForPlugin(p.key);
    final hasData = counts.favorites + counts.progress + counts.bookmarks > 0;
    final ctrl = ref.read(pluginControllerProvider.notifier);

    if (!hasData) {
      final confirmed = await showCupertinoDialog<bool>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text('卸载「${p.manifest.name}」'),
          content: const Text('确定卸载该插件吗？将删除插件脚本、设置、登录态与图片缓存。'),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            CupertinoDialogAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('卸载'),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        await ctrl.uninstallPlugin(p.key, clearLibraryData: false);
      }
      return;
    }

    final choice = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text('卸载「${p.manifest.name}」'),
        content: Text(
          '该插件下有 ${_formatCounts(counts)}。\n保留后重装同名插件可自动恢复；清空后也会同步至局域网对端。',
        ),
        actions: [
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.of(ctx).pop('keep'),
            child: const Text('仅卸载（保留书架数据）'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.of(ctx).pop('clear'),
            child: const Text('卸载并清空书架数据'),
          ),
          CupertinoDialogAction(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (choice == 'keep') {
      await ctrl.uninstallPlugin(p.key, clearLibraryData: false);
    } else if (choice == 'clear') {
      await ctrl.uninstallPlugin(
        p.key,
        clearLibraryData: true,
        libraryStore: libNotifier.store,
      );
      libNotifier.refreshFromStore();
    }
  }

  Future<void> _confirmClearOrphanData(String sourceKey) async {
    final counts = ref.read(pluginLibraryProvider).countsForPlugin(sourceKey);
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text('清理「$sourceKey」书架数据'),
        content: Text(
          '将清空 ${_formatCounts(counts)}（并写入墓碑以同步至局域网对端），确定继续吗？',
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await ref.read(pluginLibraryProvider.notifier).clearPluginData(sourceKey);
    }
  }

  void _notice(String msg) {
    if (!mounted) return;
    showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        content: Text(msg),
        actions: [
          CupertinoDialogAction(
            child: const Text('确定'),
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ],
      ),
    );
  }

  Future<void> _promptAddRepo() async {
    final inputCtrl = TextEditingController();
    final submitted = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('订阅插件仓库'),
        content: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '支持 owner/repo、owner/repo@branch、GitHub 链接或直链 index.json',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 10),
              CupertinoTextField(
                controller: inputCtrl,
                placeholder: 'owner/jmlis-plugins',
                autocorrect: false,
              ),
            ],
          ),
        ),
        actions: [
          CupertinoDialogAction(
            child: const Text('取消'),
            onPressed: () => Navigator.of(ctx).pop(),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: const Text('拉取索引'),
            onPressed: () => Navigator.of(ctx).pop(inputCtrl.text.trim()),
          ),
        ],
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 300), inputCtrl.dispose);
    if (submitted == null || submitted.isEmpty || !mounted) return;
    try {
      final sub = await ref.read(pluginControllerProvider.notifier).addOrRefreshRepo(submitted);
      if (!mounted) return;
      await _showRepoBrowser(sub);
    } catch (e) {
      _notice('添加仓库失败：$e');
    }
  }

  Future<void> _refreshRepo(PluginRepoSubscription sub) async {
    try {
      final fresh =
          await ref.read(pluginControllerProvider.notifier).addOrRefreshRepo(sub.normalizedUrl);
      if (!mounted) return;
      _notice('已刷新「${fresh.name}」，共 ${fresh.lastIndex?.plugins.length ?? 0} 个插件');
    } catch (e) {
      _notice('刷新仓库失败：$e');
    }
  }

  Future<void> _showRepoBrowser(PluginRepoSubscription sub) async {
    final index = sub.lastIndex;
    if (index == null) {
      _notice('该仓库暂无缓存索引，请先刷新。');
      return;
    }
    await showAdaptiveSheet<void>(
      context: context,
      maxWidth: 640,
      builder: (ctx) => _RepoInstallSheet(repoUrl: sub.normalizedUrl, index: index),
    );
  }

  Future<void> _checkUpdates() async {
    try {
      final updates = await ref.read(pluginControllerProvider.notifier).checkUpdates();
      if (!mounted) return;
      if (updates.isEmpty) {
        _notice('所有已安装插件均为最新版本');
        return;
      }
      final ok = await showCupertinoDialog<bool>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text('发现 ${updates.length} 个插件更新'),
          content: Text(
            updates.map((u) => '${u.current.manifest.name}: ${u.current.version} → ${u.update.version}').join('\n'),
          ),
          actions: [
            CupertinoDialogAction(
              child: const Text('稍后'),
              onPressed: () => Navigator.of(ctx).pop(false),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              child: const Text('全部升级'),
              onPressed: () => Navigator.of(ctx).pop(true),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      final ctrl = ref.read(pluginControllerProvider.notifier);
      var success = 0;
      for (final u in updates) {
        try {
          await ctrl.installPlugin(repoUrl: u.repoUrl, entry: u.update);
          success++;
        } catch (_) {}
      }
      _notice('已完成升级：$success / ${updates.length}');
    } catch (e) {
      _notice('检查更新失败：$e');
    }
  }

  Future<void> _mountLocalPlugin() async {
    final dirPath = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择包含 main.js 的本地插件目录',
    );
    if (dirPath == null || dirPath.trim().isEmpty || !mounted) return;
    try {
      final rec = await ref.read(pluginControllerProvider.notifier).mountLocalDevPlugin(dirPath);
      _notice('已挂载本地调试插件：${rec.manifest.name} (${rec.key} v${rec.version})');
    } catch (e) {
      _notice('挂载失败：$e');
    }
  }

  Future<void> _showExportDialog() async {
    final ctrl = ref.read(pluginControllerProvider.notifier);
    final jsonStr = await ctrl.exportConfigJson();
    final shareUri = await ctrl.exportShareUri();
    if (!mounted) return;
    await showAdaptiveSheet<void>(
      context: context,
      maxWidth: 460,
      builder: (ctx) {
        final isDialog = isAdaptiveDialogPresentation(ctx);
        final inner = SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, isDialog ? 20 : 12, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!isDialog) ...[
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: LiquidTokens.separator(ctx),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                const Text('脱敏配置导出', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Text(
                  '已自动剥离全部 Cookie、密码、Token 与本地开发路径',
                  style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                ),
                const SizedBox(height: 14),
                if (shareUri.length < 1800) QrCodeView(data: shareUri, size: 172),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: CupertinoButton.filled(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: jsonStr));
                          Navigator.of(ctx).pop();
                          _notice('已复制脱敏 JSON 配置到剪贴板');
                        },
                        child: const Text('复制 JSON', style: TextStyle(fontSize: 13.5)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: CupertinoButton(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        color: LiquidTokens.elevated(ctx),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: shareUri));
                          Navigator.of(ctx).pop();
                          _notice('已复制 jmlis://plugins 分享链接');
                        },
                        child: Text(
                          '复制链接',
                          style: TextStyle(fontSize: 13.5, color: LiquidTokens.ink(ctx)),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
        return _wrapCompactSheetSurface(
          isDialog: isDialog,
          child: isDialog
              ? inner
              : ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(ctx).height * 0.84,
                  ),
                  child: inner,
                ),
        );
      },
    );
  }

  Future<void> _promptImport() async {
    final inputCtrl = TextEditingController();
    final submitted = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('导入脱敏插件配置'),
        content: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: CupertinoTextField(
            controller: inputCtrl,
            placeholder: '粘贴 jmlis://plugins?... 或导出 JSON',
            maxLines: 4,
            minLines: 2,
          ),
        ),
        actions: [
          CupertinoDialogAction(
            child: const Text('取消'),
            onPressed: () => Navigator.of(ctx).pop(),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: const Text('导入'),
            onPressed: () => Navigator.of(ctx).pop(inputCtrl.text.trim()),
          ),
        ],
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 300), inputCtrl.dispose);
    if (submitted == null || submitted.isEmpty || !mounted) return;
    try {
      final res = await ref.read(pluginControllerProvider.notifier).importConfig(submitted);
      _notice('导入完成：新增仓库 ${res.reposAdded} 个，恢复插件 ${res.pluginsRestored} 个');
    } catch (e) {
      _notice('导入失败：$e');
    }
  }

  void _showLogs(InstalledPluginRecord plugin) {
    final logs = ref.read(pluginControllerProvider.notifier).runtimePool.logsFor(plugin.key);
    showAdaptiveSheet<void>(
      context: context,
      maxWidth: 580,
      builder: (ctx) {
        return _PluginLogsSheet(
          plugin: plugin,
          logs: logs,
          onClear: () {
            ref.read(pluginControllerProvider.notifier).runtimePool.clearLogsFor(plugin.key);
            Navigator.of(ctx).pop();
            if (mounted) setState(() {});
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(pluginControllerProvider);
    final ctrl = ref.read(pluginControllerProvider.notifier);
    final libState = ref.watch(pluginLibraryProvider);
    final orphanKeys = libState.orphanedSourceKeys(
      state.plugins.map((p) => p.key).toSet(),
    );

    final installedTypeFiltered = state.plugins
        .where((p) => p.manifest.matchesFilter(_installedTypeFilter))
        .toList(growable: false);
    final installedCategories = <String>{
      for (final p in installedTypeFiltered)
        if (p.manifest.category.trim().isNotEmpty) p.manifest.category.trim(),
    }.toList(growable: false);
    final effectiveInstalledCategory =
        installedCategories.contains(_installedCategoryFilter) ? _installedCategoryFilter : '';
    final normalizedInstalledQuery = _installedQuery.trim().toLowerCase();
    final filteredPlugins = installedTypeFiltered.where((p) {
      if (effectiveInstalledCategory.isNotEmpty &&
          p.manifest.category.trim() != effectiveInstalledCategory) {
        return false;
      }
      if (normalizedInstalledQuery.isEmpty) return true;
      final m = p.manifest;
      return m.name.toLowerCase().contains(normalizedInstalledQuery) ||
          m.key.toLowerCase().contains(normalizedInstalledQuery) ||
          m.description.toLowerCase().contains(normalizedInstalledQuery) ||
          m.category.toLowerCase().contains(normalizedInstalledQuery) ||
          pluginCategoryLabel(m.category.trim()).toLowerCase().contains(normalizedInstalledQuery) ||
          m.domains.any((d) => d.toLowerCase().contains(normalizedInstalledQuery));
    }).toList(growable: false);
    final hasInstalledFilter = _installedTypeFilter != 'all' ||
        effectiveInstalledCategory.isNotEmpty ||
        normalizedInstalledQuery.isNotEmpty;

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LiquidSolidCard(
          borderRadius: 16,
          padding: const EdgeInsets.all(14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              CupertinoButton.filled(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                minimumSize: Size.zero,
                borderRadius: BorderRadius.circular(10),
                onPressed: state.busy ? null : _promptAddRepo,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(CupertinoIcons.plus_circle_fill, size: 15, color: CupertinoColors.white),
                    SizedBox(width: 6),
                    Text('订阅仓库', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
              _SmallActionChip(
                icon: CupertinoIcons.arrow_2_circlepath,
                label: '检查更新',
                onTap: state.busy ? () {} : _checkUpdates,
                disabled: state.busy,
              ),
              _SmallActionChip(
                icon: CupertinoIcons.share,
                label: '脱敏导出',
                onTap: _showExportDialog,
              ),
              _SmallActionChip(
                icon: CupertinoIcons.tray_arrow_down,
                label: '导入配置',
                onTap: _promptImport,
              ),
              if (isDesktopPlatform)
                _SmallActionChip(
                  icon: CupertinoIcons.folder_badge_plus,
                  label: '挂载本地插件目录',
                  tinted: true,
                  onTap: _mountLocalPlugin,
                ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        Row(
          children: [
            Text(
              '已订阅仓库 (${state.repos.length})',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: LiquidTokens.muted(context),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (state.repos.isEmpty)
          const LiquidSolidCard(
            borderRadius: 14,
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 18),
            child: PluginEmptyStateView(
              icon: CupertinoIcons.square_stack_3d_up,
              title: '尚未订阅任何仓库',
              description: '点击上方「订阅仓库」添加插件集合索引',
              padding: EdgeInsets.symmetric(vertical: 12, horizontal: 12),
            ),
          )
        else
          LiquidSolidCard(
            borderRadius: 14,
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < state.repos.length; i++) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: LiquidTokens.accentSoft(context),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            CupertinoIcons.collections,
                            size: 17,
                            color: LiquidTokens.accentStrong(context),
                          ),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      state.repos[i].name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        color: LiquidTokens.ink(context),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  PluginBadgePill(
                                    label: '${state.repos[i].lastIndex?.plugins.length ?? 0} 个',
                                    compact: true,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                state.repos[i].normalizedUrl,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: LiquidTokens.muted(context),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        DesktopIconButton(
                          key: ValueKey('repo_refresh_$i'),
                          icon: CupertinoIcons.refresh,
                          tooltip: '刷新仓库索引',
                          size: 30,
                          iconSize: 15,
                          onTap: state.busy ? null : () => unawaited(_refreshRepo(state.repos[i])),
                        ),
                        const SizedBox(width: 4),
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          minimumSize: Size.zero,
                          color: LiquidTokens.accentSoft(context),
                          borderRadius: BorderRadius.circular(999),
                          onPressed: () => _showRepoBrowser(state.repos[i]),
                          child: Text(
                            '浏览',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: LiquidTokens.accentStrong(context),
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        DesktopIconButton(
                          icon: CupertinoIcons.trash,
                          tooltip: '移除仓库',
                          size: 30,
                          iconSize: 15,
                          color: CupertinoColors.destructiveRed,
                          onTap: () => ctrl.removeRepo(state.repos[i].normalizedUrl),
                        ),
                      ],
                    ),
                  ),
                  if (i < state.repos.length - 1)
                    Container(height: 0.6, color: LiquidTokens.separator(context)),
                ],
              ],
            ),
          ),
        const SizedBox(height: 20),
        Text(
          state.plugins.isNotEmpty && hasInstalledFilter
              ? '已安装插件 (${filteredPlugins.length} / ${state.plugins.length})'
              : '已安装插件 (${state.plugins.length})',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
        ),
        const SizedBox(height: 8),
        if (state.plugins.isEmpty)
          LiquidSolidCard(
            padding: const EdgeInsets.all(14),
            child: Text('尚未安装任何插件', style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context))),
          )
        else ...[
          LiquidSegmentedPill<String>(
            value: _installedTypeFilter,
            items: const [
              (value: 'all', label: '全部'),
              (value: 'comic', label: '漫画'),
              (value: 'novel', label: '小说'),
              (value: 'video', label: '视频'),
            ],
            onChanged: (v) => setState(() {
              _installedTypeFilter = v;
              _installedCategoryFilter = '';
            }),
          ),
          const SizedBox(height: 8),
          CupertinoSearchTextField(
            key: const ValueKey('plugin_manager_search_field'),
            controller: _installedSearchCtrl,
            placeholder: '搜索已安装插件名称、分类或域名',
            onChanged: (value) => setState(() => _installedQuery = value),
            onSuffixTap: () {
              _installedSearchCtrl.clear();
              setState(() => _installedQuery = '');
            },
          ),
          if (installedCategories.isNotEmpty) ...[
            const SizedBox(height: 8),
            _PluginCategoryPillBar(
              categories: installedCategories,
              selectedCategory: effectiveInstalledCategory,
              keyPrefix: 'plugin_manager_cat',
              onSelected: (cat) => setState(() => _installedCategoryFilter = cat),
            ),
          ],
          const SizedBox(height: 10),
          if (filteredPlugins.isEmpty)
            LiquidSolidCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Text(
                    '未找到匹配的已安装插件',
                    style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                  ),
                  const SizedBox(height: 6),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    minimumSize: Size.zero,
                    onPressed: () {
                      _installedSearchCtrl.clear();
                      setState(() {
                        _installedTypeFilter = 'all';
                        _installedCategoryFilter = '';
                        _installedQuery = '';
                      });
                    },
                    child: const Text('重置筛选', style: TextStyle(fontSize: 13)),
                  ),
                ],
              ),
            )
          else
            for (final p in filteredPlugins) ...[
              Builder(
                builder: (cardCtx) {
                  final tint = parsePluginColor(
                    p.manifest.color,
                    LiquidTokens.accentStrong(cardCtx),
                  );
                  return LiquidSolidCard(
                    borderRadius: 14,
                    padding: const EdgeInsets.all(13),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: tint.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(11),
                                border: Border.all(
                                  color: tint.withValues(alpha: 0.25),
                                  width: 0.8,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                pluginMediaTypeIcon(p.manifest.type),
                                size: 20,
                                color: tint,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          p.manifest.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w700,
                                            color: LiquidTokens.ink(cardCtx),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      PluginBadgePill(
                                        label: p.key,
                                        compact: true,
                                        monospace: true,
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        'v${p.version}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontFamily: 'Consolas',
                                          fontFamilyFallback: const ['Menlo', 'monospace'],
                                          color: LiquidTokens.muted(cardCtx),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Row(
                                    children: [
                                      if (p.manifest.domains.isNotEmpty) ...[
                                        Flexible(
                                          child: Text(
                                            '域名：${p.manifest.domains.join(', ')}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: LiquidTokens.muted(cardCtx),
                                            ),
                                          ),
                                        ),
                                        Text(
                                          ' · ',
                                          maxLines: 1,
                                          softWrap: false,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: LiquidTokens.muted(cardCtx),
                                          ),
                                        ),
                                      ],
                                      Text(
                                        '缓存：${formatPluginBytes(state.cacheBytes[p.key] ?? 0)}',
                                        maxLines: 1,
                                        softWrap: false,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: LiquidTokens.muted(cardCtx),
                                          fontFeatures: const [FontFeature.tabularFigures()],
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            CupertinoSwitch(
                              value: p.enabled,
                              onChanged: (v) => ctrl.setPluginEnabled(p.key, v),
                            ),
                          ],
                        ),
                        if (p.compatStatus != PluginCompatStatus.compatible) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: CupertinoColors.destructiveRed.withValues(alpha: 0.09),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '版本不兼容（需要应用版本 >= ${p.manifest.minAppVersion}），已暂停运行但保留数据。',
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: CupertinoColors.destructiveRed,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Container(height: 0.5, color: LiquidTokens.separator(cardCtx)),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 7,
                          runSpacing: 6,
                          children: [
                            _SmallActionChip(
                              icon: CupertinoIcons.person_crop_circle,
                              label: '账号 / Cookie',
                              onTap: () => showPluginAccountSheet(cardCtx, ref, p),
                            ),
                            if (p.manifest.settings.isNotEmpty)
                              _SmallActionChip(
                                icon: CupertinoIcons.slider_horizontal_3,
                                label: '设置',
                                onTap: () => showPluginSettingsSheet(cardCtx, ref, p),
                              ),
                            if (p.localDevDir != null || ctrl.runtimePool.logsFor(p.key).isNotEmpty)
                              _SmallActionChip(
                                icon: CupertinoIcons.doc_text_search,
                                label: '日志',
                                onTap: () => _showLogs(p),
                              ),
                            _SmallActionChip(
                              icon: CupertinoIcons.sparkles,
                              label: '清缓存',
                              onTap: () => ctrl.clearPluginCache(p.key),
                            ),
                            if (p.localDevDir != null)
                              _SmallActionChip(
                                icon: CupertinoIcons.bolt_horizontal_circle,
                                label: '热重载',
                                tinted: true,
                                onTap: () async {
                                  try {
                                    await ctrl.reloadLocalDevPlugin(p.key);
                                    _notice('已热重载 ${p.manifest.name}');
                                  } catch (e) {
                                    _notice('热重载失败：$e');
                                  }
                                },
                              ),
                            _SmallActionChip(
                              icon: CupertinoIcons.trash,
                              label: '卸载',
                              destructive: true,
                              onTap: () => unawaited(_confirmUninstallPlugin(p)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 10),
            ],
        ],
        if (orphanKeys.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(
            '已卸载插件保留的书架数据 (${orphanKeys.length})',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
          ),
          const SizedBox(height: 4),
          Text(
            '重装同名插件会自动恢复；如不再需要，可在此清理（同步到局域网对端）。',
            style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
          ),
          const SizedBox(height: 8),
          LiquidSolidCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < orphanKeys.length; i++) ...[
                  CupertinoListTile(
                    title: Text(orphanKeys[i]),
                    subtitle: Text(
                      _formatCounts(libState.countsForPlugin(orphanKeys[i])),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      minimumSize: Size.zero,
                      color: CupertinoColors.destructiveRed.withValues(alpha: 0.12),
                      onPressed: () => unawaited(_confirmClearOrphanData(orphanKeys[i])),
                      child: const Text(
                        '清理',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: CupertinoColors.destructiveRed,
                        ),
                      ),
                    ),
                  ),
                  if (i < orphanKeys.length - 1)
                    Container(height: 0.7, color: LiquidTokens.separator(context)),
                ],
              ],
            ),
          ),
        ],
      ],
    );

    if (widget.embedded) return body;

    final desktop = isDesktopLayout(context);
    if (desktop) {
      return CupertinoPageScaffold(
        backgroundColor: LiquidTokens.canvas(context),
        child: CustomScrollView(
          slivers: [
            DesktopPageHeader(
              title: '插件与仓库管理',
              subtitle: '订阅仓库、检查升级、账号凭据与本地调试',
              showBack: true,
              maxWidth: 880,
              onBack: () => Navigator.of(context).maybePop(),
            ),
            DesktopSliverContentFrame(
              maxWidth: 880,
              sliver: SliverPadding(
                padding: const EdgeInsets.only(top: 18, bottom: 48),
                sliver: SliverToBoxAdapter(child: body),
              ),
            ),
          ],
        ),
      );
    }

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      navigationBar: CupertinoNavigationBar(
        middle: const Text('插件与仓库管理'),
        backgroundColor: LiquidTokens.tintedGlassFill(context),
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 112),
          child: body,
        ),
      ),
    );
  }
}

String _formatPluginLogEntry(PluginLogEntry entry) {
  final t = entry.timestamp.toLocal();
  final hh = t.hour.toString().padLeft(2, '0');
  final mm = t.minute.toString().padLeft(2, '0');
  final ss = t.second.toString().padLeft(2, '0');
  return '[$hh:$mm:$ss] [${entry.level.toUpperCase()}] ${entry.message}';
}

class _PluginLogsSheet extends StatefulWidget {
  final InstalledPluginRecord plugin;
  final List<PluginLogEntry> logs;
  final VoidCallback onClear;

  const _PluginLogsSheet({
    required this.plugin,
    required this.logs,
    required this.onClear,
  });

  @override
  State<_PluginLogsSheet> createState() => _PluginLogsSheetState();
}

class _PluginLogsSheetState extends State<_PluginLogsSheet> {
  bool _copied = false;
  bool _onlyIssues = false;
  Timer? _copyFeedbackTimer;

  @override
  void dispose() {
    _copyFeedbackTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copied = true);
    _copyFeedbackTimer?.cancel();
    _copyFeedbackTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Color _levelColor(BuildContext context, String level) {
    final l = level.toLowerCase();
    final isDark = LiquidTokens.isDark(context);
    if (l == 'error') return isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight;
    if (l == 'warn' || l == 'warning') {
      return isDark ? const Color(0xFFE6B655) : const Color(0xFFB57A16);
    }
    return isDark ? LiquidTokens.darkIce : LiquidTokens.lightScene;
  }

  @override
  Widget build(BuildContext context) {
    final filteredLogs = _onlyIssues
        ? widget.logs
            .where((e) {
              final l = e.level.toLowerCase();
              return l == 'error' || l == 'warn' || l == 'warning';
            })
            .toList(growable: false)
        : widget.logs;

    return PluginSheetScaffold(
      title: '诊断日志',
      subtitle: '${widget.plugin.manifest.name} · 已脱敏',
      fixedHeight: (MediaQuery.sizeOf(context).height * 0.62).clamp(280.0, 460.0),
      expandBody: true,
      headerTrailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            minimumSize: const Size(30, 30),
            onPressed: filteredLogs.isEmpty
                ? null
                : () => unawaited(
                      _copyText(filteredLogs.map(_formatPluginLogEntry).join('\n')),
                    ),
            child: Text(_copied ? '已复制' : '复制', style: const TextStyle(fontSize: 13)),
          ),
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            minimumSize: const Size(30, 30),
            onPressed: widget.logs.isEmpty ? null : widget.onClear,
            child: const Text('清空', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
      bodyPadding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _SmallActionChip(
                label: '全部 (${widget.logs.length})',
                tinted: !_onlyIssues,
                onTap: () => setState(() => _onlyIssues = false),
              ),
              const SizedBox(width: 8),
              _SmallActionChip(
                label: '仅警告与错误',
                tinted: _onlyIssues,
                onTap: () => setState(() => _onlyIssues = true),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: filteredLogs.isEmpty
                ? Center(
                    child: Text(
                      '暂无日志',
                      style: TextStyle(color: LiquidTokens.muted(context)),
                    ),
                  )
                : LiquidSolidCard(
                    borderRadius: 12,
                    color: LiquidTokens.elevated(context).withValues(alpha: 0.6),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: ListView.separated(
                      itemCount: filteredLogs.length,
                      separatorBuilder: (_, __) => Container(
                        height: 0.5,
                        color: LiquidTokens.separator(context),
                      ),
                      itemBuilder: (ctx, idx) {
                        final entry = filteredLogs[filteredLogs.length - 1 - idx];
                        final line = _formatPluginLogEntry(entry);
                        final levelColor = _levelColor(ctx, entry.level);
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => unawaited(_copyText(line)),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Text(
                              line,
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontFamilyFallback: const ['Menlo', 'monospace'],
                                fontSize: 11.5,
                                height: 1.4,
                                color: entry.level.toLowerCase() == 'info'
                                    ? LiquidTokens.ink(ctx)
                                    : levelColor,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

Widget _wrapCompactSheetSurface({
  required bool isDialog,
  required Widget child,
}) {
  if (isDialog) return child;
  return ClipRRect(
    borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
    child: LiquidGlassSurface(
      variant: LiquidGlassVariant.tinted,
      borderRadius: LiquidTokens.radiusSheet,
      child: child,
    ),
  );
}

class _SmallActionChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback onTap;
  final bool destructive;
  final bool tinted;
  final bool disabled;

  const _SmallActionChip({
    required this.label,
    this.icon,
    required this.onTap,
    this.destructive = false,
    this.tinted = false,
    this.disabled = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final danger = isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight;
    final fg = destructive
        ? danger
        : (tinted ? LiquidTokens.accentStrong(context) : LiquidTokens.ink(context));
    final bg = destructive
        ? danger.withValues(alpha: isDark ? 0.16 : 0.11)
        : (tinted ? LiquidTokens.accentSoft(context) : LiquidTokens.elevated(context));
    return Opacity(
      opacity: disabled ? 0.5 : 1.0,
      child: MouseRegion(
        cursor: disabled ? SystemMouseCursors.basic : SystemMouseCursors.click,
        child: CupertinoButton(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          minimumSize: Size.zero,
          borderRadius: BorderRadius.circular(999),
          color: bg,
          onPressed: disabled ? null : onTap,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 12.5, color: fg),
                const SizedBox(width: 4.5),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RepoInstallSheet extends ConsumerStatefulWidget {
  final String repoUrl;
  final PluginRepoIndex index;

  const _RepoInstallSheet({
    required this.repoUrl,
    required this.index,
  });

  @override
  ConsumerState<_RepoInstallSheet> createState() => _RepoInstallSheetState();
}

bool _hasNewerRepoVersion(String repoVersion, String installedVersion) {
  try {
    return Version.parse(repoVersion) > Version.parse(installedVersion);
  } catch (_) {
    return false;
  }
}

class _PluginCategoryPillBar extends StatelessWidget {
  final List<String> categories;
  final String selectedCategory;
  final ValueChanged<String> onSelected;
  final Color? inactiveColor;
  final String keyPrefix;

  const _PluginCategoryPillBar({
    required this.categories,
    required this.selectedCategory,
    required this.onSelected,
    this.inactiveColor,
    required this.keyPrefix,
  });

  @override
  Widget build(BuildContext context) {
    final fillInactive = inactiveColor ?? LiquidTokens.solid(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: CupertinoButton(
                key: ValueKey('${keyPrefix}_all'),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                minimumSize: Size.zero,
                color: selectedCategory.isEmpty
                    ? LiquidTokens.accentSoft(context)
                    : fillInactive,
                borderRadius: BorderRadius.circular(999),
                onPressed: () => onSelected(''),
                child: Text(
                  '全部分类',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: selectedCategory.isEmpty ? FontWeight.w600 : FontWeight.w500,
                    color: selectedCategory.isEmpty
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
                  key: ValueKey('${keyPrefix}_$cat'),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: Size.zero,
                  color: selectedCategory == cat
                      ? LiquidTokens.accentSoft(context)
                      : fillInactive,
                  borderRadius: BorderRadius.circular(999),
                  onPressed: () => onSelected(selectedCategory == cat ? '' : cat),
                  child: Text(
                    pluginCategoryLabel(cat),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selectedCategory == cat ? FontWeight.w600 : FontWeight.w500,
                      color: selectedCategory == cat
                          ? LiquidTokens.accentStrong(context)
                          : LiquidTokens.muted(context),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _RepoInstallSheetState extends ConsumerState<_RepoInstallSheet> {
  String _typeFilter = 'all';
  String _categoryFilter = '';
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  final Set<String> _selected = {};
  bool _installing = false;
  bool _refreshing = false;
  String? _status;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshIndex() async {
    if (_refreshing || _installing) return;
    setState(() {
      _refreshing = true;
      _status = '正在刷新仓库索引…';
    });
    try {
      final fresh =
          await ref.read(pluginControllerProvider.notifier).addOrRefreshRepo(widget.repoUrl);
      if (!mounted) return;
      setState(() {
        _refreshing = false;
        _status = '索引已更新（${fresh.lastIndex?.plugins.length ?? 0} 个插件）';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _refreshing = false;
        _status = '刷新索引失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final controllerState = ref.watch(pluginControllerProvider);
    final activeIndex = controllerState.repos
            .where((r) => r.normalizedUrl == widget.repoUrl)
            .firstOrNull
            ?.lastIndex ??
        widget.index;
    final installed = {for (final p in controllerState.plugins) p.key: p};
    final typeFiltered = activeIndex.plugins
        .where((e) => e.matchesFilter(_typeFilter))
        .toList(growable: false);
    final categories = <String>{
      for (final e in typeFiltered)
        if (e.category.trim().isNotEmpty) e.category.trim(),
    }.toList(growable: false);
    final effectiveCategory =
        categories.contains(_categoryFilter) ? _categoryFilter : '';
    final normalizedQuery = _query.trim().toLowerCase();
    final visible = typeFiltered.where((e) {
      if (effectiveCategory.isNotEmpty && e.category.trim() != effectiveCategory) {
        return false;
      }
      if (normalizedQuery.isEmpty) return true;
      return e.name.toLowerCase().contains(normalizedQuery) ||
          e.key.toLowerCase().contains(normalizedQuery) ||
          e.description.toLowerCase().contains(normalizedQuery) ||
          e.category.toLowerCase().contains(normalizedQuery) ||
          pluginCategoryLabel(e.category.trim()).toLowerCase().contains(normalizedQuery) ||
          e.domains.any((d) => d.toLowerCase().contains(normalizedQuery));
    }).toList(growable: false);

    final selectedEntries = activeIndex.plugins.where((x) {
      if (!_selected.contains(x.key)) return false;
      final inst = installed[x.key];
      return inst == null || _hasNewerRepoVersion(x.version, inst.version);
    }).toList(growable: false);

    final upgradableKeys = activeIndex.plugins
        .where((x) {
          final inst = installed[x.key];
          return inst != null && _hasNewerRepoVersion(x.version, inst.version);
        })
        .map((x) => x.key)
        .toList(growable: false);

    final media = MediaQuery.of(context);
    final isDialog = isAdaptiveDialogPresentation(context);
    final maxViewport = math.max(0.0, media.size.height - media.viewInsets.bottom);
    final sheetUpper = math.min(maxViewport, media.size.height * 0.84);
    final dialogUpper = math.min(680.0, media.size.height * 0.85);
    final sheetHeight = (isDialog
            ? (media.size.height * 0.72).clamp(math.min(340.0, dialogUpper), dialogUpper)
            : (maxViewport * 0.80).clamp(math.min(300.0, sheetUpper), sheetUpper))
        .toDouble();

    return PluginSheetScaffold(
      title: activeIndex.name.isNotEmpty ? activeIndex.name : '选择安装插件',
      subtitle: '共 ${activeIndex.plugins.length} 个插件'
          '${upgradableKeys.isNotEmpty ? ' · ${upgradableKeys.length} 个可升级' : ''}',
      fixedHeight: sheetHeight,
      expandBody: true,
      closeLabel: '关闭',
      headerTrailing: CupertinoButton(
        key: const ValueKey('repo_sheet_refresh_btn'),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(30, 30),
        onPressed: (_refreshing || _installing) ? null : _refreshIndex,
        child: Text(_refreshing ? '刷新中…' : '刷新', style: const TextStyle(fontSize: 13)),
      ),
      bodyPadding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      footer: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_status != null) ...[
            Text(
              _status!,
              style: TextStyle(fontSize: 12.5, color: LiquidTokens.accentStrong(context)),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              if (upgradableKeys.isNotEmpty) ...[
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  minimumSize: Size.zero,
                  color: LiquidTokens.accentSoft(context),
                  borderRadius: BorderRadius.circular(10),
                  onPressed: (_installing || _refreshing)
                      ? null
                      : () {
                          final allUpSelected =
                              upgradableKeys.every((k) => _selected.contains(k));
                          setState(() {
                            if (allUpSelected) {
                              _selected.removeAll(upgradableKeys);
                            } else {
                              _selected.addAll(upgradableKeys);
                            }
                          });
                        },
                  child: Text(
                    upgradableKeys.every((k) => _selected.contains(k))
                        ? '取消升级'
                        : '全选可升级 (${upgradableKeys.length})',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: LiquidTokens.accentStrong(context),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: CupertinoButton.filled(
                  borderRadius: BorderRadius.circular(10),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  onPressed: (_installing || _refreshing || selectedEntries.isEmpty)
                      ? null
                      : () async {
                          setState(() {
                            _installing = true;
                            _status = '正在验签并安装…';
                          });
                          final ctrl = ref.read(pluginControllerProvider.notifier);
                          var okCount = 0;
                          String? lastErr;
                          for (final e in selectedEntries) {
                            try {
                              await ctrl.installPlugin(repoUrl: widget.repoUrl, entry: e);
                              _selected.remove(e.key);
                              okCount++;
                            } catch (err) {
                              lastErr = '$err';
                            }
                          }
                          if (!mounted) return;
                          setState(() {
                            _installing = false;
                            _status = lastErr == null
                                ? '已成功安装 $okCount 个插件'
                                : '成功 $okCount 个，失败提示：$lastErr';
                          });
                        },
                  child: Text(
                    _installing ? '安装中…' : '安装所选 (${selectedEntries.length})',
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CupertinoSearchTextField(
            key: const ValueKey('repo_install_search_field'),
            controller: _searchCtrl,
            placeholder: '筛选插件名或说明',
            onChanged: (v) => setState(() => _query = v.trim()),
            onSuffixTap: () {
              _searchCtrl.clear();
              setState(() => _query = '');
            },
          ),
          const SizedBox(height: 8),
          LiquidSegmentedPill<String>(
            value: _typeFilter,
            items: const [
              (value: 'all', label: '全部'),
              (value: 'comic', label: '漫画'),
              (value: 'novel', label: '小说'),
              (value: 'video', label: '视频'),
            ],
            onChanged: (v) => setState(() {
              _typeFilter = v;
              _categoryFilter = '';
            }),
          ),
          if (categories.isNotEmpty) ...[
            const SizedBox(height: 8),
            _PluginCategoryPillBar(
              categories: categories,
              selectedCategory: effectiveCategory,
              inactiveColor: LiquidTokens.elevated(context),
              keyPrefix: 'repo_install_cat',
              onSelected: (cat) => setState(() => _categoryFilter = cat),
            ),
          ],
          const SizedBox(height: 8),
          Expanded(
            child: ListView.separated(
              itemCount: visible.length,
              separatorBuilder: (_, __) => Container(
                height: 0.6,
                color: LiquidTokens.separator(context),
              ),
              itemBuilder: (ctx, idx) {
                final e = visible[idx];
                final inst = installed[e.key];
                final isInstalled = inst != null;
                final hasUpdate = isInstalled && _hasNewerRepoVersion(e.version, inst.version);
                final isLockedInstalled = isInstalled && !hasUpdate;
                final checked = !isLockedInstalled && _selected.contains(e.key);
                final catLabel = pluginCategoryLabel(e.category.trim());
                final showCategory =
                    catLabel.isNotEmpty && catLabel != pluginMediaTypeLabel(e.type);

                return MouseRegion(
                  cursor: isLockedInstalled
                      ? SystemMouseCursors.basic
                      : SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: isLockedInstalled
                        ? null
                        : () {
                            setState(() {
                              if (checked) {
                                _selected.remove(e.key);
                              } else {
                                _selected.add(e.key);
                              }
                            });
                          },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
                      child: Row(
                        children: [
                          Icon(
                            isLockedInstalled
                                ? CupertinoIcons.check_mark_circled_solid
                                : checked
                                    ? CupertinoIcons.check_mark_circled_solid
                                    : hasUpdate
                                        ? CupertinoIcons.arrow_up_circle
                                        : CupertinoIcons.circle,
                            size: 21,
                            color: isLockedInstalled
                                ? LiquidTokens.muted(ctx).withValues(alpha: 0.50)
                                : checked
                                    ? LiquidTokens.scene(ctx)
                                    : hasUpdate
                                        ? LiquidTokens.accentStrong(ctx)
                                        : LiquidTokens.muted(ctx),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${e.name} (${pluginRepoEntryTypeSummary(e)}${showCategory ? ' · $catLabel' : ''} · v${e.version})',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: LiquidTokens.ink(ctx),
                                  ),
                                ),
                                const SizedBox(height: 2.5),
                                Text(
                                  '访问域名：${e.domains.join(', ')}'
                                  '${e.accountType != null ? ' · 需登录(${e.accountType!.name})' : ''}'
                                  '${hasUpdate ? ' · 可升级 v${inst.version} → v${e.version}' : isInstalled ? ' · 已安装 v${inst.version}' : ''}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: LiquidTokens.muted(ctx),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (isLockedInstalled) ...[
                            const SizedBox(width: 8),
                            const PluginBadgePill(label: '已安装', compact: true),
                          ] else if (hasUpdate) ...[
                            const SizedBox(width: 8),
                            PluginBadgePill(
                              label: '可升级',
                              compact: true,
                              tint: LiquidTokens.accentStrong(ctx),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
