import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/desktop/desktop_window_service.dart';
import '../../core/i18n/app_i18n.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/utils/html_cleaner.dart';
import '../../core/utils/opencc_converter.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/liquid_glass.dart';
import 'novel_actions.dart';
import 'novel_reader_adapter.dart';
import 'offline_novel_reader_adapter.dart';

class NovelReaderScreen extends ConsumerStatefulWidget {
  final String novelId;
  final String chapterId;
  final String novelTitle;
  final List<NovelChapterMetaModel> chapters;
  final String coverUrl;
  final String author;
  final List<String> tags;
  final bool? initialIsFavorite;
  final double initialScrollRatio;
  final NovelReaderAdapter? adapter;

  const NovelReaderScreen({
    super.key,
    required this.novelId,
    required this.chapterId,
    required this.novelTitle,
    this.chapters = const [],
    this.coverUrl = '',
    this.author = '',
    this.tags = const [],
    this.initialIsFavorite,
    this.initialScrollRatio = 0.0,
    this.adapter,
  });

  @override
  ConsumerState<NovelReaderScreen> createState() => _NovelReaderScreenState();
}

class _NovelReaderScreenState extends ConsumerState<NovelReaderScreen> {
  final ScrollController _scrollCtrl = ScrollController();

  late String _chapterId;
  late bool _useSimplified;
  double _fontSize = 17;
  int _themeIdx = 0; // 0: paper, 1: obsidian, 2: black
  bool _themeEdited = false;

  List<NovelChapterMetaModel> _chapters = const [];
  String _novelTitle = '';
  String _coverUrl = '';
  String _author = '';
  List<String> _tags = const [];
  bool? _isFavorite;
  List<String> _localShelfIds = const [];
  bool _favBusy = false;
  bool _localFavBusy = false;

  NovelChapterContentModel? _chapter;
  final Map<String, NovelChapterContentModel> _chapterCache = {};
  bool _loading = true;
  String? _error;
  int _reqSeq = 0;
  bool _metaLoaded = false;
  String _lastSavedHistoryKey = '';
  double _scrollRatio = 0.0;
  double? _pendingRestoreRatio;
  bool _suppressScrollSave = false;
  late final HybridController _hybridCtrl;
  Timer? _scrollSaveTimer;

  bool _hudVisible = true;
  bool _hudMounted = true;
  Timer? _hudUnmountTimer;
  String? _modeBanner;
  Timer? _bannerTimer;

  static const _themeModes = [
    ReaderBackdropMode.paper,
    ReaderBackdropMode.obsidian,
    ReaderBackdropMode.black,
  ];
  static const _bgColors = [Color(0xFFF3F2ED), Color(0xFF0E1619), Color(0xFF000000)];
  static const _fgColors = [Color(0xFF202929), Color(0xFFE4ECEA), Color(0xFFE5E7EB)];

  static int _themeIdxForMode(ReaderBackdropMode mode) {
    final idx = _themeModes.indexOf(mode);
    return idx >= 0 ? idx : 0;
  }

