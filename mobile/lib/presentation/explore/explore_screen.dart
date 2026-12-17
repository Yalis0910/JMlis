import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../theme/liquid_glass_theme.dart';
import '../creator/creators_screen.dart';
import '../novel/novel_list_screen.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/favorite_tags_widgets.dart';
import '../widgets/liquid_glass.dart';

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
  bool _blocksExpanded = false;

  WeekMetaResult _weekMeta = const WeekMetaResult();
  String _weekCatId = '';
  String _weekTypeId = 'manga';

  List<ComicSummary> _items = const [];
  List<CommentItemModel> _forumItems = const [];
  bool _loading = false;
  String? _error;
  String? _missingAlbumId;

  @override
  void initState() {
    super.initState();
    _query = widget.initialQuery?.trim() ?? '';
    _searchType = widget.initialSearchType ?? 'all';
    _searchCtrl = TextEditingController(text: _query);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadCategoriesMeta();
      if (_query.isNotEmpty) {
        _doSearch(_query);
      } else {
        _loadActiveTab();
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCategoriesMeta() async {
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
    } catch (_) {}
  }

  Future<void> _loadActiveTab() async {
    if (_query.isNotEmpty) {
      return _doSearch(_query, page: _page);
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      if (_tab == 'ranking') {
        final res = await src.getRanking(_rankType, page: _page, category: _category);
        if (mounted) {
          setState(() {
            _items = res.albums;
            _pageCount = res.pageCount;
            _pageSize = res.pageSize;
          });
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
        if (mounted) {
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
        if (mounted) {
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
        if (mounted) {
          setState(() {
            _forumItems = list;
            _pageCount = list.isEmpty ? _page : _page + 1;
          });
        }
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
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
          if (!mounted) return;
          setState(() {
            _loading = false;
            _missingAlbumId = null;
          });
          await openAlbumDetailScreen(context, targetId, initialDetail: detail);
          return;
        } on AlbumNotFoundException {
          if (mounted) {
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
      if (mounted) {
        setState(() {
          _items = res.albums;
          _pageCount = res.pageCount;
          _pageSize = res.pageSize;
        });
        _triggerTagEnrichment();
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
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

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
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
              ],
            ),
          ),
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
                                  _searchType = 'tag';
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
                    FavoriteTagsPanel(
                      onRequestLogin: () => showAccountLoginSheet(context, ref),
                      onSelectTag: (tag) {
                        setState(() {
                          _searchType = 'tag';
                          _searchCtrl.text = tag;
                        });
                        _doSearch(tag, bypassDirectJump: true);
                      },
                    ),
                    if (_tagBlocks.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      LiquidGlassSurface(
                        variant: LiquidGlassVariant.tinted,
                        borderRadius: 18,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => setState(() => _blocksExpanded = !_blocksExpanded),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    '${i18n.s.tagBlocksTitle} (${_tagBlocks.length})',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: LiquidTokens.ink(context),
                                    ),
                                  ),
                                  Icon(
                                    _blocksExpanded
                                        ? CupertinoIcons.chevron_up
                                        : CupertinoIcons.chevron_down,
                                    size: 16,
                                    color: LiquidTokens.accentStrong(context),
                                  ),
                                ],
                              ),
                            ),
                            if (_blocksExpanded) ...[
                              const SizedBox(height: 10),
                              for (final block in _tagBlocks) ...[
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Text(
                                    block.title.isNotEmpty
                                        ? i18n.td(block.title)
                                        : i18n.s.tagBlocksDefaultTitle,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: LiquidTokens.muted(context),
                                    ),
                                  ),
                                ),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final tag in block.tags)
                                      LiquidSoftTag(
                                        label: '#${i18n.td(tag)}',
                                        active: false,
                                        compact: true,
                                        onTap: () {
                                          setState(() {
                                            _searchType = 'tag';
                                            _searchCtrl.text = tag;
                                          });
                                          _doSearch(tag, bypassDirectJump: true);
                                        },
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                              ],
                            ],
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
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
                          LiquidSoftTagScrollRow(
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
                          LiquidSoftTagScrollRow(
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
              SliverPadding(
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
                        onTap: () => openAlbumDetailScreen(context, a.albumId),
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
          const SliverToBoxAdapter(child: SizedBox(height: 112)),
        ],
      ),
    );
  }
}
