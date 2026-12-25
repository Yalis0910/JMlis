import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import 'novel_detail_screen.dart';

class NovelListScreen extends ConsumerStatefulWidget {
  final String? initialQuery;

  const NovelListScreen({super.key, this.initialQuery});

  @override
  ConsumerState<NovelListScreen> createState() => _NovelListScreenState();
}

class _NovelListScreenState extends ConsumerState<NovelListScreen> {
  late final TextEditingController _searchCtrl;
  String _order = 'mr';
  String _query = '';
  int _page = 1;

  List<NovelSummaryModel> _novels = const [];
  int _total = 0;
  int _pageSize = 0;
  bool _loading = true;
  String? _error;
  int _reqSeq = 0;

  @override
  void initState() {
    super.initState();
    _query = widget.initialQuery?.trim() ?? '';
    _searchCtrl = TextEditingController(text: _query);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final seq = ++_reqSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final res = _query.isNotEmpty
          ? await src.searchNovels(_query, page: _page)
          : await src.getNovelList(order: _order, page: _page);
      if (mounted && seq == _reqSeq) {
        if (_page == 1 && res.novels.isNotEmpty) {
          _pageSize = res.novels.length;
        }
        setState(() {
          _novels = res.novels;
          _total = res.total;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted && seq == _reqSeq) {
        setState(() {
          _error = '$e'.replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final blockedTags = ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
    final visibleNovels = filterBlockedNovels(_novels, blockedTags);
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final gridMetrics = resolveComicGridMetrics(resolveComicGridColumns(context, gridSetting));

    final desktop = isDesktopLayout(context);

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: CustomScrollView(
        physics: desktop
            ? const ClampingScrollPhysics()
            : const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          if (desktop)
            DesktopPageHeader(
              title: i18n.s.novelsTitle,
              showBack: Navigator.of(context).canPop(),
              center: _query.isEmpty
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: LiquidEditorialTabBar<String>(
                        value: _order,
                        items: [
                          (value: 'mr', label: i18n.s.orderLatest),
                          (value: 'mv', label: i18n.s.orderMostViewed),
                          (value: 'tf', label: i18n.s.orderMostLiked),
                        ],
                        onChanged: (v) {
                          setState(() {
                            _order = v;
                            _page = 1;
                            _pageSize = 0;
                          });
                          _load();
                        },
                      ),
                    )
                  : null,
              actions: [
                SizedBox(
                  width: MediaQuery.sizeOf(context).width >= 1200
                      ? 260
                      : (MediaQuery.sizeOf(context).width >= 980 ? 200 : 148),
                  height: 34,
                  child: CupertinoTextField(
                    controller: _searchCtrl,
                    placeholder: i18n.s.novelSearchHint,
                    placeholderStyle: TextStyle(color: LiquidTokens.muted(context), fontSize: 12.5),
                    style: TextStyle(color: LiquidTokens.ink(context), fontSize: 13),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    prefix: Padding(
                      padding: const EdgeInsets.only(left: 10),
                      child: Icon(CupertinoIcons.search, size: 15, color: LiquidTokens.muted(context)),
                    ),
                    suffix: (_query.isNotEmpty || _searchCtrl.text.isNotEmpty)
                        ? MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () {
                                _searchCtrl.clear();
                                setState(() {
                                  _query = '';
                                  _page = 1;
                                  _pageSize = 0;
                                });
                                _load();
                              },
                              child: Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: Icon(CupertinoIcons.clear_circled_solid, size: 16, color: LiquidTokens.muted(context)),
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
                    onSubmitted: (val) {
                      setState(() {
                        _query = val.trim();
                        _page = 1;
                        _pageSize = 0;
                      });
                      _load();
                    },
                  ),
                ),
                DesktopHoverButton(
                  label: i18n.s.reload,
                  icon: CupertinoIcons.refresh,
                  variant: DesktopButtonVariant.secondary,
                  height: 34,
                  onTap: _load,
                ),
              ],
            )
          else ...[
            CupertinoSliverNavigationBar(
              largeTitle: Text(i18n.s.novelsTitle),
              backgroundColor: LiquidTokens.tintedGlassFill(context),
              border: Border(bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.5)),
            ),
            CupertinoSliverRefreshControl(onRefresh: _load),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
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
                              placeholder: i18n.s.novelSearchHint,
                              placeholderStyle: TextStyle(color: LiquidTokens.muted(context), fontSize: 13.5),
                              style: TextStyle(color: LiquidTokens.ink(context), fontSize: 14),
                              padding: const EdgeInsets.symmetric(vertical: 9),
                              textInputAction: TextInputAction.search,
                              onChanged: (_) => setState(() {}),
                              onSubmitted: (val) {
                                setState(() {
                                  _query = val.trim();
                                  _page = 1;
                                  _pageSize = 0;
                                });
                                _load();
                              },
                            ),
                          ),
                          if (_query.isNotEmpty || _searchCtrl.text.isNotEmpty)
                            GestureDetector(
                              onTap: () {
                                _searchCtrl.clear();
                                setState(() {
                                  _query = '';
                                  _page = 1;
                                  _pageSize = 0;
                                });
                                _load();
                              },
                              child: Icon(CupertinoIcons.clear_circled_solid, size: 18, color: LiquidTokens.muted(context)),
                            ),
                        ],
                      ),
                    ),
                    if (_query.isEmpty) ...[
                      const SizedBox(height: 10),
                      LiquidGlassDock(
                        rows: [
                          LiquidSlidingRail<String>(
                            value: _order,
                            items: [
                              (value: 'mr', label: i18n.s.orderLatest),
                              (value: 'mv', label: i18n.s.orderMostViewed),
                              (value: 'tf', label: i18n.s.orderMostLiked),
                            ],
                            onChanged: (v) {
                              setState(() {
                                _order = v;
                                _page = 1;
                                _pageSize = 0;
                              });
                              _load();
                            },
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
          if (desktop) const SliverToBoxAdapter(child: SizedBox(height: 18)),
          if (_loading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CupertinoActivityIndicator()),
            )
          else if (_error != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      CupertinoButton.filled(onPressed: _load, child: Text(i18n.s.reload)),
                    ],
                  ),
                ),
              ),
            )
          else ...[
            if (visibleNovels.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(
                    i18n.s.novelEmpty,
                    style: TextStyle(color: LiquidTokens.muted(context), fontSize: 14),
                  ),
                ),
              )
            else
              if (desktop)
              DesktopSliverContentFrame(
                sliver: SliverLayoutBuilder(
                  builder: (ctx, constraints) {
                    final cols = resolveComicGridColumnsForContentWidth(constraints.crossAxisExtent, gridSetting);
                    final m = resolveComicGridMetrics(cols);
                    return SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: m.crossAxisCount,
                        mainAxisSpacing: m.mainAxisSpacing + 2,
                        crossAxisSpacing: m.crossAxisSpacing + 4,
                        childAspectRatio: m.childAspectRatio + 0.04,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (ctx, idx) {
                          final n = visibleNovels[idx];
                          return MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => Navigator.of(context, rootNavigator: true).push(
                                CupertinoPageRoute(builder: (_) => NovelDetailScreen(novelId: n.id)),
                              ),
                              child: LiquidSolidCard(
                                borderRadius: 12,
                                padding: const EdgeInsets.all(6),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: ModernCoverImage(
                                        coverUrl: n.coverUrl,
                                        fallbacks: n.coverFallbacks,
                                        headers: n.coverHeaders,
                                        borderRadius: 9,
                                        width: double.infinity,
                                      ),
                                    ),
                                    const SizedBox(height: 7),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 3),
                                      child: Text(
                                        i18n.td(n.name),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.25),
                                      ),
                                    ),
                                    if (n.author.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 3),
                                        child: Text(
                                          i18n.td(n.author),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(ctx)),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                        childCount: visibleNovels.length,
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
                      final n = visibleNovels[idx];
                      return LiquidSpringControl(
                        onTap: () => Navigator.of(context, rootNavigator: true).push(
                          CupertinoPageRoute(builder: (_) => NovelDetailScreen(novelId: n.id)),
                        ),
                        child: LiquidSolidCard(
                          borderRadius: 18,
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: ModernCoverImage(
                                  coverUrl: n.coverUrl,
                                  fallbacks: n.coverFallbacks,
                                  headers: n.coverHeaders,
                                  borderRadius: 13,
                                  width: double.infinity,
                                ),
                              ),
                              const SizedBox(height: 7),
                              Text(
                                i18n.td(n.name),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.25),
                              ),
                              if (n.author.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  i18n.td(n.author),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11, color: LiquidTokens.muted(ctx)),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                    childCount: visibleNovels.length,
                  ),
                ),
              ),
            if (_page > 1 ||
                (_total > 0 && _pageSize > 0
                    ? (_page - 1) * _pageSize + _novels.length < _total
                    : _novels.isNotEmpty && _pageSize > 0 && _novels.length >= _pageSize))
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, 16, 16, desktop ? 36 : 112),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CupertinoButton(
                        onPressed: _page > 1
                            ? () {
                                setState(() => _page--);
                                _load();
                              }
                            : null,
                        child: Text(i18n.s.prevPage),
                      ),
                      Text('$_page', style: const TextStyle(fontWeight: FontWeight.w600)),
                      CupertinoButton(
                        onPressed: (_total > 0 && _pageSize > 0
                                ? (_page - 1) * _pageSize + _novels.length < _total
                                : _novels.isNotEmpty && _pageSize > 0 && _novels.length >= _pageSize)
                            ? () {
                                setState(() => _page++);
                                _load();
                              }
                            : null,
                        child: Text(i18n.s.nextPage),
                      ),
                    ],
                  ),
                ),
              )
            else
              SliverToBoxAdapter(child: SizedBox(height: desktop ? 36 : 112)),
          ],
        ],
      ),
    );
  }
}
