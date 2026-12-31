import 'dart:async';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../../plugins/storage/plugin_library_store.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/desktop_ui.dart';
import 'plugin_detail_screen.dart';
import 'plugin_feed_player_controller.dart';
import 'plugin_ui_primitives.dart';
import 'plugin_widgets.dart';
import 'video_player_screen.dart';

/// Vertical TikTok/Reels-style short-video immersive stream backed by a SINGLE
/// shared [PluginFeedPlayerController]. Can be embedded directly inside
/// `PluginBrowseScreen` (sharing already-loaded items/cursors) or pushed
/// standalone.
class PluginShortVideoFeedView extends ConsumerStatefulWidget {
  final InstalledPluginRecord plugin;
  final List<PluginWorkItem> items;
  final int initialIndex;
  final bool hasNext;
  final bool loadingMore;
  final VoidCallback? onLoadMore;
  final VoidCallback? onBack;
  final VoidCallback? onSwitchToGrid;
  final VoidCallback? onOpenLayoutPicker;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenFilter;
  final bool hasFilters;
  final int modifiedFilterCount;
  final List<PluginFeedDef> feeds;
  final String activeFeedKey;
  final ValueChanged<String>? onSelectFeed;
  final ValueChanged<PluginSearchTarget>? onOpenSearchTarget;
  final PluginFeedPlayerController? externalPlayerController;
  final bool enableNativePlayer;

  const PluginShortVideoFeedView({
    super.key,
    required this.plugin,
    required this.items,
    this.initialIndex = 0,
    this.hasNext = false,
    this.loadingMore = false,
    this.onLoadMore,
    this.onBack,
    this.onSwitchToGrid,
    this.onOpenLayoutPicker,
    this.onOpenSearch,
    this.onOpenFilter,
    this.hasFilters = false,
    this.modifiedFilterCount = 0,
    this.feeds = const [],
    this.activeFeedKey = '',
    this.onSelectFeed,
    this.onOpenSearchTarget,
    this.externalPlayerController,
    this.enableNativePlayer = true,
  });

  @override
  ConsumerState<PluginShortVideoFeedView> createState() =>
      _PluginShortVideoFeedViewState();
}

