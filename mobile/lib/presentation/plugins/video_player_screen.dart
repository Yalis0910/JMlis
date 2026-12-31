import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:screen_brightness/screen_brightness.dart';

import '../../core/desktop/desktop_window_service.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../plugins/media/local_media_proxy_server.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../../plugins/runtime/browser_transport.dart';
import '../../plugins/security/plugin_url_guard.dart';
import '../../plugins/storage/plugin_library_store.dart';
import '../theme/liquid_glass_theme.dart';
import 'plugin_widgets.dart';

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

enum VideoPlayerErrorKind {
  /// Non-fatal audio output/device failure where video continues silently.
  nonFatalAudioDevice,

  /// Fatal playback error that prevents playback.
  fatal,
}

class VideoPlayerErrorHelper {
  const VideoPlayerErrorHelper._();

  static const Duration progressClearThreshold = Duration(milliseconds: 500);
  static const Duration stallConfirmThreshold = Duration(seconds: 3);
  static const Duration progressAdvanceThreshold = Duration(milliseconds: 250);
  static const Duration endOfMediaMargin = Duration(seconds: 2);
  static const Duration prematureCompletionMargin = Duration(seconds: 3);

  static const List<String> _nonFatalAudioPatterns = [
    'could not open/initialize audio device',
    'audio device -> no sound',
    'failed to initialize audio driver',
    'failed to open audio device',
    'cannot open audio device',
    'error opening audio device',
    'no audio output',
  ];

  static VideoPlayerErrorKind classify(String rawMessage) {
    final normalized = rawMessage.trim().toLowerCase();
    if (normalized.isEmpty) return VideoPlayerErrorKind.fatal;
    for (final pattern in _nonFatalAudioPatterns) {
      if (normalized.contains(pattern)) {
        return VideoPlayerErrorKind.nonFatalAudioDevice;
      }
    }
    return VideoPlayerErrorKind.fatal;
  }

  static bool isFullyBuffered({
    required Duration duration,
    required Duration buffered,
  }) {
    return duration > endOfMediaMargin &&
        buffered >= duration - endOfMediaMargin;
  }

  static bool shouldClearErrorOnPlaybackProgress({
    required bool hasError,
    required bool errorFromPlayerStream,
    required bool playing,
    required bool loading,
    required bool hasSource,
    required Duration duration,
    required Duration errorAtPosition,
    required Duration currentPosition,
    Duration errorAtBuffered = Duration.zero,
    Duration currentBuffered = Duration.zero,
  }) {
    if (!hasError || !errorFromPlayerStream || !playing || loading || !hasSource) {
      return false;
    }
    if (duration <= Duration.zero) return false;
    if (currentPosition <= errorAtPosition + progressClearThreshold) return false;
    if (errorAtBuffered > errorAtPosition + progressClearThreshold) {
      return isFullyBuffered(duration: duration, buffered: currentBuffered) ||
          currentPosition > errorAtBuffered ||
          currentBuffered > errorAtBuffered + progressClearThreshold;
    }
    return true;
  }

  static bool shouldDeferStreamError({
    required Duration duration,
    required bool loading,
    required bool hasSource,
  }) {
    return !loading && hasSource && duration > Duration.zero;
  }

  static bool shouldDiscardPendingError({
    required Duration duration,
    required Duration errorAtPosition,
    required Duration currentPosition,
    required Duration errorAtBuffered,
    required Duration currentBuffered,
  }) {
    if (duration <= Duration.zero) return false;
    if (currentBuffered > errorAtBuffered + progressClearThreshold) {
      return true;
    }
    if (currentPosition > errorAtPosition + progressClearThreshold) {
      return errorAtBuffered <= errorAtPosition + progressClearThreshold ||
          currentPosition > errorAtBuffered ||
          isFullyBuffered(duration: duration, buffered: currentBuffered);
    }
    return false;
  }

  static bool shouldPromotePendingError({
    required bool hasPendingError,
    required bool playing,
    required bool loading,
    required bool hasSource,
    required bool scrubbing,
    required bool horizontalSeeking,
    required Duration elapsedSinceProgress,
  }) {
    return hasPendingError &&
        playing &&
        !loading &&
        hasSource &&
        !scrubbing &&
        !horizontalSeeking &&
        elapsedSinceProgress >= stallConfirmThreshold;
  }

  static bool isPrematureCompletion({
    required Duration duration,
    required Duration position,
  }) {
    return duration > const Duration(seconds: 5) &&
        position < duration - prematureCompletionMargin;
  }

  static Duration? computeRetrySeekPosition({
    required Duration currentPosition,
    required Duration errorAtPosition,
    required Duration lastResumePosition,
    required Duration duration,
  }) {
    Duration? candidate;
    if (currentPosition > Duration.zero) {
      candidate = currentPosition;
    } else if (errorAtPosition > Duration.zero) {
      candidate = errorAtPosition;
    } else if (lastResumePosition > Duration.zero) {
      candidate = lastResumePosition;
    }
    if (candidate == null) return null;
    if (duration > const Duration(seconds: 4) &&
        candidate >= duration - endOfMediaMargin) {
      return duration - endOfMediaMargin;
    }
    return candidate;
  }
}

/// Manages seek-bar scrubbing, horizontal drag seeking, and short-lived
/// pending seek targets without returning stale preview/scrub positions when
/// a new drag begins.
class VideoSeekDragState {
  bool scrubbing = false;
  Duration scrubPosition = Duration.zero;
  bool horizontalSeeking = false;
  Duration dragStartPosition = Duration.zero;
  double dragAccumulatedDx = 0.0;
  Duration dragPreviewPosition = Duration.zero;
  Duration? pendingSeekTarget;
  DateTime? pendingSeekUntil;

  Duration displayPosition(Duration playerPosition, {DateTime? now}) {
    if (scrubbing) return scrubPosition;
    if (horizontalSeeking) return dragPreviewPosition;
    final pending = pendingSeekTarget;
    final until = pendingSeekUntil;
    if (pending != null && until != null && (now ?? DateTime.now()).isBefore(until)) {
      return pending;
    }
    return playerPosition;
  }

  Duration beginHorizontalDrag(Duration playerPosition, {DateTime? now}) {
    final start = displayPosition(playerPosition, now: now);
    horizontalSeeking = true;
    dragStartPosition = start;
    dragAccumulatedDx = 0.0;
    dragPreviewPosition = start;
    return start;
  }

  ({Duration position, int deltaSeconds, double progress})? updateHorizontalDrag({
    required double dx,
    required double width,
    required Duration duration,
  }) {
    if (!horizontalSeeking || duration <= Duration.zero || width <= 0) {
      return null;
    }
    dragAccumulatedDx += dx;
    final durMs = duration.inMilliseconds.toDouble();
    final maxWindowMs = math.min(
      durMs,
      math.max(60000.0, math.min(180000.0, durMs * 0.35)),
    );
    final deltaMs = (dragAccumulatedDx / width) * maxWindowMs;
    final targetMs = (dragStartPosition.inMilliseconds + deltaMs).clamp(0.0, durMs);
    final nextPos = Duration(milliseconds: targetMs.round());
    dragPreviewPosition = nextPos;
    return (
      position: nextPos,
      deltaSeconds: (nextPos - dragStartPosition).inSeconds,
      progress: targetMs / durMs,
    );
  }

  Duration? endHorizontalDrag() {
    if (!horizontalSeeking) return null;
    final target = dragPreviewPosition;
    horizontalSeeking = false;
    return (target - dragStartPosition).inMilliseconds.abs() >= 300 ? target : null;
  }

  Duration beginScrub(Duration playerPosition, {DateTime? now}) {
    final start = displayPosition(playerPosition, now: now);
    scrubbing = true;
    scrubPosition = start;
    return start;
  }

  void updateScrub(Duration pos) => scrubPosition = pos;

  void endScrub() => scrubbing = false;

  void setPendingSeek(
    Duration target, {
    DateTime? now,
    Duration window = const Duration(milliseconds: 700),
  }) {
    pendingSeekTarget = target;
    pendingSeekUntil = (now ?? DateTime.now()).add(window);
  }

  void clearPendingSeek() {
    pendingSeekTarget = null;
    pendingSeekUntil = null;
  }

  void onPlayerPosition(Duration v, {DateTime? now}) {
    final pending = pendingSeekTarget;
    final until = pendingSeekUntil;
    if (pending != null && until != null) {
      final converged = (v - pending).inMilliseconds.abs() <= 800;
      if (converged || (now ?? DateTime.now()).isAfter(until)) {
        pendingSeekTarget = null;
        pendingSeekUntil = null;
      }
    }
  }

  void abort() {
    scrubbing = false;
    horizontalSeeking = false;
  }
}

/// Manages real hardware window brightness via `screen_brightness` on mobile
/// and uses a smooth software dim overlay on desktop platforms (without
/// touching physical monitor hardware brightness) or unsupported displays.
class VideoBrightnessController {
  final VoidCallback? onChanged;

  VideoBrightnessController({
    this.onChanged,
    bool? preferSoftwareOverlay,
  }) : usesSoftwareOverlay = preferSoftwareOverlay ?? isDesktopPlatform;

  double value = 1.0;
  bool usesSoftwareOverlay;
  bool _disposed = false;
  bool _userAdjusted = false;
  bool _attemptedHardwareWrite = false;
  double? _pendingHardwareTarget;
  Future<void>? _hardwarePumpFuture;

  Future<void> loadInitial() async {
    if (_disposed || _userAdjusted || usesSoftwareOverlay) return;
    try {
      final appBrightness = await ScreenBrightness.instance.application;
      if (_disposed || _userAdjusted) return;
      if (appBrightness.isFinite && appBrightness >= 0.0 && appBrightness <= 1.0) {
        value = appBrightness.clamp(0.05, 1.0);
        usesSoftwareOverlay = false;
        return;
      }
    } catch (_) {}
    if (_disposed || _userAdjusted) return;
    try {
      final sysBrightness = await ScreenBrightness.instance.system;
      if (_disposed || _userAdjusted) return;
      if (sysBrightness.isFinite && sysBrightness >= 0.0 && sysBrightness <= 1.0) {
        value = sysBrightness.clamp(0.05, 1.0);
        usesSoftwareOverlay = false;
        return;
      }
    } catch (_) {}
    if (_disposed || _userAdjusted) return;
    value = 1.0;
    usesSoftwareOverlay = true;
  }

