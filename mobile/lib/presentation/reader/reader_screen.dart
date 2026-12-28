import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/desktop/desktop_window_service.dart';
import '../../core/i18n/app_i18n.dart';
import '../../core/network/jm_image_decoder.dart';
import '../../core/network/jm_skia_image_provider.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/storage/media_disk_cache.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import 'comic_reader_adapter.dart';

class VerticalPageExtent {
  final int index;
  final double top;
  final double bottom;

  const VerticalPageExtent({
    required this.index,
    required this.top,
    required this.bottom,
  });

  double get height => bottom - top;
}

/// Resolves the active vertical page index from currently mounted viewport item bounds
/// instead of extrapolating against dynamic `maxScrollExtent`.
int resolveVerticalCurrentPage({
  required List<VerticalPageExtent> visibleExtents,
  required double viewportHeight,
  required double scrollOffset,
  required double maxScrollExtent,
  required int itemCount,
  int fallbackPage = 0,
}) {
  if (itemCount <= 0) return 0;
  if (visibleExtents.isEmpty) {
    return fallbackPage.clamp(0, itemCount - 1);
  }
  final sorted = List<VerticalPageExtent>.from(visibleExtents)
    ..sort((a, b) => a.index.compareTo(b.index));

  if (scrollOffset <= 1.0) {
    return sorted.first.index.clamp(0, itemCount - 1);
  }
  if (maxScrollExtent > 0 && scrollOffset >= maxScrollExtent - 2.0) {
    for (var i = sorted.length - 1; i >= 0; i--) {
      final item = sorted[i];
      if (item.bottom > 0 && item.top < viewportHeight) {
        return item.index.clamp(0, itemCount - 1);
      }
    }
  }

  final anchorY = viewportHeight * 0.35;
  for (final item in sorted) {
    if (item.top <= anchorY && item.bottom >= anchorY) {
      return item.index.clamp(0, itemCount - 1);
    }
  }

  VerticalPageExtent? best;
  var bestOverlap = -1.0;
  var bestDist = double.infinity;
  for (final item in sorted) {
    final overlapTop = math.max(0.0, item.top);
    final overlapBottom = math.min(viewportHeight, item.bottom);
    final overlap = overlapBottom - overlapTop;
    if (overlap > 0) {
      final mid = (item.top + item.bottom) * 0.5;
      final dist = (mid - anchorY).abs();
      if (overlap > bestOverlap + 1.0 ||
          ((overlap - bestOverlap).abs() <= 1.0 && dist < bestDist)) {
        best = item;
        bestOverlap = overlap;
        bestDist = dist;
      }
    }
  }
  if (best != null) {
    return best.index.clamp(0, itemCount - 1);
  }

  var nearest = sorted.first;
  var nearestDist = double.infinity;
  for (final item in sorted) {
    final dist = item.bottom < 0
        ? -item.bottom
        : (item.top > viewportHeight ? item.top - viewportHeight : 0.0);
    if (dist < nearestDist) {
      nearestDist = dist;
      nearest = item;
    }
  }
  return nearest.index.clamp(0, itemCount - 1);
}

class _QueuedWaiter {
  final String key;
  int priority;
  int distance;
  final int seq;
  final Completer<void> completer = Completer<void>();

  _QueuedWaiter({
    required this.key,
    required this.priority,
    required this.distance,
    required this.seq,
  });
}

class PriorityFetchGate {
  final int maxConcurrent;
  int _active = 0;
  int _seqCounter = 0;
  final List<_QueuedWaiter> _waiters = [];

  PriorityFetchGate(int maxConcurrent) : maxConcurrent = math.max(1, maxConcurrent);

  void boost(String key, {int priority = 0, int distance = 0}) {
    for (final w in _waiters) {
      if (w.key == key) {
        if (priority < w.priority || (priority == w.priority && distance < w.distance)) {
          w.priority = priority;
          w.distance = distance;
        }
      }
    }
  }

  _QueuedWaiter _popBestWaiter() {
    var bestIdx = 0;
    for (var i = 1; i < _waiters.length; i++) {
      final a = _waiters[i];
      final b = _waiters[bestIdx];
      if (a.priority < b.priority ||
          (a.priority == b.priority &&
              (a.distance < b.distance || (a.distance == b.distance && a.seq < b.seq)))) {
        bestIdx = i;
      }
    }
    return _waiters.removeAt(bestIdx);
  }

  Future<T> run<T>({
    required String key,
    required int priority,
    int distance = 0,
    required Future<T> Function() task,
  }) async {
    if (_active >= maxConcurrent) {
      final w = _QueuedWaiter(
        key: key,
        priority: priority,
        distance: distance,
        seq: _seqCounter++,
      );
      _waiters.add(w);
      await w.completer.future;
    } else {
      // Reserve slot synchronously before awaiting so queued waiters cannot be bypassed.
      _active++;
    }
    try {
      return await task();
    } finally {
      if (_waiters.isNotEmpty) {
        // Hand the active slot directly to the next waiter without dipping _active.
        _popBestWaiter().completer.complete();
      } else {
        _active--;
      }
    }
  }
}

class _CachedPageBytes {
  final Uint8List bytes;
  final String pid;
  final int listIndex;
  final int scrambleNum;

  const _CachedPageBytes(
    this.bytes,
    this.pid,
    this.listIndex, {
    this.scrambleNum = 0,
  });
}

class _InFlightBytesLoad {
  late final Future<Uint8List> future;
  bool isForeground;

  _InFlightBytesLoad({required this.isForeground});
}

class _InFlightDecodeLoad {
  late final Future<ImageProvider?> future;
  bool isForeground;
  final List<bool Function()> activeChecks = [];

  _InFlightDecodeLoad({required this.isForeground});

  bool get hasActiveConsumer => activeChecks.any((check) => check());
}

class _WarmImageEntry {
  final ImageProvider provider;
  final Object cacheKey;

  const _WarmImageEntry(this.provider, this.cacheKey);
}

/// Resolves comic stage content width and symmetric horizontal inset so that
/// wide/desktop viewports in vertical mode frame roughly one full manga page
/// vertically instead of stretching it across the entire widescreen monitor.
({double contentWidth, double horizontalInset}) resolveReaderStageLayout({
  required double stageWidth,
  required double stageHeight,
  required bool isDesktop,
  required MobileReaderMode mode,
  required int portraitInsetPct,
  required int landscapeInsetPct,
}) {
  final isLandscape = stageWidth > stageHeight;
  final insetPct = (isLandscape ? landscapeInsetPct : portraitInsetPct).clamp(0, 35);
  if (mode == MobileReaderMode.vertical &&
      (isDesktop || isLandscape) &&
      stageWidth >= 680 &&
      stageHeight > 0) {
    final autoMaxWidth = (stageHeight * 0.68).clamp(420.0, 920.0);
    final baseWidth = math.min(stageWidth, autoMaxWidth);
    final scale = (1.0 - (insetPct / 100.0) * 2.0).clamp(0.30, 1.0);
    final contentWidth = math.max(240.0, baseWidth * scale);
    final horizontalInset = math.max(0.0, (stageWidth - contentWidth) / 2.0);
    return (contentWidth: contentWidth, horizontalInset: horizontalInset);
  }
  final horizontalInset = (stageWidth * (insetPct / 100.0)).clamp(0.0, stageWidth * 0.35);
  final contentWidth = math.max(120.0, stageWidth - horizontalInset * 2);
  return (contentWidth: contentWidth, horizontalInset: horizontalInset);
}

/// Computes a boundary-clamped zoom matrix for double-tap zoom so the image
/// never drifts outside the viewport edges after zooming.
Matrix4 computeDoubleTapZoomMatrix({
  required Offset focalPoint,
  required double viewportWidth,
  required double viewportHeight,
  double scale = 2.0,
}) {
  if (scale <= 1.0 || viewportWidth <= 0 || viewportHeight <= 0) {
    return Matrix4.identity();
  }
  final tx = (focalPoint.dx * (1.0 - scale))
      .clamp(viewportWidth * (1.0 - scale), 0.0);
  final ty = (focalPoint.dy * (1.0 - scale))
      .clamp(viewportHeight * (1.0 - scale), 0.0);
  final m = Matrix4.diagonal3Values(scale, scale, 1.0);
  m.setTranslationRaw(tx, ty, 0.0);
  return m;
}

class ReaderScreen extends ConsumerStatefulWidget {
  final String albumId;
  final String photoId;
  final String title;
  final String source;
  final String coverUrl;
  final int initialPage;
  final List<ComicEpisode> initialEpisodes;
  final ComicReaderAdapter? adapter;

  const ReaderScreen({
    super.key,
    required this.albumId,
    required this.photoId,
    required this.title,
    this.source = 'online',
    this.coverUrl = '',
    this.initialPage = 0,
    this.initialEpisodes = const [],
    this.adapter,
  });

  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends ConsumerState<ReaderScreen>
    with SingleTickerProviderStateMixin {
  static const int _maxMemCacheBytes = 140 * 1024 * 1024;
  static const int _maxPreDecodeAhead = 4;
  static const double _defaultVerticalAspectRatio = 0.72;

  final ScrollController _scrollCtrl = ScrollController();
  final GlobalKey _verticalListKey = GlobalKey();
  late PageController _pageCtrl;
  final TransformationController _verticalTransformCtrl = TransformationController();
  final FocusNode _keyboardFocusNode = FocusNode(debugLabel: 'comic_reader');
  DateTime? _lastWheelFlipAt;
  final ValueNotifier<int> _pagedZoomResetSignal = ValueNotifier<int>(0);
  bool _pagedZoomed = false;
  bool _verticalZoomed = false;
  Offset? _doubleTapLocalPos;
  final ValueNotifier<int> _pageNotifier = ValueNotifier<int>(0);
  final PriorityFetchGate _fetchGate = PriorityFetchGate(5);
  final PriorityFetchGate _decodeGate = PriorityFetchGate(4);
  CancelToken _chapterCancelToken = CancelToken();

  late String _photoId;
  List<ComicEpisode> _episodes = const [];
  List<ChapterImageItem> _images = const [];
  final Map<String, List<ChapterImageItem>> _chapterImagesCache = {};
  final Map<String, _CachedPageBytes> _memCache = {};
  int _memCacheBytes = 0;
  final Map<String, String> _localPathCache = {};
  final Map<String, Map<int, String>> _chapterOfflinePagesCache = {};
  final Map<String, Future<Map<int, String>>> _chapterOfflinePagesFutures = {};
  final Map<String, _InFlightBytesLoad> _inFlightBytes = {};
  final Map<String, _InFlightDecodeLoad> _inFlightDecodes = {};
  final Map<String, _WarmImageEntry> _warmProviders = {};
  final Set<ImageProvider> _trackedImageProviders = {};
  final Map<int, double> _pageAspectRatios = {};
  final Map<int, BuildContext> _verticalItemContexts = {};
  int _lastVerticalSyncAtMs = 0;
  double _lastVerticalSyncOffset = -9999.0;

  double _lastStageWidth = 390.0;
  int _lastVerticalCacheWidth = 1080;
  int _lastPagedCacheWidth = 1350;

  bool _loading = true;
  String? _loadError;
  bool _hudVisible = true;
  bool _hudMounted = true;
  Timer? _hudUnmountTimer;
  bool _epReverse = false;
  MobileReaderMode _mode = MobileReaderMode.vertical;
  int _currentPage = 0;
  Timer? _historyDebounce;
  bool _hasPendingHistory = false;
  bool _suppressVerticalScrollSync = false;
  bool _autoPlay = false;
  Timer? _autoTimer;
  Ticker? _autoScrollTicker;
  Duration? _lastAutoScrollElapsed;
  String? _modeBanner;
  Timer? _bannerTimer;
  late final HybridController _hybridCtrl;
  List<String> _localShelfIds = const [];
  bool _localFavBusy = false;

  @override
  void initState() {
    super.initState();
    _hybridCtrl = ref.read(hybridControllerProvider.notifier);
    _photoId = widget.photoId;
    _episodes = widget.initialEpisodes;
    _currentPage = widget.initialPage;
    _pageNotifier.value = widget.initialPage;
    _mode = ref.read(hybridControllerProvider).settings.readerMode;
    _pageCtrl = PageController(initialPage: widget.initialPage);
    _scrollCtrl.addListener(_onVerticalScroll);
    _verticalTransformCtrl.addListener(_onVerticalTransformChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncLayoutMetrics();
      _loadChapter();
      _loadLocalShelfStatus();
      if (_episodes.isEmpty) {
        _loadEpisodes();
      }
    });
  }

  Future<void> _loadLocalShelfStatus() async {
    if (widget.adapter != null && !widget.adapter!.supportsLocalShelf) return;
    try {
      final ids = await ref.read(hybridControllerProvider.notifier).listAlbumShelves(widget.albumId);
      if (mounted) setState(() => _localShelfIds = ids);
    } catch (_) {}
  }

