import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/liquid_glass.dart';

class CreatorWorkDetailScreen extends ConsumerStatefulWidget {
  final String workId;

  const CreatorWorkDetailScreen({super.key, required this.workId});

  @override
  ConsumerState<CreatorWorkDetailScreen> createState() => _CreatorWorkDetailScreenState();
}

class _CreatorWorkDetailScreenState extends ConsumerState<CreatorWorkDetailScreen> {
  CreatorWorkDetailModel? _detail;
  CreatorWorkInfoModel? _info;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final detailFuture = src.getCreatorWorkDetail(widget.workId);
      final infoFuture = src.getCreatorWorkInfo(widget.workId).catchError((_) => CreatorWorkInfoModel(workId: widget.workId));
      final results = await Future.wait([detailFuture, infoFuture]);
      if (mounted) {
        setState(() {
          _detail = results[0] as CreatorWorkDetailModel;
          _info = results[1] as CreatorWorkInfoModel;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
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
    final d = _detail;
    final info = _info;

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      navigationBar: CupertinoNavigationBar(
        middle: Text(
          d != null && d.name.isNotEmpty ? i18n.td(d.name) : i18n.s.creatorsTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        backgroundColor: LiquidTokens.tintedGlassFill(context),
      ),
      child: SafeArea(
        child: _loading
            ? const Center(child: CupertinoActivityIndicator())
            : _error != null || d == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error ?? '', textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          CupertinoButton.filled(onPressed: _load, child: Text(i18n.s.reload)),
                        ],
                      ),
                    ),
                  )
                : ListView(
                    padding: EdgeInsets.fromLTRB(16, 14, 16, MediaQuery.paddingOf(context).bottom + 32),
                    children: [
                      LiquidSolidCard(
                        borderRadius: 20,
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              i18n.td(d.name.isNotEmpty ? d.name : (info?.workTitle ?? '#${d.id}')),
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              [
                                if (info?.authorName.isNotEmpty == true) i18n.td(info!.authorName),
                                if (d.adddt.isNotEmpty) d.adddt else if (info?.workDate.isNotEmpty == true) info!.workDate,
                              ].join(' · '),
                              style: TextStyle(fontSize: 12.5, color: LiquidTokens.muted(context)),
                            ),
                            if (d.content.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Text(
                                i18n.td(d.content),
                                style: TextStyle(fontSize: 14, height: 1.5, color: LiquidTokens.ink(context)),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      for (final img in d.images) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: ModernCoverImage(
                            coverUrl: img.url,
                            headers: img.headers,
                            width: double.infinity,
                            height: 340,
                            borderRadius: 14,
                            fit: BoxFit.contain,
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      if (info != null && info.relatedWorks.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(i18n.s.relatedComics, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 10),
                        for (final rw in info.relatedWorks)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: LiquidSpringControl(
                              onTap: () => Navigator.of(context).push(
                                CupertinoPageRoute(builder: (_) => CreatorWorkDetailScreen(workId: rw.id)),
                              ),
                              child: LiquidSolidCard(
                                borderRadius: 16,
                                padding: const EdgeInsets.all(10),
                                child: Row(
                                  children: [
                                    ModernCoverImage(
                                      coverUrl: rw.coverUrl,
                                      headers: rw.headers,
                                      width: 52,
                                      height: 68,
                                      borderRadius: 10,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Text(
                                        i18n.td(rw.name),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
      ),
    );
  }
}
