import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/desktop/desktop_window_service.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../plugins/media/local_media_proxy_server.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../../plugins/storage/plugin_library_store.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/liquid_glass.dart';

/// Cross-platform video player backed by `media_kit` + `LocalMediaProxyServer`.
/// Always resolves video URLs fresh (never disk-cached) and revokes the active
/// loopback proxy session token immediately on close or boss-key hide.
class VideoLongPressBoostHelper {
  const VideoLongPressBoostHelper._();

  static bool canStartBoost({
    required bool loading,
    required bool hasError,
    required bool hasSource,
    required bool playing,
    required bool alreadyBoosting,
    required double baseRate,
  }) {
    return !loading &&
        !hasError &&
        hasSource &&
        playing &&
        !alreadyBoosting &&
        baseRate < VideoPlayerScreen.longPressBoostRate;
  }

  static double targetRate({
    required double baseRate,
    required bool boosting,
  }) {
    return boosting ? VideoPlayerScreen.longPressBoostRate : baseRate;
  }
}

class VideoGestureOverlay extends StatelessWidget {
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onLongPressStart;
  final VoidCallback onLongPressEnd;
  final VoidCallback onLongPressCancel;

  const VideoGestureOverlay({
    super.key,
    required this.onTap,
    required this.onDoubleTap,
    required this.onLongPressStart,
    required this.onLongPressEnd,
    required this.onLongPressCancel,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onDoubleTap: onDoubleTap,
      onLongPressStart: (_) => onLongPressStart(),
      onLongPressEnd: (_) => onLongPressEnd(),
      onLongPressCancel: onLongPressCancel,
      child: const SizedBox.expand(),
    );
  }
}

class VideoPlayerScreen extends ConsumerStatefulWidget {
  static const List<double> supportedSpeeds = [0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0];
  static const double longPressBoostRate = 2.0;

  static PluginVideoSource selectInitialSource(List<PluginVideoSource> sources) {
    return sources.where((s) => s.preferred).firstOrNull ?? sources.first;
  }

  final String pluginKey;
  final String workId;
  final String episodeId;
  final String title;
  final String coverUrl;
  final int initialPositionSeconds;
  final List<PluginChapter> episodes;
  final String? localFilePath;
  final String? offlineQualityLabel;
  final List<({String id, String title, String filePath, String qualityLabel})> offlineEpisodes;
  final void Function(String episodeId, int positionSeconds, int durationSeconds)? onOfflineProgress;

  const VideoPlayerScreen({
    super.key,
    required this.pluginKey,
    required this.workId,
    required this.episodeId,
    required this.title,
    this.coverUrl = '',
    this.initialPositionSeconds = 0,
    this.episodes = const [],
    this.localFilePath,
    this.offlineQualityLabel,
    this.offlineEpisodes = const [],
    this.onOfflineProgress,
  });