  Future<void> setBrightness(double next) async {
    if (_disposed) return;
    final clamped = next.clamp(0.05, 1.0);
    _userAdjusted = true;
    value = clamped;
    if (usesSoftwareOverlay) return;
    _pendingHardwareTarget = clamped;
    final pump = _hardwarePumpFuture ??= _pumpHardwareBrightness();
    await pump;
  }

  Future<void> _pumpHardwareBrightness() async {
    var first = true;
    try {
      while (!_disposed && !usesSoftwareOverlay && _pendingHardwareTarget != null) {
        if (!first) {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          if (_disposed || usesSoftwareOverlay || _pendingHardwareTarget == null) break;
        }
        first = false;
        final target = _pendingHardwareTarget!;
        _pendingHardwareTarget = null;
        try {
          await ScreenBrightness.instance.setApplicationScreenBrightness(target);
          _attemptedHardwareWrite = true;
        } catch (_) {
          usesSoftwareOverlay = true;
          _pendingHardwareTarget = null;
          onChanged?.call();
          return;
        }
      }
    } finally {
      _hardwarePumpFuture = null;
    }
  }

  double get softwareOverlayOpacity =>
      usesSoftwareOverlay ? ((1.0 - value) * 0.78).clamp(0.0, 0.78) : 0.0;

  Future<void> reset() async {
    _disposed = true;
    _pendingHardwareTarget = null;
    final pending = _hardwarePumpFuture;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    if (!_attemptedHardwareWrite) return;
    _attemptedHardwareWrite = false;
    try {
      await ScreenBrightness.instance.resetApplicationScreenBrightness();
    } catch (_) {}
  }
}

