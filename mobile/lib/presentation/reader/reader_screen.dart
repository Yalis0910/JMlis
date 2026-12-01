import 'dart:async';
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

class _InFlightPageLoad {
  final Future<Uint8List> future;
  bool isForeground;

  _InFlightPageLoad(this.future, {required this.isForeground});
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

  final ScrollController _scrollCtrl = ScrollController();
  late PageController _pageCtrl;
  final ValueNotifier<int> _pageNotifier = ValueNotifier<int>(0);
  final _PriorityFetchGate _fetchGate = _PriorityFetchGate(5);
  CancelToken _chapterCancelToken = CancelToken();

  late String _photoId;
  List<ComicEpisode> _episodes = const [];
  List<ChapterImageItem> _images = const [];
  final Map<String, List<ChapterImageItem>> _chapterImagesCache = {};
  final Map<String, _CachedPageBytes> _memCache = {};
  int _memCacheBytes = 0;
  final Map<String, _InFlightPageLoad> _inFlight = {};
  final Map<int, double> _pageAspectRatios = {};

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
      _loadChapter();
      if (_episodes.isEmpty) {
        _loadEpisodes();
      }
    });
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
    _inFlight.clear();
    _pageAspectRatios.clear();
    final imgCache = PaintingBinding.instance.imageCache;
    imgCache.clearLiveImages();
    if (imgCache.currentSizeBytes > 32 * 1024 * 1024) {
      imgCache.clear();
    }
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

  void _onVerticalScroll() {
    if (_suppressVerticalScrollSync ||
        _mode != MobileReaderMode.vertical ||
        _images.isEmpty ||
        !_scrollCtrl.hasClients) {
      return;
    }
    final maxExtent = _scrollCtrl.position.maxScrollExtent;
    if (maxExtent <= 0) return;
    final ratio = (_scrollCtrl.offset / maxExtent).clamp(0.0, 1.0);
    final est = (ratio * (_images.length - 1)).round();
    if (est != _currentPage) {
      _onPageChanged(est);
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
              if (mounted && _scrollCtrl.hasClients && _images.length > 1) {
                final maxExtent = _scrollCtrl.position.maxScrollExtent;
                if (maxExtent > 0) {
                  final target = (maxExtent * safePage) / (_images.length - 1);
                  _scrollCtrl.jumpTo(target);
                }
              }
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

  Uint8List? _peekMemCache(String pid, int itemIndex) => _memCache[_pageKey(pid, itemIndex)]?.bytes;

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

  Future<Uint8List> _loadPageBytesFor(
    String pid,
    ChapterImageItem item, {
    int? listIndex,
    bool foreground = true,
    int distance = 0,
  }) {
    final orderIdx = listIndex ?? math.max(0, item.index - 1);
    final key = _pageKey(pid, item.index);
    final memHit = _memCache[key];
    if (memHit != null) {
      return Future.value(memHit.bytes);
    }
    final existing = _inFlight[key];
    if (existing != null) {
      if (foreground && !existing.isForeground) {
        existing.isForeground = true;
        _fetchGate.boost(key, priority: 0, distance: 0);
      }
      return existing.future;
    }

    final token = _chapterCancelToken;
    late final _InFlightPageLoad inflight;
    final future = () async {
      if (!mounted || token.isCancelled) {
        return Uint8List(0);
      }
      final ctrl = ref.read(hybridControllerProvider.notifier);
      // Local disk cache check runs outside network concurrency gate.
      final cachedFile = await ctrl.getCachedPageFile(pid, item.index);
      if (cachedFile != null) {
        final bytes = await cachedFile.readAsBytes();
        if (mounted &&
            !token.isCancelled &&
            bytes.isNotEmpty &&
            (pid == _photoId || _nextEpisode?.photoId == pid)) {
          _putMemCache(key, bytes, pid, orderIdx);
        }
        return bytes;
      }

      return _fetchGate.run(
        key: key,
        priority: inflight.isForeground ? 0 : 1,
        distance: distance,
        task: () async {
          if (!mounted || token.isCancelled) {
            return Uint8List(0);
          }
          final memReHit = _memCache[key];
          if (memReHit != null) return memReHit.bytes;

          if (!inflight.isForeground && !_isPageRelevant(pid, orderIdx)) {
            if (identical(_inFlight[key], inflight)) {
              _inFlight.remove(key);
            }
            return Uint8List(0);
          }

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
    }();

    inflight = _InFlightPageLoad(future, isForeground: foreground);
    _inFlight[key] = inflight;
    future.whenComplete(() {
      if (identical(_inFlight[key], inflight)) {
        _inFlight.remove(key);
      }
    });
    return future;
  }

  void _schedulePreload(int anchorPage) {
    if (_images.isEmpty) return;
    final preloadCount = ref.read(hybridControllerProvider).settings.preloadCount;
    final pid = _photoId;
    final end = math.min(_images.length - 1, anchorPage + preloadCount);
    _loadPageBytesFor(pid, _images[anchorPage], listIndex: anchorPage, foreground: true)
        .catchError((_) => Uint8List(0));
    if (_mode == MobileReaderMode.doublePage && anchorPage + 1 < _images.length) {
      _loadPageBytesFor(pid, _images[anchorPage + 1], listIndex: anchorPage + 1, foreground: true)
          .catchError((_) => Uint8List(0));
    }
    for (int i = anchorPage + 1; i <= end; i++) {
      _loadPageBytesFor(
        pid,
        _images[i],
        listIndex: i,
        foreground: false,
        distance: i - anchorPage,
      ).catchError((_) => Uint8List(0));
    }

    // Near end of chapter: prefetch next chapter's metadata and first 3 pages
    final nextEp = _nextEpisode;
    if (nextEp != null && anchorPage >= _images.length - 3) {
      _fetchChapterImageList(nextEp.photoId).then((nextImgs) {
        if (!mounted || _photoId != pid) return;
        for (int i = 0; i < math.min(3, nextImgs.length); i++) {
          _loadPageBytesFor(
            nextEp.photoId,
            nextImgs[i],
            listIndex: i,
            foreground: false,
            distance: preloadCount + i + 1,
          ).catchError((_) => Uint8List(0));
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

  void _jumpToPage(int idx) {
    final clamped = idx.clamp(0, _images.isEmpty ? 0 : _images.length - 1);
    _onPageChanged(clamped);
    if (_mode == MobileReaderMode.vertical && _scrollCtrl.hasClients && _images.length > 1) {
      _suppressVerticalScrollSync = true;
      final target = (_scrollCtrl.position.maxScrollExtent * clamped) / (_images.length - 1);
      _scrollCtrl.jumpTo(target);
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
    _inFlight.clear();
    _pageAspectRatios.clear();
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
        if (mounted && _scrollCtrl.hasClients && _images.length > 1) {
          final target = (_scrollCtrl.position.maxScrollExtent * _currentPage) / (_images.length - 1);
          _scrollCtrl.jumpTo(target);
        }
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
      builder: (ctx) => ClipRRect(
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
                                _ReaderPageImage(
                                  key: ValueKey('thumb_${_photoId}_${item.index}'),
                                  fit: BoxFit.cover,
                                  initialBytes: _peekMemCache(_photoId, item.index),
                                  loader: () => _loadPageBytesFor(_photoId, item, listIndex: idx, foreground: true),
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
      ),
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
                                  return _ReaderPageImage(
                                    key: ValueKey('${_photoId}_${item.index}'),
                                    fit: BoxFit.fitWidth,
                                    cacheWidth: verticalCacheWidth,
                                    initialBytes: _peekMemCache(_photoId, item.index),
                                    knownAspectRatio: _pageAspectRatios[item.index],
                                    onAspectRatio: (r) => _pageAspectRatios[item.index] = r,
                                    loader: () => _loadPageBytesFor(_photoId, item, listIndex: idx, foreground: true),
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
                                                child: _ReaderPageImage(
                                                  key: ValueKey('dp_${_photoId}_${_images[pIdx].index}'),
                                                  fit: BoxFit.contain,
                                                  cacheWidth: pagedCacheWidth,
                                                  initialBytes: _peekMemCache(_photoId, _images[pIdx].index),
                                                  loader: () => _loadPageBytesFor(
                                                    _photoId,
                                                    _images[pIdx],
                                                    listIndex: pIdx,
                                                    foreground: true,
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
                                        child: _ReaderPageImage(
                                          key: ValueKey('${_photoId}_${item.index}_${_mode.name}'),
                                          fit: BoxFit.contain,
                                          cacheWidth: pagedCacheWidth,
                                          initialBytes: _peekMemCache(_photoId, item.index),
                                          loader: () => _loadPageBytesFor(
                                            _photoId,
                                            item,
                                            listIndex: idx,
                                            foreground: true,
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

class _ReaderPageImage extends StatefulWidget {
  final Future<Uint8List> Function() loader;
  final Uint8List? initialBytes;
  final BoxFit fit;
  final int? cacheWidth;
  final double? knownAspectRatio;
  final ValueChanged<double>? onAspectRatio;

  const _ReaderPageImage({
    super.key,
    required this.loader,
    this.initialBytes,
    this.fit = BoxFit.fitWidth,
    this.cacheWidth,
    this.knownAspectRatio,
    this.onAspectRatio,
  });

  @override
  State<_ReaderPageImage> createState() => _ReaderPageImageState();
}

class _ReaderPageImageState extends State<_ReaderPageImage> {
  Uint8List? _resolvedBytes;
  Future<Uint8List>? _future;
  bool _reportedAspect = false;

  @override
  void initState() {
    super.initState();
    final init = widget.initialBytes;
    if (init != null && init.isNotEmpty) {
      _resolvedBytes = init;
    } else {
      _future = widget.loader();
    }
  }

  @override
  void didUpdateWidget(covariant _ReaderPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.key != widget.key) {
      _reportedAspect = false;
      final init = widget.initialBytes;
      if (init != null && init.isNotEmpty) {
        _resolvedBytes = init;
        _future = null;
      } else {
        _resolvedBytes = null;
        _future = widget.loader();
      }
    } else if (_resolvedBytes == null &&
        widget.initialBytes != null &&
        widget.initialBytes!.isNotEmpty) {
      _resolvedBytes = widget.initialBytes;
      _future = null;
    }
  }

  Widget _buildImage(Uint8List bytes) {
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
    return Image.memory(
      bytes,
      fit: widget.fit,
      width: widget.fit == BoxFit.fitWidth ? double.infinity : null,
      cacheWidth: widget.cacheWidth,
      gaplessPlayback: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final direct = _resolvedBytes;
    if (direct != null && direct.isNotEmpty) {
      return _buildImage(direct);
    }
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (ctx, snap) {
        if (snap.connectionState != ConnectionState.done) {
          final ratio = widget.knownAspectRatio;
          if (ratio != null && ratio > 0 && widget.fit == BoxFit.fitWidth) {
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
        if (snap.hasError || !snap.hasData || snap.data!.isEmpty) {
          return SizedBox(
            height: 260,
            child: Center(
              child: CupertinoButton(
                onPressed: () => setState(() {
                  _resolvedBytes = null;
                  _future = widget.loader();
                }),
                child: const Text('加载失败，点击重试'),
              ),
            ),
          );
        }
        return _buildImage(snap.data!);
      },
    );
  }
}
