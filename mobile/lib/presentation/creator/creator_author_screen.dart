import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/liquid_glass.dart';
import 'creator_work_detail_screen.dart';
import 'creators_screen.dart';

class CreatorAuthorScreen extends ConsumerStatefulWidget {
  final String creatorId;

  const CreatorAuthorScreen({super.key, required this.creatorId});

  @override
  ConsumerState<CreatorAuthorScreen> createState() => _CreatorAuthorScreenState();
}

class _CreatorAuthorScreenState extends ConsumerState<CreatorAuthorScreen> {
  CreatorAuthorWorksPageResult? _data;
  String _lang = '';
  String _source = '';
  int _page = 1;
  bool _loading = true;
  String? _error;
  int _reqSeq = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final seq = ++_reqSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final res = await src.getCreatorAuthorWorks(
        widget.creatorId,
        page: _page,
        lang: _lang,
        source: _source,
      );
      if (mounted && seq == _reqSeq) {
        setState(() {
          _data = res;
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
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final gridMetrics = resolveComicGridMetrics(resolveComicGridColumns(context, gridSetting));
    final d = _data;
    final langOptions = d != null ? extractCreatorFilterOptions(d.filters, const ['lang', 'langs', 'language', 'languages']) : const <({String value, String label})>[];
    final sourceOptions = d != null ? extractCreatorFilterOptions(d.filters, const ['source', 'sources', 'platform', 'platforms']) : const <({String value, String label})>[];

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      navigationBar: CupertinoNavigationBar(
        middle: Text(d != null && d.authorName.isNotEmpty ? i18n.td(d.authorName) : i18n.s.creatorsTitle),
        backgroundColor: LiquidTokens.tintedGlassFill(context),
      ),
      child: SafeArea(
        child: _loading
            ? const Center(child: CupertinoActivityIndicator())
            : _error != null || d == null || d.error.isNotEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(d?.error.isNotEmpty == true ? d!.error : (_error ?? '')),
                          const SizedBox(height: 12),
                          CupertinoButton.filled(onPressed: _load, child: Text(i18n.s.reload)),
                        ],
                      ),
                    ),
                  )
                : CustomScrollView(
                    slivers: [
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              LiquidSolidCard(
                                borderRadius: 22,
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        ModernCoverImage(
                                          coverUrl: d.avatarUrl,
                                          headers: d.headers,
                                          width: 58,
                                          height: 58,
                                          borderRadius: 29,
                                        ),
                                        const SizedBox(width: 14),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                d.authorName.isNotEmpty ? i18n.td(d.authorName) : '#${d.creatorId}',
                                                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                                              ),
                                              if (d.workDate.isNotEmpty) ...[
                                                const SizedBox(height: 4),
                                                Text(
                                                  d.workDate,
                                                  style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (d.sponsors.isNotEmpty) ...[
                                      const SizedBox(height: 12),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 8,
                                        children: [
                                          for (final sp in d.sponsors)
                                            CupertinoButton(
                                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                              color: LiquidTokens.accentSoft(context),
                                              borderRadius: BorderRadius.circular(999),
                                              onPressed: () async {
                                                final uri = Uri.tryParse(sp.platformUrl);
                                                if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
                                                  try {
                                                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                                                  } catch (_) {}
                                                }
                                              },
                                              child: Text(
                                                sp.platformName.isNotEmpty ? sp.platformName : i18n.s.creatorSponsors,
                                                style: TextStyle(
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: LiquidTokens.accentStrong(context),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              if (langOptions.isNotEmpty || sourceOptions.isNotEmpty) ...[
                                const SizedBox(height: 12),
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
                              const SizedBox(height: 14),
                              Text(
                                i18n.fmt(i18n.s.creatorWorksCountTpl, {'count': d.works.length}),
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (d.works.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Center(
                              child: Text(i18n.s.creatorEmptyWorks, style: TextStyle(color: LiquidTokens.muted(context))),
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
                                final w = d.works[idx];
                                return LiquidSpringControl(
                                  onTap: () => Navigator.of(context).push(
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
                                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                              childCount: d.works.length,
                            ),
                          ),
                        ),
                      const SliverToBoxAdapter(child: SizedBox(height: 16)),
                      if (_page > 1 || d.works.length >= 16)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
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
                                  onPressed: d.works.length >= 16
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
                        ),
                      SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 28)),
                    ],
                  ),
      ),
    );
  }
}