String _formatVideoDuration(Duration d) {
  final total = d.inSeconds.clamp(0, 86400 * 10);
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  if (h > 0) {
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

/// High-responsiveness seek bar supporting direct tap-to-seek, jitter-free
/// dragging with floating time tooltip, buffered progress indicator, and
/// desktop hover preview.
class VideoProgressBar extends StatefulWidget {
  final Duration position;
  final Duration duration;
  final Duration buffered;
  final bool enabled;
  final VoidCallback? onScrubStart;
  final ValueChanged<Duration>? onScrubUpdate;
  final VoidCallback? onScrubCancel;
  final ValueChanged<Duration> onSeek;
  final String Function(Duration)? formatDuration;

  const VideoProgressBar({
    super.key,
    required this.position,
    required this.duration,
    this.buffered = Duration.zero,
    this.enabled = true,
    this.onScrubStart,
    this.onScrubUpdate,
    this.onScrubCancel,
    required this.onSeek,
    this.formatDuration,
  });

  @override
  State<VideoProgressBar> createState() => _VideoProgressBarState();
}

class _VideoProgressBarState extends State<VideoProgressBar> {
  bool _dragging = false;
  double _dragFraction = 0.0;
  bool _hovering = false;
  double _hoverFraction = 0.0;

  bool get _canInteract => widget.enabled && widget.duration > Duration.zero;

  @override
  void didUpdateWidget(covariant VideoProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_dragging && !_canInteract) {
      _dragging = false;
      _hovering = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onScrubCancel?.call();
      });
    }
  }

  double _fractionForDx(double dx, double width) {
    if (width <= 0) return 0.0;
    return (dx / width).clamp(0.0, 1.0);
  }

  Duration _durationForFraction(double fraction) {
    final totalMs = widget.duration.inMilliseconds;
    if (totalMs <= 0) return Duration.zero;
    return Duration(milliseconds: (totalMs * fraction.clamp(0.0, 1.0)).round());
  }

  String _fmt(Duration d) => (widget.formatDuration ?? _formatVideoDuration)(d);

  @override
  Widget build(BuildContext context) {
    final totalMs = widget.duration.inMilliseconds;
    final liveFraction = totalMs > 0
        ? (widget.position.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final activeFraction = _dragging ? _dragFraction : liveFraction;
    final bufferFraction = totalMs > 0
        ? (widget.buffered.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final showTooltip = _canInteract && (_dragging || _hovering);
    final tooltipFraction = _dragging ? _dragFraction : _hoverFraction;
    final tooltipTime = _fmt(_durationForFraction(tooltipFraction));
    final trackHeight = (_dragging || _hovering) ? 5.5 : 3.5;
    final thumbRadius = _dragging ? 8.0 : (_hovering ? 6.5 : 5.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final tooltipWidth = tooltipTime.length > 5 ? 72.0 : 56.0;
        final rawLeft = width * tooltipFraction - tooltipWidth / 2;
        final tooltipLeft = width > tooltipWidth
            ? rawLeft.clamp(0.0, width - tooltipWidth)
            : 0.0;
        final thumbCenterX = (width * activeFraction).clamp(0.0, width);

        return MouseRegion(
          cursor: _canInteract ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onEnter: (_) {
            if (!_canInteract) return;
            setState(() => _hovering = true);
          },
          onHover: (event) {
            if (!_canInteract) return;
            setState(() {
              _hovering = true;
              _hoverFraction = _fractionForDx(event.localPosition.dx, width);
            });
          },
          onExit: (_) {
            if (_hovering) setState(() => _hovering = false);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: _canInteract
                ? (details) {
                    final target = _durationForFraction(
                      _fractionForDx(details.localPosition.dx, width),
                    );
                    widget.onSeek(target);
                  }
                : null,
            onHorizontalDragStart: _canInteract
                ? (details) {
                    final frac = _fractionForDx(details.localPosition.dx, width);
                    setState(() {
                      _dragging = true;
                      _dragFraction = frac;
                    });
                    widget.onScrubStart?.call();
                    widget.onScrubUpdate?.call(_durationForFraction(frac));
                  }
                : null,
            onHorizontalDragUpdate: _canInteract
                ? (details) {
                    final frac = _fractionForDx(details.localPosition.dx, width);
                    if ((frac - _dragFraction).abs() < 0.0005) return;
                    setState(() => _dragFraction = frac);
                    widget.onScrubUpdate?.call(_durationForFraction(frac));
                  }
                : null,
            onHorizontalDragEnd: _canInteract
                ? (_) {
                    if (!_dragging) return;
                    final target = _durationForFraction(_dragFraction);
                    setState(() => _dragging = false);
                    widget.onSeek(target);
                  }
                : null,
            onHorizontalDragCancel: _canInteract
                ? () {
                    if (!_dragging) return;
                    final target = _durationForFraction(_dragFraction);
                    setState(() => _dragging = false);
                    widget.onSeek(target);
                  }
                : null,
            child: SizedBox(
              height: 30,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.centerLeft,
                children: [
                  // Background track
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 110),
                    height: trackHeight,
                    width: width,
                    decoration: BoxDecoration(
                      color: const Color(0x47FFFFFF),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  // Buffered track
                  if (bufferFraction > 0)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 110),
                      height: trackHeight,
                      width: width * bufferFraction,
                      decoration: BoxDecoration(
                        color: const Color(0x66FFFFFF),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  // Active played track
                  if (activeFraction > 0)
                    AnimatedContainer(
                      duration: _dragging ? Duration.zero : const Duration(milliseconds: 110),
                      height: trackHeight,
                      width: width * activeFraction,
                      decoration: BoxDecoration(
                        color: LiquidTokens.lightIce,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  // Thumb
                  Positioned(
                    left: thumbCenterX - thumbRadius,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 100),
                      width: thumbRadius * 2,
                      height: thumbRadius * 2,
                      decoration: BoxDecoration(
                        color: CupertinoColors.white,
                        shape: BoxShape.circle,
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x66000000),
                            blurRadius: 4,
                            offset: Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Floating preview timestamp bubble
                  if (showTooltip)
                    Positioned(
                      left: tooltipLeft,
                      bottom: 28,
                      child: IgnorePointer(
                        child: Container(
                          width: tooltipWidth,
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                          decoration: BoxDecoration(
                            color: const Color(0xD9000000),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            tooltipTime,
                            maxLines: 1,
                            softWrap: false,
                            style: const TextStyle(
                              color: CupertinoColors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

enum _VerticalDragSide { none, ignored, left, right }

class VideoGestureOverlay extends StatefulWidget {
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onLongPressStart;
  final VoidCallback onLongPressEnd;
  final VoidCallback onLongPressCancel;
  final bool locked;
  final VoidCallback? onDoubleTapLeft;
  final VoidCallback? onDoubleTapRight;
  final VoidCallback? onHorizontalDragStart;
  final void Function(double dx, double width)? onHorizontalDragUpdate;
  final VoidCallback? onHorizontalDragEnd;
  final VoidCallback? onLeftVerticalDragStart;
  final void Function(double normalizedDelta)? onLeftVerticalDragUpdate;
  final VoidCallback? onLeftVerticalDragEnd;
  final VoidCallback? onRightVerticalDragStart;
  final void Function(double normalizedDelta)? onRightVerticalDragUpdate;
  final VoidCallback? onRightVerticalDragEnd;

  const VideoGestureOverlay({
    super.key,
    required this.onTap,
    required this.onDoubleTap,
    required this.onLongPressStart,
    required this.onLongPressEnd,
    required this.onLongPressCancel,
    this.locked = false,
    this.onDoubleTapLeft,
    this.onDoubleTapRight,
    this.onHorizontalDragStart,
    this.onHorizontalDragUpdate,
    this.onHorizontalDragEnd,
    this.onLeftVerticalDragStart,
    this.onLeftVerticalDragUpdate,
    this.onLeftVerticalDragEnd,
    this.onRightVerticalDragStart,
    this.onRightVerticalDragUpdate,
    this.onRightVerticalDragEnd,
  });

  @override
  State<VideoGestureOverlay> createState() => _VideoGestureOverlayState();
}

class _VideoGestureOverlayState extends State<VideoGestureOverlay> {
  double? _lastDoubleTapDx;
  _VerticalDragSide _activeVerticalSide = _VerticalDragSide.none;
  bool _horizontalActive = false;

  bool get _hasHorizontalDrag =>
      widget.onHorizontalDragStart != null ||
      widget.onHorizontalDragUpdate != null ||
      widget.onHorizontalDragEnd != null;

  bool get _hasVerticalDrag =>
      widget.onLeftVerticalDragStart != null ||
      widget.onLeftVerticalDragUpdate != null ||
      widget.onLeftVerticalDragEnd != null ||
      widget.onRightVerticalDragStart != null ||
      widget.onRightVerticalDragUpdate != null ||
      widget.onRightVerticalDragEnd != null;

  void _finishVerticalDrag() {
    final side = _activeVerticalSide;
    _activeVerticalSide = _VerticalDragSide.none;
    if (side == _VerticalDragSide.left) {
      widget.onLeftVerticalDragEnd?.call();
    } else if (side == _VerticalDragSide.right) {
      widget.onRightVerticalDragEnd?.call();
    }
  }

  void _finishHorizontalDrag() {
    if (!_horizontalActive) return;
    _horizontalActive = false;
    widget.onHorizontalDragEnd?.call();
  }

  @override
  void didUpdateWidget(covariant VideoGestureOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.locked && !oldWidget.locked) {
      _finishHorizontalDrag();
      _finishVerticalDrag();
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite ? constraints.maxWidth : 1.0;
        final height = constraints.maxHeight.isFinite ? constraints.maxHeight : 1.0;
        final locked = widget.locked;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onDoubleTapDown: locked
              ? null
              : (details) => _lastDoubleTapDx = details.localPosition.dx,
          onDoubleTap: locked
              ? null
              : () {
                  final dx = _lastDoubleTapDx;
                  _lastDoubleTapDx = null;
                  if (dx != null && width > 0) {
                    if (dx < width * 0.28 && widget.onDoubleTapLeft != null) {
                      widget.onDoubleTapLeft!();
                      return;
                    }
                    if (dx > width * 0.72 && widget.onDoubleTapRight != null) {
                      widget.onDoubleTapRight!();
                      return;
                    }
                  }
                  widget.onDoubleTap();
                },
          onLongPressStart: locked ? null : (_) => widget.onLongPressStart(),
          onLongPressEnd: locked ? null : (_) => widget.onLongPressEnd(),
          onLongPressCancel: locked ? null : widget.onLongPressCancel,
          onHorizontalDragStart: (!locked && _hasHorizontalDrag)
              ? (_) {
                  _horizontalActive = true;
                  widget.onHorizontalDragStart?.call();
                }
              : null,
          onHorizontalDragUpdate: (!locked && _hasHorizontalDrag)
              ? (details) {
                  if (!_horizontalActive) return;
                  widget.onHorizontalDragUpdate?.call(details.delta.dx, width);
                }
              : null,
          onHorizontalDragEnd: (!locked && _hasHorizontalDrag)
              ? (_) => _finishHorizontalDrag()
              : null,
          onHorizontalDragCancel: (!locked && _hasHorizontalDrag)
              ? _finishHorizontalDrag
              : null,
          onVerticalDragStart: (!locked && _hasVerticalDrag)
              ? (details) {
                  final y = details.localPosition.dy;
                  if (height > 160 && (y < 28 || y > height - 28)) {
                    _activeVerticalSide = _VerticalDragSide.ignored;
                    return;
                  }
                  if (details.localPosition.dx < width * 0.5) {
                    _activeVerticalSide = _VerticalDragSide.left;
                    widget.onLeftVerticalDragStart?.call();
                  } else {
                    _activeVerticalSide = _VerticalDragSide.right;
                    widget.onRightVerticalDragStart?.call();
                  }
                }
              : null,
          onVerticalDragUpdate: (!locked && _hasVerticalDrag)
              ? (details) {
                  if (_activeVerticalSide == _VerticalDragSide.none ||
                      _activeVerticalSide == _VerticalDragSide.ignored) {
                    return;
                  }
                  final scale = (height * 0.65).clamp(120.0, 500.0);
                  final normalizedDelta = -details.delta.dy / scale;
                  if (_activeVerticalSide == _VerticalDragSide.left) {
                    widget.onLeftVerticalDragUpdate?.call(normalizedDelta);
                  } else {
                    widget.onRightVerticalDragUpdate?.call(normalizedDelta);
                  }
                }
              : null,
          onVerticalDragEnd: (!locked && _hasVerticalDrag)
              ? (_) => _finishVerticalDrag()
              : null,
          onVerticalDragCancel: (!locked && _hasVerticalDrag)
              ? _finishVerticalDrag
              : null,
          child: const SizedBox.expand(),
        );
      },
    );
  }
}

class VideoPlayerScreen extends ConsumerStatefulWidget {
  static const List<double> supportedSpeeds = [0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0];
  static const double longPressBoostRate = 2.0;

  static PluginVideoSource selectInitialSource(List<PluginVideoSource> sources) {
    return sources.where((s) => s.preferred).firstOrNull ?? sources.first;
  }

  /// Rewrites [rawUrl]'s host to [host] while keeping scheme, path, query,
  /// fragment, and port. Returns `null` if [rawUrl] is not HTTPS or [host] is
  /// empty, malformed, or not a public hostname.
  static String? rewriteUrlWithHost(String rawUrl, String host) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'https' || uri.host.isEmpty) {
      return null;
    }
    final nextHost = host.trim().toLowerCase();
    if (nextHost.isEmpty ||
        nextHost.contains('/') ||
        nextHost.contains('\\') ||
        nextHost.contains('?') ||
        nextHost.contains('#') ||
        nextHost.contains('@') ||
        nextHost.contains(':') ||
        nextHost.contains(' ')) {
      return null;
    }
    try {
      final rewritten = uri.replace(host: nextHost);
      PluginUrlGuard.validateUrl(rewritten, allowHttp: false);
      return rewritten.toString();
    } catch (_) {
      return null;
    }
  }

  static bool isLiveMode({required bool isLive, String? category}) {
    return isLive || category?.trim().toLowerCase() == 'live';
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
  final bool isLive;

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
    this.isLive = false,
  });

  @override
  ConsumerState<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends ConsumerState<VideoPlayerScreen> {
  late final Player _player;
  late final VideoController _videoController;
  late final VideoBrightnessController _brightnessController;
  final FocusNode _focusNode = FocusNode(debugLabel: 'video_player');
  final List<StreamSubscription<dynamic>> _subs = [];
  CancelToken _resolveCancel = CancelToken();

  late String _episodeId;
  List<PluginVideoSource> _sources = const [];
  PluginVideoSource? _activeSource;
  String? _activePrimarySourceUrl;
  String? _activeProxyToken;
  int _fallbackHostIndex = 0;
  final Set<String> _attemptedSourceUrls = {};
  bool _openingWebVideo = false;
  bool _openingMedia = false;
  late final String? _pluginCategory;

  bool _loading = true;
  bool _buffering = false;
  Object? _error;
  bool _errorFromPlayerStream = false;
  Duration _errorAtPosition = Duration.zero;
  Duration _errorAtBuffered = Duration.zero;
  String? _pendingStreamError;
  Duration _pendingErrorAtPosition = Duration.zero;
  Duration _pendingErrorAtBuffered = Duration.zero;
  Duration _pendingErrorLastProgressPosition = Duration.zero;
  DateTime? _pendingErrorLastProgressAt;
  Timer? _errorConfirmTimer;
  Duration _lastResumePosition = Duration.zero;
  int _audioWarningShownGeneration = -1;
  bool _playing = false;
  bool _muted = false;
  double _volume = 100.0;
  double _lastNonZeroVolume = 100.0;
  bool _controlsVisible = true;
  bool _locked = false;
  bool _mobileFullscreen = false;
  bool _desktopFullscreen = false;
  BoxFit _videoFit = BoxFit.contain;
  double _rate = 1.0;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _buffered = Duration.zero;

  final VideoSeekDragState _seekState = VideoSeekDragState();
  bool _verticalDragging = false;

  IconData? _gestureHudIcon;
  String _gestureHudTitle = '';
  String _gestureHudSubtitle = '';
  double? _gestureHudProgress;

  bool _longPressBoosting = false;
  IconData? _centerFeedbackIcon;
  String? _centerFeedbackLabel;

  Timer? _hideTimer;
  Timer? _progressSaveTimer;
  Timer? _centerFeedbackTimer;
  Timer? _gestureHudTimer;
  DateTime _lastHoverWake = DateTime.fromMillisecondsSinceEpoch(0);
  VoidCallback? _prevBossKeyHook;
  late final PluginLibraryNotifier _libNotifier;
  bool _initialSeekApplied = false;
  int _openGeneration = 0;

  bool get _isFullscreen => isDesktopPlatform ? _desktopFullscreen : _mobileFullscreen;
  bool get _isLiveMode =>
      VideoPlayerScreen.isLiveMode(isLive: widget.isLive, category: _pluginCategory);
  bool get _isAudioMode => _activeSource?.isAudioOnly ?? false;

  Duration get _displayPosition => _seekState.displayPosition(_position);

  @override
  void initState() {
    super.initState();
    _episodeId = widget.episodeId;
    _libNotifier = ref.read(pluginLibraryProvider.notifier);
    _pluginCategory = ref
        .read(pluginControllerProvider.notifier)
        .pluginByKey(widget.pluginKey)
        ?.manifest
        .category;
    _player = Player();
    _videoController = VideoController(_player);
    _brightnessController = VideoBrightnessController(
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    unawaited(_brightnessController.loadInitial());

    // Network resilience and safe Android hwdec fallback under proxy / weak network conditions.
    if (_player.platform is NativePlayer) {
      final nativePlayer = _player.platform as NativePlayer;
      unawaited(nativePlayer.setProperty('network-timeout', '30'));
      if (!_isOfflineMode) {
        unawaited(
          nativePlayer.setProperty(
            'stream-lavf-o',
            'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
          ),
        );
      }
      if (Platform.isAndroid) {
        unawaited(nativePlayer.setProperty('hwdec', 'mediacodec-copy'));
      }
    }

    _subs.add(_player.stream.playing.listen((v) {
      if (!v && _longPressBoosting) {
        _endLongPressBoost();
      }
      if (v && _pendingStreamError != null) {
        _pendingErrorLastProgressAt = DateTime.now();
        _pendingErrorLastProgressPosition = _position;
      }
      if (mounted) setState(() => _playing = v);
    }));
    _subs.add(_player.stream.completed.listen((completed) {
      if (!completed || _pendingStreamError == null) return;
      if (VideoPlayerErrorHelper.isPrematureCompletion(
        duration: _duration,
        position: _position,
      )) {
        _promotePendingStreamError();
      } else {
        _clearPendingStreamError();
      }
    }));
    _subs.add(_player.stream.position.listen((v) {
      if (v > Duration.zero) {
        _lastResumePosition = v;
      }
      _seekState.onPlayerPosition(v);
      if (_pendingStreamError != null) {
        if ((v - _pendingErrorLastProgressPosition).abs() >=
            VideoPlayerErrorHelper.progressAdvanceThreshold) {
          _pendingErrorLastProgressPosition = v;
          _pendingErrorLastProgressAt = DateTime.now();
        }
        if (VideoPlayerErrorHelper.shouldDiscardPendingError(
          duration: _duration,
          errorAtPosition: _pendingErrorAtPosition,
          currentPosition: v,
          errorAtBuffered: _pendingErrorAtBuffered,
          currentBuffered: _buffered,
        )) {
          _clearPendingStreamError();
        }
      }
      final shouldClearError = VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
        hasError: _error != null,
        errorFromPlayerStream: _errorFromPlayerStream,
        playing: _playing,
        loading: _loading,
        hasSource: _activeSource != null,
        duration: _duration,
        errorAtPosition: _errorAtPosition,
        currentPosition: v,
        errorAtBuffered: _errorAtBuffered,
        currentBuffered: _buffered,
      );
      if (shouldClearError) {
        _errorFromPlayerStream = false;
        if (mounted) {
          setState(() {
            _error = null;
            if (!_seekState.scrubbing && !_seekState.horizontalSeeking) {
              _position = v;
            }
          });
        } else {
          _error = null;
          _position = v;
        }
        if (_seekState.scrubbing || _seekState.horizontalSeeking) {
          _position = v;
        }
      } else if (mounted && !_seekState.scrubbing && !_seekState.horizontalSeeking) {
        setState(() => _position = v);
      } else {
        _position = v;
      }
    }));
    _subs.add(_player.stream.duration.listen((v) {
      if (mounted) setState(() => _duration = v);
    }));
    _subs.add(_player.stream.buffer.listen((v) {
      if (_pendingStreamError != null &&
          VideoPlayerErrorHelper.shouldDiscardPendingError(
            duration: _duration,
            errorAtPosition: _pendingErrorAtPosition,
            currentPosition: _position,
            errorAtBuffered: _pendingErrorAtBuffered,
            currentBuffered: v,
          )) {
        _clearPendingStreamError();
      }
      if (mounted) setState(() => _buffered = v);
    }));
    _subs.add(_player.stream.buffering.listen((v) {
      if (mounted) setState(() => _buffering = v);
    }));
    _subs.add(_player.stream.volume.listen((v) {
      final clamped = v.clamp(0.0, 100.0);
      if (clamped >= 5.0) _lastNonZeroVolume = clamped;
      if (mounted) {
        setState(() {
          _volume = clamped;
          _muted = clamped <= 0.1;
        });
      }
    }));
    _subs.add(_player.stream.error.listen((err) {
      if (!mounted) return;
      if (_loading || _openingMedia || _activeSource == null) return;
      final msg = err.trim();
      if (msg.isEmpty) return;
      if (VideoPlayerErrorHelper.classify(msg) ==
          VideoPlayerErrorKind.nonFatalAudioDevice) {
        if (_audioWarningShownGeneration != _openGeneration) {
          _audioWarningShownGeneration = _openGeneration;
          _showGestureHud(
            icon: CupertinoIcons.volume_off,
            title: '未检测到音频设备',
            subtitle: '已静音继续播放',
            autoHide: true,
            autoHideDuration: const Duration(milliseconds: 2400),
          );
        }
        return;
      }
      if (VideoPlayerErrorHelper.shouldDeferStreamError(
        duration: _duration,
        loading: _loading,
        hasSource: _activeSource != null,
      )) {
        _deferStreamError(msg);
        return;
      }
      if (_hasUntriedFallbackHost()) {
        unawaited(_tryNextFallbackHost(terminalError: msg));
        return;
      }
      _errorAtPosition = _position;
      _errorAtBuffered = _buffered;
      _errorFromPlayerStream = true;
      setState(() {
        _error = msg;
        _loading = false;
      });
    }));

    if (isDesktopPlatform) {
      _desktopFullscreen = DesktopWindowService.instance.fullScreenNotifier.value;
      DesktopWindowService.instance.fullScreenNotifier.addListener(_onDesktopFullScreenChanged);
      _prevBossKeyHook = DesktopWindowService.instance.onBossKeyHidden;
      DesktopWindowService.instance.onBossKeyHidden = _handleBossKeyHidden;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_resolveAndPlay());
    });
    _progressSaveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_isLiveMode && _playing && _position.inSeconds > 0) _persistProgress();
    });
    _scheduleHideControls();
  }

  void _onDesktopFullScreenChanged() {
    if (!mounted) return;
    setState(() {
      _desktopFullscreen = DesktopWindowService.instance.fullScreenNotifier.value;
    });
  }

  bool get _isOfflineMode =>
      (widget.localFilePath != null && widget.localFilePath!.trim().isNotEmpty) ||
      widget.offlineEpisodes.isNotEmpty;

  int get _episodeCount =>
      _isOfflineMode ? widget.offlineEpisodes.length : widget.episodes.length;

  int get _currentEpisodeIndex {
    if (_isOfflineMode) {
      return widget.offlineEpisodes.indexWhere((e) => e.id == _episodeId);
    }
    return widget.episodes.indexWhere((e) => e.id == _episodeId);
  }

  String get _currentEpisodeTitle {
    final idx = _currentEpisodeIndex;
    if (idx < 0) return '';
    return _isOfflineMode ? widget.offlineEpisodes[idx].title : widget.episodes[idx].title;
  }

  String? get _nextEpisodeId {
    final idx = _currentEpisodeIndex;
    if (idx < 0 || idx + 1 >= _episodeCount) return null;
    return _isOfflineMode ? widget.offlineEpisodes[idx + 1].id : widget.episodes[idx + 1].id;
  }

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
    if (_isLiveMode) return;
    final pos = (_seekState.scrubbing || _seekState.horizontalSeeking)
        ? _position
        : (_seekState.pendingSeekTarget ?? _position);
    if (pos.inSeconds <= 0) return;
    if (_isOfflineMode) {
      widget.onOfflineProgress?.call(
        _episodeId,
        pos.inSeconds,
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
          positionSeconds: pos.inSeconds,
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

  Future<void> _restoreMobileSystemUi() async {
    try {
      await SystemChrome.setPreferredOrientations(const []);
    } catch (_) {}
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {}
  }

  Future<void> _toggleFullscreen() async {
    if (isDesktopPlatform) {
      await DesktopWindowService.instance.toggleFullScreen();
      return;
    }
    final next = !_mobileFullscreen;
    setState(() => _mobileFullscreen = next);
    if (next) {
      try {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      } catch (_) {}
      if (!mounted) {
        unawaited(_restoreMobileSystemUi());
        return;
      }
      try {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } catch (_) {}
      if (!mounted) {
        unawaited(_restoreMobileSystemUi());
        return;
      }
    } else {
      await _restoreMobileSystemUi();
      if (!mounted) return;
    }
    _scheduleHideControls();
  }

  Future<void> _handleBackNavigation() async {
    if (_mobileFullscreen && !isDesktopPlatform) {
      await _toggleFullscreen();
      return;
    }
    if (isDesktopPlatform && DesktopWindowService.instance.fullScreenNotifier.value) {
      await DesktopWindowService.instance.exitFullScreenIfNeeded();
      return;
    }
    if (mounted) {
      unawaited(Navigator.of(context).maybePop());
    }
  }

  void _clearPendingStreamError() {
    _errorConfirmTimer?.cancel();
    _errorConfirmTimer = null;
    _pendingStreamError = null;
    _pendingErrorLastProgressAt = null;
  }

  void _promotePendingStreamError() {
    final msg = _pendingStreamError;
    if (msg == null || !mounted) return;
    _clearPendingStreamError();
    if (_hasUntriedFallbackHost()) {
      unawaited(_tryNextFallbackHost(terminalError: msg));
      return;
    }
    _errorAtPosition = _position;
    _errorAtBuffered = _buffered;
    _errorFromPlayerStream = true;
    setState(() {
      _error = msg;
      _loading = false;
    });
  }

  void _deferStreamError(String msg) {
    _pendingStreamError = msg;
    _pendingErrorAtPosition = _position;
    _pendingErrorAtBuffered = _buffered;
    _pendingErrorLastProgressPosition = _position;
    _pendingErrorLastProgressAt = DateTime.now();
    _errorConfirmTimer ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted ||
          _pendingStreamError == null ||
          _loading ||
          _activeSource == null) {
        _clearPendingStreamError();
        return;
      }
      final elapsed =
          DateTime.now().difference(_pendingErrorLastProgressAt ?? DateTime.now());
      if (VideoPlayerErrorHelper.shouldPromotePendingError(
        hasPendingError: true,
        playing: _playing,
        loading: _loading,
        hasSource: _activeSource != null,
        scrubbing: _seekState.scrubbing,
        horizontalSeeking: _seekState.horizontalSeeking,
        elapsedSinceProgress: elapsed,
      )) {
        _promotePendingStreamError();
      }
    });
  }

  void _retryPlay() {
    final resumePos = _isLiveMode
        ? null
        : VideoPlayerErrorHelper.computeRetrySeekPosition(
            currentPosition: _displayPosition,
            errorAtPosition: _errorAtPosition,
            lastResumePosition: _lastResumePosition,
            duration: _duration,
          );
    unawaited(_resolveAndPlay(seekTo: resumePos));
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _progressSaveTimer?.cancel();
    _centerFeedbackTimer?.cancel();
    _gestureHudTimer?.cancel();
    _clearPendingStreamError();
    _longPressBoosting = false;
    _persistProgress();
    if (!_resolveCancel.isCancelled) _resolveCancel.cancel('disposed');
    LocalMediaProxyServer.instance.revokeSession(_activeProxyToken);
    _activeProxyToken = null;
    unawaited(_brightnessController.reset());
    if (isDesktopPlatform) {
      DesktopWindowService.instance.fullScreenNotifier.removeListener(_onDesktopFullScreenChanged);
      if (identical(DesktopWindowService.instance.onBossKeyHidden, _handleBossKeyHidden)) {
        DesktopWindowService.instance.onBossKeyHidden = _prevBossKeyHook;
      }
      unawaited(DesktopWindowService.instance.exitFullScreenIfNeeded());
    } else if (_mobileFullscreen) {
      unawaited(_restoreMobileSystemUi());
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
      if (mounted &&
          _playing &&
          !_loading &&
          !_seekState.scrubbing &&
          !_seekState.horizontalSeeking) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _wakeControls() {
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleHideControls();
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHideControls();
  }

  void _onPointerHover(PointerHoverEvent _) {
    if (!isDesktopPlatform) return;
    final now = DateTime.now();
    if (now.difference(_lastHoverWake).inMilliseconds < 180) return;
    _lastHoverWake = now;
    _wakeControls();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (!isDesktopPlatform || _locked) return;
    if (event is PointerScrollEvent && event.scrollDelta.dy.abs() > 0) {
      final delta = event.scrollDelta.dy < 0 ? 5.0 : -5.0;
      _setVolumeWithHud(_volume + delta);
    }
  }

  void _showCenterFeedback(IconData icon, {String? label}) {
    _centerFeedbackTimer?.cancel();
    if (mounted) {
      setState(() {
        _centerFeedbackIcon = icon;
        _centerFeedbackLabel = label;
      });
    }
    _centerFeedbackTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) {
        setState(() {
          _centerFeedbackIcon = null;
          _centerFeedbackLabel = null;
        });
      }
    });
  }

  void _showGestureHud({
    required IconData icon,
    required String title,
    String subtitle = '',
    double? progress,
    bool autoHide = false,
    Duration autoHideDuration = const Duration(milliseconds: 700),
  }) {
    _gestureHudTimer?.cancel();
    if (mounted) {
      setState(() {
        _gestureHudIcon = icon;
        _gestureHudTitle = title;
        _gestureHudSubtitle = subtitle;
        _gestureHudProgress = progress?.clamp(0.0, 1.0);
      });
    }
    if (autoHide) {
      _gestureHudTimer = Timer(autoHideDuration, _clearGestureHud);
    }
  }

  void _clearGestureHud() {
    _gestureHudTimer?.cancel();
    if (!mounted) return;
    if (_gestureHudIcon != null) {
      setState(() {
        _gestureHudIcon = null;
        _gestureHudTitle = '';
        _gestureHudSubtitle = '';
        _gestureHudProgress = null;
      });
    }
  }

  void _commitSeek(Duration rawTarget) {
    final maxDur = _duration;
    final clamped = rawTarget.isNegative
        ? Duration.zero
        : (maxDur > Duration.zero && rawTarget > maxDur ? maxDur : rawTarget);
    _clearPendingStreamError();
    if (clamped > Duration.zero) {
      _lastResumePosition = clamped;
    }
    _seekState.setPendingSeek(clamped);
    if (mounted) {
      setState(() {
        _position = clamped;
      });
    }
    unawaited(_player.seek(clamped));
  }

  void _seekRelative(int seconds) {
    if (_isLiveMode ||
        _loading ||
        _error != null ||
        _activeSource == null ||
        _duration <= Duration.zero) {
      return;
    }
    final target = _displayPosition + Duration(seconds: seconds);
    _commitSeek(target);
    _showCenterFeedback(
      seconds >= 0 ? CupertinoIcons.goforward_10 : CupertinoIcons.gobackward_10,
      label: seconds >= 0 ? '+${seconds}s' : '${seconds}s',
    );
    _scheduleHideControls();
  }

  void _setVolumeWithHud(double rawVolume) {
    final next = rawVolume.clamp(0.0, 100.0);
    if (next > 0.5) _lastNonZeroVolume = next;
    unawaited(_player.setVolume(next));
    final pct = next.round();
    final icon = next <= 0.1
        ? CupertinoIcons.volume_off
        : (next < 50 ? CupertinoIcons.volume_down : CupertinoIcons.volume_up);
    if (mounted) {
      setState(() {
        _volume = next;
        _muted = next <= 0.1;
      });
    }
    _showGestureHud(
      icon: icon,
      title: '音量 $pct%',
      progress: next / 100.0,
      autoHide: true,
    );
  }

  void _toggleMute() {
    if (_muted) {
      final restore = _lastNonZeroVolume > 1.0 ? _lastNonZeroVolume : 100.0;
      _setVolumeWithHud(restore);
    } else {
      if (_volume > 0.5) _lastNonZeroVolume = _volume;
      _setVolumeWithHud(0.0);
    }
    _scheduleHideControls();
  }

  void _stepSpeed(int direction) {
    if (_isLiveMode) return;
    const speeds = VideoPlayerScreen.supportedSpeeds;
    var bestIdx = 0;
    var bestDiff = double.infinity;
    for (var i = 0; i < speeds.length; i++) {
      final diff = (speeds[i] - _rate).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        bestIdx = i;
      }
    }
    final nextIdx = (bestIdx + direction).clamp(0, speeds.length - 1);
    final nextRate = speeds[nextIdx];
    setState(() {
      _longPressBoosting = false;
      _rate = nextRate;
    });
    unawaited(_player.setRate(nextRate));
    _showGestureHud(
      icon: CupertinoIcons.speedometer,
      title: '${nextRate}x 倍速',
      autoHide: true,
    );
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
    if (_isLiveMode) return;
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

  void _onHorizontalDragStart() {
    if (_isLiveMode ||
        _loading ||
        _error != null ||
        _activeSource == null ||
        _duration <= Duration.zero) {
      return;
    }
    _hideTimer?.cancel();
    _seekState.beginHorizontalDrag(_position);
  }

  void _onHorizontalDragUpdate(double dx, double width) {
    final update = _seekState.updateHorizontalDrag(
      dx: dx,
      width: width,
      duration: _duration,
    );
    if (update == null) return;
    final deltaSec = update.deltaSeconds;
    final deltaLabel = deltaSec >= 0 ? '+${deltaSec}s' : '${deltaSec}s';
    setState(() {});
    _showGestureHud(
      icon: deltaSec >= 0 ? CupertinoIcons.forward_fill : CupertinoIcons.backward_fill,
      title: '${_formatVideoDuration(update.position)} / ${_formatVideoDuration(_duration)}',
      subtitle: deltaLabel,
      progress: update.progress,
    );
  }

  void _onHorizontalDragEnd() {
    if (!_seekState.horizontalSeeking) return;
    final target = _seekState.endHorizontalDrag();
    _clearGestureHud();
    if (target != null) {
      unawaited(HapticFeedback.selectionClick());
      _commitSeek(target);
    } else if (mounted) {
      setState(() {});
    }
    _scheduleHideControls();
  }

  void _abortActiveGestures() {
    _endLongPressBoost(restoreRate: true);
    _seekState.abort();
    _verticalDragging = false;
    _gestureHudTimer?.cancel();
    if (mounted) {
      setState(() {
        _gestureHudIcon = null;
        _gestureHudTitle = '';
        _gestureHudSubtitle = '';
        _gestureHudProgress = null;
      });
    } else {
      _gestureHudIcon = null;
      _gestureHudTitle = '';
      _gestureHudSubtitle = '';
      _gestureHudProgress = null;
    }
    _scheduleHideControls();
  }

  void _onLeftVerticalDragStart() {
    if (_loading || _error != null) return;
    _verticalDragging = true;
    _hideTimer?.cancel();
    final pct = (_brightnessController.value * 100).round();
    _showGestureHud(
      icon: CupertinoIcons.brightness,
      title: '亮度 $pct%',
      progress: _brightnessController.value,
    );
  }

  void _onLeftVerticalDragUpdate(double normalizedDelta) {
    if (!_verticalDragging || _loading || _error != null) return;
    final next = (_brightnessController.value + normalizedDelta).clamp(0.05, 1.0);
    unawaited(_brightnessController.setBrightness(next));
    final pct = (next * 100).round();
    if (mounted) setState(() {});
    _showGestureHud(
      icon: next < 0.35 ? CupertinoIcons.brightness : CupertinoIcons.sun_max_fill,
      title: '亮度 $pct%',
      progress: next,
    );
  }

  void _onRightVerticalDragStart() {
    if (_loading || _error != null) return;
    _verticalDragging = true;
    _hideTimer?.cancel();
    final pct = _volume.round();
    _showGestureHud(
      icon: _volume <= 0.1
          ? CupertinoIcons.volume_off
          : (_volume < 50 ? CupertinoIcons.volume_down : CupertinoIcons.volume_up),
      title: '音量 $pct%',
      progress: _volume / 100.0,
    );
  }

  void _onRightVerticalDragUpdate(double normalizedDelta) {
    if (!_verticalDragging || _loading || _error != null) return;
    final next = (_volume + normalizedDelta * 100.0).clamp(0.0, 100.0);
    if (next >= 5.0) _lastNonZeroVolume = next;
    unawaited(_player.setVolume(next));
    final pct = next.round();
    if (mounted) {
      setState(() {
        _volume = next;
        _muted = next <= 0.1;
      });
    }
    _showGestureHud(
      icon: next <= 0.1
          ? CupertinoIcons.volume_off
          : (next < 50 ? CupertinoIcons.volume_down : CupertinoIcons.volume_up),
      title: '音量 $pct%',
      progress: next / 100.0,
    );
  }

  void _onVerticalDragEnd() {
    if (!_verticalDragging) return;
    _verticalDragging = false;
    _gestureHudTimer?.cancel();
    _gestureHudTimer = Timer(const Duration(milliseconds: 500), _clearGestureHud);
    _scheduleHideControls();
  }

  bool _hasUntriedFallbackHost([PluginVideoSource? sourceOverride]) {
    if (_isOfflineMode) return false;
    final source = sourceOverride ?? _activeSource;
    if (source == null) return false;
    return _fallbackHostIndex < source.fallbackHosts.length;
  }

  Future<bool> _tryNextFallbackHost({
    required String terminalError,
    PluginVideoSource? sourceOverride,
    InstalledPluginRecord? plugin,
    Duration? seekTo,
  }) async {
    final base = sourceOverride ?? _activeSource;
    if (_isOfflineMode || base == null || !mounted) return false;
    final effectivePlugin = plugin ??
        ref.read(pluginControllerProvider.notifier).pluginByKey(widget.pluginKey);
    final resumePos = _isLiveMode
        ? null
        : (seekTo ??
            VideoPlayerErrorHelper.computeRetrySeekPosition(
              currentPosition: _displayPosition,
              errorAtPosition: _errorAtPosition,
              lastResumePosition: _lastResumePosition,
              duration: _duration,
            ));

    final attempted = <String>{..._attemptedSourceUrls, base.url};
    if (_activeSource != null) attempted.add(_activeSource!.url);
    _attemptedSourceUrls.addAll(attempted);

    Object lastError = terminalError;
    var switchedAny = false;
    while (_fallbackHostIndex < base.fallbackHosts.length) {
      final rawHost = base.fallbackHosts[_fallbackHostIndex++];
      final nextUrl = VideoPlayerScreen.rewriteUrlWithHost(base.url, rawHost);
      if (nextUrl == null || !attempted.add(nextUrl)) continue;
      _attemptedSourceUrls.add(nextUrl);
      switchedAny = true;

      final nextSource = PluginVideoSource(
        quality: base.quality,
        label: base.label,
        url: nextUrl,
        format: base.format,
        headers: base.headers,
        fallbackHosts: base.fallbackHosts,
        preferred: base.preferred,
        hls: base.hls,
      );
      final gen = ++_openGeneration;
      if (mounted) {
        setState(() {
          _loading = true;
          _error = null;
          _errorFromPlayerStream = false;
        });
        _showGestureHud(
          icon: CupertinoIcons.arrow_2_circlepath,
          title: '正在切换备用线路…',
          autoHide: true,
          autoHideDuration: const Duration(milliseconds: 1800),
        );
      }
      try {
        await _openSource(
          nextSource,
          plugin: effectivePlugin,
          seekTo: resumePos,
          generation: gen,
          isFallbackAttempt: true,
        );
        return true;
      } catch (e) {
        if (!mounted || gen != _openGeneration) return false;
        lastError = e;
      }
    }
    if (!mounted) return false;
    _errorAtPosition = _position;
    _errorAtBuffered = _buffered;
    _errorFromPlayerStream = !switchedAny;
    setState(() {
      _error = lastError;
      _loading = false;
    });
    return false;
  }

  Future<bool> _tryOpenWebVideo({
    required PluginController ctrl,
    required int generation,
  }) async {
    try {
      final web = await ctrl.fetchWebVideo(
        widget.pluginKey,
        workId: widget.workId,
        episodeId: _episodeId,
        cancelToken: _resolveCancel,
      );
      if (!mounted || generation != _openGeneration) return true;
      if (web == null || web.url.trim().isEmpty) return false;
      unawaited(
        Navigator.of(context).pushReplacement(
          CupertinoPageRoute(
            builder: (_) => WebVideoFallbackScreen(
              title: widget.title,
              url: web.url,
              navigationDomains: web.navigationDomains,
              pluginKey: widget.pluginKey,
            ),
          ),
        ),
      );
      return true;
    } catch (_) {
      if (!mounted || generation != _openGeneration) return true;
      return false;
    }
  }

  Future<void> _openWebVideoManually() async {
    if (_openingWebVideo || !mounted) return;
    final ctrl = ref.read(pluginControllerProvider.notifier);
    final gen = _openGeneration;
    setState(() => _openingWebVideo = true);
    try {
      final web = await ctrl.fetchWebVideo(
        widget.pluginKey,
        workId: widget.workId,
        episodeId: _episodeId,
      );
      if (!mounted || gen != _openGeneration) return;
      if (web == null || web.url.trim().isEmpty) {
        setState(() {
          _error = '未获取到可用的网页播放地址';
          _errorFromPlayerStream = false;
          _openingWebVideo = false;
        });
        return;
      }
      _openingWebVideo = false;
      unawaited(
        Navigator.of(context).pushReplacement(
          CupertinoPageRoute(
            builder: (_) => WebVideoFallbackScreen(
              title: widget.title,
              url: web.url,
              navigationDomains: web.navigationDomains,
              pluginKey: widget.pluginKey,
            ),
          ),
        ),
      );
    } catch (e) {
      if (!mounted || gen != _openGeneration) return;
      setState(() {
        _error = e;
        _errorFromPlayerStream = false;
        _openingWebVideo = false;
      });
    }
  }

  Future<void> _resolveAndPlay({Duration? seekTo}) async {
    if (!mounted) return;
    _abortActiveGestures();
    _clearPendingStreamError();
    if (!_resolveCancel.isCancelled) _resolveCancel.cancel('reload');
    _resolveCancel = CancelToken();
    _fallbackHostIndex = 0;
    _attemptedSourceUrls.clear();
    setState(() {
      _loading = true;
      _error = null;
      _errorFromPlayerStream = false;
      _openingWebVideo = false;
    });
    if (_isOfflineMode) {
      final gen = ++_openGeneration;
      final path = _activeOfflinePath();
      if (path == null || path.isEmpty || !await File(path).exists()) {
        if (!mounted || gen != _openGeneration) return;
        setState(() {
          _error = '本地视频文件不存在或已被移动';
          _errorFromPlayerStream = false;
          _loading = false;
        });
        return;
      }
      Duration? effectiveSeek = _isLiveMode ? null : seekTo;
      if (!_isLiveMode &&
          !_initialSeekApplied &&
          widget.initialPositionSeconds > 3 &&
          effectiveSeek == null) {
        effectiveSeek = Duration(seconds: widget.initialPositionSeconds);
      }
      final startPos = (effectiveSeek != null && effectiveSeek > Duration.zero)
          ? effectiveSeek
          : null;
      final wasBoosting = _longPressBoosting;
      _endLongPressBoost(restoreRate: false);
      if (!mounted || gen != _openGeneration) return;
      _activePrimarySourceUrl = null;
      _openingMedia = false;
      final qLabel = _activeOfflineQualityLabel();
      setState(() {
        _activeSource = PluginVideoSource(
          quality: qLabel,
          label: qLabel.isNotEmpty ? '$qLabel · 离线' : '离线',
          url: path,
          format: 'mp4',
        );
        _sources = const [];
        if (startPos != null) {
          _position = startPos;
          _seekState.setPendingSeek(startPos, window: const Duration(seconds: 3));
        } else {
          _seekState.clearPendingSeek();
        }
        _loading = false;
        _error = null;
        _errorFromPlayerStream = false;
      });
      await _player.open(Media(path, start: startPos));
      if (!mounted || gen != _openGeneration) return;
      _initialSeekApplied = true;
      if (wasBoosting || _rate != 1.0) {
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
        if (plugin?.manifest.capabilities.webVideo == true) {
          final opened = await _tryOpenWebVideo(ctrl: ctrl, generation: gen);
          if (opened) return;
        }
        throw const PluginException(PluginErrorCode.notFound, '未找到可用的视频播放源');
      }
      _sources = sources;
      final chosen = VideoPlayerScreen.selectInitialSource(sources);
      Duration? effectiveSeek = _isLiveMode ? null : seekTo;
      if (!_isLiveMode &&
          !_initialSeekApplied &&
          widget.initialPositionSeconds > 3 &&
          effectiveSeek == null) {
        effectiveSeek = Duration(seconds: widget.initialPositionSeconds);
      }
      try {
        await _openSource(chosen, plugin: plugin, seekTo: effectiveSeek, generation: gen);
      } catch (openError) {
        if (!mounted || gen != _openGeneration) return;
        if (_hasUntriedFallbackHost(chosen)) {
          final switched = await _tryNextFallbackHost(
            terminalError: '$openError',
            sourceOverride: chosen,
            plugin: plugin,
            seekTo: effectiveSeek,
          );
          if (!mounted) return;
          if (switched) {
            _initialSeekApplied = true;
          }
          return;
        }
        rethrow;
      }
      if (!mounted || gen != _openGeneration) return;
      _initialSeekApplied = true;
    } catch (e) {
      if (!mounted || gen != _openGeneration || _resolveCancel.isCancelled) return;
      if (e is PluginException &&
          e.code == PluginErrorCode.unsupported &&
          plugin?.manifest.capabilities.webVideo == true) {
        final opened = await _tryOpenWebVideo(ctrl: ctrl, generation: gen);
        if (opened) return;
      }
      setState(() {
        _error = e;
        _errorFromPlayerStream = false;
        _loading = false;
      });
    }
  }

  Future<void> _openSource(
    PluginVideoSource source, {
    InstalledPluginRecord? plugin,
    Duration? seekTo,
    int? generation,
    bool isFallbackAttempt = false,
  }) async {
    final gen = generation ?? ++_openGeneration;
    if (!isFallbackAttempt) {
      _activePrimarySourceUrl = source.url;
      _fallbackHostIndex = 0;
      _attemptedSourceUrls
        ..clear()
        ..add(source.url);
    }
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
      hlsEnvelope: source.hls,
    );
    if (!mounted || gen != _openGeneration) {
      LocalMediaProxyServer.instance.revokeSession(session.token);
      return;
    }
    _clearPendingStreamError();
    _activeProxyToken = session.token;
    final startPos = (seekTo != null && seekTo > Duration.zero) ? seekTo : null;
    final wasBoosting = _longPressBoosting;
    _endLongPressBoost(restoreRate: false);
    _openingMedia = true;
    try {
      setState(() {
        _activeSource = source;
        _position = startPos ?? Duration.zero;
        _duration = Duration.zero;
        _buffered = Duration.zero;
        if (startPos != null) {
          _seekState.setPendingSeek(startPos, window: const Duration(seconds: 3));
        } else {
          _seekState.clearPendingSeek();
        }
        _errorAtPosition = Duration.zero;
        _errorAtBuffered = Duration.zero;
        _loading = true;
        _error = null;
        _errorFromPlayerStream = false;
      });
      await _player.open(Media(session.proxyUri.toString(), start: startPos));
    } finally {
      if (gen == _openGeneration) {
        _openingMedia = false;
      }
      if (oldToken != null && oldToken != session.token) {
        LocalMediaProxyServer.instance.revokeSession(oldToken);
      }
    }
    if (!mounted || gen != _openGeneration) return;
    setState(() => _loading = false);
    if (wasBoosting || _rate != 1.0) {
      await _player.setRate(_rate);
      if (!mounted || gen != _openGeneration) return;
    }
    _scheduleHideControls();
  }

  void _switchEpisode(String nextEpisodeId) {
    if (nextEpisodeId == _episodeId) return;
    _persistProgress();
    _abortActiveGestures();
    _clearPendingStreamError();
    _lastResumePosition = Duration.zero;
    _fallbackHostIndex = 0;
    _attemptedSourceUrls.clear();
    _openingMedia = false;
    _activePrimarySourceUrl = null;
    _openGeneration++;
    final oldToken = _activeProxyToken;
    _activeProxyToken = null;
    unawaited(_player.stop().whenComplete(() {
      if (oldToken != null) {
        LocalMediaProxyServer.instance.revokeSession(oldToken);
      }
    }));
    setState(() {
      _episodeId = nextEpisodeId;
      _sources = const [];
      _activeSource = null;
      _position = Duration.zero;
      _duration = Duration.zero;
      _buffered = Duration.zero;
      _seekState.clearPendingSeek();
      _errorAtPosition = Duration.zero;
      _errorAtBuffered = Duration.zero;
      _loading = true;
      _error = null;
      _errorFromPlayerStream = false;
      _initialSeekApplied = true;
    });
    unawaited(_resolveAndPlay());
  }

  void _showQualityPicker() {
    if (_sources.length <= 1) return;
    final plugin = ref.read(pluginControllerProvider.notifier).pluginByKey(widget.pluginKey);
    final currentSourceUrl = _activePrimarySourceUrl ?? _activeSource?.url;
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('选择清晰度'),
        actions: [
          for (final s in _sources)
            CupertinoActionSheetAction(
              isDefaultAction: s.url == currentSourceUrl,
              onPressed: () {
                Navigator.of(ctx).pop();
                if (s.url != currentSourceUrl) {
                  _fallbackHostIndex = 0;
                  _attemptedSourceUrls.clear();
                  unawaited(() async {
                    final seekTarget = _isLiveMode ? null : _displayPosition;
                    try {
                      await _openSource(s, plugin: plugin, seekTo: seekTarget);
                    } catch (e) {
                      if (!mounted) return;
                      if (_hasUntriedFallbackHost(s)) {
                        await _tryNextFallbackHost(
                          terminalError: '$e',
                          sourceOverride: s,
                          plugin: plugin,
                          seekTo: seekTarget,
                        );
                        return;
                      }
                      setState(() {
                        _error = e;
                        _errorFromPlayerStream = false;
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
    if (_episodeCount <= 1) return;
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('选集'),
        actions: [
          if (_isOfflineMode)
            for (final ep in widget.offlineEpisodes)
              CupertinoActionSheetAction(
                isDefaultAction: ep.id == _episodeId,
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _switchEpisode(ep.id);
                },
                child: Text(ep.title),
              )
          else
            for (final ep in widget.episodes)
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
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final isRepeat = event is KeyRepeatEvent;
    if (event is! KeyDownEvent && !isRepeat) {
      return KeyEventResult.ignored;
    }
    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed || hw.isAltPressed || hw.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (_locked) {
      if (key == LogicalKeyboardKey.escape) {
        _wakeControls();
        return KeyEventResult.handled;
      }
      _wakeControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekRelative(-10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekRelative(10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _setVolumeWithHud(_volume + 5);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _setVolumeWithHud(_volume - 5);
      return KeyEventResult.handled;
    }
    if (isRepeat) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.space) {
      if (_loading || _error != null || _activeSource == null) {
        return KeyEventResult.handled;
      }
      _endLongPressBoost();
      final willPlay = !_playing;
      unawaited(_player.playOrPause());
      _showCenterFeedback(
        willPlay ? CupertinoIcons.play_fill : CupertinoIcons.pause_fill,
      );
      _wakeControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      _toggleMute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF ||
        (key == LogicalKeyboardKey.f11 && isDesktopPlatform)) {
      unawaited(_toggleFullscreen());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.bracketLeft) {
      _stepSpeed(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.bracketRight) {
      _stepSpeed(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      unawaited(_handleBackNavigation());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _buildHudPillButton({
    required String label,
    required VoidCallback? onPressed,
  }) {
    return MouseRegion(
      cursor: onPressed != null ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed == null
            ? null
            : () {
                onPressed();
                _scheduleHideControls();
              },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: const Color(0x520F1920),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: CupertinoColors.white.withValues(alpha: 0.20),
              width: 0.7,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: onPressed != null
                  ? CupertinoColors.white
                  : CupertinoColors.white.withValues(alpha: 0.45),
              fontSize: 12,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAudioBackdrop(BoxConstraints constraints, String fullTitle) {
    final hasCover = widget.coverUrl.trim().isNotEmpty;
    final maxDim = math.min(constraints.maxWidth * 0.52, constraints.maxHeight * 0.42);
    final artSize = maxDim.clamp(120.0, 240.0);
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0xFF0A0F14)),
          if (hasCover)
            Positioned.fill(
              child: ClipRect(
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                  child: PluginCoverImage(
                    pluginKey: widget.pluginKey,
                    url: widget.coverUrl,
                    fit: BoxFit.cover,
                    borderRadius: 0,
                    fallbackIcon: CupertinoIcons.music_note_2,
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
                  colors: [Color(0xFF15242B), Color(0xFF0B1014), Color(0xFF1A1E2E)],
                ),
              ),
            ),
          const ColoredBox(color: Color(0xA6000000)),
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x73000000),
                          blurRadius: 28,
                          offset: Offset(0, 12),
                        ),
                      ],
                    ),
                    child: PluginCoverImage(
                      pluginKey: widget.pluginKey,
                      url: widget.coverUrl,
                      width: artSize,
                      height: artSize,
                      borderRadius: 18,
                      fit: BoxFit.cover,
                      fallbackIcon: CupertinoIcons.music_note_2,
                      allowPreview: false,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    fullTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: CupertinoColors.white,
                      fontSize: 16.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0x33FFFFFF),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: const Color(0x28FFFFFF),
                        width: 0.6,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _playing ? CupertinoIcons.waveform : CupertinoIcons.pause_fill,
                          color: LiquidTokens.lightIce,
                          size: 13,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _playing ? '音频播放中' : '已暂停',
                          style: const TextStyle(
                            color: CupertinoColors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final displayPos = _displayPosition;
    final epTitle = _currentEpisodeTitle;
    final fullTitle =
        (_episodeCount > 1 && epTitle.isNotEmpty) ? '${widget.title} · $epTitle' : widget.title;
    final nextEpId = _nextEpisodeId;
    final softwareDim = _brightnessController.softwareOverlayOpacity;
    final canUseWebVideo = ref
            .read(pluginControllerProvider.notifier)
            .pluginByKey(widget.pluginKey)
            ?.manifest
            .capabilities
            .webVideo ==
        true;

    return PopScope(
      canPop: !_locked && (isDesktopPlatform || !_mobileFullscreen),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_locked) {
          _wakeControls();
          return;
        }
        if (_mobileFullscreen && !isDesktopPlatform) {
          unawaited(_toggleFullscreen());
        }
      },
      child: CupertinoPageScaffold(
        backgroundColor: const Color(0xFF000000),
        child: Focus(
          focusNode: _focusNode,
          autofocus: true,
          onKeyEvent: _onKeyEvent,
          child: MouseRegion(
            onHover: _onPointerHover,
            child: Listener(
              onPointerSignal: _onPointerSignal,
              child: LayoutBuilder(
                builder: (context, viewportConstraints) {
                  final showDesktopVolumeSlider =
                      isDesktopPlatform && viewportConstraints.maxWidth >= 560;
                  final compactBottom = viewportConstraints.maxWidth < 460;

                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      Video(
                        controller: _videoController,
                        controls: NoVideoControls,
                        fit: _videoFit,
                      ),
                      if (_isAudioMode && _error == null)
                        _buildAudioBackdrop(viewportConstraints, fullTitle),
                      if (softwareDim > 0.001)
                        IgnorePointer(
                          child: ColoredBox(
                            color: Color.fromRGBO(0, 0, 0, softwareDim),
                          ),
                        ),
                      Positioned.fill(
                        child: VideoGestureOverlay(
                          locked: _locked,
                          onTap: _toggleControls,
                          onDoubleTap: _handleDoubleTap,
                          onDoubleTapLeft: _isLiveMode ? null : () => _seekRelative(-10),
                          onDoubleTapRight: _isLiveMode ? null : () => _seekRelative(10),
                          onLongPressStart: _startLongPressBoost,
                          onLongPressEnd: _endLongPressBoost,
                          onLongPressCancel: _endLongPressBoost,
                          onHorizontalDragStart: _isLiveMode ? null : _onHorizontalDragStart,
                          onHorizontalDragUpdate: _isLiveMode ? null : _onHorizontalDragUpdate,
                          onHorizontalDragEnd: _isLiveMode ? null : _onHorizontalDragEnd,
                          onLeftVerticalDragStart: _onLeftVerticalDragStart,
                          onLeftVerticalDragUpdate: _onLeftVerticalDragUpdate,
                          onLeftVerticalDragEnd: _onVerticalDragEnd,
                          onRightVerticalDragStart: _onRightVerticalDragStart,
                          onRightVerticalDragUpdate: _onRightVerticalDragUpdate,
                          onRightVerticalDragEnd: _onVerticalDragEnd,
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
                                    color: const Color(0xC2000000),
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
                      if (_gestureHudIcon != null)
                        IgnorePointer(
                          child: Center(
                            child: Container(
                              constraints: const BoxConstraints(minWidth: 138, maxWidth: 210),
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                              decoration: BoxDecoration(
                                color: const Color(0xCC0A1114),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: const Color(0x28FFFFFF),
                                  width: 0.7,
                                ),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _gestureHudIcon,
                                    color: CupertinoColors.white,
                                    size: 26,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    _gestureHudTitle,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: CupertinoColors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      fontFeatures: [FontFeature.tabularFigures()],
                                    ),
                                  ),
                                  if (_gestureHudSubtitle.isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      _gestureHudSubtitle,
                                      style: const TextStyle(
                                        color: LiquidTokens.lightIce,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        fontFeatures: [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                  ],
                                  if (_gestureHudProgress != null) ...[
                                    const SizedBox(height: 10),
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(999),
                                      child: Container(
                                        height: 4,
                                        width: 116,
                                        color: const Color(0x40FFFFFF),
                                        alignment: Alignment.centerLeft,
                                        child: FractionallySizedBox(
                                          widthFactor: _gestureHudProgress!,
                                          child: Container(
                                            color: LiquidTokens.lightIce,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        )
                      else if (_centerFeedbackIcon != null)
                        IgnorePointer(
                          child: Center(
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: _centerFeedbackLabel != null ? 18 : 16,
                                vertical: 14,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xA6000000),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _centerFeedbackIcon,
                                    color: CupertinoColors.white,
                                    size: 28,
                                  ),
                                  if (_centerFeedbackLabel != null) ...[
                                    const SizedBox(width: 6),
                                    Text(
                                      _centerFeedbackLabel!,
                                      style: const TextStyle(
                                        color: CupertinoColors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        fontFeatures: [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      if (_loading || (_buffering && _error == null && _gestureHudIcon == null))
                        const IgnorePointer(
                          child: Center(
                            child: CupertinoActivityIndicator(
                              radius: 14,
                              color: CupertinoColors.white,
                            ),
                          ),
                        ),
                      if (_error != null)
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  CupertinoIcons.exclamationmark_triangle,
                                  size: 36,
                                  color: CupertinoColors.white,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  '$_error'.replaceFirst('Exception: ', ''),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: CupertinoColors.white,
                                    fontSize: 13.5,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Wrap(
                                  alignment: WrapAlignment.center,
                                  spacing: 12,
                                  runSpacing: 10,
                                  children: [
                                    CupertinoButton.filled(
                                      onPressed: _retryPlay,
                                      child: const Text('重新解析播放'),
                                    ),
                                    if (canUseWebVideo)
                                      CupertinoButton(
                                        color: const Color(0x33FFFFFF),
                                        onPressed: _openingWebVideo
                                            ? null
                                            : () => unawaited(_openWebVideoManually()),
                                        child: Text(
                                          _openingWebVideo ? '正在打开网页…' : '使用网页播放',
                                          style: const TextStyle(color: CupertinoColors.white),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      // Top & bottom gradient HUD
                      if (!_locked) ...[
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: IgnorePointer(
                            ignoring: !_controlsVisible,
                            child: AnimatedOpacity(
                              opacity: _controlsVisible ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 200),
                              child: DecoratedBox(
                                decoration: const BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [Color(0xC8000000), Color(0x00000000)],
                                  ),
                                ),
                                child: SafeArea(
                                  bottom: false,
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(10, 6, 12, 22),
                                    child: Row(
                                      children: [
                                        CupertinoButton(
                                          padding: const EdgeInsets.all(8),
                                          minimumSize: Size.zero,
                                          onPressed: () => unawaited(_handleBackNavigation()),
                                          child: const Icon(
                                            CupertinoIcons.back,
                                            color: CupertinoColors.white,
                                            size: 22,
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        Expanded(
                                          child: Text(
                                            fullTitle,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: CupertinoColors.white,
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        if (_isLiveMode) ...[
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xE0E53935),
                                              borderRadius: BorderRadius.circular(5),
                                            ),
                                            child: const Text(
                                              '● LIVE',
                                              style: TextStyle(
                                                color: CupertinoColors.white,
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w700,
                                                letterSpacing: 0.4,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                        ],
                                        CupertinoButton(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 5,
                                          ),
                                          minimumSize: Size.zero,
                                          onPressed: () {
                                            setState(() {
                                              _videoFit = _videoFit == BoxFit.contain
                                                  ? BoxFit.cover
                                                  : BoxFit.contain;
                                            });
                                            _scheduleHideControls();
                                          },
                                          child: Text(
                                            _videoFit == BoxFit.contain ? '适应' : '铺满',
                                            style: const TextStyle(
                                              color: CupertinoColors.white,
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        if (_episodeCount > 1)
                                          _buildHudPillButton(
                                            label: '选集',
                                            onPressed: _showEpisodePicker,
                                          ),
                                        if (_isOfflineMode && _activeSource != null)
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 4,
                                            ),
                                            child: Text(
                                              _activeSource!.label,
                                              style: const TextStyle(
                                                color: CupertinoColors.white,
                                                fontSize: 12.5,
                                              ),
                                            ),
                                          )
                                        else if (_sources.isNotEmpty)
                                          _buildHudPillButton(
                                            label: _activeSource?.label ??
                                                _activeSource?.quality ??
                                                '画质',
                                            onPressed: _showQualityPicker,
                                          ),
                                        if (!_isLiveMode)
                                          _buildHudPillButton(
                                            label: '${_rate}x',
                                            onPressed: _showSpeedPicker,
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          bottom: 0,
                          left: 0,
                          right: 0,
                          child: IgnorePointer(
                            ignoring: !_controlsVisible,
                            child: AnimatedOpacity(
                              opacity: _controlsVisible ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 200),
                              child: DecoratedBox(
                                decoration: const BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.bottomCenter,
                                    end: Alignment.topCenter,
                                    colors: [Color(0xD6000000), Color(0x00000000)],
                                  ),
                                ),
                                child: SafeArea(
                                  top: false,
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(14, 24, 14, 10),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (!_isLiveMode) ...[
                                          VideoProgressBar(
                                            position: displayPos,
                                            duration: _duration,
                                            buffered: _buffered,
                                            enabled: !_loading &&
                                                _error == null &&
                                                _duration > Duration.zero,
                                            onScrubStart: () {
                                              _hideTimer?.cancel();
                                              setState(() => _seekState.beginScrub(_position));
                                            },
                                            onScrubUpdate: (pos) {
                                              setState(() => _seekState.updateScrub(pos));
                                            },
                                            onScrubCancel: () {
                                              if (mounted && _seekState.scrubbing) {
                                                setState(() => _seekState.endScrub());
                                                _scheduleHideControls();
                                              }
                                            },
                                            onSeek: (target) {
                                              setState(() => _seekState.endScrub());
                                              _commitSeek(target);
                                              _scheduleHideControls();
                                            },
                                          ),
                                          const SizedBox(height: 4),
                                        ],
                                        Row(
                                          children: [
                                            CupertinoButton(
                                              padding: const EdgeInsets.all(6),
                                              minimumSize: Size.zero,
                                              onPressed: () {
                                                unawaited(_player.playOrPause());
                                                _scheduleHideControls();
                                              },
                                              child: Icon(
                                                _playing
                                                    ? CupertinoIcons.pause_fill
                                                    : CupertinoIcons.play_fill,
                                                color: CupertinoColors.white,
                                                size: 23,
                                              ),
                                            ),
                                            if (!_isLiveMode && !compactBottom) ...[
                                              CupertinoButton(
                                                padding: const EdgeInsets.all(6),
                                                minimumSize: Size.zero,
                                                onPressed: () => _seekRelative(-10),
                                                child: const Icon(
                                                  CupertinoIcons.gobackward_10,
                                                  color: CupertinoColors.white,
                                                  size: 20,
                                                ),
                                              ),
                                              CupertinoButton(
                                                padding: const EdgeInsets.all(6),
                                                minimumSize: Size.zero,
                                                onPressed: () => _seekRelative(10),
                                                child: const Icon(
                                                  CupertinoIcons.goforward_10,
                                                  color: CupertinoColors.white,
                                                  size: 20,
                                                ),
                                              ),
                                            ],
                                            if (!_isLiveMode && nextEpId != null)
                                              CupertinoButton(
                                                padding: const EdgeInsets.all(6),
                                                minimumSize: Size.zero,
                                                onPressed: () => _switchEpisode(nextEpId),
                                                child: const Icon(
                                                  CupertinoIcons.forward_end_fill,
                                                  color: CupertinoColors.white,
                                                  size: 19,
                                                ),
                                              ),
                                            const SizedBox(width: 4),
                                            if (_isLiveMode)
                                              Expanded(
                                                child: Row(
                                                  children: [
                                                    const Text(
                                                      '直播中',
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        color: CupertinoColors.white,
                                                        fontSize: 12.5,
                                                        fontWeight: FontWeight.w600,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    CupertinoButton(
                                                      padding: const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 4,
                                                      ),
                                                      minimumSize: Size.zero,
                                                      color: const Color(0x33FFFFFF),
                                                      borderRadius: BorderRadius.circular(999),
                                                      onPressed: _retryPlay,
                                                      child: const Row(
                                                        mainAxisSize: MainAxisSize.min,
                                                        children: [
                                                          Icon(
                                                            CupertinoIcons.refresh,
                                                            color: CupertinoColors.white,
                                                            size: 13,
                                                          ),
                                                          SizedBox(width: 4),
                                                          Text(
                                                            '刷新流',
                                                            style: TextStyle(
                                                              color: CupertinoColors.white,
                                                              fontSize: 12,
                                                              fontWeight: FontWeight.w600,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              )
                                            else
                                              Expanded(
                                                child: Text(
                                                  '${_formatVideoDuration(displayPos)} / ${_formatVideoDuration(_duration)}',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    color: CupertinoColors.white,
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w500,
                                                    fontFeatures: [FontFeature.tabularFigures()],
                                                  ),
                                                ),
                                              ),
                                            CupertinoButton(
                                              padding: const EdgeInsets.all(6),
                                              minimumSize: Size.zero,
                                              onPressed: _toggleMute,
                                              child: Icon(
                                                _muted
                                                    ? CupertinoIcons.volume_off
                                                    : (_volume < 50
                                                        ? CupertinoIcons.volume_down
                                                        : CupertinoIcons.volume_up),
                                                color: CupertinoColors.white,
                                                size: 20,
                                              ),
                                            ),
                                            if (showDesktopVolumeSlider)
                                              SizedBox(
                                                width: 82,
                                                child: VideoProgressBar(
                                                  position: Duration(
                                                    milliseconds: _volume.round(),
                                                  ),
                                                  duration: const Duration(milliseconds: 100),
                                                  enabled: true,
                                                  formatDuration: (d) => '${d.inMilliseconds}%',
                                                  onSeek: (d) {
                                                    _setVolumeWithHud(
                                                      d.inMilliseconds.toDouble(),
                                                    );
                                                    _scheduleHideControls();
                                                  },
                                                  onScrubStart: () => _hideTimer?.cancel(),
                                                  onScrubUpdate: (d) {
                                                    final v = d.inMilliseconds.toDouble();
                                                    unawaited(_player.setVolume(v));
                                                    setState(() {
                                                      _volume = v;
                                                      _muted = v <= 0.1;
                                                    });
                                                  },
                                                ),
                                              ),
                                            const SizedBox(width: 4),
                                            Semantics(
                                              button: true,
                                              label: _isFullscreen ? '退出全屏' : '全屏播放',
                                              child: CupertinoButton(
                                                padding: const EdgeInsets.all(6),
                                                minimumSize: Size.zero,
                                                onPressed: () => unawaited(_toggleFullscreen()),
                                                child: Icon(
                                                  _isFullscreen
                                                      ? CupertinoIcons.fullscreen_exit
                                                      : CupertinoIcons.fullscreen,
                                                  color: CupertinoColors.white,
                                                  size: 21,
                                                ),
                                              ),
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
                        ),
                      ],
                      // Screen lock button (left edge, mobile & touch-friendly)
                      if (!isDesktopPlatform || _locked)
                        Positioned(
                          left: 14,
                          top: 0,
                          bottom: 0,
                          child: IgnorePointer(
                            ignoring: !_controlsVisible,
                            child: AnimatedOpacity(
                              opacity: _controlsVisible ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 200),
                              child: SafeArea(
                                right: false,
                                child: Center(
                                  child: CupertinoButton(
                                    padding: const EdgeInsets.all(10),
                                    minimumSize: Size.zero,
                                    color: const Color(0x88000000),
                                    borderRadius: BorderRadius.circular(999),
                                    onPressed: () {
                                      final nextLocked = !_locked;
                                      if (nextLocked) {
                                        _abortActiveGestures();
                                      }
                                      setState(() {
                                        _locked = nextLocked;
                                        if (_locked) _controlsVisible = true;
                                      });
                                      _scheduleHideControls();
                                    },
                                    child: Icon(
                                      _locked
                                          ? CupertinoIcons.lock_fill
                                          : CupertinoIcons.lock_open,
                                      color: CupertinoColors.white,
                                      size: 20,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
