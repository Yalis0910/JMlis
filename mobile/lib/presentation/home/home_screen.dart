import 'dart:async';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../core/storage/swr_snapshot_store.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../explore/explore_screen.dart';
import '../novel/novel_detail_screen.dart';
import '../novel/novel_reader_screen.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/liquid_glass.dart';
import 'section_list_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  final VoidCallback? onOpenExplore;
  final VoidCallback? onOpenSettings;

  const HomeScreen({super.key, this.onOpenExplore, this.onOpenSettings});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  List<PromoteSection> _sections = const [];
  List<ComicSummary> _latestAlbums = const [];
  List<String> _hotTags = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  String _swrScope() {
    final s = ref.read(hybridControllerProvider);
    final uid = s.account.isLoggedIn
        ? (s.account.uid.isNotEmpty ? s.account.uid : s.account.username)
        : '';
    return SwrSnapshotStore.scopeKey(s.activeMode.name, uid);
  }

  Future<void> _hydrateHomeSnapshot() async {
    try {
      final scope = _swrScope();
      final snap = await SwrSnapshotStore.instance.readJson(scope, SwrSnapshotStore.slotHome);
      if (snap == null || !mounted || _sections.isNotEmpty) return;
      final ctrl = ref.read(hybridControllerProvider.notifier);
      final isLan = ref.read(hybridControllerProvider).activeMode == ActiveMode.lanServer;
      final String Function(String)? resolveCover = isLan ? (u) => ctrl.lanSource.resolveMediaUrl(u) : null;
      final token = ctrl.currentState.settings.panelToken;
      final Map<String, String> headers = isLan && token.isNotEmpty
          ? {'X-Panel-Token': token}
          : const <String, String>{};
      final sections = ((snap['sections'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => SwrSnapshotStore.promoteSectionFromJson(
                Map<String, dynamic>.from(e),
                resolveCoverUrl: resolveCover,
                coverHeaders: headers,
              ))
          .toList();
      final latest = ((snap['latest'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => SwrSnapshotStore.comicSummaryFromJson(
                Map<String, dynamic>.from(e),
                resolveCoverUrl: resolveCover,
                coverHeaders: headers,
              ))
          .toList();
      final hotTags = ((snap['hot_tags'] as List?) ?? const []).map((e) => '$e').where((e) => e.isNotEmpty).toList();
      if ((sections.isNotEmpty || latest.isNotEmpty) && mounted) {
        setState(() {
          _sections = sections;
          _latestAlbums = latest;
          if (hotTags.isNotEmpty) _hotTags = hotTags;
          _loading = false;
        });
      }
    } catch (_) {}
  }

  Future<void> _load() async {
    final hadCachedContent = _sections.isNotEmpty || _latestAlbums.isNotEmpty;
    if (!hadCachedContent) {
      await _hydrateHomeSnapshot();
    }
    final hasVisible = _sections.isNotEmpty || _latestAlbums.isNotEmpty;
    if (!hasVisible && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    } else if (mounted) {
      setState(() => _error = null);
    }
    try {
      final scope = _swrScope();
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final promoteFuture = src.getPromoteSections();
      final latestFuture = src.getLatest().catchError((_) => const <ComicSummary>[]);
      final metaFuture = src.getCategoriesMeta().catchError((_) => const CategoryMetaResult());
      final hotTagsFuture = src.getHotTags().catchError((_) => const <String>[]);
      final results = await Future.wait([promoteFuture, latestFuture, metaFuture, hotTagsFuture]);
      if (mounted) {
        final sections = results[0] as List<PromoteSection>;
        final latest = results[1] as List<ComicSummary>;
        final meta = results[2] as CategoryMetaResult;
        final hotTags = results[3] as List<String>;
        final resolvedHotTags = hotTags.isNotEmpty ? hotTags : meta.hotTags;
        setState(() {
          _sections = sections;
          _latestAlbums = latest;
          _hotTags = resolvedHotTags;
          _loading = false;
        });
        if (sections.isNotEmpty || latest.isNotEmpty) {
          unawaited(SwrSnapshotStore.instance.writeJson(
            scope,
            SwrSnapshotStore.slotHome,
            {
              'sections': sections.map(SwrSnapshotStore.promoteSectionToJson).toList(),
              'latest': latest.map(SwrSnapshotStore.comicSummaryToJson).toList(),
              'hot_tags': resolvedHotTags,
            },
          ));
        }
        if (meta.categories.isNotEmpty) {
          unawaited(SwrSnapshotStore.instance.writeJson(
            scope,
            SwrSnapshotStore.slotCategories,
            SwrSnapshotStore.categoryMetaToJson(meta),
          ));
        }
        _triggerTagEnrichment();
      }
    } catch (e) {
      if (mounted) {
        // 本地已有快照时不清空页面，避免弱网/断网白屏报错
        if (_sections.isEmpty && _latestAlbums.isEmpty) {
          setState(() {
            _error = '$e';
            _loading = false;
          });
        } else {
          setState(() => _loading = false);
        }
      }
    }
  }

  void _triggerTagEnrichment() {
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final promoteFront = <ComicSummary>[
      for (final sec in _sections) ...sec.albums.take(6),
    ];
    if (promoteFront.isNotEmpty) {
      unawaited(ctrl.enrichAlbumTagsIfNeeded(promoteFront, maxBatch: 16));
    }
    if (_latestAlbums.isNotEmpty) {
      unawaited(
        ctrl.enrichAlbumTagsIfNeeded(
          _latestAlbums.take(20).toList(),
          htmlHint: const {'kind': 'latest', 'page': 1, 'page_size': 40},
          maxBatch: 20,
        ),
      );
    }
  }

  Widget _buildMoreButton({required String label, required VoidCallback onTap}) {
    return LiquidSpringControl(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: LiquidTokens.accentSoft(context),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: LiquidTokens.accent(context),
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              CupertinoIcons.chevron_right,
              size: 13,
              color: LiquidTokens.accent(context),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    ref.listen<HybridState>(hybridControllerProvider, (prev, next) {
      if (prev != null && prev.activeMode != next.activeMode) {
        _load();
      } else if (prev != null && prev.settings.blockedTags.join('|') != next.settings.blockedTags.join('|')) {
        _triggerTagEnrichment();
      }
    });
    final activeMode = ref.watch(hybridControllerProvider.select((s) => s.activeMode));
    final account = ref.watch(hybridControllerProvider.select((s) => s.account));
    final showCovers = ref.watch(hybridControllerProvider.select((s) => s.settings.showCovers));
    final blockedTags = ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
    ref.watch(hybridControllerProvider.select((s) => s.resolvedTagsVersion));
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final history = ref.watch(hybridControllerProvider.select((s) => s.history));
    final offlineAlbums = ref.watch(hybridControllerProvider.select((s) => s.offlineAlbums));
    final visibleLatestAlbums = filterBlockedComics(
      ctrl.hydrateComicsWithCachedTags(_latestAlbums),
      blockedTags,
    );
    final isLan = activeMode == ActiveMode.lanServer;
    final modeText = isLan ? i18n.s.modeLan : i18n.s.modeDirect;
    final modeDot = isLan ? LiquidTokens.successDark : LiquidTokens.darkIce;
    final featured = _sections.isNotEmpty && _sections.first.albums.isNotEmpty
        ? _sections.first.albums.first
        : null;

    final isLoggedIn = ref.watch(hybridControllerProvider.select((s) => s.account.isLoggedIn));
    final cloudFavTags = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTags));
    final localFavTags = ref.watch(hybridControllerProvider.select((s) => s.settings.localFavoriteTags));
    final mergedHeroTags = <String>[];
    final seenHeroTags = <String>{};
    for (final raw in [
      if (isLoggedIn) ...cloudFavTags.map((e) => e.tag),
      ...localFavTags,
      ..._hotTags,
    ]) {
      final clean = raw.trim();
      if (clean.isNotEmpty && seenHeroTags.add(clean.toLowerCase())) {
        mergedHeroTags.add(clean);
      }
      if (mergedHeroTags.length >= 14) break;
    }

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          CupertinoSliverRefreshControl(onRefresh: _load),
          // Deep Sea Scenic Header Stage with Floating Clear Glass Controls
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                MediaQuery.of(context).padding.top + 12,
                16,
                8,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(28),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: Container(
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              LiquidTokens.lightSceneDeep,
                              LiquidTokens.lightScene,
                              Color(0xFF335761),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (showCovers && featured != null && featured.coverUrl.isNotEmpty)
                      Positioned.fill(
                        child: Opacity(
                          opacity: 0.24,
                          child: ImageFiltered(
                            imageFilter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                            child: ModernCoverImage(
                              coverUrl: featured.coverUrl,
                              fallbacks: featured.coverFallbacks,
                              headers: featured.coverHeaders,
                              borderRadius: 0,
                              allowPreview: false,
                            ),
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(999),
                                child: Image.asset('assets/icon/app_icon.png', width: 32, height: 32),
                              ),
                              const SizedBox(width: 10),
                              const Expanded(
                                child: Text(
                                  'JMlis',
                                  style: TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -0.5,
                                    color: CupertinoColors.white,
                                  ),
                                ),
                              ),
                              LiquidSpringControl(
                                onTap: () => ref
                                    .read(hybridControllerProvider.notifier)
                                    .probeAndSwitch()
                                    .then((_) => _load()),
                                child: LiquidGlassSurface(
                                  variant: LiquidGlassVariant.clear,
                                  onDarkScene: true,
                                  borderRadius: 999,
                                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 7,
                                        height: 7,
                                        decoration: BoxDecoration(color: modeDot, shape: BoxShape.circle),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        modeText,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: CupertinoColors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              LiquidSpringControl(
                                onTap: () {
                                  if (!account.isLoggedIn) {
                                    showAccountLoginSheet(context, ref);
                                  } else {
                                    widget.onOpenSettings?.call();
                                  }
                                },
                                child: LiquidGlassSurface(
                                  variant: LiquidGlassVariant.clear,
                                  onDarkScene: true,
                                  borderRadius: 999,
                                  padding: const EdgeInsets.all(6),
                                  child: SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: Center(
                                      child: account.isLoggedIn
                                          ? Text(
                                              account.username.substring(0, 1).toUpperCase(),
                                              style: const TextStyle(
                                                color: CupertinoColors.white,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            )
                                          : const Icon(
                                              CupertinoIcons.person,
                                              size: 15,
                                              color: CupertinoColors.white,
                                            ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Text(
                            i18n.s.homeTitle,
                            style: const TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.6,
                              color: CupertinoColors.white,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            featured != null
                                ? i18n.fmt(i18n.s.homeFeaturedTpl, {'title': i18n.td(featured.title)})
                                : i18n.s.homeSubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: CupertinoColors.white.withValues(alpha: 0.78),
                            ),
                          ),
                          const SizedBox(height: 14),
                          LiquidSpringControl(
                            onTap: widget.onOpenExplore,
                            child: LiquidGlassSurface(
                              variant: LiquidGlassVariant.clear,
                              onDarkScene: true,
                              borderRadius: 999,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                              child: Row(
                                children: [
                                  Icon(
                                    CupertinoIcons.search,
                                    size: 16,
                                    color: CupertinoColors.white.withValues(alpha: 0.82),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      i18n.s.homeSearchHint,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        color: CupertinoColors.white.withValues(alpha: 0.80),
                                      ),
                                    ),
                                  ),
                                  const Icon(
                                    CupertinoIcons.arrow_right,
                                    size: 15,
                                    color: LiquidTokens.lightIce,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (mergedHeroTags.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            SizedBox(
                              height: 32,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: mergedHeroTags.length,
                                separatorBuilder: (_, __) => const SizedBox(width: 8),
                                itemBuilder: (ctx, i) {
                                  final tag = mergedHeroTags[i];
                                  return LiquidSpringControl(
                                    onTap: () => Navigator.of(context).push(
                                      CupertinoPageRoute(
                                        builder: (_) => ExploreScreen(
                                          initialQuery: tag,
                                          initialSearchType: 'all',
                                        ),
                                      ),
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                      decoration: BoxDecoration(
                                        color: CupertinoColors.white.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(
                                          color: CupertinoColors.white.withValues(alpha: 0.24),
                                          width: 0.7,
                                        ),
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        '#${i18n.td(tag)}',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                          color: CupertinoColors.white,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (history.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      i18n.s.continueReading,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.3,
                        color: LiquidTokens.ink(context),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 212,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        itemCount: history.take(10).length,
                        separatorBuilder: (_, __) => const SizedBox(width: 12),
                        itemBuilder: (ctx, i) {
                          final h = history[i];
                          final pct = h.totalPages > 0
                              ? ((h.pageIndex + 1) / h.totalPages).clamp(0.0, 1.0)
                              : 0.0;
                          final nav = resolveHistoryNavigation(h, offlineAlbums: offlineAlbums);
                          final isNovel = nav.isNovel;
                          final novelId = isNovel ? novelIdFromHistoryId(h.albumId) : '';
                          final fallbackTitle = isNovel
                              ? '${i18n.s.novelLocalBadge} #$novelId'
                              : 'JM${h.albumId}';
                          return LiquidSpringControl(
                            onTap: () {
                              if (isNovel) {
                                Navigator.of(context, rootNavigator: true).push(
                                  CupertinoPageRoute(builder: (_) => NovelDetailScreen(novelId: novelId)),
                                );
                              } else if (nav.isPdf) {
                                showCupertinoDialog<void>(
                                  context: context,
                                  builder: (dCtx) => CupertinoAlertDialog(
                                    title: Text(h.title.isEmpty ? fallbackTitle : i18n.td(h.title)),
                                    content: Text(i18n.s.localPdfAlertMsg),
                                    actions: [
                                      CupertinoDialogAction(
                                        child: Text(i18n.s.ok),
                                        onPressed: () => Navigator.pop(dCtx),
                                      ),
                                    ],
                                  ),
                                );
                              } else if (nav.openReaderDirectly) {
                                openReaderScreen(
                                  context,
                                  albumId: h.albumId,
                                  photoId: h.photoId,
                                  title: h.title,
                                  source: nav.readerSource,
                                  coverUrl: h.coverUrl,
                                  initialPage: h.pageIndex,
                                );
                              } else {
                                openAlbumDetailScreen(context, h.albumId);
                              }
                            },
                            child: SizedBox(
                              width: 128,
                              child: LiquidSolidCard(
                                borderRadius: 20,
                                padding: const EdgeInsets.all(7),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          ModernCoverImage(
                                            coverUrl: h.coverUrl,
                                            width: 114,
                                            borderRadius: 13,
                                          ),
                                          Positioned(
                                            left: 0,
                                            right: 0,
                                            bottom: 0,
                                            child: ClipRRect(
                                              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(13)),
                                              child: Container(
                                                height: 4,
                                                color: CupertinoColors.black.withValues(alpha: 0.42),
                                                alignment: Alignment.centerLeft,
                                                child: FractionallySizedBox(
                                                  widthFactor: pct,
                                                  child: Container(color: LiquidTokens.lightIce),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 7),
                                    Text(
                                      h.title.isEmpty ? fallbackTitle : i18n.td(h.title),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                    ),
                                    const SizedBox(height: 4),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            isNovel
                                                ? i18n.fmt(i18n.s.chapterShortTpl, {'chapter': h.pageIndex + 1})
                                                : i18n.fmt(i18n.s.pageShortTpl, {'page': h.pageIndex + 1}),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 11, color: LiquidTokens.muted(ctx)),
                                          ),
                                        ),
                                        if (nav.showResumeButton)
                                          GestureDetector(
                                            behavior: HitTestBehavior.opaque,
                                            onTap: () {
                                              if (isNovel) {
                                                Navigator.of(context, rootNavigator: true).push(
                                                  CupertinoPageRoute(
                                                    builder: (_) => NovelReaderScreen(
                                                      novelId: novelId,
                                                      chapterId: h.photoId,
                                                      novelTitle: h.title,
                                                      coverUrl: h.coverUrl,
                                                    ),
                                                  ),
                                                );
                                              } else {
                                                openReaderScreen(
                                                  context,
                                                  albumId: h.albumId,
                                                  photoId: h.photoId,
                                                  title: h.title,
                                                  source: nav.readerSource,
                                                  coverUrl: h.coverUrl,
                                                  initialPage: h.pageIndex,
                                                );
                                              }
                                            },
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                              decoration: BoxDecoration(
                                                color: LiquidTokens.scene(ctx),
                                                borderRadius: BorderRadius.circular(999),
                                              ),
                                              child: Text(
                                                i18n.s.resume,
                                                style: const TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w600,
                                                  color: CupertinoColors.white,
                                                ),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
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
              ),
            ),
          if (_loading) ...[
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
            const SkeletonGridSliver(count: 6),
          ] else if (_error != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(i18n.fmt(i18n.s.loadFailedTpl, {'msg': _error}), textAlign: TextAlign.center),
                      const SizedBox(height: 14),
                      LiquidSpringControl(
                        onTap: _load,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                          decoration: BoxDecoration(
                            color: LiquidTokens.scene(context),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            i18n.s.retry,
                            style: const TextStyle(color: CupertinoColors.white, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            for (final sec in _sections)
              ...(() {
                final secAlbums = filterBlockedComics(
                  ctrl.hydrateComicsWithCachedTags(sec.albums),
                  blockedTags,
                );
                if (secAlbums.isEmpty) return const <Widget>[];
                return [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 24, 16, 12),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              i18n.td(sec.title),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.3,
                                color: LiquidTokens.ink(context),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (sec.supportsMore)
                            _buildMoreButton(
                              label: i18n.s.viewMore,
                              onTap: () => Navigator.of(context).push(
                                CupertinoPageRoute(
                                  builder: (_) => SectionListScreen.fromPromoteSection(sec),
                                ),
                              ),
                            )
                          else
                            Text(
                              i18n.fmt(i18n.s.sectionSwipeHintTpl, {'count': secAlbums.length}),
                              style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                            ),
                        ],
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 236,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: secAlbums.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 12),
                        itemBuilder: (ctx, idx) {
                          final album = secAlbums[idx];
                          return SizedBox(
                            width: 138,
                            child: ModernComicCard(
                              album: album,
                              onTap: () => openAlbumDetailScreen(
                                context,
                                album.albumId,
                                initialSummary: album,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ];
              })(),
          if (!_loading && _error == null && visibleLatestAlbums.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        i18n.s.latestUpdates,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.3,
                          color: LiquidTokens.ink(context),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _buildMoreButton(
                      label: i18n.s.viewMore,
                      onTap: () => Navigator.of(context).push(
                        CupertinoPageRoute(
                          builder: (_) => SectionListScreen(
                            kind: SectionListKind.latest,
                            title: i18n.s.latestUpdates,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 236,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: visibleLatestAlbums.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (ctx, idx) {
                    final album = visibleLatestAlbums[idx];
                    return SizedBox(
                      width: 138,
                      child: ModernComicCard(
                        album: album,
                        onTap: () => openAlbumDetailScreen(
                          context,
                          album.albumId,
                          initialSummary: album,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 112)),
        ],
      ),
    );
  }
}