  @override
  ConsumerState<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends ConsumerState<VideoPlayerScreen> {
  late final Player _player;
  late final VideoController _videoController;
  final FocusNode _focusNode = FocusNode(debugLabel: 'video_player');
  final List<StreamSubscription<dynamic>> _subs = [];
  CancelToken _resolveCancel = CancelToken();

  late String _episodeId;
  List<PluginVideoSource> _sources = const [];
  PluginVideoSource? _activeSource;
  String? _activeProxyToken;

  bool _loading = true;
  Object? _error;
  bool _playing = false;
  bool _muted = false;
  bool _controlsVisible = true;
  double _rate = 1.0;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Timer? _hideTimer;
  Timer? _progressSaveTimer;
  Timer? _centerFeedbackTimer;
  bool _longPressBoosting = false;
  IconData? _centerFeedbackIcon;
  VoidCallback? _prevBossKeyHook;
  late final PluginLibraryNotifier _libNotifier;
  bool _initialSeekApplied = false;
  int _openGeneration = 0;

  @override
  void initState() {
    super.initState();
    _episodeId = widget.episodeId;
    _libNotifier = ref.read(pluginLibraryProvider.notifier);
    _player = Player();
    _videoController = VideoController(_player);

    // Safe Android hwdec fallback under proxy / weak network conditions.
    if (Platform.isAndroid && _player.platform is NativePlayer) {
      unawaited(
        (_player.platform as NativePlayer).setProperty('hwdec', 'mediacodec-copy'),
      );
    }

    _subs.add(_player.stream.playing.listen((v) {
      if (!v && _longPressBoosting) {
        _endLongPressBoost();
      }
      if (mounted) setState(() => _playing = v);
    }));
    _subs.add(_player.stream.position.listen((v) {
      if (mounted) setState(() => _position = v);
    }));
    _subs.add(_player.stream.duration.listen((v) {
      if (mounted) setState(() => _duration = v);
    }));
    _subs.add(_player.stream.volume.listen((v) {
      if (mounted) setState(() => _muted = v <= 0.1);
    }));
    _subs.add(_player.stream.error.listen((err) {
      if (!mounted) return;
      final msg = err.trim();
      if (msg.isNotEmpty) {
        setState(() {
          _error = msg;
          _loading = false;
        });
      }
    }));

    if (isDesktopPlatform) {
      _prevBossKeyHook = DesktopWindowService.instance.onBossKeyHidden;
      DesktopWindowService.instance.onBossKeyHidden = _handleBossKeyHidden;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => _resolveAndPlay());
    _progressSaveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_playing && _position.inSeconds > 0) _persistProgress();
    });
    _scheduleHideControls();
  }

  bool get _isOfflineMode =>
      (widget.localFilePath != null && widget.localFilePath!.trim().isNotEmpty) ||
      widget.offlineEpisodes.isNotEmpty;

  String? _activeOfflinePath() {
    if (widget.offlineEpisodes.isNotEmpty) {
      final matched = widget.offlineEpisodes.where((e) => e.id == _episodeId).firstOrNull;
      if (matched != null) return matched.filePath;
      return widget.offlineEpisodes.first.filePath;
    }
    return widget.localFilePath;
  }

  String _activeOfflineQualityLabel() {
    if (widget.offlineEpisodes.isNotEmpty) {
      final matched = widget.offlineEpisodes.where((e) => e.id == _episodeId).firstOrNull;
      if (matched != null && matched.qualityLabel.isNotEmpty) return matched.qualityLabel;
    }
    return widget.offlineQualityLabel ?? '';
  }

  void _persistProgress() {
    if (_position.inSeconds <= 0) return;
    if (_isOfflineMode) {
      widget.onOfflineProgress?.call(
        _episodeId,
        _position.inSeconds,
        _duration.inSeconds,
      );
      return;
    }
    final epTitle = widget.episodes
            .where((e) => e.id == _episodeId)
            .firstOrNull
            ?.title ??
        '';
    unawaited(
      _libNotifier.recordProgress(
        PluginProgressRecord(
          sourceKey: widget.pluginKey,
          workId: widget.workId,
          mediaType: PluginMediaType.video,
          title: widget.title,
          cover: widget.coverUrl,
          chapterId: _episodeId,
          chapterTitle: epTitle,
          positionSeconds: _position.inSeconds,
          durationSeconds: _duration.inSeconds,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
  }

  void _handleBossKeyHidden() {
    _endLongPressBoost(restoreRate: true);
    unawaited(_player.pause());
    unawaited(_player.setVolume(0));
    _prevBossKeyHook?.call();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _progressSaveTimer?.cancel();
    _centerFeedbackTimer?.cancel();
    _longPressBoosting = false;
    _persistProgress();
    if (!_resolveCancel.isCancelled) _resolveCancel.cancel('disposed');
    LocalMediaProxyServer.instance.revokeSession(_activeProxyToken);
    _activeProxyToken = null;
    if (isDesktopPlatform &&
        identical(DesktopWindowService.instance.onBossKeyHidden, _handleBossKeyHidden)) {
      DesktopWindowService.instance.onBossKeyHidden = _prevBossKeyHook;
    }
    if (isDesktopPlatform) {
      unawaited(DesktopWindowService.instance.exitFullScreenIfNeeded());
    }
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(_player.dispose());
    _focusNode.dispose();
    super.dispose();
  }

  void _scheduleHideControls() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _playing && !_loading) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHideControls();
  }

  void _showCenterFeedback(IconData icon) {
    _centerFeedbackTimer?.cancel();
    if (mounted) {
      setState(() => _centerFeedbackIcon = icon);
    }
    _centerFeedbackTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted) {
        setState(() => _centerFeedbackIcon = null);
      }
    });
  }

  void _handleDoubleTap() {
    if (_loading || _error != null || _activeSource == null) return;
    if (_longPressBoosting) {
      _endLongPressBoost();
    }
    final willPlay = !_playing;
    unawaited(_player.playOrPause());
    _showCenterFeedback(
      willPlay ? CupertinoIcons.play_fill : CupertinoIcons.pause_fill,
    );
    if (willPlay && _controlsVisible) {
      _scheduleHideControls();
    } else if (!willPlay) {
      _hideTimer?.cancel();
    }
  }

  void _startLongPressBoost() {
    final canStart = VideoLongPressBoostHelper.canStartBoost(
      loading: _loading,
      hasError: _error != null,
      hasSource: _activeSource != null,
      playing: _playing,
      alreadyBoosting: _longPressBoosting,
      baseRate: _rate,
    );
    if (!canStart) return;
    setState(() => _longPressBoosting = true);
    unawaited(HapticFeedback.lightImpact());
    unawaited(
      _player.setRate(
        VideoLongPressBoostHelper.targetRate(
          baseRate: _rate,
          boosting: true,
        ),
      ),
    );
  }

  void _endLongPressBoost({bool restoreRate = true}) {
    if (!_longPressBoosting) return;
    if (mounted) {
      setState(() => _longPressBoosting = false);
    } else {
      _longPressBoosting = false;
    }
    if (restoreRate) {
      unawaited(
        _player.setRate(
          VideoLongPressBoostHelper.targetRate(
            baseRate: _rate,
            boosting: false,
          ),
        ),
      );
    }
  }

  Future<void> _resolveAndPlay({Duration? seekTo}) async {
    if (!_resolveCancel.isCancelled) _resolveCancel.cancel('reload');
    _resolveCancel = CancelToken();
    setState(() {
      _loading = true;
      _error = null;
    });
    if (_isOfflineMode) {
      final gen = ++_openGeneration;
      final path = _activeOfflinePath();
      if (path == null || path.isEmpty || !await File(path).exists()) {
        if (!mounted || gen != _openGeneration) return;
        setState(() {
          _error = '本地视频文件不存在或已被移动';
          _loading = false;
        });
        return;
      }
      Duration? effectiveSeek = seekTo;
      if (!_initialSeekApplied && widget.initialPositionSeconds > 3 && effectiveSeek == null) {
        effectiveSeek = Duration(seconds: widget.initialPositionSeconds);
      }
      _endLongPressBoost(restoreRate: false);
      if (!mounted || gen != _openGeneration) return;
      final qLabel = _activeOfflineQualityLabel();
      setState(() {
        _activeSource = PluginVideoSource(
          quality: qLabel,
          label: qLabel.isNotEmpty ? '$qLabel · 离线' : '离线',
          url: path,
          format: 'mp4',
        );
        _sources = const [];
        _loading = false;
        _error = null;
      });
      await _player.open(Media(path));
      if (!mounted || gen != _openGeneration) return;
      _initialSeekApplied = true;
      if (effectiveSeek != null && effectiveSeek > Duration.zero) {
        await _player.seek(effectiveSeek);
        if (!mounted || gen != _openGeneration) return;
      }
      if (_rate != 1.0) {
        await _player.setRate(_rate);
        if (!mounted || gen != _openGeneration) return;
      }
      _scheduleHideControls();
      return;
    }
    final gen = ++_openGeneration;
    final ctrl = ref.read(pluginControllerProvider.notifier);
    final plugin = ctrl.pluginByKey(widget.pluginKey);
    try {
      final sources = await ctrl.fetchVideoSources(
        widget.pluginKey,
        workId: widget.workId,
        episodeId: _episodeId,
        cancelToken: _resolveCancel,
      );
      if (!mounted || gen != _openGeneration) return;
      if (sources.isEmpty) {
        throw const PluginException(PluginErrorCode.notFound, '未找到可用的视频播放源');
      }
      _sources = sources;
      final chosen = VideoPlayerScreen.selectInitialSource(sources);
      Duration? effectiveSeek = seekTo;
      if (!_initialSeekApplied && widget.initialPositionSeconds > 3 && effectiveSeek == null) {
        effectiveSeek = Duration(seconds: widget.initialPositionSeconds);
      }
      await _openSource(chosen, plugin: plugin, seekTo: effectiveSeek);
      if (!mounted || gen != _openGeneration) return;
      _initialSeekApplied = true;
    } catch (e) {
      if (!mounted || gen != _openGeneration || _resolveCancel.isCancelled) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _openSource(
    PluginVideoSource source, {
    InstalledPluginRecord? plugin,
    Duration? seekTo,
  }) async {
    final gen = ++_openGeneration;
    final oldToken = _activeProxyToken;
    final ctrl = ref.read(pluginControllerProvider.notifier);
    final bridge = await ctrl.bridgeFor(widget.pluginKey);
    if (!mounted || gen != _openGeneration) return;
    final session = await LocalMediaProxyServer.instance.registerSession(
      pluginKey: widget.pluginKey,
      targetUrl: source.url,
      headers: source.headers,
      allowedDomains: plugin?.manifest.domains ?? const [],
      bridge: bridge,
    );
    if (!mounted || gen != _openGeneration) {
      LocalMediaProxyServer.instance.revokeSession(session.token);
      return;
    }
    _activeProxyToken = session.token;
    if (oldToken != null && oldToken != session.token) {
      LocalMediaProxyServer.instance.revokeSession(oldToken);
    }
    _endLongPressBoost(restoreRate: false);
    setState(() {
      _activeSource = source;
      _loading = false;
      _error = null;
    });
    await _player.open(Media(session.proxyUri.toString()));
    if (!mounted || gen != _openGeneration) return;
    if (seekTo != null && seekTo > Duration.zero) {
      await _player.seek(seekTo);
      if (!mounted || gen != _openGeneration) return;
    }
    if (_rate != 1.0) {
      await _player.setRate(_rate);
      if (!mounted || gen != _openGeneration) return;
    }
    _scheduleHideControls();
  }

  void _switchEpisode(String nextEpisodeId) {
    if (nextEpisodeId == _episodeId) return;
    _persistProgress();
    _openGeneration++;
    unawaited(_player.pause());
    if (_activeProxyToken != null) {
      LocalMediaProxyServer.instance.revokeSession(_activeProxyToken);
      _activeProxyToken = null;
    }
    setState(() {
      _episodeId = nextEpisodeId;
      _position = Duration.zero;
      _duration = Duration.zero;
      _loading = true;
      _error = null;
      _initialSeekApplied = true;
    });
    unawaited(_resolveAndPlay());
  }

  String _fmtDuration(Duration d) {
    final total = d.inSeconds.clamp(0, 86400 * 10);
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  void _showQualityPicker() {
    if (_sources.length <= 1) return;
    final plugin = ref.read(pluginControllerProvider.notifier).pluginByKey(widget.pluginKey);
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('选择清晰度'),
        actions: [
          for (final s in _sources)
            CupertinoActionSheetAction(
              isDefaultAction: s.url == _activeSource?.url,
              onPressed: () {
                Navigator.of(ctx).pop();
                if (s.url != _activeSource?.url) {
                  unawaited(() async {
                    try {
                      await _openSource(s, plugin: plugin, seekTo: _position);
                    } catch (e) {
                      if (!mounted) return;
                      setState(() {
                        _error = e;
                        _loading = false;
                      });
                    }
                  }());
                }
              },
              child: Text(s.label.isNotEmpty ? s.label : s.quality),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          child: const Text('取消'),
          onPressed: () => Navigator.of(ctx).pop(),
        ),
      ),
    );
  }

  void _showSpeedPicker() {
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('播放倍速'),
        actions: [
          for (final r in VideoPlayerScreen.supportedSpeeds)
            CupertinoActionSheetAction(
              isDefaultAction: (r - _rate).abs() < 0.01,
              onPressed: () {
                Navigator.of(ctx).pop();
                setState(() {
                  _longPressBoosting = false;
                  _rate = r;
                });
                unawaited(_player.setRate(r));
              },
              child: Text('${r}x'),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          child: const Text('取消'),
          onPressed: () => Navigator.of(ctx).pop(),
        ),
      ),
    );
  }

  void _showEpisodePicker() {
    if (_isOfflineMode) {
      if (widget.offlineEpisodes.length <= 1) return;
      showCupertinoModalPopup<void>(
        context: context,
        builder: (ctx) => CupertinoActionSheet(
          title: const Text('选集'),
          actions: [
            for (final ep in widget.offlineEpisodes)
              CupertinoActionSheetAction(
                isDefaultAction: ep.id == _episodeId,
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _switchEpisode(ep.id);
                },
                child: Text(ep.title),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(
            child: const Text('取消'),
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ),
      );
      return;
    }
    if (widget.episodes.length <= 1) return;
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('选集'),
        actions: [
          for (final ep in widget.episodes)
            CupertinoActionSheetAction(
              isDefaultAction: ep.id == _episodeId,
              onPressed: () {
                Navigator.of(ctx).pop();
                if (ep.id != _episodeId) {
                  setState(() => _episodeId = ep.id);
                  unawaited(_resolveAndPlay());
                }
              },
              child: Text(ep.title),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          child: const Text('取消'),
          onPressed: () => Navigator.of(ctx).pop(),
        ),
      ),
    );
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final isRepeat = event is KeyRepeatEvent;
    if (event is! KeyDownEvent && !isRepeat) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft) {
      final next = _position - const Duration(seconds: 10);
      unawaited(_player.seek(next.isNegative ? Duration.zero : next));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      final next = _position + const Duration(seconds: 10);
      unawaited(_player.seek(next > _duration ? _duration : next));
      return KeyEventResult.handled;
    }
    if (isRepeat) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.space) {
      unawaited(_player.playOrPause());
      _scheduleHideControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      unawaited(_player.setVolume(_muted ? 100 : 0));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f11 && isDesktopPlatform) {
      unawaited(DesktopWindowService.instance.toggleFullScreen());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (isDesktopPlatform && DesktopWindowService.instance.fullScreenNotifier.value) {
        unawaited(DesktopWindowService.instance.exitFullScreenIfNeeded());
      } else {
        Navigator.of(context).maybePop();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final maxMs = _duration.inMilliseconds > 0 ? _duration.inMilliseconds.toDouble() : 1.0;
    final posMs = _position.inMilliseconds.toDouble().clamp(0.0, maxMs);

    return CupertinoPageScaffold(
      backgroundColor: const Color(0xFF000000),
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _onKeyEvent,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Video(
              controller: _videoController,
              controls: NoVideoControls,
            ),
            Positioned.fill(
              child: VideoGestureOverlay(
                onTap: _toggleControls,
                onDoubleTap: _handleDoubleTap,
                onLongPressStart: _startLongPressBoost,
                onLongPressEnd: _endLongPressBoost,
                onLongPressCancel: _endLongPressBoost,
              ),
            ),
            if (_longPressBoosting)
              IgnorePointer(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: EdgeInsets.only(top: _controlsVisible ? 64 : 18),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xB8000000),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              CupertinoIcons.forward_fill,
                              color: CupertinoColors.white,
                              size: 14,
                            ),
                            SizedBox(width: 6),
                            Text(
                              '2.0x 倍速播放中',
                              style: TextStyle(
                                color: CupertinoColors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (_centerFeedbackIcon != null)
              IgnorePointer(
                child: Center(
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: const BoxDecoration(
                      color: Color(0x99000000),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      _centerFeedbackIcon,
                      color: CupertinoColors.white,
                      size: 32,
                    ),
                  ),
                ),
              ),
            if (_loading)
              const Center(
                child: CupertinoActivityIndicator(radius: 14, color: CupertinoColors.white),
              ),
            if (_error != null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(CupertinoIcons.exclamationmark_triangle, size: 36, color: CupertinoColors.white),
                      const SizedBox(height: 10),
                      Text(
                        '$_error'.replaceFirst('Exception: ', ''),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: CupertinoColors.white, fontSize: 13.5),
                      ),
                      const SizedBox(height: 14),
                      CupertinoButton.filled(
                        onPressed: _resolveAndPlay,
                        child: const Text('重新解析播放'),
                      ),
                    ],
                  ),
                ),
              ),
            if (_controlsVisible) ...[
              // Top HUD
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: LiquidGlassSurface(
                      variant: LiquidGlassVariant.clear,
                      onDarkScene: true,
                      blurSigma: 8,
                      borderRadius: 16,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      child: Row(
                        children: [
                          CupertinoButton(
                            padding: const EdgeInsets.all(6),
                            minimumSize: Size.zero,
                            onPressed: () => Navigator.of(context).maybePop(),
                            child: const Icon(CupertinoIcons.back, color: CupertinoColors.white, size: 20),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: CupertinoColors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (_isOfflineMode && _activeSource != null)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              child: Text(
                                _activeSource!.label,
                                style: const TextStyle(color: CupertinoColors.white, fontSize: 12.5),
                              ),
                            )
                          else if (_sources.isNotEmpty)
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              minimumSize: Size.zero,
                              onPressed: _showQualityPicker,
                              child: Text(
                                _activeSource?.label ?? _activeSource?.quality ?? '画质',
                                style: const TextStyle(color: CupertinoColors.white, fontSize: 12.5),
                              ),
                            ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            minimumSize: Size.zero,
                            onPressed: _showSpeedPicker,
                            child: Text(
                              '${_rate}x',
                              style: const TextStyle(color: CupertinoColors.white, fontSize: 12.5),
                            ),
                          ),
                          if ((_isOfflineMode ? widget.offlineEpisodes.length : widget.episodes.length) > 1)
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              minimumSize: Size.zero,
                              onPressed: _showEpisodePicker,
                              child: const Text('选集', style: TextStyle(color: CupertinoColors.white, fontSize: 12.5)),
                            ),
                          if (isDesktopPlatform)
                            CupertinoButton(
                              padding: const EdgeInsets.all(6),
                              minimumSize: Size.zero,
                              onPressed: () => DesktopWindowService.instance.toggleFullScreen(),
                              child: const Icon(
                                CupertinoIcons.fullscreen,
                                color: CupertinoColors.white,
                                size: 18,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // Bottom HUD
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: LiquidGlassSurface(
                      variant: LiquidGlassVariant.clear,
                      onDarkScene: true,
                      blurSigma: 8,
                      borderRadius: 16,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          CupertinoButton(
                            padding: const EdgeInsets.all(6),
                            minimumSize: Size.zero,
                            onPressed: () {
                              unawaited(_player.playOrPause());
                              _scheduleHideControls();
                            },
                            child: Icon(
                              _playing ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
                              color: CupertinoColors.white,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _fmtDuration(_position),
                            style: const TextStyle(color: CupertinoColors.white, fontSize: 11.5),
                          ),
                          Expanded(
                            child: CupertinoSlider(
                              value: posMs,
                              min: 0.0,
                              max: maxMs,
                              activeColor: LiquidTokens.lightIce,
                              onChanged: (v) {
                                unawaited(_player.seek(Duration(milliseconds: v.round())));
                              },
                            ),
                          ),
                          Text(
                            _fmtDuration(_duration),
                            style: const TextStyle(color: CupertinoColors.white, fontSize: 11.5),
                          ),
                          const SizedBox(width: 6),
                          CupertinoButton(
                            padding: const EdgeInsets.all(6),
                            minimumSize: Size.zero,
                            onPressed: () => _player.setVolume(_muted ? 100 : 0),
                            child: Icon(
                              _muted ? CupertinoIcons.volume_off : CupertinoIcons.volume_up,
                              color: CupertinoColors.white,
                              size: 19,
                            ),
                          ),
                        ],
                      ),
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