class _PluginShortVideoFeedViewState
    extends ConsumerState<PluginShortVideoFeedView> {
  late final PageController _pageCtrl;
  late final PluginFeedPlayerController _playerCtrl;
  late final bool _ownsPlayer;
  final FocusNode _focusNode = FocusNode(debugLabel: 'short_video_feed');

  int _activeIndex = 0;
  final Set<int> _privacyRevealedIndices = {};
  final Map<String, bool> _likedOverrides = {};
  final Map<String, int> _likeReqGen = {};
  bool _longPressBoosting = false;
  IconData? _centerFeedbackIcon;
  String? _centerFeedbackText;
  Timer? _feedbackTimer;
  DateTime _lastWheelAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _desktopSidePanelOpen = false;
  Offset? _heartBurstPos;
  int _heartBurstSeq = 0;
  Timer? _heartBurstTimer;

  // Desktop theater sidebar comment state
  String _sidebarWorkId = '';
  List<PluginComment> _sidebarComments = const [];
  bool _sidebarCommentsLoading = false;
  bool _sidebarCommentsLoadingMore = false;
  bool _sidebarCommentsHasNext = false;
  String? _sidebarCommentCursor;
  int _sidebarCommentPage = 1;
  Object? _sidebarCommentsError;
  final Map<String, List<PluginComment>> _sidebarReplies = {};
  final Set<String> _sidebarLoadingReplies = {};
  final Map<String, Object> _sidebarReplyErrors = {};

  @override
  void initState() {
    super.initState();
    _activeIndex = widget.items.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, widget.items.length - 1);
    _pageCtrl = PageController(initialPage: _activeIndex);
    _ownsPlayer = widget.externalPlayerController == null;
    _playerCtrl = widget.externalPlayerController ??
        PluginFeedPlayerController(
          enableNativePlayer: widget.enableNativePlayer,
        );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.items.isNotEmpty) {
        _activateIndex(_activeIndex);
      }
    });
  }

  @override
  void didUpdateWidget(covariant PluginShortVideoFeedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.items.isNotEmpty &&
        (oldWidget.items.isEmpty ||
            (_activeIndex < widget.items.length &&
                oldWidget.items.length > _activeIndex &&
                oldWidget.items[_activeIndex].id != widget.items[_activeIndex].id))) {
      _privacyRevealedIndices.clear();
      if (_activeIndex >= widget.items.length) {
        _activeIndex = 0;
        if (_pageCtrl.hasClients) _pageCtrl.jumpToPage(0);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.items.isNotEmpty) _activateIndex(_activeIndex);
      });
    }
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    _heartBurstTimer?.cancel();
    _pageCtrl.dispose();
    _focusNode.dispose();
    if (_ownsPlayer) {
      _playerCtrl.dispose();
    } else {
      unawaited(_playerCtrl.stop());
    }
    super.dispose();
  }

  void _triggerHeartBurst(Offset pos) {
    _heartBurstTimer?.cancel();
    setState(() {
      _heartBurstPos = pos;
      _heartBurstSeq++;
    });
    _heartBurstTimer = Timer(const Duration(milliseconds: 780), () {
      if (mounted) setState(() => _heartBurstPos = null);
    });
  }

  Future<void> _loadSidebarComments(PluginWorkItem item, {bool loadMore = false}) async {
    if (!widget.plugin.manifest.capabilities.comments) return;
    if (loadMore && (_sidebarCommentsLoadingMore || !_sidebarCommentsHasNext)) return;
    final targetWorkId = item.id;
    final nextPage = loadMore ? _sidebarCommentPage + 1 : 1;
    setState(() {
      if (loadMore) {
        _sidebarCommentsLoadingMore = true;
      } else {
        _sidebarWorkId = targetWorkId;
        _sidebarComments = const [];
        _sidebarReplies.clear();
        _sidebarLoadingReplies.clear();
        _sidebarReplyErrors.clear();
        _sidebarCommentCursor = null;
        _sidebarCommentPage = 1;
        _sidebarCommentsHasNext = false;
        _sidebarCommentsLoading = true;
        _sidebarCommentsError = null;
      }
    });
    try {
      final res = await ref.read(pluginControllerProvider.notifier).fetchComments(
            widget.plugin.key,
            targetWorkId,
            page: nextPage,
            cursor: loadMore ? _sidebarCommentCursor : null,
          );
      if (!mounted || _sidebarWorkId != targetWorkId) return;
      setState(() {
        if (loadMore) {
          final seen = _sidebarComments.where((e) => e.id.isNotEmpty).map((e) => e.id).toSet();
          final merged = List<PluginComment>.from(_sidebarComments);
          for (final c in res.items) {
            if (c.id.isNotEmpty && !seen.add(c.id)) continue;
            merged.add(c);
          }
          _sidebarComments = merged;
        } else {
          _sidebarComments = res.items;
        }
        _sidebarCommentPage = nextPage;
        _sidebarCommentCursor = res.cursor;
        _sidebarCommentsHasNext = res.hasNext;
        _sidebarCommentsLoading = false;
        _sidebarCommentsLoadingMore = false;
      });
    } catch (e) {
      if (!mounted || _sidebarWorkId != targetWorkId) return;
      setState(() {
        _sidebarCommentsLoading = false;
        _sidebarCommentsLoadingMore = false;
        if (!loadMore) _sidebarCommentsError = e;
      });
    }
  }

  Future<void> _loadSidebarReplies(String commentId) async {
    if (_sidebarWorkId.isEmpty || _sidebarLoadingReplies.contains(commentId)) return;
    final targetWorkId = _sidebarWorkId;
    setState(() {
      _sidebarLoadingReplies.add(commentId);
      _sidebarReplyErrors.remove(commentId);
    });
    try {
      final res = await ref.read(pluginControllerProvider.notifier).fetchComments(
            widget.plugin.key,
            targetWorkId,
            parentId: commentId,
          );
      if (!mounted || _sidebarWorkId != targetWorkId) return;
      setState(() {
        _sidebarReplies[commentId] = res.items;
        _sidebarLoadingReplies.remove(commentId);
      });
    } catch (e) {
      if (!mounted || _sidebarWorkId != targetWorkId) return;
      setState(() {
        _sidebarLoadingReplies.remove(commentId);
        _sidebarReplyErrors[commentId] = e;
      });
    }
  }

  String _episodeIdFor(PluginWorkItem item) {
    final firstVideo = item.media.where((m) => m.isVideo).firstOrNull;
    if (firstVideo != null && firstVideo.chapterId.isNotEmpty) {
      return firstVideo.chapterId;
    }
    return item.id;
  }

  String _slotIdFor(int index, PluginWorkItem item) =>
      'short::${widget.plugin.key}::${item.id}::$index';

  void _activateIndex(int index) {
    if (index < 0 || index >= widget.items.length) return;
    final item = widget.items[index];
    final privacy =
        ref.read(hybridControllerProvider).settings.coverPrivacyMode;
    final guarded =
        privacy != CoverPrivacyMode.show && !_privacyRevealedIndices.contains(index);
    final ctrl = ref.read(pluginControllerProvider.notifier);

    if (guarded) {
      unawaited(_playerCtrl.stop());
    } else {
      unawaited(
        _playerCtrl.activate(
          slotId: _slotIdFor(index, item),
          controller: ctrl,
          plugin: widget.plugin,
          workId: item.id,
          episodeId: _episodeIdFor(item),
          loop: true,
          autoPlay: true,
        ),
      );
    }

    // Background prefetch next video sources (in-memory only, 25s TTL) & covers.
    if (index + 1 < widget.items.length) {
      final nextItem = widget.items[index + 1];
      ctrl.prefetchVideoSources(
        widget.plugin.key,
        workId: nextItem.id,
        episodeId: _episodeIdFor(nextItem),
      );
      if (nextItem.cover.isNotEmpty) {
        unawaited(
          ctrl.fetchCoverFile(
            pluginKey: widget.plugin.key,
            coverUrl: nextItem.cover,
          ),
        );
      }
    }
    if (index + 2 < widget.items.length && widget.items[index + 2].cover.isNotEmpty) {
      unawaited(
        ctrl.fetchCoverFile(
          pluginKey: widget.plugin.key,
          coverUrl: widget.items[index + 2].cover,
        ),
      );
    }

    if (index >= widget.items.length - 3 &&
        widget.hasNext &&
        !widget.loadingMore) {
      widget.onLoadMore?.call();
    }

    if (_desktopSidePanelOpen && _sidebarWorkId != item.id) {
      unawaited(_loadSidebarComments(item));
    }
  }

  void _showCenterFeedback(IconData icon, [String? text]) {
    _feedbackTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _centerFeedbackIcon = icon;
      _centerFeedbackText = text;
    });
    _feedbackTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) {
        setState(() {
          _centerFeedbackIcon = null;
          _centerFeedbackText = null;
        });
      }
    });
  }

  void _goToPage(int next) {
    if (widget.items.isEmpty) return;
    final clamped = next.clamp(0, widget.items.length - 1);
    if (clamped == _activeIndex) return;
    unawaited(
      _pageCtrl.animateToPage(
        clamped,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  Future<void> _toggleLikeOrFavorite(PluginWorkItem item, {bool forceLike = false}) async {
    if (widget.plugin.manifest.capabilities.interaction) {
      final prev = _likedOverrides[item.id] ?? (item.isLiked == true);
      final next = forceLike ? true : !prev;
      final reqGen = (_likeReqGen[item.id] ?? 0) + 1;
      _likeReqGen[item.id] = reqGen;
      setState(() => _likedOverrides[item.id] = next);
      _showCenterFeedback(CupertinoIcons.heart_fill, next ? '已点赞' : '已取消赞');
      try {
        final res = await ref.read(pluginControllerProvider.notifier).invokeInteraction(
              widget.plugin.key,
              workId: item.id,
              type: 'like',
              value: next,
            );
        if (!mounted || _likeReqGen[item.id] != reqGen) return;
        if (!res.ok) {
          setState(() => _likedOverrides[item.id] = prev);
          _showCenterFeedback(
            CupertinoIcons.exclamationmark_circle,
            res.message.isNotEmpty ? res.message : '点赞失败',
          );
          return;
        }
        setState(() => _likedOverrides[item.id] = res.liked ?? next);
      } catch (_) {
        if (!mounted || _likeReqGen[item.id] != reqGen) return;
        setState(() => _likedOverrides[item.id] = prev);
        _showCenterFeedback(CupertinoIcons.exclamationmark_circle, '点赞失败');
      }
      return;
    }
    final lib = ref.read(pluginLibraryProvider.notifier);
    final wasFav = ref.read(pluginLibraryProvider).isFavorite(widget.plugin.key, item.id);
    if (!forceLike || !wasFav) {
      await lib.toggleFavorite(
        sourceKey: widget.plugin.key,
        workId: item.id,
        mediaType: PluginMediaType.video,
        title: item.title,
        cover: item.cover,
        authors: item.authors,
        category: item.category,
      );
    }
    _showCenterFeedback(CupertinoIcons.bookmark_fill, !wasFav || forceLike ? '已收藏' : '已取消收藏');
  }

  Future<void> _openFullVideoPlayer(PluginWorkItem item) async {
    final posSec = _playerCtrl.position.inSeconds;
    final epId = _episodeIdFor(item);
    final indexAtPush = _activeIndex;
    final itemIdAtPush = item.id;
    unawaited(_playerCtrl.stop());
    await Navigator.of(context, rootNavigator: true).push(
      CupertinoPageRoute(
        builder: (_) => VideoPlayerScreen(
          pluginKey: widget.plugin.key,
          workId: item.id,
          episodeId: epId,
          title: item.title,
          coverUrl: item.cover,
          initialPositionSeconds: posSec,
          episodes: [
            PluginChapter(
              id: epId,
              title: item.title,
              mediaType: PluginMediaType.video,
            ),
          ],
          isLive: widget.plugin.manifest.category.trim().toLowerCase() == 'live',
        ),
      ),
    );
    if (mounted &&
        _activeIndex == indexAtPush &&
        _activeIndex >= 0 &&
        _activeIndex < widget.items.length &&
        widget.items[_activeIndex].id == itemIdAtPush &&
        !_playerCtrl.isSlotActive(_slotIdFor(_activeIndex, widget.items[_activeIndex]))) {
      _activateIndex(_activeIndex);
    }
  }

  Future<void> _openDetail(PluginWorkItem item) async {
    final indexAtPush = _activeIndex;
    final itemIdAtPush = item.id;
    unawaited(_playerCtrl.stop());
    await Navigator.of(context, rootNavigator: true).push(
      CupertinoPageRoute(
        builder: (_) => PluginDetailScreen(
          pluginKey: widget.plugin.key,
          workId: item.id,
          preview: item,
        ),
      ),
    );
    if (mounted &&
        _activeIndex == indexAtPush &&
        _activeIndex >= 0 &&
        _activeIndex < widget.items.length &&
        widget.items[_activeIndex].id == itemIdAtPush &&
        !_playerCtrl.isSlotActive(_slotIdFor(_activeIndex, widget.items[_activeIndex]))) {
      _activateIndex(_activeIndex);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (widget.onBack != null) {
        widget.onBack!();
      } else {
        Navigator.of(context).maybePop();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.keyJ) {
      _goToPage(_activeIndex + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.keyK) {
      _goToPage(_activeIndex - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      if (_activeIndex >= 0 && _activeIndex < widget.items.length) {
        final slotId = _slotIdFor(_activeIndex, widget.items[_activeIndex]);
        if (!_playerCtrl.isSlotActive(slotId)) {
          _activateIndex(_activeIndex);
          _showCenterFeedback(CupertinoIcons.play_fill);
          return KeyEventResult.handled;
        }
      }
      final wasPlaying = _playerCtrl.playing;
      unawaited(_playerCtrl.togglePlayPause());
      _showCenterFeedback(
        wasPlaying ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      unawaited(_playerCtrl.toggleMute());
      _showCenterFeedback(
        _playerCtrl.muted ? CupertinoIcons.volume_off : CupertinoIcons.volume_up,
        _playerCtrl.muted ? '静音' : '恢复声音',
      );
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final now = DateTime.now();
    if (now.difference(_lastWheelAt).inMilliseconds < 350) return;
    if (event.scrollDelta.dy > 20) {
      _lastWheelAt = now;
      _goToPage(_activeIndex + 1);
    } else if (event.scrollDelta.dy < -20) {
      _lastWheelAt = now;
      _goToPage(_activeIndex - 1);
    }
  }

  Widget _buildSlide(BuildContext context, int idx, PluginWorkItem item, bool desktop) {
    final i18n = ref.watch(appI18nProvider);
    final privacy = ref.watch(
      hybridControllerProvider.select((s) => s.settings.coverPrivacyMode),
    );
    final libState = ref.watch(pluginLibraryProvider);
    final isFav = libState.isFavorite(widget.plugin.key, item.id);
    final isLiked = _likedOverrides[item.id] ?? (item.isLiked == true);
    final isPrivacyGuarded =
        privacy != CoverPrivacyMode.show && !_privacyRevealedIndices.contains(idx);
    final slotId = _slotIdFor(idx, item);
    final authorName = item.effectiveAuthorName;
    final authorAvatar = item.author?.avatar ?? '';

    Widget videoLayer = ListenableBuilder(
      listenable: _playerCtrl,
      builder: (ctx, _) {
        final isActive = _playerCtrl.isSlotActive(slotId);
        final vc = _playerCtrl.videoController;
        final loading = isActive && _playerCtrl.loading;
        final error = isActive ? _playerCtrl.error : null;
        final playing = isActive && _playerCtrl.playing;
        final pos = isActive ? _playerCtrl.position : Duration.zero;
        final dur = isActive ? _playerCtrl.duration : Duration.zero;
        final buf = isActive ? _playerCtrl.buffered : Duration.zero;

        return Stack(
          fit: StackFit.expand,
          children: [
            if (isActive && !isPrivacyGuarded && vc != null)
              Video(
                controller: vc,
                controls: NoVideoControls,
                fit: BoxFit.contain,
              )
            else if (item.cover.isNotEmpty)
              PluginCoverImage(
                pluginKey: widget.plugin.key,
                url: item.cover,
                borderRadius: 0,
                fit: BoxFit.contain,
                fallbackIcon: CupertinoIcons.play_rectangle,
                allowPreview: false,
              ),

            if (isPrivacyGuarded)
              Container(
                color: const Color(0xCC0D1418),
                alignment: Alignment.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      CupertinoIcons.eye_slash,
                      size: 36,
                      color: CupertinoColors.white,
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      '隐私模式已开启，已暂停自动播放',
                      style: TextStyle(color: CupertinoColors.white, fontSize: 13.5),
                    ),
                    const SizedBox(height: 12),
                    CupertinoButton.filled(
                      key: ValueKey('short_video_privacy_reveal_$idx'),
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                      onPressed: () {
                        setState(() => _privacyRevealedIndices.add(idx));
                        _activateIndex(idx);
                      },
                      child: const Text('预览当前视频', style: TextStyle(fontSize: 13.5)),
                    ),
                  ],
                ),
              )
            else
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () {
                  if (!_playerCtrl.isSlotActive(slotId)) {
                    if (idx == _activeIndex) {
                      _activateIndex(idx);
                      _showCenterFeedback(CupertinoIcons.play_fill);
                    }
                    return;
                  }
                  final wasPlaying = _playerCtrl.playing;
                  unawaited(_playerCtrl.togglePlayPause());
                  _showCenterFeedback(
                    wasPlaying ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
                  );
                },
                onDoubleTapDown: (d) => _triggerHeartBurst(d.localPosition),
                onDoubleTap: () => unawaited(_toggleLikeOrFavorite(item, forceLike: true)),
                onLongPressStart: (_) {
                  if (!isActive) return;
                  _longPressBoosting = true;
                  unawaited(_playerCtrl.setRate(VideoPlayerScreen.longPressBoostRate));
                  _showCenterFeedback(CupertinoIcons.forward_fill, '2.0x 倍速');
                },
                onLongPressEnd: (_) {
                  if (!_longPressBoosting) return;
                  _longPressBoosting = false;
                  unawaited(_playerCtrl.setRate(1.0));
                },
                onLongPressCancel: () {
                  if (!_longPressBoosting) return;
                  _longPressBoosting = false;
                  unawaited(_playerCtrl.setRate(1.0));
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (loading)
                      const Center(
                        child: CupertinoActivityIndicator(
                          radius: 15,
                          color: CupertinoColors.white,
                        ),
                      )
                    else if (error != null)
                      Center(
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 28),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: const Color(0xCC000000),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                error,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: CupertinoColors.white,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 10),
                              CupertinoButton(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 6,
                                ),
                                minimumSize: Size.zero,
                                color: CupertinoColors.white.withValues(alpha: 0.2),
                                onPressed: () => _activateIndex(idx),
                                child: const Text(
                                  '重试播放',
                                  style: TextStyle(
                                    color: CupertinoColors.white,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    else if (isActive && !playing)
                      Center(
                        child: Container(
                          width: 60,
                          height: 60,
                          decoration: const BoxDecoration(
                            color: Color(0x70000000),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            CupertinoIcons.play_fill,
                            color: CupertinoColors.white,
                            size: 28,
                          ),
                        ),
                      ),
                    if (_heartBurstPos != null && idx == _activeIndex)
                      Positioned(
                        left: _heartBurstPos!.dx - 38,
                        top: _heartBurstPos!.dy - 38,
                        child: IgnorePointer(
                          child: TweenAnimationBuilder<double>(
                            key: ValueKey('heart_burst_$_heartBurstSeq'),
                            tween: Tween(begin: 0.0, end: 1.0),
                            duration: const Duration(milliseconds: 680),
                            curve: Curves.easeOutBack,
                            builder: (_, t, child) {
                              final scale = t < 0.4 ? (0.4 + t * 2.1) : (1.24 - (t - 0.4) * 0.35);
                              final opacity = t > 0.55 ? (1.0 - (t - 0.55) / 0.45).clamp(0.0, 1.0) : 1.0;
                              return Opacity(
                                opacity: opacity,
                                child: Transform.scale(scale: scale, child: child),
                              );
                            },
                            child: const Icon(
                              CupertinoIcons.heart_fill,
                              size: 76,
                              color: CupertinoColors.systemPink,
                              shadows: [Shadow(color: Color(0x88000000), blurRadius: 16)],
                            ),
                          ),
                        ),
                      ),
                    if (_centerFeedbackIcon != null && idx == _activeIndex)
                      IgnorePointer(
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0x99000000),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _centerFeedbackIcon,
                                  size: 28,
                                  color: CupertinoColors.white,
                                ),
                                if (_centerFeedbackText != null) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    _centerFeedbackText!,
                                    style: const TextStyle(
                                      color: CupertinoColors.white,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),

            // Bottom gradient + metadata + scrubber
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: EdgeInsets.fromLTRB(16, 36, 76, desktop ? 16 : 22),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Color(0xD9000000), Color(0x00000000)],
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (authorName.isNotEmpty)
                        GestureDetector(
                          onTap: () {
                            final target = item.author?.search ??
                                PluginSearchTarget(keyword: authorName);
                            widget.onOpenSearchTarget?.call(target);
                          },
                          child: Text(
                            '@${i18n.td(authorName)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: CupertinoColors.white,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      const SizedBox(height: 4),
                      Text(
                        i18n.td(item.title),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: CupertinoColors.white,
                          fontSize: 13.5,
                          height: 1.35,
                        ),
                      ),
                      if (item.tags.isNotEmpty) ...[
                        const SizedBox(height: 7),
                        Wrap(
                          spacing: 6,
                          runSpacing: 5,
                          children: [
                            for (final tag in item.tags.take(4))
                              MouseRegion(
                                cursor: widget.onOpenSearchTarget != null
                                    ? SystemMouseCursors.click
                                    : SystemMouseCursors.basic,
                                child: GestureDetector(
                                  onTap: widget.onOpenSearchTarget == null
                                      ? null
                                      : () => widget.onOpenSearchTarget!(
                                            PluginSearchTarget(keyword: tag),
                                          ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                                    decoration: BoxDecoration(
                                      color: const Color(0x520F1920),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: CupertinoColors.white.withValues(alpha: 0.2),
                                        width: 0.6,
                                      ),
                                    ),
                                    child: Text(
                                      '#${i18n.td(tag)}',
                                      style: const TextStyle(
                                        color: CupertinoColors.white,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                      if (isActive && dur > Duration.zero) ...[
                        const SizedBox(height: 8),
                        VideoProgressBar(
                          position: pos,
                          duration: dur,
                          buffered: buf,
                          onSeek: (target) => unawaited(_playerCtrl.seek(target)),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),

            // Right-hand vertical action rail
            Positioned(
              right: 12,
              bottom: desktop ? 28 : 42,
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (authorAvatar.isNotEmpty || authorName.isNotEmpty) ...[
                      GestureDetector(
                        onTap: authorName.isEmpty
                            ? null
                            : () {
                                final target = item.author?.search ??
                                    PluginSearchTarget(keyword: authorName);
                                widget.onOpenSearchTarget?.call(target);
                              },
                        child: authorAvatar.isNotEmpty
                            ? PluginCoverImage(
                                pluginKey: widget.plugin.key,
                                url: authorAvatar,
                                width: 42,
                                height: 42,
                                borderRadius: 999,
                                allowPreview: false,
                              )
                            : Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  color: CupertinoColors.white.withValues(alpha: 0.2),
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  authorName.characters.first.toUpperCase(),
                                  style: const TextStyle(
                                    color: CupertinoColors.white,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    _ShortVideoRailButton(
                      icon: isLiked ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                      color: isLiked ? CupertinoColors.systemPink : CupertinoColors.white,
                      label: item.effectiveLikesLabel.isNotEmpty
                          ? item.effectiveLikesLabel
                          : '赞',
                      onTap: () => unawaited(_toggleLikeOrFavorite(item)),
                    ),
                    const SizedBox(height: 14),
                    _ShortVideoRailButton(
                      icon: isFav ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark,
                      color: isFav ? CupertinoColors.systemYellow : CupertinoColors.white,
                      label: isFav ? '已藏' : '收藏',
                      onTap: () => unawaited(
                        ref.read(pluginLibraryProvider.notifier).toggleFavorite(
                              sourceKey: widget.plugin.key,
                              workId: item.id,
                              mediaType: PluginMediaType.video,
                              title: item.title,
                              cover: item.cover,
                              authors: item.authors,
                              category: item.category,
                            ),
                      ),
                    ),
                    if (widget.plugin.manifest.capabilities.comments) ...[
                      const SizedBox(height: 14),
                      _ShortVideoRailButton(
                        icon: CupertinoIcons.chat_bubble_fill,
                        label: item.effectiveCommentCount != null
                            ? formatPluginCount(item.effectiveCommentCount!)
                            : '评论',
                        onTap: () => unawaited(
                          showPluginCommentsSheet(
                            context,
                            pluginKey: widget.plugin.key,
                            workId: item.id,
                            title: item.title,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    _ShortVideoRailButton(
                      icon: _playerCtrl.muted
                          ? CupertinoIcons.volume_off
                          : CupertinoIcons.volume_up,
                      label: _playerCtrl.muted ? '静音' : '声音',
                      onTap: () => unawaited(_playerCtrl.toggleMute()),
                    ),
                    const SizedBox(height: 14),
                    _ShortVideoRailButton(
                      icon: CupertinoIcons.fullscreen,
                      label: '全屏',
                      onTap: () => unawaited(_openFullVideoPlayer(item)),
                    ),
                    const SizedBox(height: 14),
                    _ShortVideoRailButton(
                      icon: CupertinoIcons.info_circle,
                      label: '详情',
                      onTap: () => unawaited(_openDetail(item)),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );

    if (!desktop) return videoLayer;

    // Desktop theater mode: Ambient Glow strictly gated on CoverPrivacyMode.show.
    final showAmbientGlow =
        privacy == CoverPrivacyMode.show && item.cover.trim().isNotEmpty;

    return Stack(
      fit: StackFit.expand,
      children: [
        if (showAmbientGlow)
          Positioned.fill(
            child: RepaintBoundary(
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 48, sigmaY: 48),
                child: PluginCoverImage(
                  pluginKey: widget.plugin.key,
                  url: item.cover,
                  borderRadius: 0,
                  fit: BoxFit.cover,
                  allowPreview: false,
                ),
              ),
            ),
          )
        else
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF0E181E), Color(0xFF070C0F), Color(0xFF132028)],
              ),
            ),
          ),
        const ColoredBox(color: Color(0xCC0A0F14)),
        Row(
          children: [
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      boxShadow: [
                        BoxShadow(
                          color: CupertinoColors.black.withValues(alpha: 0.55),
                          blurRadius: 40,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: videoLayer,
                  ),
                ),
              ),
            ),
            if (_desktopSidePanelOpen)
              CupertinoTheme(
                data: CupertinoThemeData(
                  brightness: Brightness.dark,
                  textTheme: LiquidTokens.buildTextTheme(dark: true),
                ),
                child: Container(
                  key: const ValueKey('short_video_theater_sidebar'),
                  width: 360,
                  decoration: BoxDecoration(
                    color: const Color(0xF0111920),
                    border: Border(
                      left: BorderSide(
                        color: CupertinoColors.white.withValues(alpha: 0.12),
                        width: 0.7,
                      ),
                    ),
                  ),
                  padding: const EdgeInsets.fromLTRB(16, 68, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (authorName.isNotEmpty) ...[
                        Row(
                          children: [
                            if (authorAvatar.isNotEmpty)
                              PluginCoverImage(
                                pluginKey: widget.plugin.key,
                                url: authorAvatar,
                                width: 32,
                                height: 32,
                                borderRadius: 999,
                                allowPreview: false,
                              )
                            else
                              Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  color: LiquidTokens.darkIce.withValues(alpha: 0.16),
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  authorName.characters.first.toUpperCase(),
                                  style: const TextStyle(
                                    color: LiquidTokens.darkIce,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Text(
                                '@${i18n.td(authorName)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: LiquidTokens.darkInk,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                      ],
                      Text(
                        i18n.td(item.title),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: LiquidTokens.darkInk,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          height: 1.35,
                        ),
                      ),
                      if (item.effectiveContent.isNotEmpty &&
                          item.effectiveContent != item.title) ...[
                        const SizedBox(height: 6),
                        Text(
                          i18n.td(item.effectiveContent),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: LiquidTokens.darkMuted,
                            fontSize: 12.5,
                            height: 1.45,
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        minimumSize: Size.zero,
                        color: CupertinoColors.white.withValues(alpha: 0.11),
                        borderRadius: BorderRadius.circular(10),
                        onPressed: () => unawaited(_openDetail(item)),
                        child: const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(CupertinoIcons.info_circle, size: 14.5, color: CupertinoColors.white),
                            SizedBox(width: 6),
                            Text(
                              '打开完整详情 / 下载',
                              style: TextStyle(
                                color: CupertinoColors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(height: 0.6, color: CupertinoColors.white.withValues(alpha: 0.12)),
                      const SizedBox(height: 10),
                      Text(
                        widget.plugin.manifest.capabilities.comments
                            ? '评论 (${_sidebarComments.length})'
                            : '评论',
                        style: const TextStyle(
                          color: LiquidTokens.darkInk,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Expanded(
                        child: widget.plugin.manifest.capabilities.comments
                            ? PluginCommentThreadView(
                                pluginKey: widget.plugin.key,
                                items: _sidebarComments,
                                i18n: i18n,
                                loading: _sidebarCommentsLoading,
                                loadingMore: _sidebarCommentsLoadingMore,
                                hasNext: _sidebarCommentsHasNext,
                                error: _sidebarCommentsError,
                                loadedReplies: _sidebarReplies,
                                loadingReplyIds: _sidebarLoadingReplies,
                                replyErrors: _sidebarReplyErrors,
                                onRetry: () => unawaited(_loadSidebarComments(item)),
                                onLoadMore: () => unawaited(
                                  _loadSidebarComments(item, loadMore: true),
                                ),
                                onLoadReplies: (cid) => unawaited(_loadSidebarReplies(cid)),
                                scrollable: true,
                                padding: const EdgeInsets.only(top: 4, bottom: 12),
                              )
                            : Center(
                                child: Text(
                                  '此源未提供评论功能',
                                  style: TextStyle(
                                    color: LiquidTokens.darkMuted,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final desktop = isDesktopLayout(context);

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Listener(
        onPointerSignal: _handlePointerSignal,
        child: CupertinoPageScaffold(
          backgroundColor: CupertinoColors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (widget.items.isEmpty)
                const Center(
                  child: Text(
                    '暂无短视频内容',
                    style: TextStyle(color: CupertinoColors.white),
                  ),
                )
              else
                PageView.builder(
                  controller: _pageCtrl,
                  scrollDirection: Axis.vertical,
                  itemCount: widget.items.length,
                  onPageChanged: (idx) {
                    setState(() {
                      _activeIndex = idx;
                      // Reset privacy reveal on slide change so next video stays protected.
                      _privacyRevealedIndices.removeWhere((i) => i != idx);
                    });
                    _activateIndex(idx);
                  },
                  itemBuilder: (ctx, idx) =>
                      _buildSlide(ctx, idx, widget.items[idx], desktop),
                ),

              // Floating top capsule bar (Back, Feeds, Filter, Search, Grid toggle)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xB8000000), Color(0x00000000)],
                      ),
                    ),
                    child: Row(
                      children: [
                        CupertinoButton(
                          key: const ValueKey('short_video_back_btn'),
                          padding: const EdgeInsets.all(6),
                          minimumSize: Size.zero,
                          onPressed: widget.onBack ?? () => Navigator.of(context).maybePop(),
                          child: const Icon(
                            CupertinoIcons.back,
                            size: 21,
                            color: CupertinoColors.white,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: widget.feeds.length > 1 && widget.onSelectFeed != null
                              ? SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      for (final f in widget.feeds)
                                        Padding(
                                          padding: const EdgeInsets.only(right: 6),
                                          child: CupertinoButton(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 4,
                                            ),
                                            minimumSize: Size.zero,
                                            color: f.key == widget.activeFeedKey
                                                ? CupertinoColors.white.withValues(alpha: 0.28)
                                                : CupertinoColors.black.withValues(alpha: 0.3),
                                            borderRadius: BorderRadius.circular(999),
                                            onPressed: () => widget.onSelectFeed!(f.key),
                                            child: Text(
                                              f.label,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: f.key == widget.activeFeedKey
                                                    ? FontWeight.w700
                                                    : FontWeight.w500,
                                                color: CupertinoColors.white,
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                )
                              : Text(
                                  widget.plugin.manifest.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: CupertinoColors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                        ),
                        if (widget.hasFilters && widget.onOpenFilter != null)
                          CupertinoButton(
                            key: const ValueKey('short_video_filter_btn'),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                            minimumSize: Size.zero,
                            onPressed: widget.onOpenFilter,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  CupertinoIcons.slider_horizontal_3,
                                  size: 18,
                                  color: CupertinoColors.white,
                                ),
                                if (widget.modifiedFilterCount > 0) ...[
                                  const SizedBox(width: 3),
                                  Text(
                                    '${widget.modifiedFilterCount}',
                                    style: const TextStyle(
                                      color: CupertinoColors.systemYellow,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        if (widget.onOpenSearch != null)
                          CupertinoButton(
                            key: const ValueKey('short_video_search_btn'),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                            minimumSize: Size.zero,
                            onPressed: widget.onOpenSearch,
                            child: const Icon(
                              CupertinoIcons.search,
                              size: 18,
                              color: CupertinoColors.white,
                            ),
                          ),
                        if (desktop)
                          CupertinoButton(
                            key: const ValueKey('short_video_sidebar_toggle_btn'),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                            minimumSize: Size.zero,
                            onPressed: () {
                              final next = !_desktopSidePanelOpen;
                              setState(() => _desktopSidePanelOpen = next);
                              if (next && widget.items.isNotEmpty) {
                                final current = widget.items[_activeIndex];
                                if (_sidebarWorkId != current.id) {
                                  unawaited(_loadSidebarComments(current));
                                }
                              }
                            },
                            child: Icon(
                              CupertinoIcons.sidebar_right,
                              size: 18,
                              color: _desktopSidePanelOpen
                                  ? LiquidTokens.lightIce
                                  : CupertinoColors.white,
                            ),
                          ),
                        if (widget.onSwitchToGrid != null)
                          CupertinoButton(
                            key: const ValueKey('short_video_grid_toggle_btn'),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                            minimumSize: Size.zero,
                            onPressed: widget.onSwitchToGrid,
                            child: const Icon(
                              CupertinoIcons.square_grid_2x2,
                              size: 19,
                              color: CupertinoColors.white,
                            ),
                          ),
                        if (widget.onOpenLayoutPicker != null)
                          CupertinoButton(
                            key: const ValueKey('short_video_layout_picker_btn'),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                            minimumSize: Size.zero,
                            onPressed: widget.onOpenLayoutPicker,
                            child: const Icon(
                              CupertinoIcons.ellipsis_circle,
                              size: 19,
                              color: CupertinoColors.white,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),

              // Desktop frosted glass prev/next rail + subtle keycap hints
              if (desktop && widget.items.length > 1)
                Positioned(
                  left: 18,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 5),
                          decoration: BoxDecoration(
                            color: const Color(0x7A0F1920),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: CupertinoColors.white.withValues(alpha: 0.16),
                              width: 0.7,
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CupertinoButton(
                                padding: const EdgeInsets.all(7),
                                minimumSize: Size.zero,
                                onPressed: _activeIndex > 0
                                    ? () => _goToPage(_activeIndex - 1)
                                    : null,
                                child: Icon(
                                  CupertinoIcons.chevron_up,
                                  size: 17,
                                  color: _activeIndex > 0
                                      ? CupertinoColors.white
                                      : CupertinoColors.white.withValues(alpha: 0.3),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 4),
                                child: Text(
                                  '${_activeIndex + 1}\n—\n${widget.items.length}',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 10,
                                    height: 1.05,
                                    fontWeight: FontWeight.w600,
                                    color: CupertinoColors.white.withValues(alpha: 0.78),
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ),
                              CupertinoButton(
                                padding: const EdgeInsets.all(7),
                                minimumSize: Size.zero,
                                onPressed: _activeIndex < widget.items.length - 1
                                    ? () => _goToPage(_activeIndex + 1)
                                    : null,
                                child: Icon(
                                  CupertinoIcons.chevron_down,
                                  size: 17,
                                  color: _activeIndex < widget.items.length - 1
                                      ? CupertinoColors.white
                                      : CupertinoColors.white.withValues(alpha: 0.3),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        CupertinoTheme(
                          data: const CupertinoThemeData(brightness: Brightness.dark),
                          child: const Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              DesktopKeycapBadge(label: '↑↓'),
                              SizedBox(height: 4),
                              DesktopKeycapBadge(label: 'Space'),
                              SizedBox(height: 4),
                              DesktopKeycapBadge(label: 'M'),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ShortVideoRailButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _ShortVideoRailButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color = CupertinoColors.white,
  });

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: const Color(0x750F1920),
                shape: BoxShape.circle,
                border: Border.all(
                  color: CupertinoColors.white.withValues(alpha: 0.22),
                  width: 0.7,
                ),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 21, color: color),
            ),
            if (label.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                label,
                style: const TextStyle(
                  color: CupertinoColors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  shadows: [Shadow(color: Color(0xAA000000), blurRadius: 4)],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