  @override
  void initState() {
    super.initState();
    _hybridCtrl = ref.read(hybridControllerProvider.notifier);
    _chapterId = widget.chapterId;
    _chapters = widget.chapters;
    _novelTitle = widget.novelTitle;
    _coverUrl = widget.coverUrl;
    _author = widget.author;
    _tags = widget.tags;
    _isFavorite = widget.initialIsFavorite;
    _metaLoaded = widget.chapters.isNotEmpty;
    _useSimplified = ref.read(hybridControllerProvider).settings.convertRemoteToSimplified;
    _themeIdx = _themeIdxForMode(ref.read(hybridControllerProvider).settings.novelReaderBackdrop);

    if (widget.initialScrollRatio > 0.005) {
      _pendingRestoreRatio = widget.initialScrollRatio.clamp(0.0, 1.0).toDouble();
      _scrollRatio = _pendingRestoreRatio!;
    } else if (widget.adapter == null || widget.adapter is OfflineNovelReaderAdapter) {
      final albumKey = 'novel:${widget.novelId}';
      for (final h in ref.read(hybridControllerProvider).history) {
        if (h.albumId == albumKey && h.photoId == _chapterId && h.scrollRatio > 0.005) {
          _pendingRestoreRatio = h.scrollRatio.clamp(0.0, 1.0).toDouble();
          _scrollRatio = _pendingRestoreRatio!;
          break;
        }
      }
    }
    _scrollCtrl.addListener(_onScrollChanged);

    // 按当前所需简/繁方向惰性加载对应词库，避免未切换到繁体时占用额外内存
    if (_useSimplified) {
      OpenCcManager.instance.ensureInitialized();
    } else {
      OpenCcManager.instance.ensureTraditionalInitialized();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      _loadLocalShelfStatus();
      if (_chapters.isEmpty || _isFavorite == null || _coverUrl.isEmpty) {
        _loadNovelMeta();
      }
    });
  }

  void _onScrollChanged() {
    if (_loading || _suppressScrollSave || _pendingRestoreRatio != null) return;
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final ratio = pos.maxScrollExtent > 0
        ? (pos.pixels / pos.maxScrollExtent).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final atEdge = ratio == 0.0 || ratio == 1.0;
    if (!atEdge && (ratio - _scrollRatio).abs() < 0.002) return;
    _scrollRatio = ratio;
    _scrollSaveTimer?.cancel();
    _scrollSaveTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) _saveReadingProgress();
    });
  }

  void _scheduleScrollRestore({int attempt = 0}) {
    final targetRatio = _pendingRestoreRatio;
    if (targetRatio == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pendingRestoreRatio == null) return;
      if (!_scrollCtrl.hasClients) {
        if (attempt < 3) _scheduleScrollRestore(attempt: attempt + 1);
        return;
      }
      final maxScroll = _scrollCtrl.position.maxScrollExtent;
      if (maxScroll <= 0) {
        if (attempt < 2) {
          _scheduleScrollRestore(attempt: attempt + 1);
          return;
        }
        _pendingRestoreRatio = null;
        return;
      }
      final targetOffset = (targetRatio * maxScroll).clamp(0.0, maxScroll).toDouble();
      _suppressScrollSave = true;
      _scrollCtrl.jumpTo(targetOffset);
      _suppressScrollSave = false;
      _scrollRatio = targetRatio;
      _pendingRestoreRatio = null;
      _saveReadingProgress();
    });
  }

  void _saveReadingProgress({bool deferred = false}) {
    final chap = _chapter;
    if (_loading || chap == null || _chapterId.isEmpty || chap.ncid != _chapterId) return;
    // Wait for chapter list resolution so pageIndex/totalPages aren't overwritten with 0.
    if (!_metaLoaded || _chapters.isEmpty) return;
    // Wait until saved intra-chapter scroll ratio has been restored before persisting.
    if (_pendingRestoreRatio != null) return;
    final currentIdx = _chapters.indexWhere((c) => c.ncid == _chapterId);
    if (currentIdx < 0) return;
    final adapter = widget.adapter;
    if (adapter != null) {
      adapter.onReadingProgress(
        chapterId: _chapterId,
        chapterIndex: currentIdx,
        totalChapters: _chapters.length,
        scrollRatio: _scrollRatio.isFinite ? _scrollRatio.clamp(0.0, 1.0).toDouble() : 0.0,
      );
      return;
    }
    final pageIndex = currentIdx;
    final totalPages = _chapters.length;
    final chapterTitle = chap.title.isNotEmpty
        ? chap.title
        : (chap.name.isNotEmpty
            ? chap.name
            : (currentIdx >= 0 ? _chapters[currentIdx].title : ''));
    final coverUrl = sanitizeNovelShelfCoverUrl(_coverUrl);
    final safeRatio = _scrollRatio.isFinite ? _scrollRatio.clamp(0.0, 1.0).toDouble() : 0.0;
    final ratioBucket = (safeRatio * 1000).round();
    final albumId = 'novel:${widget.novelId}';
    final dedupeKey = '$albumId|$_chapterId|$pageIndex|$totalPages|$_novelTitle|$chapterTitle|$coverUrl|$ratioBucket';
    if (dedupeKey == _lastSavedHistoryKey) return;
    _lastSavedHistoryKey = dedupeKey;

    final rec = HistoryRecord(
      albumId: albumId,
      photoId: _chapterId,
      source: 'online',
      title: _novelTitle,
      chapterTitle: chapterTitle,
      coverUrl: coverUrl,
      pageIndex: pageIndex,
      totalPages: totalPages,
      scrollRatio: safeRatio,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    if (deferred) {
      Future.microtask(() => _hybridCtrl.recordReading(rec));
    } else {
      _hybridCtrl.recordReading(rec);
    }
  }

  final FocusNode _keyboardFocusNode = FocusNode(debugLabel: 'novel_reader');

  @override
  void dispose() {
    _scrollSaveTimer?.cancel();
    _scrollCtrl.removeListener(_onScrollChanged);
    _saveReadingProgress(deferred: true);
    _hudUnmountTimer?.cancel();
    _bannerTimer?.cancel();
    _scrollCtrl.dispose();
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(
    FocusNode node,
    KeyEvent event,
    NovelChapterMetaModel? prevChap,
    NovelChapterMetaModel? nextChap,
  ) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (isDesktopPlatform && DesktopWindowService.instance.fullScreenNotifier.value) {
        unawaited(DesktopWindowService.instance.exitFullScreenIfNeeded());
      } else {
        Navigator.of(context).maybePop();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f11 && isDesktopPlatform) {
      unawaited(DesktopWindowService.instance.toggleFullScreen());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyH) {
      _toggleHud();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft && prevChap != null) {
      _switchChapter(prevChap);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight && nextChap != null) {
      _switchChapter(nextChap);
      return KeyEventResult.handled;
    }
    if (_scrollCtrl.hasClients) {
      final viewport = _scrollCtrl.position.viewportDimension;
      double? delta;
      if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.keyS) {
        delta = 140;
      } else if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.keyW) {
        delta = -140;
      } else if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.pageDown) {
        delta = viewport * 0.82;
      } else if (key == LogicalKeyboardKey.pageUp) {
        delta = -viewport * 0.82;
      }
      if (delta != null) {
        final target = (_scrollCtrl.offset + delta)
            .clamp(0.0, _scrollCtrl.position.maxScrollExtent);
        unawaited(
          _scrollCtrl.animateTo(
            target,
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
          ),
        );
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _showModeBanner(String message) {
    _bannerTimer?.cancel();
    setState(() => _modeBanner = message);
    _bannerTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _modeBanner = null);
    });
  }

  void _toggleHud() {
    _hudUnmountTimer?.cancel();
    final next = !_hudVisible;
    if (next) {
      setState(() {
        _hudMounted = true;
        _hudVisible = true;
      });
    } else {
      setState(() => _hudVisible = false);
      _hudUnmountTimer = Timer(const Duration(milliseconds: 460), () {
        if (mounted && !_hudVisible) {
          setState(() => _hudMounted = false);
        }
      });
    }
  }

  Future<void> _loadNovelMeta() async {
    final adapter = widget.adapter;
    if (adapter != null) {
      if (_chapters.isEmpty) {
        try {
          final chapters = await adapter.loadChapters();
          if (mounted) {
            setState(() {
              _chapters = chapters;
              _metaLoaded = true;
            });
          }
        } catch (_) {}
      } else {
        _metaLoaded = true;
      }
      return;
    }
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final detail = await src.getNovelDetail(widget.novelId);
      if (!mounted) return;
      setState(() {
        if (_chapters.isEmpty && detail.chapters.isNotEmpty) {
          _chapters = detail.chapters;
        }
        if (_novelTitle.isEmpty && detail.name.isNotEmpty) {
          _novelTitle = detail.name;
        }
        if (_coverUrl.isEmpty && detail.coverUrl.isNotEmpty) {
          _coverUrl = detail.coverUrl;
        }
        if (_author.isEmpty && detail.author.isNotEmpty) {
          _author = detail.author;
        }
        if (_tags.isEmpty && detail.tags.isNotEmpty) {
          _tags = detail.tags;
        }
        _isFavorite ??= detail.isFavorite;
        _metaLoaded = true;
      });
      if (_chapter != null) {
        _saveReadingProgress();
      }
    } catch (_) {
      // 元数据拉取失败时保留原有历史，避免以 pageIndex=0/totalPages=0 覆盖
    }
  }

  Future<void> _loadLocalShelfStatus() async {
    if (widget.adapter != null && !widget.adapter!.supportsLocalShelf) return;
    try {
      final ids = await ref.read(hybridControllerProvider.notifier).listAlbumShelves('novel:${widget.novelId}');
      if (mounted) setState(() => _localShelfIds = ids);
    } catch (_) {}
  }

  Future<void> _toggleCloudFavorite() async {
    if (_favBusy) return;
    final i18n = ref.read(appI18nProvider);
    setState(() => _favBusy = true);
    try {
      final res = await toggleNovelCloudFavorite(
        context,
        ref,
        novelId: widget.novelId,
        currentIsFavorite: _isFavorite,
      );
      if (!mounted || res.cancelled) return;
      setState(() => _isFavorite = res.isFavorite);
      if (res.message.isNotEmpty) {
        _showModeBanner(res.message);
      }
    } catch (_) {
      if (mounted) _showModeBanner(i18n.s.favOpFailed);
    } finally {
      if (mounted) setState(() => _favBusy = false);
    }
  }

  Future<void> _toggleLocalFavorite() async {
    if (_localFavBusy) return;
    final i18n = ref.read(appI18nProvider);
    final ctrl = ref.read(hybridControllerProvider.notifier);
    setState(() => _localFavBusy = true);
    try {
      final res = await ctrl.toggleDefaultLocalFavorite(
        albumId: 'novel:${widget.novelId}',
        title: _novelTitle.isNotEmpty ? _novelTitle : 'Novel ${widget.novelId}',
        author: _author,
        coverUrl: sanitizeNovelShelfCoverUrl(_coverUrl),
        tags: _tags,
        defaultShelfName: i18n.s.defaultLocalFavShelfName,
      );
      if (!mounted) return;
      setState(() => _localShelfIds = res.shelfIds);
      if (res.added) {
        _showModeBanner(i18n.s.localFavAddedHint);
      } else if (res.shelfIds.isEmpty) {
        _showModeBanner(i18n.s.localFavRemovedHint);
      } else {
        _showModeBanner(i18n.fmt(i18n.s.localFavRemovedStillInOthersTpl, {'count': res.shelfIds.length}));
      }
    } catch (_) {
      if (mounted) _showModeBanner(i18n.s.favOpFailed);
    } finally {
      if (mounted) setState(() => _localFavBusy = false);
    }
  }

  Future<void> _openLocalShelfPicker() async {
    final updated = await showLocalShelfPickerSheet(
      context: context,
      ref: ref,
      albumId: 'novel:${widget.novelId}',
      title: _novelTitle.isNotEmpty ? _novelTitle : 'Novel ${widget.novelId}',
      author: _author,
      coverUrl: sanitizeNovelShelfCoverUrl(_coverUrl),
      tags: _tags,
      onShelfIdsChanged: (ids) {
        if (mounted) setState(() => _localShelfIds = ids);
      },
    );
    if (mounted && updated != null) setState(() => _localShelfIds = updated);
  }

  Future<void> _load({bool resetScroll = false}) async {
    final targetId = _chapterId;
    final cached = _chapterCache[targetId];
    if (cached != null) {
      setState(() {
        _chapter = cached;
        _loading = false;
        _error = null;
      });
      if (resetScroll && _scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(0);
      }
      if (_pendingRestoreRatio != null) {
        _scheduleScrollRestore();
      } else {
        _saveReadingProgress();
      }
      return;
    }

    final seq = ++_reqSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    if (resetScroll && _scrollCtrl.hasClients) {
      _scrollCtrl.jumpTo(0);
    }
    try {
      // 统一拉取原文 (lang='0')，避免 JM 服务端 lang=1 转简产生「招唿」等错字，
      // 再由本地 OpenCC 双向完整词库实时转换。
      final adapter = widget.adapter;
      final res = adapter != null
          ? await adapter.loadChapter(targetId)
          : await ref.read(hybridControllerProvider.notifier).activeSource.getNovelChapter(targetId, lang: '0');
      if (mounted && seq == _reqSeq) {
        _chapterCache[targetId] = res;
        setState(() {
          _chapter = res;
          _loading = false;
        });
        if (_pendingRestoreRatio != null) {
          _scheduleScrollRestore();
        } else {
          _saveReadingProgress();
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

  void _switchChapter(NovelChapterMetaModel target) {
    if (target.ncid == _chapterId) return;
    _scrollSaveTimer?.cancel();
    _pendingRestoreRatio = null;
    _scrollRatio = 0.0;
    _lastSavedHistoryKey = '';
    setState(() {
      _chapterId = target.ncid;
      _chapter = null;
    });
    _load(resetScroll: true);
  }

  void _toggleScriptVariant() {
    final i18n = ref.read(appI18nProvider);
    final next = !_useSimplified;
    if (next) {
      OpenCcManager.instance.ensureInitialized();
    } else {
      OpenCcManager.instance.ensureTraditionalInitialized();
    }
    setState(() => _useSimplified = next);
    _showModeBanner(next ? i18n.s.novelSwitchedSimp : i18n.s.novelSwitchedTrad);
  }

  String _formatText(String raw) {
    if (raw.isEmpty) return raw;
    final cleaned = (raw.contains('<') || raw.contains('&')) ? cleanCommentHtml(raw) : raw;
    if (_useSimplified) {
      return OpenCcManager.instance.convert(cleaned);
    }
    return OpenCcManager.instance.convertToTraditional(cleaned);
  }

  void _openToc() {
    final i18n = ref.read(appI18nProvider);
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
        child: LiquidGlassSurface(
          variant: LiquidGlassVariant.tinted,
          borderRadius: LiquidTokens.radiusSheet,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.65,
              child: Column(
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: LiquidTokens.separator(ctx),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        i18n.fmt(i18n.s.novelChaptersCountTpl, {'count': _chapters.length}),
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                      CupertinoButton(
                        padding: EdgeInsets.zero,
                        onPressed: () => Navigator.pop(ctx),
                        child: Text(i18n.s.done),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: ListView.builder(
                      itemCount: _chapters.length,
                      itemBuilder: (c, idx) {
                        final ch = _chapters[idx];
                        final active = ch.ncid == _chapterId;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          decoration: BoxDecoration(
                            color: active ? LiquidTokens.accentSoft(c) : LiquidTokens.solid(c),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: active
                                  ? LiquidTokens.accentStrong(c).withValues(alpha: 0.35)
                                  : LiquidTokens.separator(c),
                              width: 0.7,
                            ),
                          ),
                          child: CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                            alignment: Alignment.centerLeft,
                            onPressed: () {
                              Navigator.pop(ctx);
                              _switchChapter(ch);
                            },
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _formatText(ch.title),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                                      color: active ? LiquidTokens.accentStrong(c) : LiquidTokens.ink(c),
                                    ),
                                  ),
                                ),
                                if (active)
                                  Icon(
                                    CupertinoIcons.checkmark_alt,
                                    size: 16,
                                    color: LiquidTokens.accentStrong(c),
                                  ),
                              ],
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
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<ReaderBackdropMode>(
      hybridControllerProvider.select((s) => s.settings.novelReaderBackdrop),
      (_, next) {
        if (!_themeEdited && mounted) {
          final nextIdx = _themeIdxForMode(next);
          if (nextIdx != _themeIdx) {
            setState(() => _themeIdx = nextIdx);
          }
        }
      },
    );
    final i18n = ref.watch(appI18nProvider);
    final mq = MediaQuery.of(context);
    final topPad = mq.padding.top;
    final bottomPad = mq.padding.bottom;

    final bg = _bgColors[_themeIdx];
    final fg = _fgColors[_themeIdx];
    final isDarkScene = _themeIdx != 0;
    final hudFg = isDarkScene ? CupertinoColors.white : LiquidTokens.lightInk;
    final hudSubFg = isDarkScene
        ? CupertinoColors.white.withValues(alpha: 0.72)
        : LiquidTokens.lightInk.withValues(alpha: 0.65);
    final hudPillBg = isDarkScene
        ? CupertinoColors.white.withValues(alpha: 0.14)
        : LiquidTokens.lightInk.withValues(alpha: 0.08);

    final currentIdx = _chapters.indexWhere((c) => c.ncid == _chapterId);
    final currentMeta = currentIdx >= 0 ? _chapters[currentIdx] : null;
    final prevChap = currentIdx > 0 ? _chapters[currentIdx - 1] : null;
    final nextChap = (currentIdx >= 0 && currentIdx < _chapters.length - 1) ? _chapters[currentIdx + 1] : null;

    final rawChapterTitle = (_chapter?.title.isNotEmpty == true)
        ? _chapter!.title
        : (_chapter?.name.isNotEmpty == true ? _chapter!.name : (currentMeta?.title ?? ''));
    final displayChapterTitle = _formatText(rawChapterTitle);
    final displayNovelTitle = _formatText(_novelTitle);

    final horizontalPad = mq.size.width > 820
        ? math.max(20.0, (mq.size.width - 780.0) * 0.5)
        : 20.0;

    return CupertinoPageScaffold(
      backgroundColor: bg,
      child: Focus(
        focusNode: _keyboardFocusNode,
        autofocus: true,
        onKeyEvent: (node, event) => _handleKeyEvent(node, event, prevChap, nextChap),
        child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _toggleHud,
              child: _loading
                  ? Center(child: CupertinoActivityIndicator(color: fg))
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
                                  onPressed: () => _load(),
                                  child: Text(i18n.s.retry),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView(
                          controller: _scrollCtrl,
                          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                          padding: EdgeInsets.fromLTRB(
                            horizontalPad,
                            topPad + 76,
                            horizontalPad,
                            (bottomPad > 0 ? bottomPad : 14) + 132,
                          ),
                          children: [
                            if (displayChapterTitle.isNotEmpty) ...[
                              Text(
                                displayChapterTitle,
                                style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: fg),
                              ),
                              if ((_chapter?.adddt ?? '').isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(
                                  _chapter!.adddt,
                                  style: TextStyle(fontSize: 12, color: fg.withValues(alpha: 0.55)),
                                ),
                              ],
                              const SizedBox(height: 18),
                            ],
                            if ((_chapter?.paragraphs ?? const []).isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 36),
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
                                    '　　${_formatText(p)}',
                                    style: TextStyle(fontSize: _fontSize, height: 1.85, color: fg),
                                  ),
                                ),
                            if (_chapters.isNotEmpty) ...[
                              const SizedBox(height: 22),
                              Row(
                                children: [
                                  Expanded(
                                    child: LiquidSpringControl(
                                      onTap: prevChap != null ? () => _switchChapter(prevChap) : null,
                                      child: Opacity(
                                        opacity: prevChap != null ? 1.0 : 0.38,
                                        child: Container(
                                          height: 44,
                                          alignment: Alignment.center,
                                          padding: const EdgeInsets.symmetric(horizontal: 12),
                                          decoration: BoxDecoration(
                                            color: fg.withValues(alpha: 0.08),
                                            borderRadius: BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            i18n.s.novelPrevChapter,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: fg,
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: LiquidSpringControl(
                                      onTap: nextChap != null ? () => _switchChapter(nextChap) : null,
                                      child: Opacity(
                                        opacity: nextChap != null ? 1.0 : 0.38,
                                        child: Container(
                                          height: 44,
                                          alignment: Alignment.center,
                                          padding: const EdgeInsets.symmetric(horizontal: 12),
                                          decoration: BoxDecoration(
                                            color: nextChap != null
                                                ? LiquidTokens.accentSoft(context)
                                                : fg.withValues(alpha: 0.08),
                                            borderRadius: BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            nextChap != null
                                                ? '${i18n.s.novelNextChapter} · ${_formatText(nextChap.title)}'
                                                : i18n.s.novelNextChapter,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: nextChap != null ? LiquidTokens.accentStrong(context) : fg,
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
            ),
          ),

          // 顶部操作反馈横幅
          if (_modeBanner != null)
            Positioned(
              top: topPad + (_hudVisible ? 68 : 14),
              left: 24,
              right: 24,
              child: IgnorePointer(
                child: Center(
                  child: LiquidGlassSurface(
                    variant: LiquidGlassVariant.tinted,
                    onDarkScene: true,
                    borderRadius: 999,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                    child: Text(
                      _modeBanner!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: LiquidTokens.lightIce,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // 顶部悬浮液态玻璃胶囊 HUD
          if (_hudMounted)
            Positioned(
              top: topPad + 10,
              left: 14,
              right: 14,
              child: IgnorePointer(
                ignoring: !_hudVisible,
                child: AnimatedSlide(
                  offset: _hudVisible ? Offset.zero : const Offset(0, -1.6),
                  duration: LiquidTokens.releaseDuration,
                  curve: const Cubic(0.26, 1.32, 0.52, 1.0),
                  child: AnimatedOpacity(
                    opacity: _hudVisible ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 220),
                    child: LiquidGlassSurface(
                      variant: LiquidGlassVariant.clear,
                      onDarkScene: isDarkScene,
                      blurSigma: 8,
                      borderRadius: 999,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      child: Row(
                        children: [
                          LiquidSpringControl(
                            onTap: () => Navigator.of(context).maybePop(),
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(color: hudPillBg, shape: BoxShape.circle),
                              child: Icon(CupertinoIcons.back, size: 18, color: hudFg),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  displayNovelTitle.isNotEmpty ? displayNovelTitle : displayChapterTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: hudFg,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (displayChapterTitle.isNotEmpty && displayNovelTitle.isNotEmpty)
                                  Text(
                                    displayChapterTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: hudSubFg, fontSize: 11),
                                  ),
                              ],
                            ),
                          ),
                          if (_chapters.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            LiquidSpringControl(
                              onTap: _openToc,
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(color: hudPillBg, shape: BoxShape.circle),
                                child: Icon(CupertinoIcons.list_bullet, size: 17, color: hudFg),
                              ),
                            ),
                          ],
                          const SizedBox(width: 6),
                          LiquidSpringControl(
                            onTap: _toggleScriptVariant,
                            child: Container(
                              width: 34,
                              height: 34,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(color: hudPillBg, shape: BoxShape.circle),
                              child: Text(
                                _useSimplified ? i18n.s.novelLangSimpShort : i18n.s.novelLangTradShort,
                                style: TextStyle(
                                  color: hudFg,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                          if (widget.adapter == null || widget.adapter!.supportsCloudFavorite) ...[
                            const SizedBox(width: 6),
                            LiquidSpringControl(
                              onTap: _favBusy ? null : _toggleCloudFavorite,
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: _isFavorite == true
                                      ? CupertinoColors.systemPink.withValues(alpha: 0.22)
                                      : hudPillBg,
                                  shape: BoxShape.circle,
                                ),
                                child: _favBusy
                                    ? const Center(child: CupertinoActivityIndicator(radius: 7))
                                    : Icon(
                                        _isFavorite == true ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                                        size: 16,
                                        color: _isFavorite == true ? CupertinoColors.systemPink : hudFg,
                                      ),
                              ),
                            ),
                          ],
                          if (widget.adapter == null || widget.adapter!.supportsLocalShelf) ...[
                            const SizedBox(width: 6),
                            GestureDetector(
                              onLongPress: _openLocalShelfPicker,
                              child: LiquidSpringControl(
                                onTap: _localFavBusy ? null : _toggleLocalFavorite,
                                child: Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                    color: _localShelfIds.isNotEmpty
                                        ? const Color(0xFFFBBF24).withValues(alpha: 0.24)
                                        : hudPillBg,
                                    shape: BoxShape.circle,
                                  ),
                                  child: _localFavBusy
                                      ? const Center(child: CupertinoActivityIndicator(radius: 7))
                                      : Icon(
                                          _localShelfIds.isNotEmpty ? CupertinoIcons.star_fill : CupertinoIcons.star,
                                          size: 16,
                                          color: _localShelfIds.isNotEmpty ? const Color(0xFFFBBF24) : hudFg,
                                        ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // 底部悬浮液态玻璃胶囊 HUD
          if (_hudMounted)
            Positioned(
              left: 14,
              right: 14,
              bottom: bottomPad > 0 ? bottomPad + 8 : 14,
              child: IgnorePointer(
                ignoring: !_hudVisible,
                child: AnimatedSlide(
                  offset: _hudVisible ? Offset.zero : const Offset(0, 1.6),
                  duration: LiquidTokens.releaseDuration,
                  curve: const Cubic(0.26, 1.32, 0.52, 1.0),
                  child: AnimatedOpacity(
                    opacity: _hudVisible ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 220),
                    child: LiquidGlassSurface(
                      variant: LiquidGlassVariant.clear,
                      onDarkScene: isDarkScene,
                      blurSigma: 8,
                      borderRadius: LiquidTokens.radiusSheet,
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_chapters.isNotEmpty) ...[
                            Row(
                              children: [
                                Expanded(
                                  child: LiquidSpringControl(
                                    onTap: prevChap != null ? () => _switchChapter(prevChap) : null,
                                    child: Opacity(
                                      opacity: prevChap != null ? 1.0 : 0.38,
                                      child: Container(
                                        height: 36,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: hudPillBg,
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          i18n.s.readerPrevChapterBtn,
                                          style: TextStyle(
                                            color: hudFg,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                LiquidSpringControl(
                                  onTap: _openToc,
                                  child: Container(
                                    height: 36,
                                    padding: const EdgeInsets.symmetric(horizontal: 16),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: isDarkScene
                                          ? CupertinoColors.white.withValues(alpha: 0.18)
                                          : LiquidTokens.accentSoft(context),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      i18n.fmt(i18n.s.readerTocBtnTpl, {'count': _chapters.length}),
                                      style: TextStyle(
                                        color: isDarkScene ? LiquidTokens.lightIce : LiquidTokens.accentStrong(context),
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: LiquidSpringControl(
                                    onTap: nextChap != null ? () => _switchChapter(nextChap) : null,
                                    child: Opacity(
                                      opacity: nextChap != null ? 1.0 : 0.38,
                                      child: Container(
                                        height: 36,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: hudPillBg,
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          i18n.s.readerNextChapterBtn,
                                          style: TextStyle(
                                            color: hudFg,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                          ],
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                decoration: BoxDecoration(
                                  color: hudPillBg,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    CupertinoButton(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                      minimumSize: const Size(32, 30),
                                      onPressed: () => setState(() => _fontSize = (_fontSize - 1).clamp(13, 26)),
                                      child: Text(
                                        'A-',
                                        style: TextStyle(color: hudFg, fontSize: 13.5, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                    SizedBox(
                                      width: 26,
                                      child: Text(
                                        '${_fontSize.round()}',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: hudFg,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    CupertinoButton(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                      minimumSize: const Size(32, 30),
                                      onPressed: () => setState(() => _fontSize = (_fontSize + 1).clamp(13, 26)),
                                      child: Text(
                                        'A+',
                                        style: TextStyle(color: hudFg, fontSize: 13.5, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Row(
                                children: [
                                  for (var i = 0; i < _bgColors.length; i++)
                                    GestureDetector(
                                      onTap: () {
                                        _themeEdited = true;
                                        setState(() => _themeIdx = i);
                                        unawaited(_hybridCtrl.setNovelReaderBackdrop(_themeModes[i]));
                                      },
                                      child: Container(
                                        width: 26,
                                        height: 26,
                                        margin: const EdgeInsets.only(left: 8),
                                        decoration: BoxDecoration(
                                          color: _bgColors[i],
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: _themeIdx == i
                                                ? LiquidTokens.accentStrong(context)
                                                : hudFg.withValues(alpha: 0.35),
                                            width: _themeIdx == i ? 2.4 : 1,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      ),
    );
  }
}
