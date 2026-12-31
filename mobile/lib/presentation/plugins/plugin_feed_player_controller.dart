import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/desktop/desktop_window_service.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../plugins/media/local_media_proxy_server.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import 'video_player_screen.dart';

/// Shared single-active-player controller used across:
/// - `timeline` inline card video playback
/// - `shortVideo` vertical immersive feed
/// - `post` detail inline video playback while scrolling comments
///
/// Guarantees at most ONE live `media_kit.Player` and ONE active
/// `LocalMediaProxyServer` session token at any time.
class PluginFeedPlayerController extends ChangeNotifier {
  final LocalMediaProxyServer _proxyServer;
  final bool enableNativePlayer;

  Player? _player;
  VideoController? _videoController;
  final List<StreamSubscription<dynamic>> _subs = [];
  CancelToken _resolveCancel = CancelToken();

  String? _activeSlotId;
  String? _activeProxyToken;
  List<PluginVideoSource> _sources = const [];
  PluginVideoSource? _activeSource;
  String? _activePrimaryUrl;
  int _fallbackHostIndex = 0;
  int _activationGen = 0;
  bool _disposed = false;
  late final VoidCallback _bossKeyListener = _handleBossKeyHidden;
  bool _bossKeyHooked = false;
  bool _mutedForBossKey = false;

  bool _loading = false;
  bool _buffering = false;
  bool _playing = false;
  bool _muted = false;
  double _rate = 1.0;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _buffered = Duration.zero;
  String? _error;

  PluginFeedPlayerController({
    LocalMediaProxyServer? proxyServer,
    this.enableNativePlayer = true,
  }) : _proxyServer = proxyServer ?? LocalMediaProxyServer.instance;

  String? get activeSlotId => _activeSlotId;
  String? get activeProxyToken => _activeProxyToken;
  VideoController? get videoController => _videoController;
  List<PluginVideoSource> get sources => _sources;
  PluginVideoSource? get activeSource => _activeSource;
  bool get loading => _loading;
  bool get buffering => _buffering;
  bool get playing => _playing;
  bool get muted => _muted;
  double get rate => _rate;
  Duration get position => _position;
  Duration get duration => _duration;
  Duration get buffered => _buffered;
  String? get error => _error;

  bool isSlotActive(String slotId) => _activeSlotId == slotId;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  void _ensurePlayerInitialized() {
    if (!enableNativePlayer || _player != null) return;
    final player = Player();
    final vc = VideoController(player);
    _player = player;
    _videoController = vc;

    if (player.platform is NativePlayer) {
      final nativePlayer = player.platform as NativePlayer;
      unawaited(nativePlayer.setProperty('network-timeout', '30'));
      unawaited(
        nativePlayer.setProperty(
          'stream-lavf-o',
          'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
        ),
      );
      if (Platform.isAndroid) {
        unawaited(nativePlayer.setProperty('hwdec', 'mediacodec-copy'));
      }
    }

    _subs.add(player.stream.playing.listen((v) {
      if (_playing == v) return;
      _playing = v;
      _safeNotify();
    }));
    _subs.add(player.stream.buffering.listen((v) {
      if (_buffering == v) return;
      _buffering = v;
      _safeNotify();
    }));
    _subs.add(player.stream.position.listen((v) {
      _position = v;
      _safeNotify();
    }));
    _subs.add(player.stream.duration.listen((v) {
      if (_duration == v) return;
      _duration = v;
      _safeNotify();
    }));
    _subs.add(player.stream.buffer.listen((v) {
      _buffered = v;
    }));
    _subs.add(player.stream.error.listen((msg) {
      final trimmed = msg.trim();
      if (trimmed.isEmpty || _loading || _activeSource == null) return;
      if (VideoPlayerErrorHelper.classify(trimmed) ==
          VideoPlayerErrorKind.nonFatalAudioDevice) {
        return;
      }
      if (_tryNextFallbackHost(terminalError: trimmed)) return;
      _error = trimmed;
      _loading = false;
      _safeNotify();
    }));

    _ensureBossKeyHook();
  }

  void _ensureBossKeyHook() {
    if (isDesktopPlatform && !_bossKeyHooked && !_disposed) {
      _bossKeyHooked = true;
      DesktopWindowService.instance.addBossKeyHiddenListener(_bossKeyListener);
    }
  }

  void _handleBossKeyHidden() {
    if (_disposed) return;
    if (enableNativePlayer && _player != null) {
      _mutedForBossKey = true;
      unawaited(_player!.setVolume(0.0));
    }
    unawaited(pause());
  }

  void _revokeActiveProxy() {
    final token = _activeProxyToken;
    _activeProxyToken = null;
    if (token != null && token.isNotEmpty) {
      _proxyServer.revokeSession(token);
    }
  }

