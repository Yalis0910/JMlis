import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import 'plugin_detail_screen.dart';
import 'plugin_widgets.dart';

class _SourceSearchResult {
  final InstalledPluginRecord plugin;
  final bool loading;
  final List<PluginWorkItem> items;
  final Object? error;

  const _SourceSearchResult({
    required this.plugin,
    this.loading = false,
    this.items = const [],
    this.error,
  });
}

/// Fault-isolated cross-source aggregate search across enabled plugins
/// (`全部 / 漫画 / 小说 / 视频`), capped at 5 concurrent searches with 12s timeout.
class PluginAggregateSearchScreen extends ConsumerStatefulWidget {
  final String? initialQuery;

  const PluginAggregateSearchScreen({super.key, this.initialQuery});

  @override
  ConsumerState<PluginAggregateSearchScreen> createState() =>
      _PluginAggregateSearchScreenState();
}

class _PluginAggregateSearchScreenState
    extends ConsumerState<PluginAggregateSearchScreen> {
  static const int _maxConcurrent = 5;
  static const Duration _perPluginTimeout = Duration(seconds: 12);

  final TextEditingController _searchCtrl = TextEditingController();
  String _typeFilter = 'all';
  String _submittedQuery = '';
  int _searchGen = 0;
  final Map<String, CancelToken> _cancelTokens = {};
  List<_SourceSearchResult> _results = const [];

  @override
  void initState() {
    super.initState();
    final initial = widget.initialQuery?.trim() ?? '';
    if (initial.isNotEmpty) {
      _searchCtrl.text = initial;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(() async {
        await ref.read(pluginControllerProvider.notifier).ensureInitialized();
        if (!mounted) return;
        if (initial.isNotEmpty) {
          _runSearch(initial);
        }
      }());
    });
  }

  @override
  void dispose() {
    _cancelAll();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _cancelAll() {
    for (final t in _cancelTokens.values) {
      if (!t.isCancelled) t.cancel('new search');
    }
    _cancelTokens.clear();
  }

  void _runSearch(String raw) {
    final query = raw.trim();
    if (query.isEmpty) return;
    _cancelAll();
    final gen = ++_searchGen;
    _submittedQuery = query;

    final typeFilter = _typeFilter;
    final targets = ref.read(pluginControllerProvider).enabledPlugins.where((p) {
      if (!p.manifest.capabilities.search) return false;
      if (!p.manifest.matchesFilter(typeFilter)) return false;
      return true;
    }).toList(growable: false);

    setState(() {
      _results = targets
          .map((p) => _SourceSearchResult(plugin: p, loading: true))
          .toList(growable: true);
    });

    if (targets.isEmpty) return;

    var nextIdx = 0;
    Future<void> worker() async {
      while (true) {
        if (!mounted || gen != _searchGen) return;
        final idx = nextIdx++;
        if (idx >= targets.length) return;
        await _searchOne(gen, idx, targets[idx], query, typeFilter);
      }
    }

    final workerCount = targets.length < _maxConcurrent ? targets.length : _maxConcurrent;
    for (var i = 0; i < workerCount; i++) {
      unawaited(worker());
    }
  }

  Future<void> _searchOne(
    int gen,
    int idx,
    InstalledPluginRecord plugin,
    String query,
    String typeFilter,
  ) async {
    final token = CancelToken();
    _cancelTokens[plugin.key] = token;
    try {
      final page = await ref
          .read(pluginControllerProvider.notifier)
          .search(
            plugin.key,
            keyword: query,
            page: 1,
            mediaType:
                (typeFilter != 'all' && plugin.manifest.type == PluginMediaType.mixed)
                    ? typeFilter
                    : null,
            cancelToken: token,
          )
          .timeout(_perPluginTimeout);
      if (!mounted || gen != _searchGen || token.isCancelled) return;
      setState(() {
        final copy = List<_SourceSearchResult>.from(_results);
        if (idx < copy.length && copy[idx].plugin.key == plugin.key) {
          copy[idx] = _SourceSearchResult(plugin: plugin, items: page.items);
          _results = copy;
        }
      });
    } on TimeoutException catch (e) {
      if (!token.isCancelled) token.cancel('timeout');
      if (!mounted || gen != _searchGen) return;
      setState(() {
        final copy = List<_SourceSearchResult>.from(_results);
        if (idx < copy.length && copy[idx].plugin.key == plugin.key) {
          copy[idx] = _SourceSearchResult(plugin: plugin, error: e);
          _results = copy;
        }
      });
    } catch (e) {
      if (!mounted || gen != _searchGen || token.isCancelled) return;
      setState(() {
        final copy = List<_SourceSearchResult>.from(_results);
        if (idx < copy.length && copy[idx].plugin.key == plugin.key) {
          copy[idx] = _SourceSearchResult(plugin: plugin, error: e);
          _results = copy;
        }
      });
    } finally {
      if (identical(_cancelTokens[plugin.key], token)) {
        _cancelTokens.remove(plugin.key);
      }
    }
  }

  void _retryOne(int idx) {
    if (_submittedQuery.isEmpty || idx >= _results.length) return;
    final plugin = _results[idx].plugin;
    final gen = _searchGen;
    setState(() {
      final copy = List<_SourceSearchResult>.from(_results);
      copy[idx] = _SourceSearchResult(plugin: plugin, loading: true);
      _results = copy;
    });
    unawaited(_searchOne(gen, idx, plugin, _submittedQuery, _typeFilter));
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final blockedRules =
        ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
    final isBlurPrivacy = ref.watch(
      hybridControllerProvider.select((s) => s.settings.coverPrivacyMode == CoverPrivacyMode.blur),
    );
    final compiledRules = compileBlockRules(blockedRules);
    final desktop = isDesktopLayout(context);

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      navigationBar: CupertinoNavigationBar(
        middle: const Text('跨源聚合搜索'),
        backgroundColor: LiquidTokens.tintedGlassFill(context),
      ),
      child: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(desktop ? 28 : 16, 12, desktop ? 28 : 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: CupertinoSearchTextField(
                            controller: _searchCtrl,
                            placeholder: '输入关键词并发搜索全部已启用插件',
                            onSubmitted: _runSearch,
                          ),
                        ),
                        const SizedBox(width: 8),
                        CupertinoButton.filled(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          minimumSize: Size.zero,
                          onPressed: () => _runSearch(_searchCtrl.text),
                          child: const Text('搜索', style: TextStyle(fontSize: 13.5)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    LiquidSegmentedPill<String>(
                      value: _typeFilter,
                      items: const [
                        (value: 'all', label: '全部'),
                        (value: 'comic', label: '漫画'),
                        (value: 'novel', label: '小说'),
                        (value: 'video', label: '视频'),
                      ],
                      onChanged: (v) {
                        setState(() => _typeFilter = v);
                        if (_submittedQuery.isNotEmpty) _runSearch(_submittedQuery);
                      },
                    ),
                  ],
                ),
              ),
            ),
            if (_submittedQuery.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(
                    '输入关键词后将并发检索已启用的插件源（单源异常不影响其他源）',
                    style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                  ),
                ),
              )
            else if (_results.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(
                    '当前分类下没有已启用且支持搜索的插件',
                    style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(desktop ? 28 : 16, 4, desktop ? 28 : 16, desktop ? 48 : 112),
                sliver: SliverList.separated(
                  itemCount: _results.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 14),
                  itemBuilder: (ctx, idx) {
                    final r = _results[idx];
                    final blockFiltered = compiledRules.isEmpty
                        ? r.items
                        : r.items
                            .where(
                              (it) =>
                                  matchComicWithCompiledRules(
                                    title: it.title,
                                    authors: it.authors,
                                    tags: it.tags,
                                    category: it.category,
                                    rules: compiledRules,
                                  ) ==
                                  null,
                            )
                            .toList(growable: false);
                    final visibleItems =
                        (_typeFilter != 'all' && r.plugin.manifest.type == PluginMediaType.mixed)
                            ? blockFiltered
                                .where(
                                  (it) => it.mediaType == null || it.mediaType!.name == _typeFilter,
                                )
                                .toList(growable: false)
                            : blockFiltered;
                    return LiquidSolidCard(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(
                                pluginMediaTypeIcon(r.plugin.manifest.type),
                                size: 18,
                                color: parsePluginColor(
                                  r.plugin.manifest.color,
                                  LiquidTokens.accentStrong(ctx),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '${r.plugin.manifest.name} · ${pluginManifestTypeSummary(r.plugin.manifest)}',
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (r.loading)
                                const CupertinoActivityIndicator(radius: 8)
                              else if (r.error != null)
                                CupertinoButton(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                  minimumSize: Size.zero,
                                  onPressed: () => _retryOne(idx),
                                  child: const Text('重试', style: TextStyle(fontSize: 12.5)),
                                )
                              else
                                Text(
                                  '${visibleItems.length} 条',
                                  style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                                ),
                            ],
                          ),
                          if (r.error != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              '检索失败：${r.error}'.replaceFirst('Exception: ', ''),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: CupertinoColors.destructiveRed,
                              ),
                            ),
                          ] else if (!r.loading && visibleItems.isEmpty) ...[
                            const SizedBox(height: 8),
                            Text(
                              '无匹配结果',
                              style: TextStyle(fontSize: 12.5, color: LiquidTokens.muted(ctx)),
                            ),
                          ] else if (visibleItems.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Builder(
                              builder: (_) {
                                PluginMediaType itemType(PluginWorkItem it) {
                                  if (it.mediaType == null &&
                                      _typeFilter != 'all' &&
                                      r.plugin.manifest.type == PluginMediaType.mixed) {
                                    final parsed = PluginMediaType.tryParseConcrete(_typeFilter);
                                    if (parsed != null) return parsed;
                                  }
                                  return resolvePluginWorkMediaType(
                                    manifest: r.plugin.manifest,
                                    preview: it,
                                  );
                                }
                                bool isLandscapeCard(PluginWorkItem it) =>
                                    (it.coverAspect != null && it.coverAspect! > 1.15) ||
                                    (it.coverAspect == null &&
                                        itemType(it) == PluginMediaType.video);
                                final showMediaBadge =
                                    r.plugin.manifest.type == PluginMediaType.mixed &&
                                        _typeFilter == 'all';
                                final allLandscape = visibleItems.every(isLandscapeCard);
                                return SizedBox(
                                  height: allLandscape ? 148 : 174,
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: visibleItems.length.clamp(0, 15),
                                    separatorBuilder: (_, __) => const SizedBox(width: 10),
                                    itemBuilder: (_, itemIdx) {
                                      final item = visibleItems[itemIdx];
                                      final resolvedType = itemType(item);
                                      final isLandscapeItem = isLandscapeCard(item);
                                      return GestureDetector(
                                        onTap: () => Navigator.of(ctx, rootNavigator: true).push(
                                          CupertinoPageRoute(
                                            builder: (_) => PluginDetailScreen(
                                              pluginKey: r.plugin.key,
                                              workId: item.id,
                                              preview: item.mediaType != null
                                                  ? item
                                                  : item.withMediaType(resolvedType),
                                            ),
                                          ),
                                        ),
                                        child: SizedBox(
                                          width: isLandscapeItem ? 168 : 108,
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.stretch,
                                            children: [
                                              Expanded(
                                                child: (item.duration.isNotEmpty || showMediaBadge)
                                                    ? Stack(
                                                        fit: StackFit.expand,
                                                        children: [
                                                          PluginCoverImage(
                                                            pluginKey: r.plugin.key,
                                                            url: item.cover,
                                                            borderRadius: 10,
                                                            fallbackIcon: pluginMediaTypeIcon(
                                                              resolvedType,
                                                            ),
                                                          ),
                                                          if (showMediaBadge)
                                                            Positioned(
                                                              left: 5,
                                                              top: 5,
                                                              child: IgnorePointer(
                                                                child: PluginMediaTypeBadge(
                                                                  mediaType: resolvedType,
                                                                  compact: true,
                                                                  overlay: true,
                                                                ),
                                                              ),
                                                            ),
                                                          if (item.duration.isNotEmpty)
                                                            Positioned(
                                                              right: (isBlurPrivacy && item.cover.trim().isNotEmpty)
                                                                  ? 40
                                                                  : 5,
                                                              bottom: (isBlurPrivacy && item.cover.trim().isNotEmpty)
                                                                  ? 8
                                                                  : 5,
                                                              child: IgnorePointer(
                                                                child: PluginCoverDurationBadge(
                                                                  duration: item.duration,
                                                                ),
                                                              ),
                                                            ),
                                                        ],
                                                      )
                                                    : PluginCoverImage(
                                                        pluginKey: r.plugin.key,
                                                        url: item.cover,
                                                        borderRadius: 10,
                                                        fallbackIcon: pluginMediaTypeIcon(
                                                          resolvedType,
                                                        ),
                                                      ),
                                              ),
                                              const SizedBox(height: 5),
                                              FixedLineTextSlot(
                                                text: i18n.td(item.title),
                                                lines: 2,
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w500,
                                                  height: 1.22,
                                                  color: LiquidTokens.ink(ctx),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
