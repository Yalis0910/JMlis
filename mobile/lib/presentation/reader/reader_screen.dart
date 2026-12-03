import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/liquid_glass.dart';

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

class _PriorityFetchGate {
  final int maxConcurrent;
  int _active = 0;
  int _seqCounter = 0;
  final List<_QueuedWaiter> _waiters = [];

  _PriorityFetchGate(this.maxConcurrent);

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
    }
    _active++;
    try {
      return await task();
    } finally {
      _active--;
      if (_waiters.isNotEmpty) {
        _popBestWaiter().completer.complete();
      }
    }
  }
}

class _CachedPageBytes {
  final Uint8List bytes;
  final String pid;
  final int listIndex;

  const _CachedPageBytes(this.bytes, this.pid, this.listIndex);
}

class _InFlightBytesLoad {
  final Future<Uint8List> future;
  bool isForeground;

  _InFlightBytesLoad(this.future, {required this.isForeground});
}

class _InFlightDecodeLoad {
  final Future<ImageProvider?> future;
  bool isForeground;
  final List<bool Function()> activeChecks = [];

  _InFlightDecodeLoad(this.future, {required this.isForeground});

  bool get hasActiveConsumer => activeChecks.any((check) => check());
}

class _WarmImageEntry {
  final ImageProvider provider;
  final Object cacheKey;

  const _WarmImageEntry(this.provider, this.cacheKey);
}

class ReaderScreen extends ConsumerStatefulWidget {
  final String albumId;
  final String photoId;
  final String title;
  final String source;
  final String coverUrl;
  final int initialPage;
  final List<ComicEpisode> initialEpisodes;

  const ReaderScreen({
    super.key,
    required this.albumId,
    required this.photoId,
    required this.title,
    this.source = 'online',
    this.coverUrl = '',
    this.initialPage = 0,
    this.initialEpisodes = const [],
  });

  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends ConsumerState<ReaderScreen> {
  static const int _maxMemCacheBytes = 140 * 1024 * 1024;
  static const int _maxPreDecodeAhead = 4;
  static const double _defaultVerticalAspectRatio = 0.72;

  final ScrollController _scrollCtrl = ScrollController();
  final GlobalKey _verticalListKey = GlobalKey();
  late PageController _pageCtrl;
  final ValueNotifier<int> _pageNotifier = ValueNotifier<int>(0);
  final _PriorityFetchGate _fetchGate = _PriorityFetchGate(5);
  final _PriorityFetchGate _decodeGate = _PriorityFetchGate(4);
  CancelToken _chapterCancelToken = CancelToken();

  late String _photoId;
  List<ComicEpisode> _episodes = const [];
  List<ChapterImageItem> _images = const [];
  final Map<String, List<ChapterImageItem>> _chapterImagesCache = {};
  final Map<String, _CachedPageBytes> _memCache = {};
  int _memCacheBytes = 0;
  final Map<String, String> _localPathCache = {};
  final Map<String, _InFlightBytesLoad> _inFlightBytes = {};
  final Map<String, _InFlightDecodeLoad> _inFlightDecodes = {};
  final Map<String, _WarmImageEntry> _warmProviders = {};
  final Set<ImageProvider> _trackedImageProviders = {};
  final Map<int, double> _pageAspectRatios = {};
  final Map<int, BuildContext> _verticalItemContexts = {};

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
  String? _modeBanner;
  Timer? _bannerTimer;

  @override
  void initState() {
    super.initState();
    _photoId = widget.photoId;
    _episodes = widget.initialEpisodes;
    _currentPage = widget.initialPage;
    _pageNotifier.value = widget.initialPage;
    _mode = ref.read(hybridControllerProvider).settings.readerMode;
    _pageCtrl = PageController(initialPage: widget.initialPage);
    _scrollCtrl.addListener(_onVerticalScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncLayoutMetrics();
      _loadChapter();
      if (_episodes.isEmpty) {
        _loadEpisodes();
      }
    });
  }

