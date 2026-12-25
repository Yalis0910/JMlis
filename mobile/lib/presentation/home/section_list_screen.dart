import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';

enum SectionListKind { promote, category, search, latest }

String cleanSectionTitle(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'→右滑看更多→|→+$'), '').trim();
  return cleaned.isNotEmpty ? cleaned : (raw.trim().isNotEmpty ? raw.trim() : '分类作品');
}

class SectionListScreen extends ConsumerStatefulWidget {
  final SectionListKind kind;
  final String title;
  final String promoteId;
  final String category;
  final String query;

  const SectionListScreen({
    super.key,
    required this.kind,
    required this.title,
    this.promoteId = '',
    this.category = '0',
    this.query = '',
  });

  factory SectionListScreen.fromPromoteSection(PromoteSection section, {Key? key}) {
    final title = cleanSectionTitle(section.title);
    if (section.type == 'category_id') {
      final cat = section.slug.isNotEmpty ? section.slug : section.filterVal;
      return SectionListScreen(
        key: key,
        kind: SectionListKind.category,
        title: title,
        category: cat.isNotEmpty ? cat : '0',
      );
    }
    if (section.type == 'not_in_category_id') {
      final q = section.slug.isNotEmpty ? section.slug : title;
      return SectionListScreen(
        key: key,
        kind: SectionListKind.search,
        title: title,
        query: q,
      );
    }
    return SectionListScreen(
      key: key,
      kind: SectionListKind.promote,
      title: title,
      promoteId: section.id,
    );
  }

  @override
  ConsumerState<SectionListScreen> createState() => _SectionListScreenState();
}

