import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../core/storage/swr_snapshot_store.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../theme/liquid_glass_theme.dart';
import '../creator/creators_screen.dart';
import '../novel/novel_list_screen.dart';
import '../plugins/plugin_hub_screen.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/favorite_tags_widgets.dart';
import '../widgets/liquid_glass.dart';

/// Incremented when desktop `Ctrl+K` (or the titlebar search button) requests
/// focus in the Explore search box.
final exploreSearchFocusTriggerProvider = StateProvider<int>((ref) => 0);

class ExploreScreen extends ConsumerStatefulWidget {
  final String? initialQuery;
  final String? initialSearchType;

  const ExploreScreen({
    super.key,
    this.initialQuery,
    this.initialSearchType,
  });

  @override
  ConsumerState<ExploreScreen> createState() => _ExploreScreenState();
}

class _ExploreScreenState extends ConsumerState<ExploreScreen> {
  late final TextEditingController _searchCtrl;
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'explore_search');
  ProviderSubscription<int>? _searchFocusSub;
  String _tab = 'ranking';
  String _rankType = 'latest';
  String _category = '0';
  String _subCategory = '';
  String _orderBy = 'mv';
  String _timeRange = 'a';
  String _searchType = 'all';
  String _searchOrderBy = 'mr';
  String _query = '';
  int _page = 1;
  int _pageCount = 1;
  int _pageSize = 40;

  List<CategoryOptionItem> _categories = CategoryMetaResult.fallbackCategories;
  Map<String, List<SubCategoryOptionItem>> _subCategoriesMap = CategoryMetaResult.fallbackSubCategories;
  List<CategoryBlockItem> _tagBlocks = const [];
  List<String> _hotTags = const [];

  WeekMetaResult _weekMeta = const WeekMetaResult();
  String _weekCatId = '';
  String _weekTypeId = 'manga';

  List<ComicSummary> _items = const [];
  List<CommentItemModel> _forumItems = const [];
  bool _loading = false;
  int _requestSeq = 0;
  String? _error;
  String? _missingAlbumId;

  @override
  void initState() {
    super.initState();
    _query = widget.initialQuery?.trim() ?? '';
    _searchType = widget.initialSearchType ?? 'all';
    _searchCtrl = TextEditingController(text: _query);
    _searchFocusSub = ref.listenManual<int>(
      exploreSearchFocusTriggerProvider,
      (prev, next) {
        if (!mounted || next == prev) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _searchFocusNode.requestFocus();
          if (_searchCtrl.text.isNotEmpty) {
            _searchCtrl.selection = TextSelection(
              baseOffset: 0,
              extentOffset: _searchCtrl.text.length,
            );
          }
        });
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadCategoriesMeta();
      if (_query.isNotEmpty) {
        _doSearch(_query, bypassDirectJump: true);
      } else {
        _loadActiveTab();
      }
    });
  }

  @override
  void dispose() {
    _searchFocusSub?.close();
    _searchFocusNode.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  String _swrScope() {
    final s = ref.read(hybridControllerProvider);
    final uid = s.account.isLoggedIn
        ? (s.account.uid.isNotEmpty ? s.account.uid : s.account.username)
        : '';
    return SwrSnapshotStore.scopeKey(s.activeMode.name, uid);
  }

  Future<void> _loadCategoriesMeta() async {
    final scope = _swrScope();
    // SWR：先渲染本地分类元数据快照，随后后台静默刷新
    try {
      final cachedMeta = await SwrSnapshotStore.instance.readJson(scope, SwrSnapshotStore.slotCategories);
      if (cachedMeta != null && mounted) {
        final meta = SwrSnapshotStore.categoryMetaFromJson(cachedMeta);
        if (meta.categories.isNotEmpty) {
          setState(() {
            _categories = meta.categories;
            if (meta.subCategories.isNotEmpty) _subCategoriesMap = meta.subCategories;
            if (meta.blocks.isNotEmpty) _tagBlocks = meta.blocks;
            if (_hotTags.isEmpty && meta.hotTags.isNotEmpty) _hotTags = meta.hotTags;
          });
        }
      }
    } catch (_) {}

    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final metaFuture = src.getCategoriesMeta();
      final hotFuture = src.getHotTags().catchError((_) => const <String>[]);
      final results = await Future.wait([metaFuture, hotFuture]);
      final meta = results[0] as CategoryMetaResult;
      final hot = results[1] as List<String>;
      if (mounted) {
        setState(() {
          if (meta.categories.isNotEmpty) {
            _categories = meta.categories;
          }
          if (meta.subCategories.isNotEmpty) {
            _subCategoriesMap = meta.subCategories;
          }
          _tagBlocks = meta.blocks;
          _hotTags = hot.isNotEmpty ? hot : meta.hotTags;
        });
      }
      if (meta.categories.isNotEmpty) {
        unawaited(SwrSnapshotStore.instance.writeJson(
          scope,
          SwrSnapshotStore.slotCategories,
          SwrSnapshotStore.categoryMetaToJson(meta),
        ));
      }
    } catch (_) {}
  }

  Future<void> _loadActiveTab() async {
    if (_query.isNotEmpty) {
      return _doSearch(_query, page: _page);
    }
    final seq = ++_requestSeq;
    final scope = _swrScope();
    final isDefaultRankingFirstPage =
        _tab == 'ranking' && _rankType == 'latest' && _category == '0' && _page == 1;

    if (isDefaultRankingFirstPage && _items.isEmpty) {
      try {
        final snap = await SwrSnapshotStore.instance.readJson(scope, SwrSnapshotStore.slotExploreDefault);
        if (snap != null && mounted && seq == _requestSeq) {
          final ctrl = ref.read(hybridControllerProvider.notifier);
          final isLan = ref.read(hybridControllerProvider).activeMode == ActiveMode.lanServer;
          final String Function(String)? resolveCover = isLan ? (u) => ctrl.lanSource.resolveMediaUrl(u) : null;
          final token = ctrl.currentState.settings.panelToken;
          final Map<String, String> headers = isLan && token.isNotEmpty
              ? {'X-Panel-Token': token}
              : const <String, String>{};
          final albums = ((snap['albums'] as List?) ?? const [])
              .whereType<Map>()
              .map((e) => SwrSnapshotStore.comicSummaryFromJson(
                    Map<String, dynamic>.from(e),
                    resolveCoverUrl: resolveCover,
                    coverHeaders: headers,
                  ))
              .toList();
          if (albums.isNotEmpty) {
            setState(() {
              _items = albums;
              _pageCount = (snap['page_count'] is num) ? (snap['page_count'] as num).toInt() : 1;
              _pageSize = (snap['page_size'] is num) ? (snap['page_size'] as num).toInt() : 40;
              _loading = false;
            });
          }
        }
      } catch (_) {}
    }

    if (mounted && seq == _requestSeq) {
      setState(() {
        _loading = !(isDefaultRankingFirstPage && _items.isNotEmpty);
        _error = null;
      });
    }
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      if (_tab == 'ranking') {
        final res = await src.getRanking(_rankType, page: _page, category: _category);
        if (mounted && seq == _requestSeq) {
          setState(() {
            _items = res.albums;
            _pageCount = res.pageCount;
            _pageSize = res.pageSize;
          });
          if (isDefaultRankingFirstPage && res.albums.isNotEmpty) {
            unawaited(SwrSnapshotStore.instance.writeJson(
              scope,
              SwrSnapshotStore.slotExploreDefault,
              {
                'albums': res.albums.map(SwrSnapshotStore.comicSummaryToJson).toList(),
                'page_count': res.pageCount,
                'page_size': res.pageSize,
              },
            ));
          }
          _triggerTagEnrichment();
        }
      } else if (_tab == 'filter') {
        final res = await src.getCategoryFilter(
          page: _page,
          time: _timeRange,
          orderBy: _orderBy,
          category: _category,
          subCategory: src.supportsWebOnlyFilters && _subCategory.isNotEmpty ? _subCategory : null,
        );
        if (mounted && seq == _requestSeq) {
          setState(() {
            _items = res.albums;
            _pageCount = res.pageCount;
            _pageSize = res.pageSize;
          });
          _triggerTagEnrichment();
        }
      } else if (_tab == 'week') {
        var meta = _weekMeta;
        if (meta.categories.isEmpty) {
          meta = await src.getWeekMeta();
        }
        final catId = _weekCatId.isNotEmpty
            ? _weekCatId
            : (meta.categories.isNotEmpty ? meta.categories.first.id : '');
        final typeId = _weekTypeId;
        final list = catId.isNotEmpty
            ? await src.getWeekFilter(catId, typeId: typeId)
            : const <ComicSummary>[];
        if (mounted && seq == _requestSeq) {
          setState(() {
            _weekMeta = meta;
            if (_weekCatId.isEmpty && catId.isNotEmpty) _weekCatId = catId;
            _items = list;
            _pageCount = 1;
          });
          _triggerTagEnrichment();
        }
      } else if (_tab == 'forum') {
        final list = await src.getForumComments(page: _page);
        if (mounted && seq == _requestSeq) {
          setState(() {
            _forumItems = list;
            _pageCount = list.isEmpty ? _page : _page + 1;
          });
        }
      }
    } catch (e) {
      if (mounted && seq == _requestSeq) {
        if (!(isDefaultRankingFirstPage && _items.isNotEmpty)) {
          setState(() => _error = '$e');
        }
      }
    } finally {
      if (mounted && seq == _requestSeq) setState(() => _loading = false);
    }
  }

  Future<void> _doSearch(String q, {int page = 1, bool bypassDirectJump = false}) async {
    final clean = q.trim();
    if (clean.isEmpty) {
      setState(() {
        _query = '';
        _page = 1;
        _missingAlbumId = null;
      });
      return _loadActiveTab();
    }

    final idMatch = !bypassDirectJump && page == 1 && _searchType == 'all'
        ? RegExp(r'^(?:jm)?(\d{4,8})$', caseSensitive: false).firstMatch(clean)
        : null;

    final seq = ++_requestSeq;
    setState(() {
      _query = clean;
      _page = page;
      _loading = true;
      _error = null;
      if (bypassDirectJump || page > 1 || idMatch == null) {
        _missingAlbumId = null;
      }
    });

    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      if (idMatch != null) {
        final targetId = idMatch.group(1)!;
        try {
          final detail = await src.getAlbumDetail(targetId);
          if (!mounted || seq != _requestSeq) return;
          setState(() {
            _loading = false;
            _missingAlbumId = null;
          });
          await openAlbumDetailScreen(context, targetId, initialDetail: detail);
          return;
        } on AlbumNotFoundException {
          if (mounted && seq == _requestSeq) {
            setState(() => _missingAlbumId = targetId);
          }
        } catch (_) {
          // 网络或解析异常时继续回退到关键词搜索，不阻塞用户查看结果
        }
      }

      final res = await src.search(
        clean,
        type: _searchType,
        page: page,
        orderBy: _searchOrderBy,
        time: _timeRange,
        category: src.supportsWebOnlyFilters ? _category : '0',
        subCategory: src.supportsWebOnlyFilters && _subCategory.isNotEmpty ? _subCategory : null,
      );
      if (mounted && seq == _requestSeq) {
        setState(() {
          _items = res.albums;
          _pageCount = res.pageCount;
          _pageSize = res.pageSize;
        });
        _triggerTagEnrichment();
      }
    } catch (e) {
      if (mounted && seq == _requestSeq) setState(() => _error = '$e');
    } finally {
      if (mounted && seq == _requestSeq) setState(() => _loading = false);
    }
  }

  void _triggerTagEnrichment() {
    if (_items.isEmpty) return;
    Map<String, dynamic>? htmlHint;
    if (_query.isNotEmpty) {
      htmlHint = {
        'kind': 'search',
        'query': _query,
        'search_type': _searchType,
        'order_by': _searchOrderBy,
        'time_range': _timeRange,
        'category': _category,
        if (_subCategory.isNotEmpty) 'sub_category': _subCategory,
        'page': _page,
        'page_size': _pageSize,
      };
    } else if (_tab == 'ranking') {
      htmlHint = {
        'kind': 'ranking',
        'ranking_type': _rankType,
        'category': _category,
        'page': _page,
        'page_size': _pageSize,
      };
    } else if (_tab == 'filter') {
      htmlHint = {
        'kind': 'filter',
        'category': _category,
        if (_subCategory.isNotEmpty) 'sub_category': _subCategory,
        'order_by': _orderBy,
        'time_range': _timeRange,
        'page': _page,
        'page_size': _pageSize,
      };
    }
    unawaited(ref.read(hybridControllerProvider.notifier).enrichAlbumTagsIfNeeded(_items, htmlHint: htmlHint));
  }

  void _openTagsHubSheet() {
    showExploreTagsHubSheet(
      context,
      tagBlocks: _tagBlocks,
      onRequestLogin: () => showAccountLoginSheet(context, ref),
      onSelectTag: (tag) {
        setState(() {
          _searchType = 'all';
          _searchCtrl.text = tag;
        });
        _doSearch(tag, bypassDirectJump: true);
      },
    );
  }

  Widget _buildCategoryScrollRowWithHub(
    BuildContext context, {
    required int savedTagCount,
    required List<Widget> children,
  }) {
    return Row(
      children: [
        Expanded(
          child: LiquidSoftTagScrollRow(
            children: children,
          ),
        ),
        Container(
          width: 0.8,
          height: 16,
          margin: const EdgeInsets.only(left: 4, right: 6),
          color: LiquidTokens.separator(context),
        ),
        LiquidSpringControl(
          onTap: _openTagsHubSheet,
          child: Container(
            height: 29,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              color: LiquidTokens.solid(context),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: LiquidTokens.separator(context),
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  CupertinoIcons.slider_horizontal_3,
                  size: 14,
                  color: LiquidTokens.accentStrong(context),
                ),
                if (savedTagCount > 0) ...[
                  const SizedBox(width: 4),
                  Text(
                    '$savedTagCount',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: LiquidTokens.accentStrong(context),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    ref.listen<HybridState>(hybridControllerProvider, (prev, next) {
      if (prev != null && prev.activeMode != next.activeMode) {
        _loadCategoriesMeta();
        _loadActiveTab();
      } else if (prev != null && prev.settings.blockedTags.join('|') != next.settings.blockedTags.join('|')) {
        _triggerTagEnrichment();
      }
    });
    final activeMode = ref.watch(hybridControllerProvider.select((s) => s.activeMode));
    final account = ref.watch(hybridControllerProvider.select((s) => s.account));
    final cloudFavTags = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTags));
    final localFavTags = ref.watch(hybridControllerProvider.select((s) => s.settings.localFavoriteTags));
    final savedTagCount = (account.isLoggedIn ? cloudFavTags.length : 0) + localFavTags.length;
    final blockedTags = ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
    ref.watch(hybridControllerProvider.select((s) => s.resolvedTagsVersion));
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final visibleItems = filterBlockedComics(ctrl.hydrateComicsWithCachedTags(_items), blockedTags);
    final webOnly = activeMode == ActiveMode.lanServer;
    final gridMetrics = resolveComicGridMetrics(resolveComicGridColumns(context, gridSetting));
    final subCats = webOnly ? (_subCategoriesMap[_category] ?? const <SubCategoryOptionItem>[]) : const <SubCategoryOptionItem>[];

    final tabs = [
      (value: 'ranking', label: i18n.s.exploreTabRanking),
      (value: 'filter', label: i18n.s.exploreTabFilter),
      (value: 'week', label: i18n.s.exploreTabWeek),
      (value: 'forum', label: i18n.s.exploreTabForum),
    ];

    final rankTypes = [
      (value: 'latest', label: i18n.s.rankLatest),
      (value: 'likes', label: i18n.s.rankLikes),
      (value: 'day', label: i18n.s.rankDay),
      (value: 'week', label: i18n.s.rankWeek),
      (value: 'month', label: i18n.s.rankMonth),
      (value: 'all', label: i18n.s.rankAll),
    ];

    final searchTypes = [
      (id: 'all', label: i18n.s.searchTypeAll),
      (id: 'author', label: i18n.s.searchTypeAuthor),
      (id: 'tag', label: i18n.s.searchTypeTag),
      (id: 'work', label: i18n.s.searchTypeWork),
      (id: 'actor', label: i18n.s.searchTypeActor),
    ];

    final timeRanges = [
      (value: 'a', label: i18n.s.timeAll),
      (value: 't', label: i18n.s.timeToday),
      (value: 'w', label: i18n.s.timeWeek),
      (value: 'm', label: i18n.s.timeMonth),
    ];

    final filterOrders = [
      (value: 'mv', label: i18n.s.orderMostViewed),
      (value: 'tf', label: i18n.s.orderMostLiked),
      (value: 'mr', label: i18n.s.orderLatest),
      (value: 'mp', label: i18n.s.orderPages),
      if (webOnly) ...[
        (value: 'tr', label: i18n.s.orderRating),
        (value: 'md', label: i18n.s.orderComments),
      ],
    ];

    final searchOrders = [
      (value: 'mr', label: i18n.s.orderLatest),
      (value: 'mv', label: i18n.s.orderViewShort),
      (value: 'tf', label: i18n.s.orderLikeShort),
      (value: 'mp', label: i18n.s.orderPages),
      if (webOnly) ...[
        (value: 'tr', label: i18n.s.orderRating),
        (value: 'md', label: i18n.s.orderComments),
      ],
    ];

    final desktop = isDesktopLayout(context);

    Widget buildDesktopFilterRow(String label, List<Widget> chips) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 52,
              child: Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: LiquidTokens.muted(context),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: chips,
              ),
            ),
          ],
        ),
      );
    }

    Widget buildDesktopFilterPanel(List<Widget> rows) {
      return Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        decoration: BoxDecoration(
          color: LiquidTokens.solid(context),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: LiquidTokens.separator(context), width: 0.9),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (int i = 0; i < rows.length; i++) ...[
              if (i > 0)
                Container(
                  height: 0.6,
                  margin: const EdgeInsets.symmetric(vertical: 6),
                  color: LiquidTokens.separator(context),
                ),
              rows[i],
            ],
          ],
        ),
      );
    }

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: CustomScrollView(
        physics: desktop
            ? const ClampingScrollPhysics()
            : const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          if (desktop)
            DesktopPageHeader(
              title: i18n.s.exploreTitle,
              center: Align(
                alignment: Alignment.centerLeft,
                child: LiquidEditorialTabBar<String>(
                  value: _tab,
                  items: tabs,
                  onChanged: (v) {
                    setState(() {
                      _tab = v;
                      _query = '';
                      _searchCtrl.clear();
                      _page = 1;
                    });
                    _loadActiveTab();
                  },
                ),
              ),
              actions: [
                SizedBox(
                  width: MediaQuery.sizeOf(context).width >= 1200
                      ? 260
                      : (MediaQuery.sizeOf(context).width >= 980 ? 200 : 148),
                  height: 34,
                  child: CupertinoTextField(
                    controller: _searchCtrl,
                    focusNode: _searchFocusNode,
                    placeholder: i18n.s.exploreSearchHint,
                    placeholderStyle: TextStyle(color: LiquidTokens.muted(context), fontSize: 12.5),
                    style: TextStyle(color: LiquidTokens.ink(context), fontSize: 13),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    prefix: Padding(
                      padding: const EdgeInsets.only(left: 10),
                      child: Icon(CupertinoIcons.search, size: 15, color: LiquidTokens.muted(context)),
                    ),
                    suffix: (_searchCtrl.text.isNotEmpty || _query.isNotEmpty)
                        ? MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () {
                                _searchCtrl.clear();
                                _doSearch('');
                              },
                              child: Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: Icon(
                                  CupertinoIcons.clear_circled_solid,
                                  size: 16,
                                  color: LiquidTokens.muted(context),
                                ),
                              ),
                            ),
                          )
                        : null,
                    decoration: BoxDecoration(
                      color: LiquidTokens.solid(context),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: LiquidTokens.separator(context), width: 0.9),
                    ),
                    textInputAction: TextInputAction.search,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (val) => _doSearch(val),
                  ),
                ),
                DesktopHoverButton(
                  label: savedTagCount > 0 ? '${i18n.s.tagsPanelTitle} ($savedTagCount)' : i18n.s.tagsPanelTitle,
                  icon: CupertinoIcons.tag,
                  variant: DesktopButtonVariant.secondary,
                  height: 34,
                  onTap: _openTagsHubSheet,
                ),
              ],
            )
          else
            CupertinoSliverNavigationBar(
              largeTitle: Text(i18n.s.exploreTitle),
              backgroundColor: LiquidTokens.tintedGlassFill(context),
              border: Border(bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.5)),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GestureDetector(
                    onTap: () => Navigator.of(context).push(
                      CupertinoPageRoute(builder: (_) => const NovelListScreen()),
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: LiquidTokens.accentSoft(context),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        i18n.s.novelsTitle,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: LiquidTokens.accentStrong(context),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: () => Navigator.of(context).push(
                      CupertinoPageRoute(builder: (_) => const CreatorsScreen()),
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: LiquidTokens.accentSoft(context),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        i18n.s.creatorsTitle,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: LiquidTokens.accentStrong(context),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: () => Navigator.of(context).push(
                      CupertinoPageRoute(builder: (_) => const PluginHubScreen()),
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: LiquidTokens.accentSoft(context),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '插件',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: LiquidTokens.accentStrong(context),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (desktop)
            DesktopSliverContentFrame(
              sliver: SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 16, 0, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (RegExp(r'^(?:jm)?(\d{4,8})$', caseSensitive: false).hasMatch(_searchCtrl.text.trim())) ...[
                        Builder(
                          builder: (ctx) {
                            final m = RegExp(r'^(?:jm)?(\d{4,8})$', caseSensitive: false)
                                .firstMatch(_searchCtrl.text.trim())!;
                            final targetId = m.group(1)!;
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: DesktopHoverButton(
                                label: i18n.fmt(i18n.s.directAlbumJumpTpl, {'id': targetId}),
                                trailingIcon: CupertinoIcons.arrow_right,
                                variant: DesktopButtonVariant.primary,
                                height: 38,
                                onTap: () => _doSearch(targetId),
                              ),
                            );
                          },
                        ),
                      ],
                      if (_missingAlbumId != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: LiquidSolidCard(
                            borderRadius: 12,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            child: Row(
                              children: [
                                const Icon(
                                  CupertinoIcons.exclamationmark_circle,
                                  size: 16,
                                  color: CupertinoColors.systemOrange,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    i18n.fmt(i18n.s.missingAlbumBannerTpl, {'id': _missingAlbumId}),
                                    style: TextStyle(fontSize: 12.5, color: LiquidTokens.ink(context)),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (_query.isNotEmpty) ...[
                        buildDesktopFilterPanel([
                          buildDesktopFilterRow(
                            i18n.s.searchTypeAll,
                            [
                              for (final st in searchTypes)
                                LiquidSoftTag(
                                  label: st.label,
                                  active: _searchType == st.id,
                                  compact: true,
                                  onTap: () {
                                    setState(() => _searchType = st.id);
                                    _doSearch(_query, bypassDirectJump: true);
                                  },
                                ),
                            ],
                          ),
                          buildDesktopFilterRow(
                            i18n.s.orderLatest,
                            [
                              for (final o in searchOrders)
                                LiquidSoftTag(
                                  label: o.label,
                                  active: _searchOrderBy == o.value,
                                  compact: true,
                                  onTap: () {
                                    setState(() => _searchOrderBy = o.value);
                                    _doSearch(_query, bypassDirectJump: true);
                                  },
                                ),
                              Container(
                                width: 1,
                                height: 18,
                                margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                                color: LiquidTokens.separator(context),
                              ),
                              for (final tm in timeRanges)
                                LiquidSoftTag(
                                  label: tm.label,
                                  active: _timeRange == tm.value,
                                  compact: true,
                                  onTap: () {
                                    setState(() => _timeRange = tm.value);
                                    _doSearch(_query, bypassDirectJump: true);
                                  },
                                ),
                            ],
                          ),
                        ]),
                        if (_searchType == 'tag' && _query.trim().isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Builder(
                            builder: (ctx) {
                              final cleanQ = _query.trim();
                              final isFav = localFavTags.any((t) => isTagMatched(t, cleanQ, i18n)) ||
                                  (account.isLoggedIn && cloudFavTags.any((c) => isTagMatched(c.tag, cleanQ, i18n)));
                              return Align(
                                alignment: Alignment.centerLeft,
                                child: DesktopHoverButton(
                                  label: '${isFav ? i18n.s.tagsCollectedTag : i18n.s.tagsCollectTag} #${i18n.td(cleanQ)}',
                                  icon: isFav ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark,
                                  active: isFav,
                                  variant: DesktopButtonVariant.secondary,
                                  height: 32,
                                  onTap: () => handleCollectTagAction(ctx, ref, cleanQ),
                                ),
                              );
                            },
                          ),
                        ],
                      ] else ...[
                        if (_tab == 'ranking')
                          buildDesktopFilterPanel([
                            buildDesktopFilterRow(
                              i18n.s.exploreTabRanking,
                              [
                                for (final rt in rankTypes)
                                  LiquidSoftTag(
                                    label: rt.label,
                                    active: _rankType == rt.value,
                                    compact: true,
                                    onTap: () {
                                      setState(() {
                                        _rankType = rt.value;
                                        _page = 1;
                                      });
                                      _loadActiveTab();
                                    },
                                  ),
                              ],
                            ),
                            buildDesktopFilterRow(
                              i18n.s.fallbackCategoryTitle,
                              [
                                for (final c in _categories)
                                  LiquidSoftTag(
                                    label: i18n.categoryLabel(c.value, c.label),
                                    active: _category == c.value,
                                    compact: true,
                                    onTap: () {
                                      setState(() {
                                        _category = c.value;
                                        _subCategory = '';
                                        _page = 1;
                                      });
                                      _loadActiveTab();
                                    },
                                  ),
                              ],
                            ),
                          ])
                        else if (_tab == 'filter') ...[
                          buildDesktopFilterPanel([
                            buildDesktopFilterRow(
                              i18n.s.orderLatest,
                              [
                                for (final o in filterOrders)
                                  LiquidSoftTag(
                                    label: o.label,
                                    active: _orderBy == o.value,
                                    compact: true,
                                    onTap: () {
                                      setState(() {
                                        _orderBy = o.value;
                                        _page = 1;
                                      });
                                      _loadActiveTab();
                                    },
                                  ),
                                Container(
                                  width: 1,
                                  height: 18,
                                  margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                                  color: LiquidTokens.separator(context),
                                ),
                                for (final tm in timeRanges)
                                  LiquidSoftTag(
                                    label: tm.label,
                                    active: _timeRange == tm.value,
                                    compact: true,
                                    onTap: () {
                                      setState(() {
                                        _timeRange = tm.value;
                                        _page = 1;
                                      });
                                      _loadActiveTab();
                                    },
                                  ),
                              ],
                            ),
                            buildDesktopFilterRow(
                              i18n.s.fallbackCategoryTitle,
                              [
                                for (final c in _categories)
                                  LiquidSoftTag(
                                    label: i18n.categoryLabel(c.value, c.label),
                                    active: _category == c.value,
                                    compact: true,
                                    onTap: () {
                                      setState(() {
                                        _category = c.value;
                                        _subCategory = '';
                                        _page = 1;
                                      });
                                      _loadActiveTab();
                                    },
                                  ),
                              ],
                            ),
                            if (subCats.isNotEmpty)
                              buildDesktopFilterRow(
                                i18n.s.allSubCategories,
                                [
                                  LiquidSoftTag(
                                    label: i18n.s.allSubCategories,
                                    active: _subCategory.isEmpty,
                                    compact: true,
                                    onTap: () {
                                      setState(() {
                                        _subCategory = '';
                                        _page = 1;
                                      });
                                      _loadActiveTab();
                                    },
                                  ),
                                  for (final sc in subCats)
                                    LiquidSoftTag(
                                      label: i18n.subCategoryLabel(sc.slug, sc.name),
                                      active: _subCategory == sc.slug,
                                      compact: true,
                                      onTap: () {
                                        setState(() {
                                          _subCategory = sc.slug;
                                          _page = 1;
                                        });
                                        _loadActiveTab();
                                      },
                                    ),
                                ],
                              ),
                          ]),
                          if (!webOnly) ...[
                            const SizedBox(height: 6),
                            Text(
                              i18n.s.directFilterTip,
                              style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
                            ),
                          ],
                        ] else if (_tab == 'week' && _weekMeta.categories.isNotEmpty)
                          buildDesktopFilterPanel([
                            Row(
                              children: [
                                Flexible(
                                  child: LiquidPillSelect<String>(
                                    value: _weekCatId.isNotEmpty
                                        ? _weekCatId
                                        : _weekMeta.categories.first.id,
                                    sheetTitle: i18n.s.selectWeekIssue,
                                    items: [
                                      for (final wc in _weekMeta.categories)
                                        (
                                          value: wc.id,
                                          label: wc.title.isNotEmpty
                                              ? i18n.td(wc.title)
                                              : (wc.time.isNotEmpty
                                                  ? i18n.td(wc.time)
                                                  : i18n.fmt(i18n.s.weekIssueTpl, {'id': wc.id})),
                                        ),
                                    ],
                                    onChanged: (id) {
                                      if (id == _weekCatId) return;
                                      setState(() => _weekCatId = id);
                                      _loadActiveTab();
                                    },
                                  ),
                                ),
                                if (_weekMeta.types.isNotEmpty) ...[
                                  const SizedBox(width: 14),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      for (final wt in _weekMeta.types)
                                        LiquidSoftTag(
                                          label: wt.title.isNotEmpty ? i18n.td(wt.title) : wt.id,
                                          active: _weekTypeId == wt.id,
                                          compact: true,
                                          onTap: () {
                                            if (wt.id == _weekTypeId) return;
                                            setState(() => _weekTypeId = wt.id);
                                            _loadActiveTab();
                                          },
                                        ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ]),
                        if (_hotTags.isNotEmpty && _tab != 'forum') ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                i18n.s.officialHotTagsTitle,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: LiquidTokens.muted(context),
                                ),
                              ),
                              for (final tag in _hotTags.take(14))
                                LiquidSoftTag(
                                  label: '#${i18n.td(tag)}',
                                  active: false,
                                  compact: true,
                                  pill: true,
                                  onTap: () {
                                    setState(() {
                                      _searchType = 'all';
                                      _searchCtrl.text = tag;
                                    });
                                    _doSearch(tag, bypassDirectJump: true);
                                  },
                                ),
                            ],
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            )
          else
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LiquidGlassSurface(
                    variant: LiquidGlassVariant.tinted,
                    borderRadius: 999,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    child: Row(
                      children: [
                        Icon(CupertinoIcons.search, size: 17, color: LiquidTokens.muted(context)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: CupertinoTextField.borderless(
                            controller: _searchCtrl,
                            focusNode: _searchFocusNode,
                            placeholder: i18n.s.exploreSearchHint,
                            placeholderStyle: TextStyle(color: LiquidTokens.muted(context), fontSize: 14),
                            style: TextStyle(color: LiquidTokens.ink(context), fontSize: 14.5),
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            textInputAction: TextInputAction.search,
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (val) => _doSearch(val),
                          ),
                        ),
                        if (_searchCtrl.text.isNotEmpty || _query.isNotEmpty)
                          GestureDetector(
                            onTap: () {
                              _searchCtrl.clear();
                              _doSearch('');
                            },
                            child: Icon(
                              CupertinoIcons.clear_circled_solid,
                              size: 18,
                              color: LiquidTokens.muted(context),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (RegExp(r'^(?:jm)?(\d{4,8})$', caseSensitive: false).hasMatch(_searchCtrl.text.trim())) ...[
                    Builder(
                      builder: (ctx) {
                        final m = RegExp(r'^(?:jm)?(\d{4,8})$', caseSensitive: false)
                            .firstMatch(_searchCtrl.text.trim())!;
                        final targetId = m.group(1)!;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: LiquidSpringControl(
                            onTap: () => _doSearch(targetId),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                              decoration: BoxDecoration(
                                color: LiquidTokens.scene(ctx),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    i18n.fmt(i18n.s.directAlbumJumpTpl, {'id': targetId}),
                                    style: const TextStyle(
                                      color: CupertinoColors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const Icon(CupertinoIcons.arrow_right, size: 16, color: CupertinoColors.white),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                  if (_missingAlbumId != null) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: LiquidSolidCard(
                        borderRadius: 16,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                        child: Row(
                          children: [
                            const Icon(
                              CupertinoIcons.exclamationmark_circle,
                              size: 17,
                              color: CupertinoColors.systemOrange,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                i18n.fmt(i18n.s.missingAlbumBannerTpl, {'id': _missingAlbumId}),
                                style: TextStyle(fontSize: 12.5, color: LiquidTokens.ink(context)),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (_query.isNotEmpty) ...[
                    LiquidGlassDock(
                      rows: [
                        LiquidSlidingRail<String>(
                          value: _searchType,
                          items: [
                            for (final st in searchTypes) (value: st.id, label: st.label),
                          ],
                          onChanged: (v) {
                            setState(() => _searchType = v);
                            _doSearch(_query, bypassDirectJump: true);
                          },
                        ),
                        LiquidSoftTagScrollRow(
                          children: [
                            for (final o in searchOrders) ...[
                              LiquidSoftTag(
                                label: o.label,
                                active: _searchOrderBy == o.value,
                                compact: true,
                                onTap: () {
                                  setState(() => _searchOrderBy = o.value);
                                  _doSearch(_query, bypassDirectJump: true);
                                },
                              ),
                              const SizedBox(width: 4),
                            ],
                            Container(
                              width: 1,
                              height: 14,
                              margin: const EdgeInsets.symmetric(horizontal: 6),
                              color: LiquidTokens.separator(context),
                            ),
                            for (final tm in timeRanges) ...[
                              LiquidSoftTag(
                                label: tm.label,
                                active: _timeRange == tm.value,
                                compact: true,
                                onTap: () {
                                  setState(() => _timeRange = tm.value);
                                  _doSearch(_query, bypassDirectJump: true);
                                },
                              ),
                              const SizedBox(width: 4),
                            ],
                          ],
                        ),
                      ],
                    ),
                    if (_searchType == 'tag' && _query.trim().isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Builder(
                        builder: (ctx) {
                          final cleanQ = _query.trim();
                          final isFav = localFavTags.any((t) => isTagMatched(t, cleanQ, i18n)) ||
                              (account.isLoggedIn && cloudFavTags.any((c) => isTagMatched(c.tag, cleanQ, i18n)));
                          return Align(
                            alignment: Alignment.centerLeft,
                            child: LiquidSpringControl(
                              onTap: () => handleCollectTagAction(ctx, ref, cleanQ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
                                decoration: BoxDecoration(
                                  color: isFav ? LiquidTokens.accentSoft(ctx) : LiquidTokens.solid(ctx),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: LiquidTokens.separator(ctx)),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      isFav ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark,
                                      size: 14,
                                      color: isFav ? LiquidTokens.accentStrong(ctx) : LiquidTokens.ink(ctx),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      '${isFav ? i18n.s.tagsCollectedTag : i18n.s.tagsCollectTag} #${i18n.td(cleanQ)}',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: isFav ? LiquidTokens.accentStrong(ctx) : LiquidTokens.ink(ctx),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ] else ...[
                    if (_hotTags.isNotEmpty) ...[
                      LiquidSoftTagScrollRow(
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Text(
                              i18n.s.officialHotTagsTitle,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.muted(context),
                              ),
                            ),
                          ),
                          for (final tag in _hotTags.take(16)) ...[
                            LiquidSoftTag(
                              label: '#${i18n.td(tag)}',
                              active: false,
                              compact: true,
                              onTap: () {
                                setState(() {
                                  _searchType = 'all';
                                  _searchCtrl.text = tag;
                                });
                                _doSearch(tag, bypassDirectJump: true);
                              },
                            ),
                            const SizedBox(width: 4),
                          ],
                        ],
                      ),
                      const SizedBox(height: 10),
                    ],
                    LiquidEditorialTabBar<String>(
                      value: _tab,
                      items: tabs,
                      onChanged: (v) {
                        setState(() {
                          _tab = v;
                          _page = 1;
                        });
                        _loadActiveTab();
                      },
                    ),
                    if (_tab != 'forum') const SizedBox(height: 12),
                    if (_tab == 'ranking') ...[
                      LiquidGlassDock(
                        rows: [
                          LiquidSlidingRail<String>(
                            value: _rankType,
                            items: rankTypes,
                            onChanged: (v) {
                              setState(() {
                                _rankType = v;
                                _page = 1;
                              });
                              _loadActiveTab();
                            },
                          ),
                          _buildCategoryScrollRowWithHub(
                            context,
                            savedTagCount: savedTagCount,
                            children: [
                              for (int i = 0; i < _categories.length; i++) ...[
                                if (i > 0) const SizedBox(width: 4),
                                LiquidSoftTag(
                                  label: i18n.categoryLabel(_categories[i].value, _categories[i].label),
                                  active: _category == _categories[i].value,
                                  onTap: () {
                                    setState(() {
                                      _category = _categories[i].value;
                                      _subCategory = '';
                                      _page = 1;
                                    });
                                    _loadActiveTab();
                                  },
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ] else if (_tab == 'filter') ...[
                      LiquidGlassDock(
                        rows: [
                          LiquidSlidingRail<String>(
                            value: _orderBy,
                            items: filterOrders,
                            onChanged: (v) {
                              setState(() {
                                _orderBy = v;
                                _page = 1;
                              });
                              _loadActiveTab();
                            },
                          ),
                          _buildCategoryScrollRowWithHub(
                            context,
                            savedTagCount: savedTagCount,
                            children: [
                              for (final tm in timeRanges) ...[
                                LiquidSoftTag(
                                  label: tm.label,
                                  active: _timeRange == tm.value,
                                  compact: true,
                                  onTap: () {
                                    setState(() {
                                      _timeRange = tm.value;
                                      _page = 1;
                                    });
                                    _loadActiveTab();
                                  },
                                ),
                                const SizedBox(width: 4),
                              ],
                              Container(
                                width: 1,
                                height: 14,
                                margin: const EdgeInsets.symmetric(horizontal: 6),
                                color: LiquidTokens.separator(context),
                              ),
                              for (int i = 0; i < _categories.length; i++) ...[
                                if (i > 0) const SizedBox(width: 4),
                                LiquidSoftTag(
                                  label: i18n.categoryLabel(_categories[i].value, _categories[i].label),
                                  active: _category == _categories[i].value,
                                  onTap: () {
                                    setState(() {
                                      _category = _categories[i].value;
                                      _subCategory = '';
                                      _page = 1;
                                    });
                                    _loadActiveTab();
                                  },
                                ),
                              ],
                            ],
                          ),
                          if (subCats.isNotEmpty)
                            LiquidSoftTagScrollRow(
                              height: 29,
                              children: [
                                LiquidSoftTag(
                                  label: i18n.s.allSubCategories,
                                  active: _subCategory.isEmpty,
                                  compact: true,
                                  onTap: () {
                                    setState(() {
                                      _subCategory = '';
                                      _page = 1;
                                    });
                                    _loadActiveTab();
                                  },
                                ),
                                for (final sc in subCats) ...[
                                  const SizedBox(width: 4),
                                  LiquidSoftTag(
                                    label: i18n.subCategoryLabel(sc.slug, sc.name),
                                    active: _subCategory == sc.slug,
                                    compact: true,
                                    onTap: () {
                                      setState(() {
                                        _subCategory = sc.slug;
                                        _page = 1;
                                      });
                                      _loadActiveTab();
                                    },
                                  ),
                                ],
                              ],
                            ),
                        ],
                      ),
                      if (!webOnly) ...[
                        const SizedBox(height: 8),
                        Text(
                          i18n.s.directFilterTip,
                          style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
                        ),
                      ],
                    ] else if (_tab == 'week' && _weekMeta.categories.isNotEmpty) ...[
                      LiquidGlassSurface(
                        variant: LiquidGlassVariant.tinted,
                        borderRadius: LiquidTokens.radiusCard,
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            LiquidPillSelect<String>(
                              value: _weekCatId.isNotEmpty
                                  ? _weekCatId
                                  : _weekMeta.categories.first.id,
                              sheetTitle: i18n.s.selectWeekIssue,
                              items: [
                                for (final wc in _weekMeta.categories)
                                  (
                                    value: wc.id,
                                    label: wc.title.isNotEmpty
                                        ? i18n.td(wc.title)
                                        : (wc.time.isNotEmpty
                                            ? i18n.td(wc.time)
                                            : i18n.fmt(i18n.s.weekIssueTpl, {'id': wc.id})),
                                  ),
                              ],
                              onChanged: (id) {
                                if (id == _weekCatId) return;
                                setState(() => _weekCatId = id);
                                _loadActiveTab();
                              },
                            ),
                            if (_weekMeta.types.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              LiquidSlidingRail<String>(
                                value: _weekMeta.types.any((t) => t.id == _weekTypeId)
                                    ? _weekTypeId
                                    : _weekMeta.types.first.id,
                                items: [
                                  for (final wt in _weekMeta.types)
                                    (
                                      value: wt.id,
                                      label: wt.title.isNotEmpty ? i18n.td(wt.title) : wt.id,
                                    ),
                                ],
                                onChanged: (id) {
                                  if (id == _weekTypeId) return;
                                  setState(() => _weekTypeId = id);
                                  _loadActiveTab();
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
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
                        onTap: _loadActiveTab,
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
          else if (_query.isEmpty && _tab == 'forum') ...[
            if (desktop)
              DesktopSliverContentFrame(
                maxWidth: 960,
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (ctx, idx) {
                      final c = _forumItems[idx];
                      return CommentCardTile(
                        comment: c,
                        onOpenAlbum: c.albumId.isNotEmpty
                            ? () => openAlbumDetailScreen(context, c.albumId)
                            : null,
                      );
                    },
                    childCount: _forumItems.length,
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (ctx, idx) {
                      final c = _forumItems[idx];
                      return CommentCardTile(
                        comment: c,
                        onOpenAlbum: c.albumId.isNotEmpty
                            ? () => openAlbumDetailScreen(context, c.albumId)
                            : null,
                      );
                    },
                    childCount: _forumItems.length,
                  ),
                ),
              ),
            SliverToBoxAdapter(
              child: LiquidPaginationBar(
                page: _page,
                hasNext: _forumItems.length >= 10,
                onPageChange: (nextPage) {
                  setState(() => _page = nextPage);
                  _loadActiveTab();
                },
              ),
            ),
          ] else ...[
            if (visibleItems.isEmpty)
              (desktop
                  ? DesktopSliverContentFrame(
                      sliver: SliverToBoxAdapter(
                        child: LiquidSolidCard(
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
                          child: Center(
                            child: Text(
                              _items.isNotEmpty
                                  ? i18n.fmt(i18n.s.exploreBlockedAllTpl, {'count': _items.length})
                                  : (_query.isNotEmpty && _query.trim().length == 1 && _searchType != 'author')
                                      ? i18n.s.searchShortQueryEmpty
                                      : (_query.isEmpty &&
                                              _tab == 'ranking' &&
                                              _category == 'another_cosplay' &&
                                              ['day', 'week', 'month'].contains(_rankType))
                                          ? i18n.s.rankingCosplayTimeEmpty
                                          : i18n.s.exploreEmptyResults,
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 13.5, height: 1.45, color: LiquidTokens.muted(context)),
                            ),
                          ),
                        ),
                      ),
                    )
                  : SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverToBoxAdapter(
                        child: LiquidSolidCard(
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
                          child: Center(
                            child: Text(
                              _items.isNotEmpty
                                  ? i18n.fmt(i18n.s.exploreBlockedAllTpl, {'count': _items.length})
                                  : (_query.isNotEmpty && _query.trim().length == 1 && _searchType != 'author')
                                      ? i18n.s.searchShortQueryEmpty
                                      : (_query.isEmpty &&
                                              _tab == 'ranking' &&
                                              _category == 'another_cosplay' &&
                                              ['day', 'week', 'month'].contains(_rankType))
                                          ? i18n.s.rankingCosplayTimeEmpty
                                          : i18n.s.exploreEmptyResults,
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 13.5, height: 1.45, color: LiquidTokens.muted(context)),
                            ),
                          ),
                        ),
                      ),
                    ))
            else if (desktop)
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
                          final a = visibleItems[idx];
                          return ModernComicCard(
                            album: a,
                            rank: (_query.isEmpty && _tab == 'ranking') ? (_page - 1) * _pageSize + idx + 1 : null,
                            onTap: () => openAlbumDetailScreen(context, a.albumId, initialSummary: a),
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
                      final a = visibleItems[idx];
                      return ModernComicCard(
                        album: a,
                        rank: (_query.isEmpty && _tab == 'ranking') ? (_page - 1) * _pageSize + idx + 1 : null,
                        onTap: () => openAlbumDetailScreen(context, a.albumId, initialSummary: a),
                      );
                    },
                    childCount: visibleItems.length,
                  ),
                ),
              ),
            if ((_query.isNotEmpty || _tab != 'week') && _pageCount > 1)
              SliverToBoxAdapter(
                child: LiquidPaginationBar(
                  page: _page,
                  pageCount: _pageCount,
                  onPageChange: (nextPage) {
                    setState(() => _page = nextPage);
                    _loadActiveTab();
                  },
                ),
              ),
          ],
          SliverToBoxAdapter(child: SizedBox(height: desktop ? 36 : 112)),
        ],
      ),
    );
  }
}
