import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../../plugins/storage/plugin_library_store.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/qr_code_widget.dart';
import 'plugin_widgets.dart';

class PluginManagerScreen extends ConsumerStatefulWidget {
  final bool embedded;

  const PluginManagerScreen({super.key, this.embedded = false});

  @override
  ConsumerState<PluginManagerScreen> createState() => _PluginManagerScreenState();
}

class _PluginManagerScreenState extends ConsumerState<PluginManagerScreen> {
  final _mirrorCtrl = TextEditingController();
  bool _mirrorSynced = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ref.read(pluginControllerProvider.notifier).ensureInitialized());
      unawaited(ref.read(pluginLibraryProvider.notifier).ensureLoaded());
    });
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

  @override
  void dispose() {
    _mirrorCtrl.dispose();
    super.dispose();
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
        final isDialog = isAdaptiveDialogPresentation(ctx);
        final inner = SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, isDialog ? 18 : 12, 18, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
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
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${plugin.manifest.name} · 诊断日志（已脱敏）',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                    ),
                    CupertinoButton(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(32, 32),
                      onPressed: () {
                        ref.read(pluginControllerProvider.notifier).runtimePool.clearLogsFor(plugin.key);
                        Navigator.of(ctx).pop();
                      },
                      child: const Text('清空'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: (MediaQuery.sizeOf(ctx).height * 0.45).clamp(160.0, 280.0),
                  child: logs.isEmpty
                      ? Center(child: Text('暂无日志', style: TextStyle(color: LiquidTokens.muted(ctx))))
                      : ListView.builder(
                          itemCount: logs.length,
                          itemBuilder: (_, idx) {
                            final entry = logs[logs.length - 1 - idx];
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Text(
                                '[${entry.level.toUpperCase()}] ${entry.message}',
                                style: TextStyle(fontSize: 12, color: LiquidTokens.ink(ctx)),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
        return _wrapCompactSheetSurface(isDialog: isDialog, child: inner);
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
    if (state.initialized && !_mirrorSynced) {
      _mirrorSynced = true;
      _mirrorCtrl.text = state.mirrorPrefix;
    }

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LiquidSolidCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('GitHub Raw 加速镜像前缀', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: CupertinoTextField(
                      controller: _mirrorCtrl,
                      placeholder: '留空直连，例如 https://ghfast.top/',
                      autocorrect: false,
                    ),
                  ),
                  const SizedBox(width: 8),
                  CupertinoButton.filled(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    minimumSize: Size.zero,
                    onPressed: () async {
                      try {
                        await ctrl.setMirrorPrefix(_mirrorCtrl.text);
                        _notice('已保存镜像前缀');
                      } catch (e) {
                        _notice('$e');
                      }
                    },
                    child: const Text('保存', style: TextStyle(fontSize: 13)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  CupertinoButton.filled(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    minimumSize: Size.zero,
                    onPressed: state.busy ? null : _promptAddRepo,
                    child: const Text('订阅仓库', style: TextStyle(fontSize: 13)),
                  ),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    minimumSize: Size.zero,
                    color: LiquidTokens.elevated(context),
                    onPressed: state.busy ? null : _checkUpdates,
                    child: Text('检查更新', style: TextStyle(fontSize: 13, color: LiquidTokens.ink(context))),
                  ),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    minimumSize: Size.zero,
                    color: LiquidTokens.elevated(context),
                    onPressed: _showExportDialog,
                    child: Text('脱敏导出', style: TextStyle(fontSize: 13, color: LiquidTokens.ink(context))),
                  ),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    minimumSize: Size.zero,
                    color: LiquidTokens.elevated(context),
                    onPressed: _promptImport,
                    child: Text('导入配置', style: TextStyle(fontSize: 13, color: LiquidTokens.ink(context))),
                  ),
                  if (isDesktopPlatform)
                    CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      minimumSize: Size.zero,
                      color: LiquidTokens.accentSoft(context),
                      onPressed: _mountLocalPlugin,
                      child: Text(
                        '挂载本地插件目录',
                        style: TextStyle(fontSize: 13, color: LiquidTokens.accentStrong(context)),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text(
          '已订阅仓库 (${state.repos.length})',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
        ),
        const SizedBox(height: 8),
        if (state.repos.isEmpty)
          LiquidSolidCard(
            padding: const EdgeInsets.all(14),
            child: Text('尚未订阅任何仓库', style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context))),
          )
        else
          LiquidSolidCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < state.repos.length; i++) ...[
                  CupertinoListTile(
                    title: Text(state.repos[i].name),
                    subtitle: Text(
                      '${state.repos[i].lastIndex?.plugins.length ?? 0} 个插件 · ${state.repos[i].normalizedUrl}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CupertinoButton(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(30, 30),
                          onPressed: () => _showRepoBrowser(state.repos[i]),
                          child: const Text('浏览', style: TextStyle(fontSize: 13)),
                        ),
                        CupertinoButton(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(30, 30),
                          onPressed: () => ctrl.removeRepo(state.repos[i].normalizedUrl),
                          child: const Icon(CupertinoIcons.trash, size: 16, color: CupertinoColors.destructiveRed),
                        ),
                      ],
                    ),
                  ),
                  if (i < state.repos.length - 1)
                    Container(height: 0.7, color: LiquidTokens.separator(context)),
                ],
              ],
            ),
          ),
        const SizedBox(height: 20),
        Text(
          '已安装插件 (${state.plugins.length})',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
        ),
        const SizedBox(height: 8),
        if (state.plugins.isEmpty)
          LiquidSolidCard(
            padding: const EdgeInsets.all(14),
            child: Text('尚未安装任何插件', style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context))),
          )
        else
          for (final p in state.plugins) ...[
            LiquidSolidCard(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(pluginMediaTypeIcon(p.manifest.type), size: 20, color: LiquidTokens.accentStrong(context)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${p.manifest.name} (${p.key} v${p.version})',
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                            ),
                            Text(
                              '域名：${p.manifest.domains.join(', ')}'
                              ' · 缓存：${formatPluginBytes(state.cacheBytes[p.key] ?? 0)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
                            ),
                          ],
                        ),
                      ),
                      CupertinoSwitch(
                        value: p.enabled,
                        onChanged: (v) => ctrl.setPluginEnabled(p.key, v),
                      ),
                    ],
                  ),
                  if (p.compatStatus != PluginCompatStatus.compatible) ...[
                    const SizedBox(height: 6),
                    Text(
                      '版本不兼容（需要应用版本 >= ${p.manifest.minAppVersion}），已暂停运行但保留数据。',
                      style: const TextStyle(fontSize: 11.5, color: CupertinoColors.destructiveRed),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _SmallActionChip(
                        label: '账号 / Cookie',
                        onTap: () => showPluginAccountSheet(context, ref, p),
                      ),
                      if (p.manifest.settings.isNotEmpty)
                        _SmallActionChip(
                          label: '设置',
                          onTap: () => showPluginSettingsSheet(context, ref, p),
                        ),
                      _SmallActionChip(
                        label: '日志',
                        onTap: () => _showLogs(p),
                      ),
                      _SmallActionChip(
                        label: '清缓存',
                        onTap: () => ctrl.clearPluginCache(p.key),
                      ),
                      if (p.localDevDir != null)
                        _SmallActionChip(
                          label: '热重载',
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
                        label: '卸载',
                        destructive: true,
                        onTap: () => unawaited(_confirmUninstallPlugin(p)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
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

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      navigationBar: CupertinoNavigationBar(
        middle: const Text('插件与仓库管理'),
        backgroundColor: LiquidTokens.tintedGlassFill(context),
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(16, 16, 16, isDesktopLayout(context) ? 48 : 112),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: body,
            ),
          ),
        ),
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
  final VoidCallback onTap;
  final bool destructive;

  const _SmallActionChip({
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  @override
  Widget build(BuildContext context) {
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      minimumSize: Size.zero,
      borderRadius: BorderRadius.circular(999),
      color: destructive
          ? CupertinoColors.destructiveRed.withValues(alpha: 0.14)
          : LiquidTokens.elevated(context),
      onPressed: onTap,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: destructive ? CupertinoColors.destructiveRed : LiquidTokens.ink(context),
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

class _RepoInstallSheetState extends ConsumerState<_RepoInstallSheet> {
  String _typeFilter = 'all';
  String _query = '';
  final Set<String> _selected = {};
  bool _installing = false;
  String? _status;

  @override
  Widget build(BuildContext context) {
    final installed = {for (final p in ref.watch(pluginControllerProvider).plugins) p.key: p};
    final visible = widget.index.plugins.where((e) {
      if (_typeFilter != 'all' && e.type.name != _typeFilter) return false;
      if (_query.isNotEmpty) {
        final q = _query.toLowerCase();
        return e.name.toLowerCase().contains(q) ||
            e.key.toLowerCase().contains(q) ||
            e.description.toLowerCase().contains(q);
      }
      return true;
    }).toList(growable: false);

    final media = MediaQuery.of(context);
    final isDialog = isAdaptiveDialogPresentation(context);
    final maxViewport = math.max(0.0, media.size.height - media.viewInsets.bottom);
    final sheetUpper = math.min(maxViewport, media.size.height * 0.80);
    final dialogUpper = math.min(680.0, media.size.height * 0.85);
    final sheetHeight = (isDialog
            ? (media.size.height * 0.70).clamp(math.min(320.0, dialogUpper), dialogUpper)
            : (maxViewport * 0.78).clamp(math.min(280.0, sheetUpper), sheetUpper))
        .toDouble();

    final inner = SizedBox(
      height: sheetHeight,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(18, isDialog ? 18 : 12, 18, isDialog ? 18 : 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!isDialog) ...[
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: LiquidTokens.separator(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.index.name.isNotEmpty ? widget.index.name : '选择安装插件',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                  ),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(32, 32),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              CupertinoSearchTextField(
                placeholder: '筛选插件名或说明',
                onChanged: (v) => setState(() => _query = v.trim()),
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
                onChanged: (v) => setState(() => _typeFilter = v),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: ListView.separated(
                  itemCount: visible.length,
                  separatorBuilder: (_, __) => Container(height: 0.7, color: LiquidTokens.separator(context)),
                  itemBuilder: (_, idx) {
                    final e = visible[idx];
                    final inst = installed[e.key];
                    final checked = _selected.contains(e.key);
                    return CupertinoListTile(
                      onTap: () {
                        setState(() {
                          if (checked) {
                            _selected.remove(e.key);
                          } else {
                            _selected.add(e.key);
                          }
                        });
                      },
                      leading: Icon(
                        checked ? CupertinoIcons.check_mark_circled_solid : CupertinoIcons.circle,
                        color: checked ? LiquidTokens.scene(context) : LiquidTokens.muted(context),
                      ),
                      title: Text('${e.name} (${pluginMediaTypeLabel(e.type)} · v${e.version})'),
                      subtitle: Text(
                        '访问域名：${e.domains.join(', ')}'
                        '${e.accountType != null ? ' · 需登录(${e.accountType!.name})' : ''}'
                        '${inst != null ? ' · 已安装 v${inst.version}' : ''}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    );
                  },
                ),
              ),
              if (_status != null) ...[
                const SizedBox(height: 6),
                Text(_status!, style: TextStyle(fontSize: 12.5, color: LiquidTokens.accentStrong(context))),
              ],
              const SizedBox(height: 10),
              CupertinoButton.filled(
                onPressed: (_installing || _selected.isEmpty)
                    ? null
                    : () async {
                        setState(() {
                          _installing = true;
                          _status = '正在验签并安装…';
                        });
                        final ctrl = ref.read(pluginControllerProvider.notifier);
                        var okCount = 0;
                        String? lastErr;
                        for (final e in widget.index.plugins.where((x) => _selected.contains(x.key))) {
                          try {
                            await ctrl.installPlugin(repoUrl: widget.repoUrl, entry: e);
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
                child: Text(_installing ? '安装中…' : '安装所选 (${_selected.length})'),
              ),
            ],
          ),
        ),
      ),
    );
    if (isDialog) return inner;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: _wrapCompactSheetSurface(isDialog: false, child: inner),
    );
  }
}