  void _syncLayoutMetrics() {
    if (!mounted) return;
    final mq = MediaQuery.maybeOf(context);
    if (mq == null) return;
    _lastStageWidth = mq.size.width > 0 ? mq.size.width : _lastStageWidth;
    final dpr = mq.devicePixelRatio > 0 ? mq.devicePixelRatio : 2.5;
    _lastVerticalCacheWidth = (_lastStageWidth * dpr).round().clamp(480, 1600);
    _lastPagedCacheWidth = (_lastStageWidth * dpr * 1.25).round().clamp(720, 2048);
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
    _bannerTimer?.cancel();
    _hudUnmountTimer?.cancel();
    if (!_chapterCancelToken.isCancelled) {
      _chapterCancelToken.cancel('reader disposed');
    }
    _memCache.clear();
    _memCacheBytes = 0;
    _localPathCache.clear();
    _inFlightBytes.clear();
    _inFlightDecodes.clear();
    _pageAspectRatios.clear();
    _verticalItemContexts.clear();
    _evictTrackedReaderImages();
    _scrollCtrl.removeListener(_onVerticalScroll);
    _scrollCtrl.dispose();
    _pageCtrl.dispose();
    _pageNotifier.dispose();
    super.dispose();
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

  void _onVerticalScroll() {
    if (_suppressVerticalScrollSync ||
        _mode != MobileReaderMode.vertical ||
        _images.isEmpty ||
        !_scrollCtrl.hasClients) {
      return;
    }
    final listBox = _verticalListKey.currentContext?.findRenderObject() as RenderBox?;
    if (listBox == null || !listBox.hasSize) return;
    final visible = _collectVerticalExtents(listBox);
    if (visible.isEmpty) return;
    final nextPage = resolveVerticalCurrentPage(
      visibleExtents: visible,
      viewportHeight: listBox.size.height,
      scrollOffset: _scrollCtrl.offset,
      maxScrollExtent: _scrollCtrl.position.maxScrollExtent,
      itemCount: _images.length,
      fallbackPage: _currentPage,
    );
    if (nextPage != _currentPage) {
      _onPageChanged(nextPage);
    }
  }

  Future<List<ChapterImageItem>> _fetchChapterImageList(String targetPhotoId) async {
    final cached = _chapterImagesCache[targetPhotoId];
    if (cached != null && cached.isNotEmpty) return cached;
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
            _loadError = '未获取到章节图片，请检查网络或切换线路后重试';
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
                _pageCtrl.jumpToPage(safePage);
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

  void _putMemCache(String key, Uint8List bytes, String pid, int listIndex) {
    final prev = _memCache.remove(key);
    if (prev != null) {
      _memCacheBytes -= prev.bytes.lengthInBytes;
    }
    _memCache[key] = _CachedPageBytes(bytes, pid, listIndex);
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

  Future<String?> _resolveLocalFilePath(String pid, ChapterImageItem item, String pageKey) async {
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

    final ctrl = ref.read(hybridControllerProvider.notifier);
    final cachedFile = await ctrl.getCachedPageFile(pid, item.index);
    if (cachedFile != null) {
      _localPathCache[pageKey] = cachedFile.path;
      return cachedFile.path;
    }
    _localPathCache[pageKey] = '';
    return null;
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
    late final _InFlightBytesLoad inflight;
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

        final ctrl = ref.read(hybridControllerProvider.notifier);
        final bytes = await ctrl.activeSource.fetchChapterImageBytes(
          item,
          cancelToken: token,
          fastDecode: true,
        );
        if (mounted &&
            !token.isCancelled &&
            bytes.isNotEmpty &&
            (pid == _photoId || _nextEpisode?.photoId == pid)) {
          _putMemCache(key, bytes, pid, orderIdx);
        }
        return bytes;
      },
    );

    inflight = _InFlightBytesLoad(future, isForeground: foreground);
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
  }) async {
    final orderIdx = listIndex ?? math.max(0, item.index - 1);
    final pageKey = _pageKey(pid, item.index);
    final decodeKey = _decodeKey(pid, item.index, cacheWidth);
    final token = _chapterCancelToken;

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

    late final _InFlightDecodeLoad inflight;
    final future = () async {
      if (!mounted || token.isCancelled) return null;

      // For online pages, start fetching compressed bytes first so decode gate isn't blocked on I/O.
      String? localPath = await _resolveLocalFilePath(pid, item, pageKey);
      Uint8List? remoteBytes;
      if (localPath == null) {
        remoteBytes = _memCache[pageKey]?.bytes;
        if (remoteBytes == null) {
          remoteBytes = await _fetchRemoteBytes(
            pid,
            item,
            orderIdx: orderIdx,
            foreground: foreground,
            distance: distance,
          );
        }
        if (!mounted || token.isCancelled || remoteBytes.isEmpty) {
          return null;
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

          final ImageProvider baseProvider;
          if (localPath != null) {
            baseProvider = FileImage(File(localPath));
          } else {
            final bytes = remoteBytes ?? _memCache[pageKey]?.bytes;
            if (bytes == null || bytes.isEmpty) return null;
            baseProvider = MemoryImage(bytes);
          }

          final sizedProvider = ResizeImage.resizeIfNeeded(cacheWidth, null, baseProvider);
          await _preDecodeAndRecordAspect(sizedProvider, item, decodeKey);
          if (!mounted || token.isCancelled) return null;
          return sizedProvider;
        },
      );
    }();

    inflight = _InFlightDecodeLoad(future, isForeground: foreground);
    if (isActive != null) {
      inflight.activeChecks.add(isActive);
    }
    _inFlightDecodes[decodeKey] = inflight;
    future.whenComplete(() {
      if (identical(_inFlightDecodes[decodeKey], inflight)) {
        _inFlightDecodes.remove(decodeKey);
      }
    });
    return future;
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
    var cover = widget.coverUrl;
    if (cover.isEmpty) {
      for (final h in ref.read(hybridControllerProvider).history) {
        if (h.albumId == widget.albumId && h.coverUrl.isNotEmpty) {
          cover = h.coverUrl;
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
    );
  }

  void _flushHistorySave({bool deferred = false}) {
    if (!_hasPendingHistory || _images.isEmpty) return;
    _hasPendingHistory = false;
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final rec = _buildHistoryRecord();
    if (deferred) {
      Future.microtask(() => ctrl.recordReading(rec));
    } else {
      ctrl.recordReading(rec);
    }
  }

  void _onPageChanged(int idx) {
    final clamped = idx.clamp(0, _images.isEmpty ? 0 : _images.length - 1);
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

  void _switchChapter(ComicEpisode target) {
    if (target.photoId == _photoId) return;
    _historyDebounce?.cancel();
    _flushHistorySave();
    if (!_chapterCancelToken.isCancelled) {
      _chapterCancelToken.cancel('chapter switched');
    }
    _chapterCancelToken = CancelToken();
    _inFlightBytes.clear();
    _inFlightDecodes.clear();
    _localPathCache.clear();
    _pageAspectRatios.clear();
    _verticalItemContexts.clear();
    _evictTrackedReaderImages();
    _suppressVerticalScrollSync = false;
    if (_mode != MobileReaderMode.vertical) {
      final oldCtrl = _pageCtrl;
      _pageCtrl = PageController(initialPage: 0);
      WidgetsBinding.instance.addPostFrameCallback((_) => oldCtrl.dispose());
    }
    _currentPage = 0;
    _pageNotifier.value = 0;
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

    switch (next) {
      case MobileReaderMode.vertical:
        _showModeBanner('条漫模式 · 上下连续滚动');
        break;
      case MobileReaderMode.singleLtr:
        _showModeBanner('左→右模式 · 点击右侧或向左滑翻下一页');
        break;
      case MobileReaderMode.singleRtl:
        _showModeBanner('日漫模式 · 点击左侧或向右滑翻下一页');
        break;
      case MobileReaderMode.doublePage:
        _showModeBanner('双页模式 · 适合平板或横屏跨页阅读');
        break;
    }
  }

  void _stepPage(int delta) {
    if (_images.isEmpty) return;
    if (_mode == MobileReaderMode.doublePage) {
      final spreads = _computeDoubleSpreads(ref.read(hybridControllerProvider).settings);
      final curSpread = _spreadIndexForPage(_currentPage, spreads);
      final targetSpread = curSpread + delta;
      if (targetSpread < 0) {
        _showModeBanner(_prevEpisode != null ? '已到第 1 页 · 可切换上一话' : '已经是第 1 页');
        return;
      }
      if (targetSpread >= spreads.length) {
        _showModeBanner(_nextEpisode != null ? '已到本话末页 · 点击「下一话」继续' : '已经是最后一页');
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
      _showModeBanner(_prevEpisode != null ? '已到第 1 页 · 可切换上一话' : '已经是第 1 页');
      return;
    }
    if (target >= _images.length) {
      _showModeBanner(_nextEpisode != null ? '已到本话末页 · 点击「下一话」继续' : '已经是最后一页');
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
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) {
        final mq = MediaQuery.of(ctx);
        final thumbCacheWidth = ((mq.size.width / 4) * mq.devicePixelRatio).round().clamp(140, 320);
        return ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.tinted,
            borderRadius: LiquidTokens.radiusSheet,
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: mq.size.height * 0.62,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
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
                    const SizedBox(height: 12),
                    Text('快速跳页 (共 ${_images.length} 页)', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 12),
                    Expanded(
                      child: GridView.builder(
                        physics: const BouncingScrollPhysics(),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 4,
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
                                  ReaderPageImage(
                                    key: ValueKey('thumb_${_photoId}_${item.index}'),
                                    fit: BoxFit.cover,
                                    initialProvider: _peekWarmProvider(
                                      _photoId,
                                      item.index,
                                      cacheWidth: thumbCacheWidth,
                                    ),
                                    loader: (isActive) => _loadPageImageProvider(
                                      _photoId,
                                      item,
                                      listIndex: idx,
                                      cacheWidth: thumbCacheWidth,
                                      foreground: true,
                                      isActive: isActive,
                                    ),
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
          ),
        );
      },
    );
  }

  void _openChapterSheet() {
    if (_episodes.isEmpty) return;
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final ordered = _epReverse ? _episodes.reversed.toList() : _episodes;
          return ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
            child: LiquidGlassSurface(
              variant: LiquidGlassVariant.tinted,
              borderRadius: LiquidTokens.radiusSheet,
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
              child: SafeArea(
                top: false,
                child: SizedBox(
                  height: MediaQuery.of(ctx).size.height * 0.62,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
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
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '章节目录 (${_episodes.length})',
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
                                _epReverse ? '倒序' : '正序',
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
                              final ep = ordered[idx];
                              final active = ep.photoId == _photoId;
                              return Container(
                                color: active ? LiquidTokens.accentSoft(ctx) : null,
                                child: CupertinoListTile(
                                  title: Text(
                                    '第 ${ep.index} 话 ${ep.name}'.trim(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                                      color: active ? LiquidTokens.accentStrong(ctx) : LiquidTokens.ink(ctx),
                                    ),
                                  ),
                                  trailing: active
                                      ? Text(
                                          '当前',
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
            ),
          );
        },
      ),
    );
  }

  void _openSettingsSheet() {
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => Consumer(
        builder: (ctx, modalRef, _) {
          final settings = modalRef.watch(hybridControllerProvider).settings;
          final ctrl = modalRef.read(hybridControllerProvider.notifier);
          return ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
            child: LiquidGlassSurface(
              variant: LiquidGlassVariant.tinted,
              borderRadius: LiquidTokens.radiusSheet,
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 26),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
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
                    const SizedBox(height: 14),
                    const Text('阅读器设置', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 14),
                    LiquidSolidCard(
                      padding: EdgeInsets.zero,
                      child: Column(
                        children: [
                          CupertinoListTile(
                            title: const Text('双页日漫方向 (右→左)'),
                            trailing: CupertinoSwitch(
                              activeTrackColor: LiquidTokens.accent(ctx),
                              value: settings.doublePageRtl,
                              onChanged: (v) => ctrl.updateSettings(settings.copyWith(doublePageRtl: v)),
                            ),
                          ),
                          Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                          CupertinoListTile(
                            title: const Text('双页封面单独成页'),
                            trailing: CupertinoSwitch(
                              activeTrackColor: LiquidTokens.accent(ctx),
                              value: settings.doublePageCoverOffset,
                              onChanged: (v) => ctrl.updateSettings(settings.copyWith(doublePageCoverOffset: v)),
                            ),
                          ),
                          Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                          CupertinoListTile(
                            title: const Text('预加载张数'),
                            subtitle: const Text('阅读时后台提前解密后续页面'),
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
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<ActiveMode>(
      hybridControllerProvider.select((s) => s.activeMode),
      (prev, next) {
        if (prev != null && prev != next && _images.isEmpty && !_loading) {
          _loadChapter();
          if (_episodes.isEmpty) _loadEpisodes();
        }
      },
    );

    final mq = MediaQuery.of(context);
    final topPad = mq.padding.top;
    final bottomPad = mq.padding.bottom;
    final stageWidth = mq.size.width;
    final dpr = mq.devicePixelRatio;
    final verticalCacheWidth = (stageWidth * dpr).round().clamp(480, 1600);
    final pagedCacheWidth = (stageWidth * dpr * 1.25).round().clamp(720, 2048);
    if (stageWidth > 0) _lastStageWidth = stageWidth;
    _lastVerticalCacheWidth = verticalCacheWidth;
    _lastPagedCacheWidth = pagedCacheWidth;

    final settings = ref.watch(hybridControllerProvider.select((s) => s.settings));
    final bookmarks = ref.watch(hybridControllerProvider.select((s) => s.bookmarks));
    final curEp = _currentEpisode;
    final prevEp = _prevEpisode;
    final nextEp = _nextEpisode;
    final doubleSpreads = _mode == MobileReaderMode.doublePage ? _computeDoubleSpreads(settings) : const <List<int>>[];

    return CupertinoPageScaffold(
      backgroundColor: const Color(0xFF080D10),
      child: Stack(
        children: [
          RepaintBoundary(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapUp: (details) => _handleStageTapUp(details, stageWidth),
              child: _loading
                  ? const Center(child: CupertinoActivityIndicator(color: CupertinoColors.white))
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
                                  color: CupertinoColors.white.withValues(alpha: 0.65),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  _loadError ?? '未能加载章节图片',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: CupertinoColors.white.withValues(alpha: 0.85),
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
                                  child: const Text('重新加载', style: TextStyle(color: CupertinoColors.white)),
                                ),
                              ],
                            ),
                          ),
                        )
                      : _mode == MobileReaderMode.vertical
                          ? Listener(
                              onPointerDown: (_) => _suppressVerticalScrollSync = false,
                              onPointerSignal: (_) => _suppressVerticalScrollSync = false,
                              child: ListView.builder(
                                key: _verticalListKey,
                                controller: _scrollCtrl,
                                cacheExtent: 900,
                                physics: const BouncingScrollPhysics(),
                                itemCount: _images.length + (nextEp != null ? 1 : 0),
                                itemBuilder: (ctx, idx) {
                                  if (idx >= _images.length && nextEp != null) {
                                    return Padding(
                                      padding: const EdgeInsets.fromLTRB(24, 24, 24, 120),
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
                                            '继续阅读下一话：第 ${nextEp.index} 话 ${nextEp.name}'.trim(),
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
                                    child: ReaderPageImage(
                                      key: ValueKey('${_photoId}_${item.index}'),
                                      fit: BoxFit.fitWidth,
                                      fallbackAspectRatio: _defaultVerticalAspectRatio,
                                      knownAspectRatio: _pageAspectRatios[item.index],
                                      onAspectRatio: (r) => _pageAspectRatios[item.index] = r,
                                      initialProvider: _peekWarmProvider(
                                        _photoId,
                                        item.index,
                                        cacheWidth: verticalCacheWidth,
                                      ),
                                      loader: (isActive) => _loadPageImageProvider(
                                        _photoId,
                                        item,
                                        listIndex: idx,
                                        cacheWidth: verticalCacheWidth,
                                        foreground: true,
                                        isActive: isActive,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            )
                          : _mode == MobileReaderMode.doublePage
                              ? PageView.builder(
                                  key: ValueKey('pv_double_${_photoId}_${settings.doublePageRtl}_${settings.doublePageCoverOffset}'),
                                  controller: _pageCtrl,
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
                                    return InteractiveViewer(
                                      minScale: 1.0,
                                      maxScale: 4.0,
                                      child: SizedBox.expand(
                                        child: Row(
                                          children: [
                                            for (final pIdx in ordered)
                                              Expanded(
                                                child: ReaderPageImage(
                                                  key: ValueKey('dp_${_photoId}_${_images[pIdx].index}'),
                                                  fit: BoxFit.contain,
                                                  initialProvider: _peekWarmProvider(
                                                    _photoId,
                                                    _images[pIdx].index,
                                                    cacheWidth: pagedCacheWidth,
                                                  ),
                                                  loader: (isActive) => _loadPageImageProvider(
                                                    _photoId,
                                                    _images[pIdx],
                                                    listIndex: pIdx,
                                                    cacheWidth: pagedCacheWidth,
                                                    foreground: true,
                                                    isActive: isActive,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                )
                              : PageView.builder(
                                  key: ValueKey('pv_${_photoId}_${_mode.name}'),
                                  controller: _pageCtrl,
                                  reverse: _mode == MobileReaderMode.singleRtl,
                                  itemCount: _images.length,
                                  onPageChanged: _onPageChanged,
                                  itemBuilder: (ctx, idx) {
                                    final item = _images[idx];
                                    return InteractiveViewer(
                                      minScale: 1.0,
                                      maxScale: 4.0,
                                      child: SizedBox.expand(
                                        child: ReaderPageImage(
                                          key: ValueKey('${_photoId}_${item.index}_${_mode.name}'),
                                          fit: BoxFit.contain,
                                          initialProvider: _peekWarmProvider(
                                            _photoId,
                                            item.index,
                                            cacheWidth: pagedCacheWidth,
                                          ),
                                          loader: (isActive) => _loadPageImageProvider(
                                            _photoId,
                                            item,
                                            listIndex: idx,
                                            cacheWidth: pagedCacheWidth,
                                            foreground: true,
                                            isActive: isActive,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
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
                            ? '← 下一话：第 ${nextEp.index} 话'
                            : '下一话：第 ${nextEp.index} 话 →',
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
                                  widget.title,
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
                                    '第 ${curEp.index} 话 ${curEp.name}'.trim(),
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
                          const SizedBox(width: 6),
                          ValueListenableBuilder<int>(
                            valueListenable: _pageNotifier,
                            builder: (_, pageIdx, __) {
                              final curBookmarkId = '${widget.source}:${widget.albumId}:$_photoId:$pageIdx';
                              final isBookmarked =
                                  bookmarks.any((b) => b.bookmarkId == curBookmarkId && !b.deleted);
                              return LiquidSpringControl(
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
                                  _showModeBanner(isBookmarked ? '已移除本页书签' : '已收藏第 ${pageIdx + 1} 页书签');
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
                              );
                            },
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
                          const SizedBox(width: 6),
                          ValueListenableBuilder<int>(
                            valueListenable: _pageNotifier,
                            builder: (_, pageIdx, __) => Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: CupertinoColors.white.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '${_images.isEmpty ? 0 : pageIdx + 1}/${_images.length}',
                                style: const TextStyle(
                                  color: LiquidTokens.lightIce,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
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
                                        child: const Text(
                                          '‹ 上一话',
                                          style: TextStyle(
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
                                      '目录 (${_episodes.length})',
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
                                        child: const Text(
                                          '下一话 ›',
                                          style: TextStyle(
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
                            items: const [
                              (value: MobileReaderMode.vertical, label: '条漫'),
                              (value: MobileReaderMode.singleLtr, label: '左→右'),
                              (value: MobileReaderMode.singleRtl, label: '日漫'),
                              (value: MobileReaderMode.doublePage, label: '双页'),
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
        ],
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

class ReaderPageImage extends StatefulWidget {
  final Future<ImageProvider?> Function(bool Function() isActive) loader;
  final ImageProvider? initialProvider;
  final BoxFit fit;
  final double? fallbackAspectRatio;
  final double? knownAspectRatio;
  final ValueChanged<double>? onAspectRatio;

  const ReaderPageImage({
    super.key,
    required this.loader,
    this.initialProvider,
    this.fit = BoxFit.fitWidth,
    this.fallbackAspectRatio,
    this.knownAspectRatio,
    this.onAspectRatio,
  });

  @override
  State<ReaderPageImage> createState() => _ReaderPageImageState();
}

class _ReaderPageImageState extends State<ReaderPageImage> {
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
  void didUpdateWidget(covariant _ReaderPageImage oldWidget) {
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
        _future = widget.loader(_isActive);
      }),
      child: const Text('加载失败，点击重试'),
    );
    if (widget.fit == BoxFit.fitWidth) {
      return SizedBox(height: 260, child: Center(child: btn));
    }
    return Center(child: btn);
  }

  Widget _buildImage(ImageProvider provider) {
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