  Future<void> _toggleLocalFavorite() async {
    if (_localFavBusy) return;
    final i18n = ref.read(appI18nProvider);
    final ctrl = ref.read(hybridControllerProvider.notifier);
    setState(() => _localFavBusy = true);
    try {
      final res = await ctrl.toggleDefaultLocalFavorite(
        albumId: widget.albumId,
        title: widget.title,
        coverUrl: widget.coverUrl,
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
    } catch (e) {
      if (mounted) {
        _showModeBanner(i18n.s.favOpFailed);
      }
    } finally {
      if (mounted) setState(() => _localFavBusy = false);
    }
  }

  Future<void> _openLocalShelfPicker() async {
    final updated = await showLocalShelfPickerSheet(
      context: context,
      ref: ref,
      albumId: widget.albumId,
      title: widget.title,
      coverUrl: widget.coverUrl,
      onShelfIdsChanged: (ids) {
        if (mounted) setState(() => _localShelfIds = ids);
      },
    );
    if (mounted && updated != null) setState(() => _localShelfIds = updated);
  }

  void _onVerticalTransformChanged() {
    final zoomed = _verticalTransformCtrl.value.getMaxScaleOnAxis() > 1.05;
    if (zoomed != _verticalZoomed && mounted) {
      setState(() => _verticalZoomed = zoomed);
    }
  }

  void _resetZoomControllers() {
    _pagedZoomResetSignal.value = _pagedZoomResetSignal.value + 1;
    if (_pagedZoomed && mounted) {
      setState(() => _pagedZoomed = false);
    }
    if (_verticalTransformCtrl.value != Matrix4.identity()) {
      _verticalTransformCtrl.value = Matrix4.identity();
    }
  }

  void _handleVerticalDoubleTap(double stageWidth, double stageHeight) {
    if (_mode != MobileReaderMode.vertical || _images.isEmpty || _loading) return;
    if (_verticalTransformCtrl.value.getMaxScaleOnAxis() > 1.05) {
      _verticalTransformCtrl.value = Matrix4.identity();
      return;
    }
    final pos = _doubleTapLocalPos ?? Offset(stageWidth / 2, stageHeight / 2);
    _verticalTransformCtrl.value = computeDoubleTapZoomMatrix(
      focalPoint: pos,
      viewportWidth: stageWidth,
      viewportHeight: stageHeight,
      scale: 2.0,
    );
  }

  void _syncLayoutMetrics() {
    if (!mounted) return;
    final mq = MediaQuery.maybeOf(context);
    if (mq == null) return;
    final settings = ref.read(hybridControllerProvider).settings;
    final rawWidth = mq.size.width > 0 ? mq.size.width : _lastStageWidth;
    final titleBarH =
        (isDesktopPlatform && !DesktopWindowService.instance.fullScreenNotifier.value)
            ? 44.0
            : 0.0;
    final rawHeight = math.max(0.0, mq.size.height - titleBarH);
    final stageLayout = resolveReaderStageLayout(
      stageWidth: rawWidth,
      stageHeight: rawHeight,
      isDesktop: isDesktopPlatform,
      mode: _mode,
      portraitInsetPct: settings.readerSideInsetPortrait,
      landscapeInsetPct: settings.readerSideInsetLandscape,
    );
    final contentWidth = stageLayout.contentWidth;
    _lastStageWidth = contentWidth;
    final dpr = mq.devicePixelRatio > 0 ? mq.devicePixelRatio : 2.5;
    _lastVerticalCacheWidth = (contentWidth * dpr).round().clamp(480, 1600);
    _lastPagedCacheWidth = (contentWidth * dpr * 1.25).round().clamp(720, 2048);
  }

  int _activeCacheWidth() =>
      _mode == MobileReaderMode.vertical ? _lastVerticalCacheWidth : _lastPagedCacheWidth;

  void _evictTrackedReaderImages() {
    for (final provider in _trackedImageProviders) {
      provider.evict().catchError((_) => false);
    }
    _trackedImageProviders.clear();
    _warmProviders.clear();
  }

  @override
  void dispose() {
    _historyDebounce?.cancel();
    _flushHistorySave(deferred: true);
    _autoTimer?.cancel();
    _autoScrollTicker?.stop();
    _autoScrollTicker?.dispose();
    _autoScrollTicker = null;
    _bannerTimer?.cancel();
    _hudUnmountTimer?.cancel();
    if (!_chapterCancelToken.isCancelled) {
      _chapterCancelToken.cancel('reader disposed');
    }
    _memCache.clear();
    _memCacheBytes = 0;
    _localPathCache.clear();
    _chapterOfflinePagesCache.clear();
    _chapterOfflinePagesFutures.clear();
    _inFlightBytes.clear();
    _inFlightDecodes.clear();
    _pageAspectRatios.clear();
    _verticalItemContexts.clear();
    _evictTrackedReaderImages();
    _scrollCtrl.removeListener(_onVerticalScroll);
    _verticalTransformCtrl.removeListener(_onVerticalTransformChanged);
    _verticalTransformCtrl.dispose();
    _pagedZoomResetSignal.dispose();
    _scrollCtrl.dispose();
    _pageCtrl.dispose();
    _pageNotifier.dispose();
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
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

    if (_mode == MobileReaderMode.vertical) {
      if (!_scrollCtrl.hasClients) return KeyEventResult.ignored;
      final viewport = _scrollCtrl.position.viewportDimension;
      double? delta;
      if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.keyS) {
        delta = 160;
      } else if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.keyW) {
        delta = -160;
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
      return KeyEventResult.ignored;
    }

    final settings = ref.read(hybridControllerProvider).settings;
    final isRtl = _mode == MobileReaderMode.singleRtl ||
        (_mode == MobileReaderMode.doublePage && settings.doublePageRtl);
    if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.keyA) {
      _stepPage(isRtl ? 1 : -1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.keyD) {
      _stepPage(isRtl ? -1 : 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.pageDown) {
      _stepPage(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp) {
      _stepPage(-1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _handlePointerSignal(PointerSignalEvent event, Size viewportSize) {
    if (event is! PointerScrollEvent) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    if (_mode == MobileReaderMode.vertical) {
      if (HardwareKeyboard.instance.isControlPressed) {
        _applyWheelZoom(_verticalTransformCtrl, event, viewportSize, maxScale: 3.5);
      }
      return;
    }
    if (HardwareKeyboard.instance.isControlPressed || _pagedZoomed) {
      return;
    }
    final now = DateTime.now();
    if (_lastWheelFlipAt != null &&
        now.difference(_lastWheelFlipAt!) < const Duration(milliseconds: 220)) {
      return;
    }
    _lastWheelFlipAt = now;
    _stepPage(dy > 0 ? 1 : -1);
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

  int get _currentEpisodeIndex => _episodes.indexWhere((e) => e.photoId == _photoId);
  ComicEpisode? get _currentEpisode =>
      _currentEpisodeIndex >= 0 ? _episodes[_currentEpisodeIndex] : null;
  ComicEpisode? get _prevEpisode =>
      _currentEpisodeIndex > 0 ? _episodes[_currentEpisodeIndex - 1] : null;
  ComicEpisode? get _nextEpisode =>
      (_currentEpisodeIndex >= 0 && _currentEpisodeIndex < _episodes.length - 1)
          ? _episodes[_currentEpisodeIndex + 1]
          : null;

  Future<void> _loadEpisodes() async {
    try {
      final adapter = widget.adapter;
      if (adapter != null) {
        final eps = await adapter.loadEpisodes();
        if (mounted && eps.isNotEmpty) {
          setState(() => _episodes = eps);
        }
        return;
      }
      final ctrl = ref.read(hybridControllerProvider.notifier);
      List<ComicEpisode> eps;
      if (widget.source == 'local') {
        eps = await ctrl.lanSource.getLocalEpisodes(widget.albumId);
      } else if (widget.source == 'offline') {
        eps = await ctrl.getOfflineEpisodes(widget.albumId);
        if (eps.isEmpty && RegExp(r'^\d+$').hasMatch(widget.albumId)) {
          eps = (await ctrl.activeSource.getAlbumDetail(widget.albumId)).episodes;
        }
      } else {
        eps = (await ctrl.activeSource.getAlbumDetail(widget.albumId)).episodes;
      }
      if (mounted && eps.isNotEmpty) {
        setState(() => _episodes = eps);
      }
    } catch (_) {}
  }

  List<VerticalPageExtent> _collectVerticalExtents(RenderBox listBox) {
    final extents = <VerticalPageExtent>[];
    for (final entry in _verticalItemContexts.entries) {
      final ctx = entry.value;
      if (!ctx.mounted) continue;
      final ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.attached || !ro.hasSize) continue;
      final top = ro.localToGlobal(Offset.zero, ancestor: listBox).dy;
      extents.add(
        VerticalPageExtent(
          index: entry.key,
          top: top,
          bottom: top + ro.size.height,
        ),
      );
    }
    return extents;
  }

  void _syncVerticalCurrentPage({bool force = false}) {
    if (_suppressVerticalScrollSync ||
        _mode != MobileReaderMode.vertical ||
        _images.isEmpty ||
        !_scrollCtrl.hasClients) {
      return;
    }
    final offset = _scrollCtrl.offset;
    final maxExtent = _scrollCtrl.position.maxScrollExtent;
    final atBoundary = offset <= 1.0 || (maxExtent > 0 && offset >= maxExtent - 2.0);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!force &&
        !atBoundary &&
        (offset - _lastVerticalSyncOffset).abs() < 32.0 &&
        (nowMs - _lastVerticalSyncAtMs) < 64) {
      return;
    }
    _lastVerticalSyncOffset = offset;
    _lastVerticalSyncAtMs = nowMs;

    final listBox = _verticalListKey.currentContext?.findRenderObject() as RenderBox?;
    if (listBox == null || !listBox.hasSize) return;
    final visible = _collectVerticalExtents(listBox);
    if (visible.isEmpty) return;
    final nextPage = resolveVerticalCurrentPage(
      visibleExtents: visible,
      viewportHeight: listBox.size.height,
      scrollOffset: offset,
      maxScrollExtent: maxExtent,
      itemCount: _images.length,
      fallbackPage: _currentPage,
    );
    if (nextPage != _currentPage) {
      _onPageChanged(nextPage);
    }
  }

  void _onVerticalScroll() => _syncVerticalCurrentPage();

  Future<List<ChapterImageItem>> _fetchChapterImageList(String targetPhotoId) async {
    final cached = _chapterImagesCache[targetPhotoId];
    if (cached != null && cached.isNotEmpty) return cached;
    final adapter = widget.adapter;
    if (adapter != null) {
      final list = await adapter.loadChapterImages(targetPhotoId);
      if (list.isNotEmpty) {
        _chapterImagesCache[targetPhotoId] = list;
      }
      return list;
    }
    final ctrl = ref.read(hybridControllerProvider.notifier);
    List<ChapterImageItem> list;
    if (widget.source == 'local') {
      try {
        list = await ctrl.lanSource.getLocalChapterImages(widget.albumId, targetPhotoId);
      } catch (_) {
        try {
          list = await ctrl.activeSource.getChapterImages(targetPhotoId);
        } catch (e) {
          final offlineList = await ctrl.listOfflineChapterImages(targetPhotoId);
          if (offlineList.isEmpty) rethrow;
          list = offlineList;
        }
      }
    } else if (widget.source == 'offline') {
      final offlineList = await ctrl.listOfflineChapterImages(targetPhotoId);
      if (offlineList.isNotEmpty) {
        list = offlineList;
      } else {
        list = await ctrl.activeSource.getChapterImages(targetPhotoId);
      }
    } else {
      try {
        list = await ctrl.activeSource.getChapterImages(targetPhotoId);
      } catch (e) {
        final offlineList = await ctrl.listOfflineChapterImages(targetPhotoId);
        if (offlineList.isEmpty) rethrow;
        list = offlineList;
      }
    }
    if (list.isNotEmpty) {
      _chapterImagesCache[targetPhotoId] = list;
    }
    return list;
  }

  Future<void> _loadChapter({String? targetPhotoId}) async {
    final pid = targetPhotoId ?? _photoId;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final list = await _fetchChapterImageList(pid);
      if (mounted && pid == _photoId) {
        if (list.isEmpty) {
          setState(() {
            _images = const [];
            _loading = false;
            _loadError = ref.read(appI18nProvider).s.readerNoImagesErr;
          });
          return;
        }
        final safePage = _currentPage.clamp(0, list.length - 1);
        _currentPage = safePage;
        _pageNotifier.value = safePage;
        setState(() {
          _images = list;
          _loading = false;
          _loadError = null;
        });
        _schedulePreload(safePage);
        // Record chapter entry immediately even if the user exits on page 1.
        _hasPendingHistory = true;
        _flushHistorySave();
        if (safePage > 0) {
          if (_mode == MobileReaderMode.vertical) {
            _suppressVerticalScrollSync = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _jumpToVerticalPage(safePage);
            });
          } else {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _pageCtrl.hasClients) {
                final targetIndex = _mode == MobileReaderMode.doublePage
                    ? _spreadIndexForPage(safePage, _computeDoubleSpreads(_hybridCtrl.currentState.settings))
                    : safePage;
                _pageCtrl.jumpToPage(targetIndex);
              }
            });
          }
        }
      }
    } catch (e) {
      if (mounted && pid == _photoId) {
        setState(() {
          _loading = false;
          _loadError = '$e'.replaceFirst('Exception: ', '');
        });
      }
    }
  }

  String _pageKey(String pid, int index) => '$pid|$index';

  String _decodeKey(String pid, int index, int? cacheWidth) => '$pid|$index|${cacheWidth ?? 0}';

  ImageProvider? _peekWarmProvider(String pid, int itemIndex, {int? cacheWidth}) {
    final key = _decodeKey(pid, itemIndex, cacheWidth);
    final entry = _warmProviders[key];
    if (entry == null) return null;
    if (PaintingBinding.instance.imageCache.containsKey(entry.cacheKey)) {
      return entry.provider;
    }
    _warmProviders.remove(key);
    return null;
  }

  int _evictionScore(_CachedPageBytes entry, int curPage, int preloadCount) {
    if (entry.pid != _photoId) {
      if (_nextEpisode?.photoId == entry.pid && curPage >= _images.length - 3) {
        return 10000 + entry.listIndex;
      }
      return 1000000;
    }
    if (entry.listIndex < curPage - 2) {
      return 500000 + (curPage - entry.listIndex);
    }
    if (entry.listIndex > curPage + preloadCount) {
      return 100000 + (entry.listIndex - curPage);
    }
    return (entry.listIndex - curPage).abs();
  }

  void _evictMemCacheIfNeeded() {
    final preloadCount = ref.read(hybridControllerProvider).settings.preloadCount;
    final maxCount = math.max(26, preloadCount + 8);
    if (_memCache.length <= maxCount && _memCacheBytes <= _maxMemCacheBytes) {
      return;
    }
    while ((_memCache.length > maxCount || _memCacheBytes > _maxMemCacheBytes) && _memCache.length > 1) {
      String? victimKey;
      var bestScore = -1;
      for (final e in _memCache.entries) {
        final score = _evictionScore(e.value, _currentPage, preloadCount);
        if (score > bestScore) {
          bestScore = score;
          victimKey = e.key;
        }
      }
      if (victimKey == null) break;
      final removed = _memCache.remove(victimKey);
      if (removed != null) {
        _memCacheBytes -= removed.bytes.lengthInBytes;
      }
    }
  }

  void _putMemCache(
    String key,
    Uint8List bytes,
    String pid,
    int listIndex, {
    int scrambleNum = 0,
  }) {
    final prev = _memCache.remove(key);
    if (prev != null) {
      _memCacheBytes -= prev.bytes.lengthInBytes;
    }
    _memCache[key] = _CachedPageBytes(bytes, pid, listIndex, scrambleNum: scrambleNum);
    _memCacheBytes += bytes.lengthInBytes;
    _evictMemCacheIfNeeded();
  }

  bool _isPageRelevant(String pid, int orderIdx) {
    if (pid == _photoId) {
      final preloadCount = ref.read(hybridControllerProvider).settings.preloadCount;
      return orderIdx >= _currentPage - 1 && orderIdx <= _currentPage + preloadCount + 1;
    }
    return _nextEpisode?.photoId == pid && _currentPage >= _images.length - 3;
  }

  Future<Map<int, String>> _getOfflineChapterPages(String pid) {
    final cached = _chapterOfflinePagesCache[pid];
    if (cached != null) return Future<Map<int, String>>.value(cached);
    final existing = _chapterOfflinePagesFutures[pid];
    if (existing != null) return existing;
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final future = ctrl.listCachedChapterPagePaths(pid).then((map) {
      _chapterOfflinePagesCache[pid] = map;
      return map;
    });
    _chapterOfflinePagesFutures[pid] = future;
    future.whenComplete(() {
      if (identical(_chapterOfflinePagesFutures[pid], future)) {
        _chapterOfflinePagesFutures.remove(pid);
      }
    });
    return future;
  }

  Future<String?> _resolveLocalFilePath(String pid, ChapterImageItem item, String pageKey) async {
    // External plugin adapters have untrusted chapter IDs that must never probe
    // JM's local offline directory.
    if (widget.adapter != null) return null;
    final cachedPath = _localPathCache[pageKey];
    if (cachedPath != null) {
      if (cachedPath.isEmpty) return null;
      if (await File(cachedPath).exists()) return cachedPath;
      _localPathCache.remove(pageKey);
    }

    final directPath = item.localPath;
    if (directPath != null && directPath.isNotEmpty) {
      if (await File(directPath).exists()) {
        _localPathCache[pageKey] = directPath;
        return directPath;
      }
    }

    final chapterMap = await _getOfflineChapterPages(pid);
    final mappedPath = chapterMap[item.index];
    if (mappedPath != null && mappedPath.isNotEmpty) {
      if (await File(mappedPath).exists()) {
        _localPathCache[pageKey] = mappedPath;
        return mappedPath;
      }
    }
    _localPathCache[pageKey] = '';
    return null;
  }

  String get _diskCacheBucket =>
      widget.adapter?.diskCacheBucketName() ?? MediaDiskCache.bucketPages;

  String _pageDiskCacheKey(String pid, ChapterImageItem item) {
    final adapter = widget.adapter;
    if (adapter != null) {
      return adapter.diskCacheKey(pid, item);
    }
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final mode = ctrl.activeSource.mode;
    final isLan = mode == ActiveMode.lanServer;
    final scrambleNum = isLan ? 0 : JmImageDecoder.getNumByUrl(item.scrambleId, item.url);
    return 'page|${mode.name}|$pid|${item.index}|s$scrambleNum';
  }

  int _expectedScrambleNum(ChapterImageItem item) {
    final adapter = widget.adapter;
    if (adapter != null) return adapter.expectedScrambleNum(item);
    final ctrl = ref.read(hybridControllerProvider.notifier);
    if (ctrl.activeSource.mode == ActiveMode.lanServer) return 0;
    return JmImageDecoder.getNumByUrl(item.scrambleId, item.url);
  }

  void _invalidatePageCaches(String pid, int itemIndex, int? cacheWidth, {ChapterImageItem? item}) {
    final pageKey = _pageKey(pid, itemIndex);
    final decodeKey = _decodeKey(pid, itemIndex, cacheWidth);
    final warm = _warmProviders.remove(decodeKey);
    if (warm != null) {
      _trackedImageProviders.remove(warm.provider);
      warm.provider.evict().catchError((_) => false);
    }
    final removedBytes = _memCache.remove(pageKey);
    if (removedBytes != null) {
      _memCacheBytes = math.max(0, _memCacheBytes - removedBytes.bytes.lengthInBytes);
    }
    _localPathCache.remove(pageKey);
    _chapterOfflinePagesCache.remove(pid);
    _chapterOfflinePagesFutures.remove(pid);
    if (item != null) {
      unawaited(MediaDiskCache.instance.invalidate(_diskCacheBucket, _pageDiskCacheKey(pid, item)));
    }
  }

  Future<Uint8List> _fetchRemoteBytes(
    String pid,
    ChapterImageItem item, {
    required int orderIdx,
    required bool foreground,
    required int distance,
  }) {
    final key = _pageKey(pid, item.index);
    final memHit = _memCache[key];
    if (memHit != null) {
      return Future.value(memHit.bytes);
    }
    final existing = _inFlightBytes[key];
    if (existing != null) {
      if (foreground && !existing.isForeground) {
        existing.isForeground = true;
        _fetchGate.boost(key, priority: 0, distance: 0);
      }
      return existing.future;
    }

    final token = _chapterCancelToken;
    // Construct inflight before _fetchGate.run so synchronous task execution never reads uninitialized late state.
    final inflight = _InFlightBytesLoad(isForeground: foreground);
    final future = _fetchGate.run(
      key: key,
      priority: foreground ? 0 : 1,
      distance: distance,
      task: () async {
        if (!mounted || token.isCancelled) {
          return Uint8List(0);
        }
        final memReHit = _memCache[key];
        if (memReHit != null) return memReHit.bytes;

        if (!inflight.isForeground && !_isPageRelevant(pid, orderIdx)) {
          return Uint8List(0);
        }

        final diskKey = _pageDiskCacheKey(pid, item);
        final diskHit = await MediaDiskCache.instance.getFile(_diskCacheBucket, diskKey);
        if (diskHit != null) {
          try {
            final diskBytes = await diskHit.readAsBytes();
            if (diskBytes.isNotEmpty) {
              final adapter = widget.adapter;
              final sNum = adapter != null
                  ? adapter.expectedScrambleNumForChapter(pid, item)
                  : _expectedScrambleNum(item);
              if (mounted && !token.isCancelled && (pid == _photoId || _nextEpisode?.photoId == pid)) {
                _putMemCache(key, diskBytes, pid, orderIdx, scrambleNum: sNum);
              }
              return diskBytes;
            }
          } catch (_) {
            unawaited(MediaDiskCache.instance.invalidate(_diskCacheBucket, diskKey));
          }
        }

        final adapter = widget.adapter;
        final ({Uint8List bytes, int scrambleNum}) raw;
        if (adapter != null) {
          raw = await adapter.fetchImageRaw(
            pid,
            item,
            cancelToken: token,
            foreground: inflight.isForeground,
          );
        } else {
          final ctrl = ref.read(hybridControllerProvider.notifier);
          final imgSource =
              (widget.source == 'local' && ctrl.currentState.hasLanSync)
                  ? ctrl.lanSource
                  : ctrl.activeSource;
          raw = await imgSource.fetchChapterImageRaw(
            item,
            cancelToken: token,
            foreground: inflight.isForeground,
          );
        }
        final bytes = raw.bytes;
        if (mounted &&
            !token.isCancelled &&
            bytes.isNotEmpty &&
            (pid == _photoId || _nextEpisode?.photoId == pid)) {
          _putMemCache(key, bytes, pid, orderIdx, scrambleNum: raw.scrambleNum);
          // Adapters (e.g. plugins) persist validated bytes directly under diskKey.
          if (adapter == null) {
            unawaited(MediaDiskCache.instance.putBytes(_diskCacheBucket, diskKey, bytes));
          }
        }
        return bytes;
      },
    );

    inflight.future = future;
    _inFlightBytes[key] = inflight;
    future.whenComplete(() {
      if (identical(_inFlightBytes[key], inflight)) {
        _inFlightBytes.remove(key);
      }
    });
    return future;
  }

  Future<void> _preDecodeAndRecordAspect(
    ImageProvider sizedProvider,
    ChapterImageItem item,
    String decodeKey,
  ) async {
    final cacheKey = await sizedProvider.obtainKey(ImageConfiguration.empty);
    if (!mounted || _chapterCancelToken.isCancelled) return;
    _trackedImageProviders.add(sizedProvider);

    final completer = Completer<ImageInfo?>();
    final stream = sizedProvider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo info, bool sync) {
        if (!completer.isCompleted) {
          completer.complete(info);
        } else {
          info.dispose();
        }
      },
      onError: (Object error, StackTrace? stack) {
        if (!completer.isCompleted) {
          completer.completeError(error, stack);
        }
      },
    );
    stream.addListener(listener);
    try {
      final info = await completer.future.timeout(const Duration(seconds: 15));
      if (info != null) {
        try {
          if (mounted && info.image.width > 0 && info.image.height > 0) {
            final ratio = info.image.width / info.image.height;
            if (ratio.isFinite && ratio > 0) {
              _pageAspectRatios[item.index] = ratio;
            }
          }
        } finally {
          info.dispose();
        }
      }
      if (mounted && !_chapterCancelToken.isCancelled) {
        _warmProviders[decodeKey] = _WarmImageEntry(sizedProvider, cacheKey);
      }
    } catch (_) {
      _trackedImageProviders.remove(sizedProvider);
      sizedProvider.evict().catchError((_) => false);
      rethrow;
    } finally {
      stream.removeListener(listener);
    }
  }

  Future<ImageProvider?> _loadPageImageProvider(
    String pid,
    ChapterImageItem item, {
    int? listIndex,
    int? cacheWidth,
    bool foreground = true,
    int distance = 0,
    bool Function()? isActive,
    bool forceRefresh = false,
  }) async {
    final orderIdx = listIndex ?? math.max(0, item.index - 1);
    final pageKey = _pageKey(pid, item.index);
    final decodeKey = _decodeKey(pid, item.index, cacheWidth);
    final token = _chapterCancelToken;

    if (forceRefresh) {
      _invalidatePageCaches(pid, item.index, cacheWidth, item: item);
    } else {
      final warm = _peekWarmProvider(pid, item.index, cacheWidth: cacheWidth);
      if (warm != null) {
        return warm;
      }

      final existingDecode = _inFlightDecodes[decodeKey];
      if (existingDecode != null) {
        if (isActive != null) {
          existingDecode.activeChecks.add(isActive);
        }
        if (foreground && !existingDecode.isForeground) {
          existingDecode.isForeground = true;
          _decodeGate.boost(decodeKey, priority: 0, distance: 0);
          _fetchGate.boost(pageKey, priority: 0, distance: 0);
        }
        final res = await existingDecode.future;
        if (res == null && (isActive?.call() ?? false) && mounted && !token.isCancelled) {
          return _loadPageImageProvider(
            pid,
            item,
            listIndex: listIndex,
            cacheWidth: cacheWidth,
            foreground: foreground,
            distance: distance,
            isActive: isActive,
          );
        }
        return res;
      }
    }

    final inflight = _InFlightDecodeLoad(isForeground: foreground);
    if (isActive != null) {
      inflight.activeChecks.add(isActive);
    }
    final future = () async {
      if (!mounted || token.isCancelled) return null;

      // For online pages, check local offline file and MediaDiskCache BEFORE entering the
      // network fetch gate so disk-cached pages never queue behind slow remote downloads.
      String? localPath = await _resolveLocalFilePath(pid, item, pageKey);
      File? diskCachedFile;
      Uint8List? remoteBytes;
      if (localPath == null) {
        remoteBytes = _memCache[pageKey]?.bytes;
        if (remoteBytes == null) {
          final diskKey = _pageDiskCacheKey(pid, item);
          final syncHit = MediaDiskCache.instance.peekFileSync(_diskCacheBucket, diskKey);
          if (syncHit != null && await syncHit.exists()) {
            diskCachedFile = syncHit;
          } else {
            diskCachedFile = await MediaDiskCache.instance.getFile(_diskCacheBucket, diskKey);
          }
        }
        if (remoteBytes == null && diskCachedFile == null) {
          remoteBytes = await _fetchRemoteBytes(
            pid,
            item,
            orderIdx: orderIdx,
            foreground: inflight.isForeground,
            distance: distance,
          );
          if (!mounted || token.isCancelled || remoteBytes.isEmpty) {
            return null;
          }
        }
      }

      return _decodeGate.run<ImageProvider?>(
        key: decodeKey,
        priority: inflight.isForeground ? 0 : 1,
        distance: distance,
        task: () async {
          if (!mounted || token.isCancelled) return null;

          final warmAgain = _peekWarmProvider(pid, item.index, cacheWidth: cacheWidth);
          if (warmAgain != null) return warmAgain;

          final stillWanted = inflight.activeChecks.isNotEmpty
              ? (inflight.hasActiveConsumer || _isPageRelevant(pid, orderIdx))
              : _isPageRelevant(pid, orderIdx);
          if (!stillWanted) {
            return null;
          }

          final ImageProvider sizedProvider;
          if (localPath != null) {
            sizedProvider = ResizeImage.resizeIfNeeded(cacheWidth, null, FileImage(File(localPath)));
          } else if (diskCachedFile != null) {
            final scrambleNum = widget.adapter != null
                ? widget.adapter!.expectedScrambleNumForChapter(pid, item)
                : _expectedScrambleNum(item);
            sizedProvider = await createOptimalJmImageProvider(
              cacheKey: decodeKey,
              filePath: diskCachedFile.path,
              scrambleNum: scrambleNum,
              targetWidth: cacheWidth,
            );
          } else {
            final memEntry = _memCache[pageKey];
            final bytes = remoteBytes ?? memEntry?.bytes;
            if (bytes == null || bytes.isEmpty) return null;
            final scrambleNum = memEntry?.scrambleNum ??
                (widget.adapter != null
                    ? widget.adapter!.expectedScrambleNumForChapter(pid, item)
                    : _expectedScrambleNum(item));
            sizedProvider = await createOptimalJmImageProvider(
              cacheKey: decodeKey,
              bytes: bytes,
              scrambleNum: scrambleNum,
              targetWidth: cacheWidth,
            );
          }

          try {
            await _preDecodeAndRecordAspect(sizedProvider, item, decodeKey);
          } catch (_) {
            if (localPath == null) {
              final removed = _memCache.remove(pageKey);
              if (removed != null) {
                _memCacheBytes = math.max(0, _memCacheBytes - removed.bytes.lengthInBytes);
              }
              unawaited(
                MediaDiskCache.instance.invalidate(
                  _diskCacheBucket,
                  _pageDiskCacheKey(pid, item),
                ),
              );
            }
            rethrow;
          }
          if (!mounted || token.isCancelled) return null;
          return sizedProvider;
        },
      );
    }();

    inflight.future = future;
    _inFlightDecodes[decodeKey] = inflight;
    future.whenComplete(() {
      if (identical(_inFlightDecodes[decodeKey], inflight)) {
        _inFlightDecodes.remove(decodeKey);
      }
    });
    return future;
  }

  Widget _buildReaderPageImage({
    required Key key,
    required ChapterImageItem item,
    required int listIndex,
    required int cacheWidth,
    required BoxFit fit,
    double? fallbackAspectRatio,
    double? knownAspectRatio,
    ValueChanged<double>? onAspectRatio,
  }) {
    final pid = _photoId;
    return ReaderPageImage(
      key: key,
      fit: fit,
      fallbackAspectRatio: fallbackAspectRatio,
      knownAspectRatio: knownAspectRatio,
      onAspectRatio: onAspectRatio,
      initialProvider: _peekWarmProvider(pid, item.index, cacheWidth: cacheWidth),
      loader: (isActive) => _loadPageImageProvider(
        pid,
        item,
        listIndex: listIndex,
        cacheWidth: cacheWidth,
        foreground: true,
        isActive: isActive,
      ),
      retryLoader: (isActive) => _loadPageImageProvider(
        pid,
        item,
        listIndex: listIndex,
        cacheWidth: cacheWidth,
        foreground: true,
        isActive: isActive,
        forceRefresh: true,
      ),
    );
  }

  void _schedulePreload(int anchorPage) {
    if (_images.isEmpty) return;
    final preloadCount = ref.read(hybridControllerProvider).settings.preloadCount;
    final pid = _photoId;
    final cacheWidth = _activeCacheWidth();
    final decodeAhead = math.min(preloadCount, _maxPreDecodeAhead);
    final decodeEnd = math.min(_images.length - 1, anchorPage + decodeAhead);
    final byteEnd = math.min(_images.length - 1, anchorPage + preloadCount);

    _loadPageImageProvider(
      pid,
      _images[anchorPage],
      listIndex: anchorPage,
      cacheWidth: cacheWidth,
      foreground: true,
    ).catchError((_) => null);

    if (_mode == MobileReaderMode.doublePage && anchorPage + 1 < _images.length) {
      _loadPageImageProvider(
        pid,
        _images[anchorPage + 1],
        listIndex: anchorPage + 1,
        cacheWidth: cacheWidth,
        foreground: true,
      ).catchError((_) => null);
    }

    // Pre-decode only a small window ahead so ImageCache never thrashes live pages.
    for (int i = anchorPage + 1; i <= decodeEnd; i++) {
      _loadPageImageProvider(
        pid,
        _images[i],
        listIndex: i,
        cacheWidth: cacheWidth,
        foreground: false,
        distance: i - anchorPage,
      ).catchError((_) => null);
    }

    // For remote pages beyond the pre-decode window, prefetch compressed bytes up to preloadCount.
    for (int i = decodeEnd + 1; i <= byteEnd; i++) {
      final item = _images[i];
      if (item.localPath != null && item.localPath!.isNotEmpty) continue;
      final pk = _pageKey(pid, item.index);
      if (_localPathCache[pk]?.isNotEmpty == true || _memCache.containsKey(pk)) continue;
      _resolveLocalFilePath(pid, item, pk).then((localPath) {
        if (localPath != null || !mounted || _photoId != pid) return;
        _fetchRemoteBytes(
          pid,
          item,
          orderIdx: i,
          foreground: false,
          distance: i - anchorPage,
        ).catchError((_) => Uint8List(0));
      }).catchError((_) {});
    }

    // Near end of chapter: prefetch next chapter's metadata and first 3 pages
    final nextEp = _nextEpisode;
    if (nextEp != null && anchorPage >= _images.length - 3) {
      _fetchChapterImageList(nextEp.photoId).then((nextImgs) {
        if (!mounted || _photoId != pid) return;
        for (int i = 0; i < math.min(3, nextImgs.length); i++) {
          _loadPageImageProvider(
            nextEp.photoId,
            nextImgs[i],
            listIndex: i,
            cacheWidth: cacheWidth,
            foreground: false,
            distance: preloadCount + i + 1,
          ).catchError((_) => null);
        }
      }).catchError((_) {});
    }
  }

  HistoryRecord _buildHistoryRecord() {
    final ep = _currentEpisode;
    final chapterTitle = ep == null ? '' : '第 ${ep.index} 话 ${ep.name}'.trim();
    final hybridState = _hybridCtrl.currentState;
    var cover = widget.coverUrl;
    bool? preservedFromJmlis;
    var preservedFormat = '';
    for (final h in hybridState.history) {
      if (h.albumId == widget.albumId) {
        if (cover.isEmpty && h.coverUrl.isNotEmpty) {
          cover = h.coverUrl;
        }
        preservedFromJmlis ??= h.fromJmlis;
        if (preservedFormat.isEmpty && h.localFormat.isNotEmpty) {
          preservedFormat = h.localFormat;
        }
      }
    }
    if (widget.source == 'offline' && preservedFromJmlis == null) {
      for (final g in hybridState.offlineAlbums) {
        if (g.albumId == widget.albumId) {
          preservedFromJmlis = g.isJmSource;
          break;
        }
      }
    }
    return HistoryRecord(
      albumId: widget.albumId,
      photoId: _photoId,
      source: widget.source,
      title: widget.title,
      chapterTitle: chapterTitle,
      coverUrl: cover,
      pageIndex: _currentPage,
      totalPages: _images.length,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      fromJmlis: preservedFromJmlis,
      localFormat: preservedFormat,
    );
  }

  void _flushHistorySave({bool deferred = false}) {
    if (!_hasPendingHistory || _images.isEmpty) return;
    _hasPendingHistory = false;
    final adapter = widget.adapter;
    if (adapter != null) {
      adapter.onReadingProgress(
        chapterId: _photoId,
        pageIndex: _currentPage,
        totalPages: _images.length,
      );
      return;
    }
    final rec = _buildHistoryRecord();
    if (deferred) {
      Future.microtask(() => _hybridCtrl.recordReading(rec));
    } else {
      _hybridCtrl.recordReading(rec);
    }
  }

  void _onPageChanged(int idx) {
    final clamped = idx.clamp(0, _images.isEmpty ? 0 : _images.length - 1);
    _pagedZoomResetSignal.value = _pagedZoomResetSignal.value + 1;
    if (_pagedZoomed && mounted) {
      setState(() => _pagedZoomed = false);
    }
    if (_currentPage == clamped) return;
    _currentPage = clamped;
    _pageNotifier.value = clamped;
    _schedulePreload(clamped);

    _hasPendingHistory = true;
    _historyDebounce?.cancel();
    _historyDebounce = Timer(const Duration(milliseconds: 600), _flushHistorySave);
  }

  List<List<int>> _computeDoubleSpreads(HybridSettings settings) {
    if (_images.isEmpty) return const [];
    final spreads = <List<int>>[];
    var i = 0;
    if (settings.doublePageCoverOffset && _images.isNotEmpty) {
      spreads.add([0]);
      i = 1;
    }
    while (i < _images.length) {
      if (i + 1 < _images.length) {
        spreads.add([i, i + 1]);
      } else {
        spreads.add([i]);
      }
      i += 2;
    }
    return spreads;
  }

  int _spreadIndexForPage(int pageIdx, List<List<int>> spreads) {
    for (var s = 0; s < spreads.length; s++) {
      if (spreads[s].contains(pageIdx)) return s;
    }
    return 0;
  }

  double _estimateVerticalOffsetForPage(int targetPage) {
    if (_images.length <= 1 || !_scrollCtrl.hasClients) return 0.0;
    final maxExtent = _scrollCtrl.position.maxScrollExtent;
    if (maxExtent <= 0) return 0.0;
    final fallbackHeight = _lastStageWidth > 0 ? _lastStageWidth / _defaultVerticalAspectRatio : 520.0;
    var sumBefore = 0.0;
    var sumAll = 0.0;
    for (var i = 0; i < _images.length; i++) {
      final ratio = _pageAspectRatios[_images[i].index];
      final h = (ratio != null && ratio > 0 && _lastStageWidth > 0)
          ? (_lastStageWidth / ratio)
          : fallbackHeight;
      if (i < targetPage) sumBefore += h;
      sumAll += h;
    }
    if (sumAll <= 0) {
      return (maxExtent * targetPage) / (_images.length - 1);
    }
    return (maxExtent * (sumBefore / sumAll)).clamp(0.0, maxExtent);
  }

  void _alignVerticalToPage(int targetPage, {int remainingAttempts = 3}) {
    if (!_suppressVerticalScrollSync ||
        !mounted ||
        _mode != MobileReaderMode.vertical ||
        !_scrollCtrl.hasClients ||
        _images.isEmpty ||
        targetPage != _currentPage) {
      return;
    }
    final listBox = _verticalListKey.currentContext?.findRenderObject() as RenderBox?;
    if (listBox == null || !listBox.hasSize) {
      _suppressVerticalScrollSync = false;
      return;
    }
    final targetCtx = _verticalItemContexts[targetPage];
    if (targetCtx != null && targetCtx.mounted) {
      final ro = targetCtx.findRenderObject();
      if (ro is RenderBox && ro.attached && ro.hasSize) {
        final dy = ro.localToGlobal(Offset.zero, ancestor: listBox).dy;
        final nextOffset = (_scrollCtrl.offset + dy).clamp(0.0, _scrollCtrl.position.maxScrollExtent);
        if ((nextOffset - _scrollCtrl.offset).abs() > 2.0) {
          _scrollCtrl.jumpTo(nextOffset);
        }
        _suppressVerticalScrollSync = false;
        return;
      }
    }
    if (remainingAttempts <= 0) {
      _suppressVerticalScrollSync = false;
      return;
    }
    final visible = _collectVerticalExtents(listBox);
    if (visible.isNotEmpty) {
      visible.sort((a, b) => a.index.compareTo(b.index));
      final anchorItem = visible.first;
      final fallbackHeight = _lastStageWidth > 0 ? _lastStageWidth / _defaultVerticalAspectRatio : 520.0;
      final deltaPages = targetPage - anchorItem.index;
      if (deltaPages != 0) {
        final nextOffset = (_scrollCtrl.offset + deltaPages * fallbackHeight)
            .clamp(0.0, _scrollCtrl.position.maxScrollExtent);
        if ((nextOffset - _scrollCtrl.offset).abs() > 1.0) {
          _scrollCtrl.jumpTo(nextOffset);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _alignVerticalToPage(targetPage, remainingAttempts: remainingAttempts - 1);
          });
          return;
        }
      }
    }
    _suppressVerticalScrollSync = false;
  }

  void _jumpToVerticalPage(int targetPage) {
    if (!mounted ||
        _mode != MobileReaderMode.vertical ||
        !_scrollCtrl.hasClients ||
        _images.isEmpty) {
      _suppressVerticalScrollSync = false;
      return;
    }
    final listBox = _verticalListKey.currentContext?.findRenderObject() as RenderBox?;
    final targetCtx = _verticalItemContexts[targetPage];
    if (listBox != null && listBox.hasSize && targetCtx != null && targetCtx.mounted) {
      final ro = targetCtx.findRenderObject();
      if (ro is RenderBox && ro.attached && ro.hasSize) {
        final dy = ro.localToGlobal(Offset.zero, ancestor: listBox).dy;
        final nextOffset = (_scrollCtrl.offset + dy).clamp(0.0, _scrollCtrl.position.maxScrollExtent);
        _scrollCtrl.jumpTo(nextOffset);
        _suppressVerticalScrollSync = false;
        return;
      }
    }
    final estOffset = _estimateVerticalOffsetForPage(targetPage);
    _scrollCtrl.jumpTo(estOffset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _alignVerticalToPage(targetPage);
    });
  }

  void _jumpToPage(int idx) {
    final clamped = idx.clamp(0, _images.isEmpty ? 0 : _images.length - 1);
    _onPageChanged(clamped);
    if (_mode == MobileReaderMode.vertical && _scrollCtrl.hasClients && _images.length > 1) {
      _suppressVerticalScrollSync = true;
      _jumpToVerticalPage(clamped);
    } else if (_mode == MobileReaderMode.doublePage && _pageCtrl.hasClients) {
      final spreads = _computeDoubleSpreads(ref.read(hybridControllerProvider).settings);
      _pageCtrl.jumpToPage(_spreadIndexForPage(clamped, spreads));
    } else if (_mode != MobileReaderMode.vertical && _pageCtrl.hasClients) {
      _pageCtrl.jumpToPage(clamped);
    }
  }

  void _stopAutoPlay() {
    _autoTimer?.cancel();
    _autoTimer = null;
    _autoScrollTicker?.stop();
    _autoScrollTicker?.dispose();
    _autoScrollTicker = null;
    _lastAutoScrollElapsed = null;
    if (_autoPlay && mounted) {
      setState(() => _autoPlay = false);
    } else {
      _autoPlay = false;
    }
  }

  void _startAutoPlay() {
    _autoTimer?.cancel();
    _autoTimer = null;
    _autoScrollTicker?.stop();
    _autoScrollTicker?.dispose();
    _autoScrollTicker = null;
    _lastAutoScrollElapsed = null;
    if (_images.isEmpty) return;
    setState(() => _autoPlay = true);
    final speed = ref.read(hybridControllerProvider).settings.autoScrollSpeed;
    if (_mode == MobileReaderMode.vertical) {
      _autoScrollTicker = createTicker((elapsed) {
        if (!mounted || !_autoPlay || _mode != MobileReaderMode.vertical || !_scrollCtrl.hasClients) {
          _stopAutoPlay();
          return;
        }
        final prev = _lastAutoScrollElapsed;
        _lastAutoScrollElapsed = elapsed;
        if (prev == null) return;
        final dtSec = ((elapsed - prev).inMicroseconds / 1000000.0).clamp(0.0, 0.1);
        if (dtSec <= 0) return;
        final maxScroll = _scrollCtrl.position.maxScrollExtent;
        if (_scrollCtrl.offset >= maxScroll - 2.0) {
          _stopAutoPlay();
          return;
        }
        final next = (_scrollCtrl.offset + speed * dtSec).clamp(0.0, maxScroll);
        _scrollCtrl.jumpTo(next);
      })
        ..start();
    } else {
      final intervalMs = math.max(2000, ((100 / math.max(15, speed)) * 3200).round());
      _autoTimer = Timer.periodic(Duration(milliseconds: intervalMs), (_) {
        if (!mounted || !_autoPlay || _mode == MobileReaderMode.vertical) {
          _stopAutoPlay();
          return;
        }
        if (_currentPage >= _images.length - 1) {
          _stopAutoPlay();
          return;
        }
        _stepPage(1);
      });
    }
  }

  void _toggleAutoPlay() {
    final i18n = ref.read(appI18nProvider);
    if (_autoPlay) {
      _stopAutoPlay();
      _showModeBanner(i18n.s.readerAutoPaused);
    } else {
      _startAutoPlay();
      _showModeBanner(_mode == MobileReaderMode.vertical ? i18n.s.readerAutoScrollOn : i18n.s.readerAutoFlipOn);
    }
  }

  void _switchChapter(ComicEpisode target, {int initialPage = 0}) {
    if (target.photoId == _photoId) return;
    _stopAutoPlay();
    _historyDebounce?.cancel();
    _flushHistorySave();
    if (!_chapterCancelToken.isCancelled) {
      _chapterCancelToken.cancel('chapter switched');
    }
    _chapterCancelToken = CancelToken();
    _inFlightBytes.clear();
    _inFlightDecodes.clear();
    _localPathCache.clear();
    _chapterOfflinePagesCache.clear();
    _chapterOfflinePagesFutures.clear();
    _pageAspectRatios.clear();
    _verticalItemContexts.clear();
    _lastVerticalSyncOffset = -9999.0;
    _lastVerticalSyncAtMs = 0;
    _evictTrackedReaderImages();
    _suppressVerticalScrollSync = false;
    final safeInitialPage = initialPage < 0 ? 0 : initialPage;
    if (_mode != MobileReaderMode.vertical) {
      final oldCtrl = _pageCtrl;
      // 新章节图片尚未加载，先以 0 初始化，待 _loadChapter 拿到真实页数后按单/双页模式精确定位
      _pageCtrl = PageController(initialPage: 0);
      WidgetsBinding.instance.addPostFrameCallback((_) => oldCtrl.dispose());
    }
    _currentPage = safeInitialPage;
    _pageNotifier.value = safeInitialPage;
    _resetZoomControllers();
    setState(() {
      _photoId = target.photoId;
      _images = const [];
      _loadError = null;
    });
    if (_scrollCtrl.hasClients) {
      _scrollCtrl.jumpTo(0);
    }
    _loadChapter(targetPhotoId: target.photoId);
  }

  void _showModeBanner(String text) {
    _bannerTimer?.cancel();
    setState(() => _modeBanner = text);
    _bannerTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _modeBanner = null);
    });
  }

  void _setReaderMode(MobileReaderMode next) {
    if (_mode == next) return;
    final wasAutoPlaying = _autoPlay;
    _stopAutoPlay();
    _resetZoomControllers();
    final settings = ref.read(hybridControllerProvider).settings;
    if (next != MobileReaderMode.vertical) {
      _verticalItemContexts.clear();
      final oldCtrl = _pageCtrl;
      final initIndex = next == MobileReaderMode.doublePage
          ? _spreadIndexForPage(_currentPage, _computeDoubleSpreads(settings))
          : _currentPage;
      _pageCtrl = PageController(initialPage: initIndex);
      WidgetsBinding.instance.addPostFrameCallback((_) => oldCtrl.dispose());
    }
    setState(() => _mode = next);

    final ctrl = ref.read(hybridControllerProvider.notifier);
    ctrl.updateSettings(settings.copyWith(readerMode: next));

    if (next == MobileReaderMode.vertical) {
      _suppressVerticalScrollSync = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _jumpToVerticalPage(_currentPage);
      });
    } else {
      _suppressVerticalScrollSync = false;
    }

    final i18n = ref.read(appI18nProvider);
    switch (next) {
      case MobileReaderMode.vertical:
        _showModeBanner(i18n.s.readerModeVerticalBanner);
        break;
      case MobileReaderMode.singleLtr:
        _showModeBanner(i18n.s.readerModeLtrBanner);
        break;
      case MobileReaderMode.singleRtl:
        _showModeBanner(i18n.s.readerModeRtlBanner);
        break;
      case MobileReaderMode.doublePage:
        _showModeBanner(i18n.s.readerModeDoubleBanner);
        break;
    }
    if (wasAutoPlaying) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startAutoPlay();
      });
    }
  }

  void _stepPage(int delta) {
    if (_images.isEmpty) return;
    final i18n = ref.read(appI18nProvider);
    if (_mode == MobileReaderMode.doublePage) {
      final spreads = _computeDoubleSpreads(ref.read(hybridControllerProvider).settings);
      final curSpread = _spreadIndexForPage(_currentPage, spreads);
      final targetSpread = curSpread + delta;
      if (targetSpread < 0) {
        _showModeBanner(_prevEpisode != null ? i18n.s.readerFirstPageWithPrev : i18n.s.readerFirstPage);
        return;
      }
      if (targetSpread >= spreads.length) {
        _showModeBanner(_nextEpisode != null ? i18n.s.readerLastPageWithNext : i18n.s.readerLastPage);
        return;
      }
      if (_pageCtrl.hasClients) {
        _pageCtrl.animateToPage(
          targetSpread,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
      return;
    }
    final target = _currentPage + delta;
    if (target < 0) {
      _showModeBanner(_prevEpisode != null ? i18n.s.readerFirstPageWithPrev : i18n.s.readerFirstPage);
      return;
    }
    if (target >= _images.length) {
      _showModeBanner(_nextEpisode != null ? i18n.s.readerLastPageWithNext : i18n.s.readerLastPage);
      return;
    }
    if (_pageCtrl.hasClients) {
      _pageCtrl.animateToPage(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    } else {
      _jumpToPage(target);
    }
  }

  void _handleStageTapUp(TapUpDetails details, double width) {
    if (_mode == MobileReaderMode.vertical || _images.isEmpty || _loading) {
      _toggleHud();
      return;
    }
    if (_pagedZoomed) {
      _toggleHud();
      return;
    }
    final settings = ref.read(hybridControllerProvider).settings;
    final isRtl = _mode == MobileReaderMode.singleRtl ||
        (_mode == MobileReaderMode.doublePage && settings.doublePageRtl);
    final ratio = width > 0 ? details.localPosition.dx / width : 0.5;
    if (ratio < 0.30) {
      _stepPage(isRtl ? 1 : -1);
    } else if (ratio > 0.70) {
      _stepPage(isRtl ? -1 : 1);
    } else {
      _toggleHud();
    }
  }

  void _openThumbsSheet() {
    if (_images.isEmpty) return;
    showAdaptiveSheet<void>(
      context: context,
      maxWidth: 720,
      builder: (ctx) {
        final mq = MediaQuery.of(ctx);
        final isDialog = isAdaptiveDialogPresentation(ctx);
        final cols = isDialog ? 5 : 4;
        final thumbCacheWidth = ((mq.size.width / cols) * mq.devicePixelRatio).round().clamp(140, 320);
        final inner = SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, isDialog ? 16 : 12, 18, isDialog ? 18 : 22),
            child: SizedBox(
              height: isDialog ? 480 : mq.size.height * 0.62,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isDialog) ...[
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
                    const SizedBox(height: 12),
                  ],
                  Text(
                    ref.read(appI18nProvider).fmt(ref.read(appI18nProvider).s.readerThumbsTitleTpl, {'count': _images.length}),
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: GridView.builder(
                      physics: const BouncingScrollPhysics(),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        mainAxisSpacing: 10,
                        crossAxisSpacing: 10,
                        childAspectRatio: 0.78,
                      ),
                        itemCount: _images.length,
                        itemBuilder: (_, idx) {
                          final active = idx == _currentPage;
                          final item = _images[idx];
                          return GestureDetector(
                            onTap: () {
                              Navigator.pop(ctx);
                              _jumpToPage(idx);
                            },
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: active ? LiquidTokens.accentStrong(ctx) : LiquidTokens.separator(ctx),
                                  width: active ? 2 : 1,
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  _buildReaderPageImage(
                                    key: ValueKey('thumb_${_photoId}_${item.index}'),
                                    fit: BoxFit.cover,
                                    item: item,
                                    listIndex: idx,
                                    cacheWidth: thumbCacheWidth,
                                  ),
                                  Positioned(
                                    right: 4,
                                    bottom: 4,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: active ? LiquidTokens.scene(ctx) : CupertinoColors.black.withValues(alpha: 0.7),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        '${idx + 1}',
                                        style: const TextStyle(
                                          color: CupertinoColors.white,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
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
          );
        if (isDialog) return inner;
        return ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.tinted,
            borderRadius: LiquidTokens.radiusSheet,
            child: inner,
          ),
        );
      },
    );
  }

  void _openChapterSheet() {
    if (_episodes.isEmpty) return;
    showAdaptiveSheet<void>(
      context: context,
      maxWidth: 500,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final ordered = _epReverse ? _episodes.reversed.toList() : _episodes;
          final isDialog = isAdaptiveDialogPresentation(ctx);
          final inner = SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(18, isDialog ? 16 : 12, 18, isDialog ? 18 : 22),
              child: SizedBox(
                height: isDialog ? 440 : MediaQuery.of(ctx).size.height * 0.62,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isDialog) ...[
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
                      const SizedBox(height: 12),
                    ],
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          ref.read(appI18nProvider).fmt(ref.read(appI18nProvider).s.readerChaptersTitleTpl, {'count': _episodes.length}),
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                          ),
                          GestureDetector(
                            onTap: () {
                              setState(() => _epReverse = !_epReverse);
                              setSheetState(() {});
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                              decoration: BoxDecoration(
                                color: LiquidTokens.solid(ctx),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: LiquidTokens.separator(ctx)),
                              ),
                              child: Text(
                                _epReverse
                                    ? ref.read(appI18nProvider).s.reverseOrder
                                    : ref.read(appI18nProvider).s.forwardOrder,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: LiquidTokens.accentStrong(ctx),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: LiquidSolidCard(
                          padding: EdgeInsets.zero,
                          child: ListView.separated(
                            physics: const BouncingScrollPhysics(),
                            itemCount: ordered.length,
                            separatorBuilder: (_, __) =>
                                Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            itemBuilder: (_, idx) {
                              final i18n = ref.read(appI18nProvider);
                              final ep = ordered[idx];
                              final active = ep.photoId == _photoId;
                              return Container(
                                color: active ? LiquidTokens.accentSoft(ctx) : null,
                                child: CupertinoListTile(
                                  title: Text(
                                    i18n.fmt(i18n.s.chapterLabelTpl, {'index': ep.index, 'name': i18n.td(ep.name)}).trim(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                                      color: active ? LiquidTokens.accentStrong(ctx) : LiquidTokens.ink(ctx),
                                    ),
                                  ),
                                  trailing: active
                                      ? Text(
                                          i18n.s.readerCurrent,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: LiquidTokens.accentStrong(ctx),
                                          ),
                                        )
                                      : const CupertinoListTileChevron(),
                                  onTap: () {
                                    Navigator.pop(ctx);
                                    _switchChapter(ep);
                                  },
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          if (isDialog) return inner;
          return ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
            child: LiquidGlassSurface(
              variant: LiquidGlassVariant.tinted,
              borderRadius: LiquidTokens.radiusSheet,
              child: inner,
            ),
          );
        },
      ),
    );
  }

  void _openBookmarksSheet() {
    final noteCtrl = TextEditingController();
    final curBookmarks = ref
        .read(hybridControllerProvider)
        .bookmarks
        .where((b) => b.albumId == widget.albumId && !b.deleted)
        .toList();
    final curBmId = '${widget.source}:${widget.albumId}:$_photoId:$_currentPage';
    for (final b in curBookmarks) {
      if (b.bookmarkId == curBmId) {
        noteCtrl.text = b.note;
        break;
      }
    }

    showAdaptiveSheet<void>(
      context: context,
      maxWidth: 500,
      builder: (ctx) => Consumer(
        builder: (ctx, modalRef, _) {
          final i18n = modalRef.watch(appI18nProvider);
          final all = modalRef.watch(hybridControllerProvider.select((s) => s.bookmarks));
          final albumBms = all.where((b) => b.albumId == widget.albumId && !b.deleted).toList();
          final curEp = _currentEpisode;
          final activeBmId = '${widget.source}:${widget.albumId}:$_photoId:$_currentPage';
          final hasCurrent = albumBms.any((b) => b.bookmarkId == activeBmId);
          final isDialog = isAdaptiveDialogPresentation(ctx);
          final inner = SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(18, isDialog ? 16 : 12, 18, (isDialog ? 18 : 22) + MediaQuery.of(ctx).viewInsets.bottom),
              child: SizedBox(
                height: isDialog ? 440 : MediaQuery.of(ctx).size.height * 0.62,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isDialog) ...[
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
                      const SizedBox(height: 12),
                    ],
                    Text(
                      i18n.fmt(i18n.s.readerBookmarksTitleTpl, {'count': albumBms.length}),
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: CupertinoTextField(
                              controller: noteCtrl,
                              placeholder: i18n.fmt(i18n.s.readerBookmarkNoteHintTpl, {'page': _currentPage + 1}),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                              decoration: BoxDecoration(
                                color: LiquidTokens.solid(ctx),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: LiquidTokens.separator(ctx)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            color: LiquidTokens.scene(ctx),
                            borderRadius: BorderRadius.circular(999),
                            onPressed: () async {
                              await modalRef.read(hybridControllerProvider.notifier).toggleBookmark(
                                    albumId: widget.albumId,
                                    photoId: _photoId,
                                    source: widget.source,
                                    title: widget.title,
                                    chapterTitle:
                                        curEp == null ? '' : '第 ${curEp.index} 话 ${curEp.name}'.trim(),
                                    coverUrl: widget.coverUrl,
                                    pageIndex: _currentPage,
                                    note: noteCtrl.text.trim(),
                                  );
                              if (ctx.mounted) {
                                _showModeBanner(
                                  hasCurrent
                                      ? i18n.s.readerBookmarkUpdated
                                      : i18n.fmt(i18n.s.readerBookmarkSavedTpl, {'page': _currentPage + 1}),
                                );
                              }
                            },
                            child: Text(
                              hasCurrent ? i18n.s.readerUpdate : i18n.s.save,
                              style: const TextStyle(color: CupertinoColors.white, fontSize: 13.5),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: albumBms.isEmpty
                            ? Center(
                                child: Text(
                                  i18n.s.readerEmptyBookmarks,
                                  style: TextStyle(color: LiquidTokens.muted(ctx), fontSize: 13),
                                ),
                              )
                            : LiquidSolidCard(
                                padding: EdgeInsets.zero,
                                child: ListView.separated(
                                  physics: const BouncingScrollPhysics(),
                                  itemCount: albumBms.length,
                                  separatorBuilder: (_, __) =>
                                      Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                                  itemBuilder: (_, idx) {
                                    final b = albumBms[idx];
                                    return CupertinoListTile(
                                      title: Text(
                                        i18n.fmt(i18n.s.bookmarkPageTpl, {
                                          'chapter': b.chapterTitle.isNotEmpty ? '${i18n.td(b.chapterTitle)} · ' : '',
                                          'page': b.pageIndex + 1,
                                        }),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      subtitle: b.note.isNotEmpty
                                          ? Text(
                                              i18n.fmt(i18n.s.notePrefixTpl, {'note': b.note}),
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                            )
                                          : null,
                                      trailing: CupertinoButton(
                                        padding: const EdgeInsets.symmetric(horizontal: 6),
                                        onPressed: () => modalRef.read(hybridControllerProvider.notifier).toggleBookmark(
                                              albumId: b.albumId,
                                              photoId: b.photoId,
                                              source: b.source,
                                              title: b.title,
                                              pageIndex: b.pageIndex,
                                            ),
                                        child: const Icon(
                                          CupertinoIcons.trash,
                                          size: 17,
                                          color: CupertinoColors.systemRed,
                                        ),
                                      ),
                                      onTap: () {
                                        Navigator.pop(ctx);
                                        if (b.photoId == _photoId) {
                                          _jumpToPage(b.pageIndex);
                                        } else {
                                          ComicEpisode? targetEp;
                                          for (final ep in _episodes) {
                                            if (ep.photoId == b.photoId) {
                                              targetEp = ep;
                                              break;
                                            }
                                          }
                                          targetEp ??= ComicEpisode(
                                            photoId: b.photoId,
                                            index: 1,
                                            name: b.chapterTitle,
                                          );
                                          _switchChapter(targetEp, initialPage: b.pageIndex);
                                        }
                                      },
                                    );
                                  },
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          if (isDialog) return inner;
          return ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
            child: LiquidGlassSurface(
              variant: LiquidGlassVariant.tinted,
              borderRadius: LiquidTokens.radiusSheet,
              child: inner,
            ),
          );
        },
      ),
    ).whenComplete(() => Future<void>.delayed(const Duration(milliseconds: 300), noteCtrl.dispose));
  }

  void _openSettingsSheet() {
    showAdaptiveSheet<void>(
      context: context,
      maxWidth: 500,
      builder: (ctx) => Consumer(
        builder: (ctx, modalRef, _) {
          final settings = modalRef.watch(hybridControllerProvider.select((s) => s.settings));
          final i18n = modalRef.watch(appI18nProvider);
          final albumBookmarkCount = modalRef
              .watch(hybridControllerProvider.select((s) => s.bookmarks))
              .where((b) => b.albumId == widget.albumId && !b.deleted)
              .length;
          final ctrl = modalRef.read(hybridControllerProvider.notifier);
          final isDialog = isAdaptiveDialogPresentation(ctx);
          final inner = SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(20, isDialog ? 18 : 14, 20, isDialog ? 20 : 26),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isDialog) ...[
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
                    const SizedBox(height: 14),
                  ],
                  Text(i18n.s.readerSettingsTitle, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 14),
                  LiquidSolidCard(
                    padding: EdgeInsets.zero,
                    child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(i18n.s.readerBackdrop, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                                  const SizedBox(height: 8),
                                  LiquidSegmentedPill<ReaderBackdropMode>(
                                    value: settings.readerBackdrop,
                                    items: [
                                      (value: ReaderBackdropMode.obsidian, label: i18n.s.readerBgObsidian),
                                      (value: ReaderBackdropMode.black, label: i18n.s.readerBgBlack),
                                      (value: ReaderBackdropMode.paper, label: i18n.s.readerBgPaper),
                                    ],
                                    onChanged: (bg) => ctrl.updateSettings(settings.copyWith(readerBackdrop: bg)),
                                  ),
                                ],
                              ),
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            CupertinoListTile(
                              title: Text(i18n.s.readerDoubleRtl),
                              trailing: CupertinoSwitch(
                                activeTrackColor: LiquidTokens.accent(ctx),
                                value: settings.doublePageRtl,
                                onChanged: (v) => ctrl.updateSettings(settings.copyWith(doublePageRtl: v)),
                              ),
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            CupertinoListTile(
                              title: Text(i18n.s.readerDoubleCoverOffset),
                              trailing: CupertinoSwitch(
                                activeTrackColor: LiquidTokens.accent(ctx),
                                value: settings.doublePageCoverOffset,
                                onChanged: (v) => ctrl.updateSettings(settings.copyWith(doublePageCoverOffset: v)),
                              ),
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            CupertinoListTile(
                              title: Text(i18n.s.readerDragLockTitle),
                              subtitle: Text(i18n.s.readerDragLockSub),
                              trailing: CupertinoSwitch(
                                activeTrackColor: LiquidTokens.accent(ctx),
                                value: settings.readerDragLock,
                                onChanged: (v) => ctrl.updateSettings(
                                  settings.copyWith(readerDragLock: v),
                                ),
                              ),
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            CupertinoListTile(
                              title: Text(
                                i18n.fmt(
                                  i18n.s.readerSideInsetPortraitTpl,
                                  {'pct': settings.readerSideInsetPortrait},
                                ),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CupertinoButton(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                    onPressed: settings.readerSideInsetPortrait <= 0
                                        ? null
                                        : () => ctrl.updateSettings(
                                              settings.copyWith(
                                                readerSideInsetPortrait:
                                                    (settings.readerSideInsetPortrait - 2).clamp(0, 25),
                                              ),
                                            ),
                                    child: const Icon(CupertinoIcons.minus_circle, size: 22),
                                  ),
                                  SizedBox(
                                    width: 36,
                                    child: Text(
                                      '${settings.readerSideInsetPortrait}%',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  CupertinoButton(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                    onPressed: settings.readerSideInsetPortrait >= 25
                                        ? null
                                        : () => ctrl.updateSettings(
                                              settings.copyWith(
                                                readerSideInsetPortrait:
                                                    (settings.readerSideInsetPortrait + 2).clamp(0, 25),
                                              ),
                                            ),
                                    child: const Icon(CupertinoIcons.plus_circle, size: 22),
                                  ),
                                ],
                              ),
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            CupertinoListTile(
                              title: Text(
                                i18n.fmt(
                                  i18n.s.readerSideInsetLandscapeTpl,
                                  {'pct': settings.readerSideInsetLandscape},
                                ),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CupertinoButton(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                    onPressed: settings.readerSideInsetLandscape <= 0
                                        ? null
                                        : () => ctrl.updateSettings(
                                              settings.copyWith(
                                                readerSideInsetLandscape:
                                                    (settings.readerSideInsetLandscape - 2).clamp(0, 30),
                                              ),
                                            ),
                                    child: const Icon(CupertinoIcons.minus_circle, size: 22),
                                  ),
                                  SizedBox(
                                    width: 36,
                                    child: Text(
                                      '${settings.readerSideInsetLandscape}%',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  CupertinoButton(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                    onPressed: settings.readerSideInsetLandscape >= 30
                                        ? null
                                        : () => ctrl.updateSettings(
                                              settings.copyWith(
                                                readerSideInsetLandscape:
                                                    (settings.readerSideInsetLandscape + 2).clamp(0, 30),
                                              ),
                                            ),
                                    child: const Icon(CupertinoIcons.plus_circle, size: 22),
                                  ),
                                ],
                              ),
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            CupertinoListTile(
                              title: Text(i18n.fmt(i18n.s.readerPageGapTpl, {'gap': settings.readerPageGap})),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CupertinoButton(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                    onPressed: settings.readerPageGap <= 0
                                        ? null
                                        : () => ctrl.updateSettings(
                                              settings.copyWith(readerPageGap: settings.readerPageGap - 4),
                                            ),
                                    child: const Icon(CupertinoIcons.minus_circle, size: 22),
                                  ),
                                  SizedBox(
                                    width: 28,
                                    child: Text(
                                      '${settings.readerPageGap}',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  CupertinoButton(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                    onPressed: settings.readerPageGap >= 32
                                        ? null
                                        : () => ctrl.updateSettings(
                                              settings.copyWith(readerPageGap: settings.readerPageGap + 4),
                                            ),
                                    child: const Icon(CupertinoIcons.plus_circle, size: 22),
                                  ),
                                ],
                              ),
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            CupertinoListTile(
                              title: Text(i18n.fmt(i18n.s.readerAutoSpeedTpl, {'speed': settings.autoScrollSpeed})),
                              subtitle: Text(i18n.s.readerAutoSpeedSub),
                              trailing: SizedBox(
                                width: 132,
                                child: CupertinoSlider(
                                  min: 15,
                                  max: 160,
                                  value: settings.autoScrollSpeed.toDouble().clamp(15, 160),
                                  onChanged: (v) {
                                    ctrl.updateSettings(settings.copyWith(autoScrollSpeed: v.round()));
                                    if (_autoPlay) _startAutoPlay();
                                  },
                                ),
                              ),
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            CupertinoListTile(
                              title: Text(i18n.s.readerViewBookmarks),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    i18n.fmt(i18n.s.readerBookmarksCountUnitTpl, {'count': albumBookmarkCount}),
                                    style: TextStyle(fontSize: 13, color: LiquidTokens.accentStrong(ctx)),
                                  ),
                                  const SizedBox(width: 4),
                                  const CupertinoListTileChevron(),
                                ],
                              ),
                              onTap: () {
                                Navigator.pop(ctx);
                                _openBookmarksSheet();
                              },
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            CupertinoListTile(
                              title: Text(i18n.s.readerPreloadCount),
                              subtitle: Text(i18n.s.readerPreloadSub),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CupertinoButton(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                    onPressed: settings.preloadCount <= 1
                                        ? null
                                        : () {
                                            ctrl.updateSettings(
                                              settings.copyWith(preloadCount: settings.preloadCount - 1),
                                            );
                                            _schedulePreload(_currentPage);
                                          },
                                    child: const Icon(CupertinoIcons.minus_circle, size: 22),
                                  ),
                                  SizedBox(
                                    width: 28,
                                    child: Text(
                                      '${settings.preloadCount}',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  CupertinoButton(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                    onPressed: settings.preloadCount >= 20
                                        ? null
                                        : () {
                                            ctrl.updateSettings(
                                              settings.copyWith(preloadCount: settings.preloadCount + 1),
                                            );
                                            _schedulePreload(_currentPage);
                                          },
                                    child: const Icon(CupertinoIcons.plus_circle, size: 22),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
          if (isDialog) return inner;
          return ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
            child: LiquidGlassSurface(
              variant: LiquidGlassVariant.tinted,
              borderRadius: LiquidTokens.radiusSheet,
              child: inner,
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    ref.listen<ActiveMode>(
      hybridControllerProvider.select((s) => s.activeMode),
      (prev, next) {
        if (prev != null && prev != next && _images.isEmpty && !_loading) {
          _loadChapter();
          if (_episodes.isEmpty) _loadEpisodes();
        }
      },
    );

    final settings = ref.watch(hybridControllerProvider.select((s) => s.settings));
    final mq = MediaQuery.of(context);
    final topPad = mq.padding.top;
    final bottomPad = mq.padding.bottom;
    final dpr = mq.devicePixelRatio;

    final bookmarks = ref.watch(hybridControllerProvider.select((s) => s.bookmarks));
    final curEp = _currentEpisode;
    final prevEp = _prevEpisode;
    final nextEp = _nextEpisode;
    final doubleSpreads = _mode == MobileReaderMode.doublePage ? _computeDoubleSpreads(settings) : const <List<int>>[];

    final stageBgColor = switch (settings.readerBackdrop) {
      ReaderBackdropMode.black => const Color(0xFF000000),
      ReaderBackdropMode.paper => LiquidTokens.lightPaper,
      ReaderBackdropMode.obsidian => const Color(0xFF080D10),
    };
    final stageFgColor = settings.readerBackdrop == ReaderBackdropMode.paper
        ? LiquidTokens.lightInk
        : CupertinoColors.white;

    return CupertinoPageScaffold(
      backgroundColor: stageBgColor,
      child: LayoutBuilder(
        builder: (context, stageConstraints) {
          final stageWidth = stageConstraints.maxWidth.isFinite && stageConstraints.maxWidth > 0
              ? stageConstraints.maxWidth
              : mq.size.width;
          final stageHeight = stageConstraints.maxHeight.isFinite && stageConstraints.maxHeight > 0
              ? stageConstraints.maxHeight
              : mq.size.height;
          final stageLayout = resolveReaderStageLayout(
            stageWidth: stageWidth,
            stageHeight: stageHeight,
            isDesktop: isDesktopPlatform,
            mode: _mode,
            portraitInsetPct: settings.readerSideInsetPortrait,
            landscapeInsetPct: settings.readerSideInsetLandscape,
          );
          final sideInsetPx = stageLayout.horizontalInset;
          final contentWidth = stageLayout.contentWidth;
          final verticalCacheWidth = (contentWidth * dpr).round().clamp(480, 1600);
          final pagedCacheWidth = (contentWidth * dpr * 1.25).round().clamp(720, 2048);
          if (contentWidth > 0) _lastStageWidth = contentWidth;
          _lastVerticalCacheWidth = verticalCacheWidth;
          _lastPagedCacheWidth = pagedCacheWidth;

          return Focus(
            focusNode: _keyboardFocusNode,
            autofocus: true,
            onKeyEvent: _handleKeyEvent,
            child: Stack(
            children: [
              Listener(
                onPointerSignal: (event) => _handlePointerSignal(event, Size(stageWidth, stageHeight)),
                child: RepaintBoundary(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onDoubleTapDown: (details) => _doubleTapLocalPos = details.localPosition,
                  onDoubleTap: _mode == MobileReaderMode.vertical
                      ? () => _handleVerticalDoubleTap(stageWidth, stageHeight)
                      : null,
              onTapUp: (details) => _handleStageTapUp(details, stageWidth),
              child: _loading
                  ? Center(child: CupertinoActivityIndicator(color: stageFgColor))
                  : (_loadError != null || _images.isEmpty)
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 28),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  CupertinoIcons.exclamationmark_circle,
                                  size: 40,
                                  color: stageFgColor.withValues(alpha: 0.65),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  _loadError ?? i18n.s.readerLoadFailed,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: stageFgColor.withValues(alpha: 0.85),
                                    fontSize: 14,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                CupertinoButton(
                                  color: LiquidTokens.lightScene,
                                  borderRadius: BorderRadius.circular(999),
                                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
                                  onPressed: () {
                                    _chapterImagesCache.remove(_photoId);
                                    _loadChapter();
                                  },
                                  child: Text(i18n.s.reload, style: const TextStyle(color: CupertinoColors.white)),
                                ),
                              ],
                            ),
                          ),
                        )
                      : _mode == MobileReaderMode.vertical
                          ? InteractiveViewer(
                              transformationController: _verticalTransformCtrl,
                              minScale: 1.0,
                              maxScale: 3.5,
                              scaleEnabled: !isDesktopPlatform,
                              panEnabled: _verticalZoomed,
                              boundaryMargin: EdgeInsets.zero,
                              panAxis: settings.readerDragLock
                                  ? PanAxis.aligned
                                  : PanAxis.free,
                              child: Listener(
                                onPointerDown: (_) => _suppressVerticalScrollSync = false,
                                onPointerSignal: (_) {
                                  if (!HardwareKeyboard.instance.isControlPressed) {
                                    _suppressVerticalScrollSync = false;
                                  }
                                },
                                child: NotificationListener<ScrollEndNotification>(
                                  onNotification: (_) {
                                    _syncVerticalCurrentPage(force: true);
                                    return false;
                                  },
                                  child: ListView.builder(
                                  key: _verticalListKey,
                                  controller: _scrollCtrl,
                                  cacheExtent: 900,
                                  physics: _verticalZoomed
                                      ? const NeverScrollableScrollPhysics()
                                      : const _CtrlZoomAwareBouncingScrollPhysics(),
                                  itemCount: _images.length + (nextEp != null ? 1 : 0),
                                  itemBuilder: (ctx, idx) {
                                    if (idx >= _images.length && nextEp != null) {
                                      final footerPadH = math.max(24.0, sideInsetPx);
                                      return Padding(
                                        padding: EdgeInsets.fromLTRB(footerPadH, 24, footerPadH, 120),
                                        child: LiquidSpringControl(
                                          onTap: () => _switchChapter(nextEp),
                                          child: Container(
                                            height: 50,
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: LiquidTokens.lightSaltMist,
                                              borderRadius: BorderRadius.circular(999),
                                            ),
                                            child: Text(
                                              i18n.fmt(i18n.s.readerNextChapterBarTpl, {
                                                'chapter': i18n.fmt(i18n.s.chapterLabelTpl, {
                                                  'index': nextEp.index,
                                                  'name': i18n.td(nextEp.name),
                                                }).trim(),
                                              }),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: LiquidTokens.lightInk,
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    }
                                    final item = _images[idx];
                                    return _VerticalReaderItem(
                                      index: idx,
                                      onMount: (i, itemCtx) => _verticalItemContexts[i] = itemCtx,
                                      onUnmount: (i, itemCtx) {
                                        if (identical(_verticalItemContexts[i], itemCtx)) {
                                          _verticalItemContexts.remove(i);
                                        }
                                      },
                                      child: Padding(
                                        padding: EdgeInsets.fromLTRB(
                                          sideInsetPx,
                                          0,
                                          sideInsetPx,
                                          settings.readerPageGap.toDouble(),
                                        ),
                                        child: _buildReaderPageImage(
                                          key: ValueKey('${_photoId}_${item.index}'),
                                          fit: BoxFit.fitWidth,
                                          fallbackAspectRatio: _defaultVerticalAspectRatio,
                                          knownAspectRatio: _pageAspectRatios[item.index],
                                          onAspectRatio: (r) => _pageAspectRatios[item.index] = r,
                                          item: item,
                                          listIndex: idx,
                                          cacheWidth: verticalCacheWidth,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                                ),
                              ),
                            )
                          : _mode == MobileReaderMode.doublePage
                              ? PageView.builder(
                                  key: ValueKey('pv_double_${_photoId}_${settings.doublePageRtl}_${settings.doublePageCoverOffset}'),
                                  controller: _pageCtrl,
                                  physics: _pagedZoomed ? const NeverScrollableScrollPhysics() : null,
                                  reverse: settings.doublePageRtl,
                                  itemCount: doubleSpreads.length,
                                  onPageChanged: (spreadIdx) {
                                    if (spreadIdx >= 0 && spreadIdx < doubleSpreads.length) {
                                      _onPageChanged(doubleSpreads[spreadIdx].first);
                                    }
                                  },
                                  itemBuilder: (ctx, spreadIdx) {
                                    final indices = doubleSpreads[spreadIdx];
                                    final ordered = settings.doublePageRtl ? indices.reversed.toList() : indices;
                                    return _ZoomableReaderSlot(
                                      resetSignal: _pagedZoomResetSignal,
                                      dragLock: settings.readerDragLock,
                                      onZoomChanged: (z) {
                                        if (z != _pagedZoomed && mounted) {
                                          setState(() => _pagedZoomed = z);
                                        }
                                      },
                                      child: SizedBox.expand(
                                        child: Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: sideInsetPx,
                                          ),
                                          child: Row(
                                            children: [
                                              for (final pIdx in ordered)
                                                Expanded(
                                                  child: _buildReaderPageImage(
                                                    key: ValueKey('dp_${_photoId}_${_images[pIdx].index}'),
                                                    fit: BoxFit.contain,
                                                    item: _images[pIdx],
                                                    listIndex: pIdx,
                                                    cacheWidth: pagedCacheWidth,
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                )
                              : PageView.builder(
                                  key: ValueKey('pv_${_photoId}_${_mode.name}'),
                                  controller: _pageCtrl,
                                  physics: _pagedZoomed ? const NeverScrollableScrollPhysics() : null,
                                  reverse: _mode == MobileReaderMode.singleRtl,
                                  itemCount: _images.length,
                                  onPageChanged: _onPageChanged,
                                  itemBuilder: (ctx, idx) {
                                    final item = _images[idx];
                                    return _ZoomableReaderSlot(
                                      resetSignal: _pagedZoomResetSignal,
                                      dragLock: settings.readerDragLock,
                                      onZoomChanged: (z) {
                                        if (z != _pagedZoomed && mounted) {
                                          setState(() => _pagedZoomed = z);
                                        }
                                      },
                                      child: SizedBox.expand(
                                        child: Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: sideInsetPx,
                                          ),
                                          child: _buildReaderPageImage(
                                            key: ValueKey('${_photoId}_${item.index}_${_mode.name}'),
                                            fit: BoxFit.contain,
                                            item: item,
                                            listIndex: idx,
                                            cacheWidth: pagedCacheWidth,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
            ),
          ),
          ),
          // Floating shortcut to next chapter on last page in single-page mode
          if (!_loading && _mode != MobileReaderMode.vertical && nextEp != null && !_hudVisible)
            Positioned(
              left: _mode == MobileReaderMode.singleRtl ? 16 : null,
              right: _mode == MobileReaderMode.singleRtl ? null : 16,
              bottom: (bottomPad > 0 ? bottomPad : 12) + 16,
              child: ValueListenableBuilder<int>(
                valueListenable: _pageNotifier,
                builder: (_, pageIdx, __) {
                  final isLastPage = _images.isNotEmpty && pageIdx >= _images.length - 1;
                  if (!isLastPage) return const SizedBox.shrink();
                  return LiquidSpringControl(
                    onTap: () => _switchChapter(nextEp),
                    child: LiquidGlassSurface(
                      variant: LiquidGlassVariant.clear,
                      onDarkScene: true,
                      blurSigma: 8,
                      borderRadius: 999,
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      child: Text(
                        _mode == MobileReaderMode.singleRtl
                            ? i18n.fmt(i18n.s.readerNextChapterRtlTpl, {'index': nextEp.index})
                            : i18n.fmt(i18n.s.readerNextChapterLtrTpl, {'index': nextEp.index}),
                        style: const TextStyle(
                          color: LiquidTokens.lightIce,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          if (_modeBanner != null)
            Positioned(
              top: topPad + 74,
              left: 24,
              right: 24,
              child: IgnorePointer(
                child: Center(
                  child: LiquidGlassSurface(
                    variant: LiquidGlassVariant.clear,
                    onDarkScene: true,
                    blurSigma: 8,
                    borderRadius: 999,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Text(
                      _modeBanner!,
                      textAlign: TextAlign.center,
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
          // Floating Liquid Glass Top Capsule HUD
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
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: LiquidGlassSurface(
                      variant: LiquidGlassVariant.clear,
                      onDarkScene: true,
                      blurSigma: 8,
                      borderRadius: 999,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      child: Row(
                        children: [
                          LiquidSpringControl(
                            onTap: () => Navigator.of(context).pop(),
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: CupertinoColors.white.withValues(alpha: 0.14),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(CupertinoIcons.back, size: 18, color: CupertinoColors.white),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  i18n.td(widget.title),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: CupertinoColors.white,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (curEp != null)
                                  Text(
                                    i18n.fmt(i18n.s.chapterLabelTpl, {'index': curEp.index, 'name': i18n.td(curEp.name)}).trim(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: CupertinoColors.white.withValues(alpha: 0.72),
                                      fontSize: 11,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (_episodes.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            LiquidSpringControl(
                              onTap: _openChapterSheet,
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: CupertinoColors.white.withValues(alpha: 0.14),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  CupertinoIcons.list_bullet,
                                  size: 17,
                                  color: CupertinoColors.white,
                                ),
                              ),
                            ),
                          ],
                          if (widget.adapter == null || widget.adapter!.supportsBookmark) ...[
                            const SizedBox(width: 6),
                            ValueListenableBuilder<int>(
                              valueListenable: _pageNotifier,
                              builder: (_, pageIdx, __) {
                                final curBookmarkId = '${widget.source}:${widget.albumId}:$_photoId:$pageIdx';
                                final isBookmarked =
                                    bookmarks.any((b) => b.bookmarkId == curBookmarkId && !b.deleted);
                                return GestureDetector(
                                  onLongPress: _openBookmarksSheet,
                                  child: LiquidSpringControl(
                                    onTap: () {
                                      ref.read(hybridControllerProvider.notifier).toggleBookmark(
                                            albumId: widget.albumId,
                                            photoId: _photoId,
                                            source: widget.source,
                                            title: widget.title,
                                            chapterTitle: curEp == null ? '' : '第 ${curEp.index} 话 ${curEp.name}'.trim(),
                                            coverUrl: widget.coverUrl,
                                            pageIndex: pageIdx,
                                          );
                                      _showModeBanner(
                                        isBookmarked
                                            ? i18n.s.readerBookmarkToggleRemoved
                                            : i18n.fmt(i18n.s.readerBookmarkToggleSavedTpl, {'page': pageIdx + 1}),
                                      );
                                    },
                                    child: Container(
                                      width: 34,
                                      height: 34,
                                      decoration: BoxDecoration(
                                        color: isBookmarked
                                            ? LiquidTokens.lightIce.withValues(alpha: 0.25)
                                            : CupertinoColors.white.withValues(alpha: 0.14),
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(
                                        isBookmarked ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark,
                                        size: 16,
                                        color: isBookmarked ? LiquidTokens.lightIce : CupertinoColors.white,
                                      ),
                                    ),
                                  ),
                                );
                              },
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
                                        : CupertinoColors.white.withValues(alpha: 0.14),
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    _localShelfIds.isNotEmpty ? CupertinoIcons.star_fill : CupertinoIcons.star,
                                    size: 16,
                                    color: _localShelfIds.isNotEmpty
                                        ? const Color(0xFFFBBF24)
                                        : CupertinoColors.white,
                                  ),
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 6),
                          LiquidSpringControl(
                            onTap: _toggleAutoPlay,
                            child: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: _autoPlay
                                    ? LiquidTokens.lightIce.withValues(alpha: 0.25)
                                    : CupertinoColors.white.withValues(alpha: 0.14),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                _autoPlay ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
                                size: 15,
                                color: _autoPlay ? LiquidTokens.lightIce : CupertinoColors.white,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          LiquidSpringControl(
                            onTap: _openThumbsSheet,
                            child: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: CupertinoColors.white.withValues(alpha: 0.14),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                CupertinoIcons.square_grid_2x2,
                                size: 16,
                                color: CupertinoColors.white,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          LiquidSpringControl(
                            onTap: _openSettingsSheet,
                            child: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: CupertinoColors.white.withValues(alpha: 0.14),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                CupertinoIcons.slider_horizontal_3,
                                size: 16,
                                color: CupertinoColors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          // Floating Liquid Glass Bottom Capsule HUD
          if (_hudMounted && _images.isNotEmpty)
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
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: LiquidGlassSurface(
                      variant: LiquidGlassVariant.clear,
                      onDarkScene: true,
                      blurSigma: 8,
                      borderRadius: LiquidTokens.radiusSheet,
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_images.length > 1)
                            ValueListenableBuilder<int>(
                              valueListenable: _pageNotifier,
                              builder: (_, pageIdx, __) => Row(
                                children: [
                                  Text(
                                    '${pageIdx + 1}',
                                    style: const TextStyle(color: CupertinoColors.white, fontSize: 12),
                                  ),
                                  Expanded(
                                    child: CupertinoSlider(
                                      min: 0,
                                      max: (_images.length - 1).toDouble(),
                                      activeColor: LiquidTokens.lightIce,
                                      value: pageIdx.toDouble().clamp(0, (_images.length - 1).toDouble()),
                                      onChanged: (v) => _jumpToPage(v.round()),
                                    ),
                                  ),
                                  Text(
                                    '${_images.length}',
                                    style: const TextStyle(color: CupertinoColors.white, fontSize: 12),
                                  ),
                                ],
                              ),
                            ),
                          if (_episodes.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: LiquidSpringControl(
                                    onTap: prevEp != null ? () => _switchChapter(prevEp) : null,
                                    child: Opacity(
                                      opacity: prevEp != null ? 1.0 : 0.38,
                                      child: Container(
                                        height: 36,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: CupertinoColors.white.withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          i18n.s.readerPrevChapterBtn,
                                          style: const TextStyle(
                                            color: CupertinoColors.white,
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
                                  onTap: _openChapterSheet,
                                  child: Container(
                                    height: 36,
                                    padding: const EdgeInsets.symmetric(horizontal: 16),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: CupertinoColors.white.withValues(alpha: 0.18),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      i18n.fmt(i18n.s.readerTocBtnTpl, {'count': _episodes.length}),
                                      style: const TextStyle(
                                        color: LiquidTokens.lightIce,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: LiquidSpringControl(
                                    onTap: nextEp != null ? () => _switchChapter(nextEp) : null,
                                    child: Opacity(
                                      opacity: nextEp != null ? 1.0 : 0.38,
                                      child: Container(
                                        height: 36,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: CupertinoColors.white.withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          i18n.s.readerNextChapterBtn,
                                          style: const TextStyle(
                                            color: CupertinoColors.white,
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
                          ],
                          const SizedBox(height: 8),
                          LiquidSegmentedPill<MobileReaderMode>(
                            onDarkScene: true,
                            value: _mode,
                            items: [
                              (value: MobileReaderMode.vertical, label: i18n.s.readerModeVertical),
                              (value: MobileReaderMode.singleLtr, label: i18n.s.readerModeLtr),
                              (value: MobileReaderMode.singleRtl, label: i18n.s.readerModeRtl),
                              (value: MobileReaderMode.doublePage, label: i18n.s.readerModeDouble),
                            ],
                            onChanged: _setReaderMode,
                          ),
                        ],
                      ),
                    ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      );
        },
      ),
    );
  }
}

class _VerticalReaderItem extends StatefulWidget {
  final int index;
  final void Function(int index, BuildContext context) onMount;
  final void Function(int index, BuildContext context) onUnmount;
  final Widget child;

  const _VerticalReaderItem({
    required this.index,
    required this.onMount,
    required this.onUnmount,
    required this.child,
  });

  @override
  State<_VerticalReaderItem> createState() => _VerticalReaderItemState();
}

class _VerticalReaderItemState extends State<_VerticalReaderItem> {
  @override
  void initState() {
    super.initState();
    widget.onMount(widget.index, context);
  }

  @override
  void didUpdateWidget(covariant _VerticalReaderItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) {
      widget.onUnmount(oldWidget.index, context);
      widget.onMount(widget.index, context);
    }
  }

  @override
  void dispose() {
    widget.onUnmount(widget.index, context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class ReaderPageImage extends ConsumerStatefulWidget {
  final Future<ImageProvider?> Function(bool Function() isActive) loader;
  final Future<ImageProvider?> Function(bool Function() isActive)? retryLoader;
  final ImageProvider? initialProvider;
  final BoxFit fit;
  final double? fallbackAspectRatio;
  final double? knownAspectRatio;
  final ValueChanged<double>? onAspectRatio;

  const ReaderPageImage({
    super.key,
    required this.loader,
    this.retryLoader,
    this.initialProvider,
    this.fit = BoxFit.fitWidth,
    this.fallbackAspectRatio,
    this.knownAspectRatio,
    this.onAspectRatio,
  });

  @override
  ConsumerState<ReaderPageImage> createState() => _ReaderPageImageState();
}

class _ReaderPageImageState extends ConsumerState<ReaderPageImage> {
  ImageProvider? _resolvedProvider;
  Future<ImageProvider?>? _future;
  bool _reportedAspect = false;

  bool _isActive() => mounted;

  @override
  void initState() {
    super.initState();
    final init = widget.initialProvider;
    if (init != null) {
      _resolvedProvider = init;
    } else {
      _future = widget.loader(_isActive);
    }
  }

  @override
  void didUpdateWidget(covariant ReaderPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.key != widget.key) {
      _reportedAspect = false;
      final init = widget.initialProvider;
      if (init != null) {
        _resolvedProvider = init;
        _future = null;
      } else {
        _resolvedProvider = null;
        _future = widget.loader(_isActive);
      }
    } else if (_resolvedProvider == null && widget.initialProvider != null) {
      _resolvedProvider = widget.initialProvider;
      _future = null;
    }
  }

  Widget _buildPlaceholder() {
    if (widget.fit == BoxFit.fitWidth) {
      final ratio = widget.knownAspectRatio ?? widget.fallbackAspectRatio;
      if (ratio != null && ratio > 0) {
        return AspectRatio(
          aspectRatio: ratio,
          child: const Center(child: CupertinoActivityIndicator(color: CupertinoColors.white)),
        );
      }
      return const SizedBox(
        height: 360,
        child: Center(child: CupertinoActivityIndicator(color: CupertinoColors.white)),
      );
    }
    return const Center(child: CupertinoActivityIndicator(color: CupertinoColors.white));
  }

  Widget _buildErrorWidget() {
    final btn = CupertinoButton(
      onPressed: () => setState(() {
        _resolvedProvider = null;
        _future = (widget.retryLoader ?? widget.loader)(_isActive);
      }),
      child: Text(ref.watch(appI18nProvider).s.readerImageRetry),
    );
    if (widget.fit == BoxFit.fitWidth) {
      return SizedBox(height: 260, child: Center(child: btn));
    }
    return Center(child: btn);
  }

  Widget _buildImage(ImageProvider provider) {
    if (provider is JmDirectScrambledImageProvider) {
      return JmDirectScrambledImage(
        provider: provider,
        fit: widget.fit,
        width: widget.fit == BoxFit.fitWidth ? double.infinity : null,
        onAspectRatio: widget.knownAspectRatio == null ? widget.onAspectRatio : null,
        loadingBuilder: (_) => _buildPlaceholder(),
        errorBuilder: (_, __, ___) => _buildErrorWidget(),
      );
    }
    return Image(
      image: provider,
      fit: widget.fit,
      width: widget.fit == BoxFit.fitWidth ? double.infinity : null,
      gaplessPlayback: true,
      frameBuilder: (ctx, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || frame != null) {
          if (!_reportedAspect && widget.onAspectRatio != null && widget.knownAspectRatio == null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || _reportedAspect) return;
              final sz = context.size;
              if (sz != null && sz.width > 0 && sz.height > 0) {
                _reportedAspect = true;
                widget.onAspectRatio?.call(sz.width / sz.height);
              }
            });
          }
          return child;
        }
        return _buildPlaceholder();
      },
      errorBuilder: (ctx, _, __) => _buildErrorWidget(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final direct = _resolvedProvider;
    if (direct != null) {
      return _buildImage(direct);
    }
    return FutureBuilder<ImageProvider?>(
      future: _future,
      builder: (ctx, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return _buildPlaceholder();
        }
        if (snap.hasError || !snap.hasData || snap.data == null) {
          return _buildErrorWidget();
        }
        return _buildImage(snap.data!);
      },
    );
  }
}

class _ZoomableReaderSlot extends StatefulWidget {
  final ValueNotifier<int> resetSignal;
  final ValueChanged<bool> onZoomChanged;
  final bool dragLock;
  final Widget child;

  const _ZoomableReaderSlot({
    required this.resetSignal,
    required this.onZoomChanged,
    this.dragLock = false,
    required this.child,
  });

  @override
  State<_ZoomableReaderSlot> createState() => _ZoomableReaderSlotState();
}

class _ZoomableReaderSlotState extends State<_ZoomableReaderSlot> {
  final TransformationController _ctrl = TransformationController();
  bool _zoomed = false;
  Offset? _doubleTapPos;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_handleMatrixChanged);
    widget.resetSignal.addListener(_handleReset);
  }

  @override
  void didUpdateWidget(covariant _ZoomableReaderSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetSignal != widget.resetSignal) {
      oldWidget.resetSignal.removeListener(_handleReset);
      widget.resetSignal.addListener(_handleReset);
    }
  }

  @override
  void dispose() {
    widget.resetSignal.removeListener(_handleReset);
    _ctrl.removeListener(_handleMatrixChanged);
    _ctrl.dispose();
    super.dispose();
  }

  void _handleReset() {
    if (_ctrl.value != Matrix4.identity()) {
      _ctrl.value = Matrix4.identity();
    }
  }

  void _handleMatrixChanged() {
    final nextZoomed = _ctrl.value.getMaxScaleOnAxis() > 1.05;
    if (nextZoomed != _zoomed) {
      _zoomed = nextZoomed;
      widget.onZoomChanged(nextZoomed);
    }
  }

  void _onDoubleTap(BoxConstraints constraints) {
    if (_ctrl.value.getMaxScaleOnAxis() > 1.05) {
      _ctrl.value = Matrix4.identity();
      return;
    }
    final pos = _doubleTapPos ?? Offset(constraints.maxWidth / 2, constraints.maxHeight / 2);
    _ctrl.value = computeDoubleTapZoomMatrix(
      focalPoint: pos,
      viewportWidth: constraints.maxWidth,
      viewportHeight: constraints.maxHeight,
      scale: 2.0,
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, constraints) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
        onDoubleTap: () => _onDoubleTap(constraints),
        child: Listener(
          onPointerSignal: (event) {
            if (isDesktopPlatform &&
                event is PointerScrollEvent &&
                HardwareKeyboard.instance.isControlPressed) {
              _applyWheelZoom(
                _ctrl,
                event,
                constraints.biggest,
                maxScale: 4.0,
              );
            }
          },
          child: InteractiveViewer(
            transformationController: _ctrl,
            minScale: 1.0,
            maxScale: 4.0,
            scaleEnabled: !isDesktopPlatform,
            panEnabled: !isDesktopPlatform || _zoomed,
            boundaryMargin: EdgeInsets.zero,
            panAxis: widget.dragLock ? PanAxis.aligned : PanAxis.free,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _CtrlZoomAwareBouncingScrollPhysics extends BouncingScrollPhysics {
  const _CtrlZoomAwareBouncingScrollPhysics({super.parent});

  @override
  _CtrlZoomAwareBouncingScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return _CtrlZoomAwareBouncingScrollPhysics(parent: buildParent(ancestor));
  }

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) {
    if (isDesktopPlatform && HardwareKeyboard.instance.isControlPressed) {
      return false;
    }
    return super.shouldAcceptUserOffset(position);
  }
}

void _applyWheelZoom(
  TransformationController ctrl,
  PointerScrollEvent event,
  Size viewportSize, {
  required double maxScale,
}) {
  final dy = event.scrollDelta.dy;
  if (dy == 0 || viewportSize.width <= 0 || viewportSize.height <= 0) return;
  final current = ctrl.value.getMaxScaleOnAxis();
  final factor = dy < 0 ? 1.15 : (1.0 / 1.15);
  final nextScale = (current * factor).clamp(1.0, maxScale);
  if ((nextScale - current).abs() < 0.005) return;
  if (nextScale <= 1.01) {
    ctrl.value = Matrix4.identity();
    return;
  }
  final focal = event.localPosition;
  final sceneX = (focal.dx - ctrl.value.storage[12]) / current;
  final sceneY = (focal.dy - ctrl.value.storage[13]) / current;
  final minTx = viewportSize.width * (1.0 - nextScale);
  final minTy = viewportSize.height * (1.0 - nextScale);
  final tx = (focal.dx - sceneX * nextScale).clamp(minTx, 0.0);
  final ty = (focal.dy - sceneY * nextScale).clamp(minTy, 0.0);
  final matrix = Matrix4.diagonal3Values(nextScale, nextScale, 1.0)
    ..setTranslationRaw(tx, ty, 0.0);
  ctrl.value = matrix;
}
