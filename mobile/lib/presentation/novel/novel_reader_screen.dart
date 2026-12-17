import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../theme/liquid_glass_theme.dart';

class NovelReaderScreen extends ConsumerStatefulWidget {
  final String novelId;
  final String chapterId;
  final String novelTitle;
  final List<NovelChapterMetaModel> chapters;

  const NovelReaderScreen({
    super.key,
    required this.novelId,
    required this.chapterId,
    required this.novelTitle,
    this.chapters = const [],
  });

  @override
  ConsumerState<NovelReaderScreen> createState() => _NovelReaderScreenState();
}

class _NovelReaderScreenState extends ConsumerState<NovelReaderScreen> {
  late String _chapterId;
  late String _lang;
  double _fontSize = 17;
  int _themeIdx = 0; // 0: paper, 1: obsidian, 2: black
  NovelChapterContentModel? _chapter;
  bool _loading = true;
  String? _error;
  int _reqSeq = 0;

  static const _bgColors = [Color(0xFFF3F2ED), Color(0xFF0E1619), Color(0xFF000000)];
  static const _fgColors = [Color(0xFF202929), Color(0xFFE4ECEA), Color(0xFFE5E7EB)];

  @override
  void initState() {
    super.initState();
    _chapterId = widget.chapterId;
    _lang = ref.read(hybridControllerProvider).settings.convertRemoteToSimplified ? '1' : '0';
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
      final res = await src.getNovelChapter(_chapterId, lang: _lang);
      if (mounted && seq == _reqSeq) {
        setState(() {
          _chapter = res;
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

  void _openToc() {
    final i18n = ref.read(appI18nProvider);
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => Container(
        height: MediaQuery.of(context).size.height * 0.65,
        decoration: BoxDecoration(
          color: LiquidTokens.canvas(ctx),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(i18n.s.novelToc, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    CupertinoButton(
                      padding: EdgeInsets.zero,
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(i18n.s.done),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: widget.chapters.length,
                  itemBuilder: (c, idx) {
                    final ch = widget.chapters[idx];
                    final active = ch.ncid == _chapterId;
                    return CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                      alignment: Alignment.centerLeft,
                      onPressed: () {
                        Navigator.pop(ctx);
                        setState(() => _chapterId = ch.ncid);
                        _load();
                      },
                      child: Text(
                        i18n.td(ch.title),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                          color: active ? LiquidTokens.accentStrong(c) : LiquidTokens.ink(c),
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final bg = _bgColors[_themeIdx];
    final fg = _fgColors[_themeIdx];
    final currentIdx = widget.chapters.indexWhere((c) => c.ncid == _chapterId);
    final prevChap = currentIdx > 0 ? widget.chapters[currentIdx - 1] : null;
    final nextChap = (currentIdx >= 0 && currentIdx < widget.chapters.length - 1)
        ? widget.chapters[currentIdx + 1]
        : null;

    return CupertinoPageScaffold(
      backgroundColor: bg,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: bg.withValues(alpha: 0.92),
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => Navigator.of(context).maybePop(),
          child: Icon(CupertinoIcons.back, color: fg),
        ),
        middle: Text(
          _chapter?.title.isNotEmpty == true
              ? (_lang == '0' ? _chapter!.title : i18n.td(_chapter!.title))
              : i18n.td(widget.novelTitle),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: fg, fontSize: 14),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              onPressed: () {
                setState(() => _lang = _lang == '0' ? '1' : '0');
                _load();
              },
              child: Text(_lang == '0' ? '繁' : '简', style: TextStyle(color: fg, fontSize: 13)),
            ),
            if (widget.chapters.isNotEmpty)
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                onPressed: _openToc,
                child: Icon(CupertinoIcons.list_bullet, size: 19, color: fg),
              ),
          ],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _loading
                  ? const Center(child: CupertinoActivityIndicator())
                  : _error != null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: fg)),
                                const SizedBox(height: 12),
                                CupertinoButton.filled(
                                  onPressed: _load,
                                  child: Text(i18n.s.retry),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView(
                          padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
                          children: [
                            if (_chapter?.title.isNotEmpty == true) ...[
                              Text(
                                _lang == '0' ? _chapter!.title : i18n.td(_chapter!.title),
                                style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: fg),
                              ),
                              const SizedBox(height: 16),
                            ],
                            if ((_chapter?.paragraphs ?? const []).isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 32),
                                child: Text(
                                  i18n.s.novelEmptyContent,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: fg.withValues(alpha: 0.7), fontSize: 14),
                                ),
                              )
                            else
                              for (final p in _chapter!.paragraphs)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 14),
                                  child: Text(
                                    '　　${_lang == '0' ? p : i18n.td(p)}',
                                    style: TextStyle(fontSize: _fontSize, height: 1.85, color: fg),
                                  ),
                                ),
                            const SizedBox(height: 18),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                CupertinoButton(
                                  onPressed: prevChap == null
                                      ? null
                                      : () {
                                          setState(() => _chapterId = prevChap.ncid);
                                          _load();
                                        },
                                  child: Text(i18n.s.novelPrevChapter),
                                ),
                                CupertinoButton(
                                  onPressed: nextChap == null
                                      ? null
                                      : () {
                                          setState(() => _chapterId = nextChap.ncid);
                                          _load();
                                        },
                                  child: Text(i18n.s.novelNextChapter),
                                ),
                              ],
                            ),
                          ],
                        ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: bg.withValues(alpha: 0.94),
                border: Border(top: BorderSide(color: fg.withValues(alpha: 0.12), width: 0.5)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        onPressed: () => setState(() => _fontSize = (_fontSize - 1).clamp(13, 26)),
                        child: Text('A-', style: TextStyle(color: fg, fontSize: 14)),
                      ),
                      Text('${_fontSize.round()}', style: TextStyle(color: fg, fontSize: 12.5)),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        onPressed: () => setState(() => _fontSize = (_fontSize + 1).clamp(13, 26)),
                        child: Text('A+', style: TextStyle(color: fg, fontSize: 14)),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      for (var i = 0; i < _bgColors.length; i++)
                        GestureDetector(
                          onTap: () => setState(() => _themeIdx = i),
                          child: Container(
                            width: 24,
                            height: 24,
                            margin: const EdgeInsets.only(left: 8),
                            decoration: BoxDecoration(
                              color: _bgColors[i],
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: _themeIdx == i
                                    ? LiquidTokens.accentStrong(context)
                                    : fg.withValues(alpha: 0.3),
                                width: _themeIdx == i ? 2.2 : 1,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