  bool _tryNextFallbackHost({required String terminalError}) {
    final src = _activeSource;
    final primaryUrl = _activePrimaryUrl;
    if (src == null || primaryUrl == null) return false;
    while (_fallbackHostIndex < src.fallbackHosts.length) {
      final nextHost = src.fallbackHosts[_fallbackHostIndex++];
      final rewritten = VideoPlayerScreen.rewriteUrlWithHost(primaryUrl, nextHost);
      if (rewritten != null && rewritten != src.url) {
        unawaited(_openRewrittenUrl(rewritten));
        return true;
      }
    }
    return false;
  }

  String? _lastPluginKey;
  List<String> _lastAllowedDomains = const [];
  dynamic _lastBridge;
  bool _lastLoop = true;

  Future<void> _openRewrittenUrl(String nextUrl) async {
    final src = _activeSource;
    final pluginKey = _lastPluginKey;
    if (src == null || pluginKey == null || _disposed) return;
    final gen = _activationGen;
    _revokeActiveProxy();
    try {
      final reg = await _proxyServer.registerSession(
        pluginKey: pluginKey,
        targetUrl: nextUrl,
        headers: src.headers,
        allowedDomains: _lastAllowedDomains,
        bridge: _lastBridge,
        hlsEnvelope: src.hls,
      );
      if (_disposed || gen != _activationGen) {
        _proxyServer.revokeSession(reg.token);
        return;
      }
      _activeProxyToken = reg.token;
      if (enableNativePlayer && _player != null) {
        await _player!.setPlaylistMode(
          _lastLoop ? PlaylistMode.single : PlaylistMode.none,
        );
        await _player!.setVolume(_muted ? 0.0 : 100.0);
        await _player!.open(Media(reg.proxyUri.toString()), play: true);
      }
    } catch (e) {
      if (_disposed || gen != _activationGen) return;
      _error = '$e'.replaceFirst('Exception: ', '');
      _loading = false;
      _safeNotify();
    }
  }

  Future<void> activate({
    required String slotId,
    required PluginController controller,
    required InstalledPluginRecord plugin,
    required String workId,
    required String episodeId,
    bool loop = true,
    bool autoPlay = true,
    PluginVideoSource? preferredSource,
  }) async {
    if (_disposed) return;
    final gen = ++_activationGen;
    if (!_resolveCancel.isCancelled) {
      _resolveCancel.cancel('switch_slot');
    }
    _resolveCancel = CancelToken();
    final cancelToken = _resolveCancel;

    _revokeActiveProxy();
    if (_player != null) {
      try {
        await _player!.pause();
      } catch (_) {}
    }

    _activeSlotId = slotId;
    _ensureBossKeyHook();
    _mutedForBossKey = false;
    _loading = true;
    _buffering = false;
    _playing = false;
    _error = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    _buffered = Duration.zero;
    _sources = const [];
    _activeSource = null;
    _activePrimaryUrl = null;
    _fallbackHostIndex = 0;
    _lastPluginKey = plugin.key;
    _lastAllowedDomains = plugin.manifest.domains;
    _lastLoop = loop;
    _safeNotify();

    try {
      final resolvedSources = preferredSource != null
          ? <PluginVideoSource>[preferredSource]
          : await controller.fetchVideoSourcesCached(
              plugin.key,
              workId: workId,
              episodeId: episodeId,
              cancelToken: cancelToken,
            );
      if (_disposed || gen != _activationGen || cancelToken.isCancelled) return;
      if (resolvedSources.isEmpty) {
        _error = '暂无可用视频流';
        _loading = false;
        _safeNotify();
        return;
      }
      final chosen = resolvedSources.where((s) => s.preferred).firstOrNull ??
          resolvedSources.first;
      final bridge = await controller.bridgeFor(plugin.key);
      if (_disposed || gen != _activationGen || cancelToken.isCancelled) return;
      _lastBridge = bridge;

      final reg = await _proxyServer.registerSession(
        pluginKey: plugin.key,
        targetUrl: chosen.url,
        headers: chosen.headers,
        allowedDomains: plugin.manifest.domains,
        bridge: bridge,
        hlsEnvelope: chosen.hls,
      );
      if (_disposed || gen != _activationGen || cancelToken.isCancelled) {
        _proxyServer.revokeSession(reg.token);
        return;
      }

      _sources = resolvedSources;
      _activeSource = chosen;
      _activePrimaryUrl = chosen.url;
      _activeProxyToken = reg.token;
      _ensurePlayerInitialized();

      if (enableNativePlayer && _player != null) {
        await _player!.setPlaylistMode(
          loop ? PlaylistMode.single : PlaylistMode.none,
        );
        await _player!.setRate(_rate);
        await _player!.setVolume(_muted ? 0.0 : 100.0);
        await _player!.open(Media(reg.proxyUri.toString()), play: autoPlay);
      } else {
        _playing = autoPlay;
      }
      _loading = false;
      _safeNotify();
    } catch (e) {
      if (_disposed || gen != _activationGen || cancelToken.isCancelled) return;
      _error = '$e'.replaceFirst('Exception: ', '');
      _loading = false;
      _safeNotify();
    }
  }

