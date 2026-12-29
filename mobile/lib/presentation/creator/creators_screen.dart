import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import 'creator_author_screen.dart';
import 'creator_work_detail_screen.dart';

List<({String value, String label})> extractCreatorFilterOptions(
  Map<String, dynamic> filters,
  List<String> keys,
) {
  for (final k in keys) {
    final raw = filters[k];
    if (raw == null) continue;
    if (raw is List) {
      final out = <({String value, String label})>[];
      for (final item in raw) {
        if (item is String) {
          final v = item.trim();
          if (v.isNotEmpty) out.add((value: v, label: v));
        } else if (item is Map) {
          final m = Map<String, dynamic>.from(item);
          final v = '${m['value'] ?? m['id'] ?? m['key'] ?? m['slug'] ?? m['code'] ?? ''}'.trim();
          final l = '${m['name'] ?? m['label'] ?? m['title'] ?? v}'.trim();
          if (v.isNotEmpty) out.add((value: v, label: l.isNotEmpty ? l : v));
        }
      }
      if (out.isNotEmpty) return out;
    } else if (raw is Map) {
      final out = <({String value, String label})>[];
      raw.forEach((key, val) {
        final v = '$key'.trim();
        final l = '$val'.trim();
        if (v.isNotEmpty) out.add((value: v, label: l.isNotEmpty ? l : v));
      });
      if (out.isNotEmpty) return out;
    }
  }
  return const [];
}

class CreatorsScreen extends ConsumerStatefulWidget {
  const CreatorsScreen({super.key});

  @override
  ConsumerState<CreatorsScreen> createState() => _CreatorsScreenState();
}