class _SectionListScreenState extends ConsumerState<SectionListScreen> {
  final ScrollController _scrollCtrl = ScrollController();
  List<ComicSummary> _items = const [];
  int _page = 1;
  int? _pageCount;
  int _total = 0;
  bool _hasNext = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      if (widget.kind == SectionListKind.latest) {
        final list = await src.getLatest(page: _page);
        if (mounted) {
          setState(() {
            _items = list;
            _pageCount = null;
            _total = 0;
            _hasNext = list.length >= 40;
          });
          _triggerTagEnrichment();
        }
      } else {
        final PagedComicsResult res;
        switch (widget.kind) {
          case SectionListKind.promote:
            res = await src.getPromoteList(widget.promoteId, page: _page);
            break;
          case SectionListKind.category:
            res = await src.getCategoryFilter(
              page: _page,
              time: 'a',
              orderBy: 'mr',
              category: widget.category,
            );
            break;
          case SectionListKind.search:
            res = await src.search(
              widget.query,
              type: 'all',
              page: _page,
              orderBy: 'mr',
            );
            break;
          case SectionListKind.latest:
            res = const PagedComicsResult();
            break;
        }
        if (mounted) {
          setState(() {
            _items = res.albums;
            _pageCount = res.pageCount;
            _total = res.total;
            _hasNext = _page < res.pageCount;
          });
          _triggerTagEnrichment();
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = '$e');
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  void _triggerTagEnrichment() {
    if (_items.isEmpty) return;
    Map<String, dynamic>? htmlHint;
    if (widget.kind == SectionListKind.latest) {
      htmlHint = {'kind': 'latest', 'page': _page, 'page_size': 40};
    } else if (widget.kind == SectionListKind.category) {
      htmlHint = {'kind': 'filter', 'category': widget.category, 'order_by': 'mr', 'time_range': 'a', 'page': _page, 'page_size': 40};
    } else if (widget.kind == SectionListKind.search && widget.query.isNotEmpty) {
      htmlHint = {'kind': 'search', 'query': widget.query, 'search_type': 'all', 'order_by': 'mr', 'time_range': 'a', 'page': _page, 'page_size': 40};
    }
    unawaited(ref.read(hybridControllerProvider.notifier).enrichAlbumTagsIfNeeded(_items, htmlHint: htmlHint));
  }

  void _changePage(int nextPage) {
    final safePage = nextPage < 1 ? 1 : nextPage;
    if (safePage == _page) return;
    setState(() => _page = safePage);
    if (_scrollCtrl.hasClients) {
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
    _load();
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
    final blockedTags = ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
    ref.watch(hybridControllerProvider.select((s) => s.resolvedTagsVersion));
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final visibleItems = filterBlockedComics(ctrl.hydrateComicsWithCachedTags(_items), blockedTags);
    final displayTitle = widget.kind == SectionListKind.latest
        ? i18n.s.latestUpdates
        : (widget.title == '分类作品'
            ? i18n.s.fallbackCategoryTitle
            : i18n.td(widget.title));
    final gridMetrics = resolveComicGridMetrics(resolveComicGridColumns(context, gridSetting));
    final showPagination = _page > 1 || (_pageCount != null && _pageCount! > 1) || _hasNext;

    final desktop = isDesktopLayout(context);

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: CustomScrollView(
        controller: _scrollCtrl,
        physics: desktop
            ? const ClampingScrollPhysics()
            : const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          if (desktop)
            DesktopPageHeader(
              title: displayTitle,
              showBack: Navigator.of(context).canPop(),
              badge: _total > 0
                  ? Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                      decoration: BoxDecoration(
                        color: LiquidTokens.accentSoft(context),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Text(
                        i18n.fmt(i18n.s.totalWorksTpl, {'count': _total}),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: LiquidTokens.accent(context),
                        ),
                      ),
                    )
                  : null,
              actions: [
                DesktopHoverButton(
                  label: i18n.s.reload,
                  icon: CupertinoIcons.refresh,
                  variant: DesktopButtonVariant.secondary,
                  height: 32,
                  onTap: _load,
                ),
              ],
            )
          else
            CupertinoSliverNavigationBar(
              largeTitle: Text(
                displayTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              previousPageTitle: i18n.s.tabHome,
              backgroundColor: LiquidTokens.tintedGlassFill(context),
              border: Border(bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.5)),
              trailing: _total > 0
                  ? Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: LiquidTokens.accentSoft(context),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        i18n.fmt(i18n.s.totalWorksTpl, {'count': _total}),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: LiquidTokens.accent(context),
                        ),
                      ),
                    )
                  : null,
            ),
          if (!desktop) CupertinoSliverRefreshControl(onRefresh: _load),
          SliverToBoxAdapter(child: SizedBox(height: desktop ? 18 : 14)),
          if (_loading)
            const SkeletonGridSliver(count: 6)
          else if (_error != null)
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
          else if (visibleItems.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _page > 1 ? i18n.s.noMoreOnPage : i18n.s.emptyCategory,
                        style: TextStyle(color: LiquidTokens.muted(context), fontSize: 14),
                      ),
                      if (_page > 1) ...[
                        const SizedBox(height: 12),
                        LiquidPaginationBar(
                          page: _page,
                          pageCount: _pageCount,
                          hasNext: false,
                          onPageChange: _changePage,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            )
          else ...[
            if (desktop)
              DesktopSliverContentFrame(
                sliver: SliverLayoutBuilder(
                  builder: (ctx, constraints) {
                    final cols = resolveComicGridColumnsForContentWidth(
                      constraints.crossAxisExtent,
                      gridSetting,
                    );
                    final metrics = resolveComicGridMetrics(cols);
                    return SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: metrics.crossAxisCount,
                        mainAxisSpacing: metrics.mainAxisSpacing + 2,
                        crossAxisSpacing: metrics.crossAxisSpacing + 4,
                        childAspectRatio: metrics.childAspectRatio + 0.04,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (ctx, idx) {
                          final album = visibleItems[idx];
                          return ModernComicCard(
                            album: album,
                            onTap: () => openAlbumDetailScreen(context, album.albumId, initialSummary: album),
                          );
                        },
                        childCount: visibleItems.length,
                      ),
                    );
                  },
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: gridMetrics.crossAxisCount,
                    mainAxisSpacing: gridMetrics.mainAxisSpacing,
                    crossAxisSpacing: gridMetrics.crossAxisSpacing,
                    childAspectRatio: gridMetrics.childAspectRatio,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (ctx, idx) {
                      final album = visibleItems[idx];
                      return ModernComicCard(
                        album: album,
                        onTap: () => openAlbumDetailScreen(context, album.albumId, initialSummary: album),
                      );
                    },
                    childCount: visibleItems.length,
                  ),
                ),
              ),
            if (showPagination)
              SliverToBoxAdapter(
                child: LiquidPaginationBar(
                  page: _page,
                  pageCount: _pageCount,
                  hasNext: _hasNext,
                  onPageChange: _changePage,
                ),
              ),
          ],
          SliverToBoxAdapter(child: SizedBox(height: desktop ? 36 : 48)),
        ],
      ),
    );
  }
}