  Future<void> switchSource({
    required PluginVideoSource source,
    required InstalledPluginRecord plugin,
    required PluginController controller,
  }) async {
    if (_disposed || _activeSlotId == null) return;
    final currentPos = _position;
    final gen = ++_activationGen;
    _mutedForBossKey = false;
    _revokeActiveProxy();
    _loading = true;
    _error = null;
    _activeSource = source;
    _activePrimaryUrl = source.url;
    _fallbackHostIndex = 0;
    _safeNotify();

    try {
      final bridge = await controller.bridgeFor(plugin.key);
      if (_disposed || gen != _activationGen) return;
      _lastBridge = bridge;
      final reg = await _proxyServer.registerSession(
        pluginKey: plugin.key,
        targetUrl: source.url,
        headers: source.headers,
        allowedDomains: plugin.manifest.domains,
        bridge: bridge,
        hlsEnvelope: source.hls,
      );
      if (_disposed || gen != _activationGen) {
        _proxyServer.revokeSession(reg.token);
        return;
      }
      _activeProxyToken = reg.token;
      if (enableNativePlayer && _player != null) {
        await _player!.open(Media(reg.proxyUri.toString()), play: true);
        if (currentPos > const Duration(seconds: 1)) {
          await _player!.seek(currentPos);
        }
      }
      _loading = false;
      _safeNotify();
    } catch (e) {
      if (_disposed || gen != _activationGen) return;
      _error = '$e'.replaceFirst('Exception: ', '');
      _loading = false;
      _safeNotify();
    }
  }

  Future<void> pause() async {
    if (_disposed) return;
    if (_loading && _activeSource == null) {
      await stop(clearSlot: true);
      return;
    }
    if (enableNativePlayer && _player != null) {
      try {
        await _player!.pause();
      } catch (_) {}
    }
    _buffering = false;
    _playing = false;
    _safeNotify();
  }

  Future<void> stop({bool clearSlot = true}) async {
    if (!clearSlot) {
      await pause();
      return;
    }
    _activationGen++;
    if (!_resolveCancel.isCancelled) {
      _resolveCancel.cancel('stop');
    }
    _mutedForBossKey = false;
    _revokeActiveProxy();
    if (_player != null) {
      try {
        await _player!.pause();
      } catch (_) {}
    }
    _loading = false;
    _buffering = false;
    _playing = false;
    _error = null;
    _activeSlotId = null;
    _activeSource = null;
    _sources = const [];
    _position = Duration.zero;
    _duration = Duration.zero;
    _safeNotify();
  }

  Future<void> togglePlayPause() async {
    if (_disposed || _activeSlotId == null) return;
    if (enableNativePlayer && _player != null) {
      if (_mutedForBossKey && !_playing) {
        _mutedForBossKey = false;
        await _player!.setVolume(_muted ? 0.0 : 100.0);
      }
      await _player!.playOrPause();
    } else {
      _playing = !_playing;
      _safeNotify();
    }
  }

  Future<void> toggleMute() async {
    _mutedForBossKey = false;
    _muted = !_muted;
    if (enableNativePlayer && _player != null) {
      await _player!.setVolume(_muted ? 0.0 : 100.0);
    }
    _safeNotify();
  }

  Future<void> seek(Duration target) async {
    _position = target;
    if (enableNativePlayer && _player != null) {
      await _player!.seek(target);
    }
    _safeNotify();
  }

  Future<void> setRate(double nextRate) async {
    final clamped = nextRate.clamp(0.5, 3.0);
    _rate = clamped;
    if (enableNativePlayer && _player != null) {
      await _player!.setRate(clamped);
    }
    _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    _activationGen++;
    if (!_resolveCancel.isCancelled) {
      _resolveCancel.cancel('disposed');
    }
    _revokeActiveProxy();
    if (_bossKeyHooked && isDesktopPlatform) {
      DesktopWindowService.instance.removeBossKeyHiddenListener(_bossKeyListener);
      _bossKeyHooked = false;
    }
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
    final player = _player;
    _player = null;
    _videoController = null;
    if (player != null) {
      unawaited(player.dispose());
    }
    super.dispose();
  }
}