class _CreatorsScreenState extends ConsumerState<CreatorsScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _tab = 'authors'; // 'authors' | 'works'
  String _query = '';
  String _lang = '';
  String _source = '';
  int _page = 1;

  List<CreatorAuthorMetaModel> _authors = const [];
  List<CreatorWorkMetaModel> _works = const [];
  int _authorsTotal = 0;
  int _worksTotal = 0;
  Map<String, dynamic> _filters = const {};
  bool _loading = true;
  String? _error;
  int _reqSeq = 0;

  @override
  void initState() {
    super.initState();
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
      if (_tab == 'authors') {
        final res = await src.getCreatorAuthors(page: _page, query: _query);
        if (mounted && seq == _reqSeq) {
          setState(() {
            _authors = res.authors;
            _authorsTotal = res.total;
            _loading = false;
          });
        }
      } else {
        final res = await src.getCreatorWorks(
          page: _page,
          query: _query,
          lang: _lang,
          source: _source,
        );
        if (mounted && seq == _reqSeq) {
          setState(() {
            _works = res.works;
            _worksTotal = res.total;
            _filters = res.filters;
            _loading = false;
          });
        }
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
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final gridMetrics = resolveComicGridMetrics(resolveComicGridColumns(context, gridSetting));
    final langOptions = extractCreatorFilterOptions(_filters, const ['lang', 'langs', 'language', 'languages']);
    final sourceOptions = extractCreatorFilterOptions(_filters, const ['source', 'sources', 'platform', 'platforms']);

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
              title: i18n.s.creatorsTitle,
              showBack: Navigator.of(context).canPop(),
              center: Align(
                alignment: Alignment.centerLeft,
                child: LiquidEditorialTabBar<String>(
                  value: _tab,
                  items: [
                    (value: 'authors', label: i18n.s.creatorTabAuthors),
                    (value: 'works', label: i18n.s.creatorTabWorks),
                  ],
                  onChanged: (v) {
                    _searchCtrl.clear();
                    setState(() {
                      _tab = v;
                      _query = '';
                      _lang = '';
                      _source = '';
                      _page = 1;
                    });
                    _load();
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
                    placeholder: _tab == 'authors'
                        ? i18n.s.creatorSearchAuthorHint
                        : i18n.s.creatorSearchWorkHint,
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
          else
            CupertinoSliverNavigationBar(
              largeTitle: Text(i18n.s.creatorsTitle),
              backgroundColor: LiquidTokens.tintedGlassFill(context),
              border: Border(bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.5)),
            ),
          if (!desktop) CupertinoSliverRefreshControl(onRefresh: _load),
          if (desktop) ...[
            if (_tab == 'works' && (langOptions.isNotEmpty || sourceOptions.isNotEmpty))
              DesktopSliverContentFrame(
                sliver: SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 16, bottom: 14),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                      decoration: BoxDecoration(
                        color: LiquidTokens.solid(context),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: LiquidTokens.separator(context), width: 0.9),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (langOptions.isNotEmpty)
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                LiquidSoftTag(
                                  label: i18n.s.creatorAllLangs,
                                  active: _lang.isEmpty,
                                  compact: true,
                                  onTap: () {
                                    setState(() {
                                      _lang = '';
                                      _page = 1;
                                    });
                                    _load();
                                  },
                                ),
                                for (final o in langOptions)
                                  LiquidSoftTag(
                                    label: i18n.td(o.label),
                                    active: _lang == o.value,
                                    compact: true,
                                    onTap: () {
                                      setState(() {
                                        _lang = o.value;
                                        _page = 1;
                                      });
                                      _load();
                                    },
                                  ),
                              ],
                            ),
                          if (langOptions.isNotEmpty && sourceOptions.isNotEmpty)
                            Container(
                              height: 0.6,
                              margin: const EdgeInsets.symmetric(vertical: 8),
                              color: LiquidTokens.separator(context),
                            ),
                          if (sourceOptions.isNotEmpty)
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                LiquidSoftTag(
                                  label: i18n.s.creatorAllSources,
                                  active: _source.isEmpty,
                                  compact: true,
                                  onTap: () {
                                    setState(() {
                                      _source = '';
                                      _page = 1;
                                    });
                                    _load();
                                  },
                                ),
                                for (final o in sourceOptions)
                                  LiquidSoftTag(
                                    label: i18n.td(o.label),
                                    active: _source == o.value,
                                    compact: true,
                                    onTap: () {
                                      setState(() {
                                        _source = o.value;
                                        _page = 1;
                                      });
                                      _load();
                                    },
                                  ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              )
            else
              const SliverToBoxAdapter(child: SizedBox(height: 18)),
          ] else
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LiquidEditorialTabBar<String>(
                    value: _tab,
                    items: [
                      (value: 'authors', label: i18n.s.creatorTabAuthors),
                      (value: 'works', label: i18n.s.creatorTabWorks),
                    ],
                    onChanged: (v) {
                      _searchCtrl.clear();
                      setState(() {
                        _tab = v;
                        _query = '';
                        _lang = '';
                        _source = '';
                        _page = 1;
                      });
                      _load();
                    },
                  ),
                  const SizedBox(height: 12),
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
                            placeholder: _tab == 'authors'
                                ? i18n.s.creatorSearchAuthorHint
                                : i18n.s.creatorSearchWorkHint,
                            placeholderStyle: TextStyle(color: LiquidTokens.muted(context), fontSize: 13.5),
                            style: TextStyle(color: LiquidTokens.ink(context), fontSize: 14),
                            padding: const EdgeInsets.symmetric(vertical: 9),
                            textInputAction: TextInputAction.search,
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (val) {
                              setState(() {
                                _query = val.trim();
                                _page = 1;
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
                              });
                              _load();
                            },
                            child: Icon(CupertinoIcons.clear_circled_solid, size: 18, color: LiquidTokens.muted(context)),
                          ),
                      ],
                    ),
                  ),
                  if (_tab == 'works' && (langOptions.isNotEmpty || sourceOptions.isNotEmpty)) ...[
                    const SizedBox(height: 10),
                    LiquidGlassDock(
                      rows: [
                        if (langOptions.isNotEmpty)
                          LiquidSoftTagScrollRow(
                            children: [
                              LiquidSoftTag(
                                label: i18n.s.creatorAllLangs,
                                active: _lang.isEmpty,
                                compact: true,
                                onTap: () {
                                  setState(() {
                                    _lang = '';
                                    _page = 1;
                                  });
                                  _load();
                                },
                              ),
                              for (final o in langOptions) ...[
                                const SizedBox(width: 4),
                                LiquidSoftTag(
                                  label: i18n.td(o.label),
                                  active: _lang == o.value,
                                  compact: true,
                                  onTap: () {
                                    setState(() {
                                      _lang = o.value;
                                      _page = 1;
                                    });
                                    _load();
                                  },
                                ),
                              ],
                            ],
                          ),
                        if (sourceOptions.isNotEmpty)
                          LiquidSoftTagScrollRow(
                            children: [
                              LiquidSoftTag(
                                label: i18n.s.creatorAllSources,
                                active: _source.isEmpty,
                                compact: true,
                                onTap: () {
                                  setState(() {
                                    _source = '';
                                    _page = 1;
                                  });
                                  _load();
                                },
                              ),
                              for (final o in sourceOptions) ...[
                                const SizedBox(width: 4),
                                LiquidSoftTag(
                                  label: i18n.td(o.label),
                                  active: _source == o.value,
                                  compact: true,
                                  onTap: () {
                                    setState(() {
                                      _source = o.value;
                                      _page = 1;
                                    });
                                    _load();
                                  },
                                ),
                              ],
                            ],
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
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
          else if (_tab == 'authors') ...[
            if (_authors.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(i18n.s.creatorEmptyAuthors, style: TextStyle(color: LiquidTokens.muted(context))),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverList.builder(
                  itemCount: _authors.length,
                  itemBuilder: (ctx, idx) {
                    final a = _authors[idx];
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: LiquidSpringControl(
                        onTap: () => Navigator.of(context, rootNavigator: true).push(
                          CupertinoPageRoute(builder: (_) => CreatorAuthorScreen(creatorId: a.id)),
                        ),
                        child: LiquidSolidCard(
                          borderRadius: 20,
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              ModernCoverImage(
                                coverUrl: a.avatarUrl,
                                headers: a.headers,
                                width: 52,
                                height: 52,
                                borderRadius: 26,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      a.name.isNotEmpty ? i18n.td(a.name) : '#${a.id}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                                    ),
                                    if (a.updateDate.isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(
                                        a.updateDate,
                                        style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              Icon(CupertinoIcons.chevron_forward, size: 16, color: LiquidTokens.muted(ctx)),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            if (_page > 1 ||
                _authors.length >= 16 ||
                (_authors.isNotEmpty && _authorsTotal > _page * _authors.length))
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 112),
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
                        onPressed: (_authors.length >= 16 ||
                                (_authors.isNotEmpty && _authorsTotal > _page * _authors.length))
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
              const SliverToBoxAdapter(child: SizedBox(height: 40)),
          ] else ...[
            if (_works.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(i18n.s.creatorEmptyWorks, style: TextStyle(color: LiquidTokens.muted(context))),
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
                          final w = _works[idx];
                          return MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => Navigator.of(context, rootNavigator: true).push(
                                CupertinoPageRoute(builder: (_) => CreatorWorkDetailScreen(workId: w.id)),
                              ),
                              child: LiquidSolidCard(
                                borderRadius: 12,
                                padding: const EdgeInsets.all(6),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: ModernCoverImage(
                                        coverUrl: w.coverUrl,
                                        headers: w.headers,
                                        borderRadius: 9,
                                        width: double.infinity,
                                      ),
                                    ),
                                    const SizedBox(height: 7),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 3),
                                      child: Text(
                                        i18n.td(w.name),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.25),
                                      ),
                                    ),
                                    if (w.authorName.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 3),
                                        child: Text(
                                          i18n.td(w.authorName),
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
                        childCount: _works.length,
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
                      final w = _works[idx];
                      return LiquidSpringControl(
                        onTap: () => Navigator.of(context, rootNavigator: true).push(
                          CupertinoPageRoute(builder: (_) => CreatorWorkDetailScreen(workId: w.id)),
                        ),
                        child: LiquidSolidCard(
                          borderRadius: 18,
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: ModernCoverImage(
                                  coverUrl: w.coverUrl,
                                  headers: w.headers,
                                  borderRadius: 13,
                                  width: double.infinity,
                                ),
                              ),
                              const SizedBox(height: 7),
                              Text(
                                i18n.td(w.name),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.25),
                              ),
                              if (w.authorName.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  i18n.td(w.authorName),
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
                    childCount: _works.length,
                  ),
                ),
              ),
            if (_page > 1 ||
                _works.length >= 16 ||
                (_works.isNotEmpty && _worksTotal > _page * _works.length))
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 112),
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
                        onPressed: (_works.length >= 16 ||
                                (_works.isNotEmpty && _worksTotal > _page * _works.length))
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
              const SliverToBoxAdapter(child: SizedBox(height: 40)),
          ],
        ],
      ),
    );
  }
}
