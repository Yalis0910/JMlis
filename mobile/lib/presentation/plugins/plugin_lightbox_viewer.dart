import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';

import '../theme/liquid_glass_theme.dart';
import 'plugin_widgets.dart';

class PluginLightboxItem {
  final String url;
  final String preview;
  final String title;
  final String alt;
  final VoidCallback? onOpenDetail;

  const PluginLightboxItem({
    required this.url,
    this.preview = '',
    this.title = '',
    this.alt = '',
    this.onOpenDetail,
  });

  String get displayUrl => url.isNotEmpty ? url : preview;
}

/// High-craft fullscreen image viewer featuring:
/// - Smooth fade/slide chrome transitions
/// - Focal-point animated double-tap zoom (`1.0x <-> 2.2x`) & zoom reset pill
/// - Multi-image thumbnail filmstrip (`46px`)
/// - Damped vertical swipe-to-dismiss when unzoomed
/// - Desktop keyboard (`←` / `→` / `Esc`) & glass hover arrows
/// - Full `CoverPrivacyMode` compliance via `PluginCoverImage`
class PluginLightboxViewer extends StatefulWidget {
  final String pluginKey;
  final List<PluginLightboxItem> items;
  final int initialIndex;

  const PluginLightboxViewer({
    super.key,
    required this.pluginKey,
    required this.items,
    this.initialIndex = 0,
  });

  @override
  State<PluginLightboxViewer> createState() => _PluginLightboxViewerState();
}

class _PluginLightboxViewerState extends State<PluginLightboxViewer>
    with SingleTickerProviderStateMixin {
  late final PageController _pageCtrl;
  final ScrollController _stripCtrl = ScrollController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'plugin_lightbox');
  final Map<int, TransformationController> _zoomCtrls = {};
  late final AnimationController _zoomAnimCtrl;
  Animation<Matrix4>? _zoomAnim;
  int? _animatingIndex;

  late int _index;
  bool _chromeVisible = true;
  bool _isZoomed = false;
  double _currentScale = 1.0;
  TapDownDetails? _lastDoubleTapDown;
  double _dragOffsetY = 0.0;

  @override
  void initState() {
    super.initState();
    _index = widget.items.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, widget.items.length - 1);
    _pageCtrl = PageController(initialPage: _index);
    _zoomAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    )..addListener(() {
        final anim = _zoomAnim;
        final idx = _animatingIndex;
        if (anim != null && idx != null) {
          _zoomCtrlFor(idx).value = anim.value;
          _syncZoomState(idx);
        }
      });
  }

  @override
  void dispose() {
    _zoomAnimCtrl.dispose();
    for (final c in _zoomCtrls.values) {
      c.dispose();
    }
    _zoomCtrls.clear();
    _stripCtrl.dispose();
    _pageCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  TransformationController _zoomCtrlFor(int idx) {
    return _zoomCtrls.putIfAbsent(idx, () => TransformationController());
  }

  void _syncZoomState(int idx) {
    final scale = _zoomCtrlFor(idx).value.getMaxScaleOnAxis();
    final zoomed = scale > 1.02;
    if ((zoomed != _isZoomed || (scale - _currentScale).abs() > 0.05) && mounted) {
      setState(() {
        _isZoomed = zoomed;
        _currentScale = scale;
      });
    }
  }

  void _animateZoomTo(int idx, Matrix4 target) {
    final ctrl = _zoomCtrlFor(idx);
    _animatingIndex = idx;
    _zoomAnim = Matrix4Tween(
      begin: ctrl.value.clone(),
      end: target,
    ).animate(CurvedAnimation(parent: _zoomAnimCtrl, curve: Curves.easeOutCubic));
    unawaited(_zoomAnimCtrl.forward(from: 0));
  }

  void _toggleDoubleTapZoom(int idx) {
    final ctrl = _zoomCtrlFor(idx);
    final currentScale = ctrl.value.getMaxScaleOnAxis();
    if (currentScale > 1.05) {
      _animateZoomTo(idx, Matrix4.identity());
      return;
    }
    const double targetScale = 2.2;
    final pos = _lastDoubleTapDown?.localPosition;
    final Matrix4 matrix;
    if (pos != null) {
      matrix = Matrix4.identity()
        ..translateByDouble(-pos.dx * (targetScale - 1), -pos.dy * (targetScale - 1), 0, 1)
        ..scaleByDouble(targetScale, targetScale, 1, 1);
    } else {
      matrix = Matrix4.diagonal3Values(targetScale, targetScale, 1.0);
    }
    _animateZoomTo(idx, matrix);
  }

  void _resetCurrentZoom() {
    _animateZoomTo(_index, Matrix4.identity());
  }

  void _goTo(int next) {
    if (widget.items.isEmpty) return;
    final clamped = next.clamp(0, widget.items.length - 1);
    if (clamped == _index) return;
    _zoomAnimCtrl.stop();
    _zoomCtrls[_index]?.value = Matrix4.identity();
    setState(() {
      _isZoomed = false;
      _currentScale = 1.0;
    });
    unawaited(
      _pageCtrl.animateToPage(
        clamped,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _goTo(_index - 1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _goTo(_index + 1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _syncFilmstripScroll(int idx) {
    if (!_stripCtrl.hasClients || widget.items.length <= 1) return;
    const thumbPitch = 52.0;
    final target = (idx * thumbPitch - 120).clamp(0.0, _stripCtrl.position.maxScrollExtent);
    unawaited(
      _stripCtrl.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  Widget _buildGlassCircleButton({
    Key? key,
    required IconData icon,
    required VoidCallback onPressed,
    double size = 36,
    double iconSize = 18,
  }) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: const Color(0x8A0F1920),
            shape: BoxShape.circle,
            border: Border.all(
              color: CupertinoColors.white.withValues(alpha: 0.22),
              width: 0.7,
            ),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: iconSize, color: CupertinoColors.white),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) {
      return const CupertinoPageScaffold(
        backgroundColor: CupertinoColors.black,
        child: Center(
          child: Text('暂无图片', style: TextStyle(color: CupertinoColors.white)),
        ),
      );
    }
    final current = widget.items[_index];
    final hasCaption = current.title.isNotEmpty || current.alt.isNotEmpty;
    final dismissProgress = (_dragOffsetY.abs() / 260).clamp(0.0, 1.0);
    final bgOpacity = (1.0 - dismissProgress * 0.55).clamp(0.45, 1.0);
    final scaleFactor = (1.0 - dismissProgress * 0.14).clamp(0.86, 1.0);

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: CupertinoPageScaffold(
        backgroundColor: CupertinoColors.black.withValues(alpha: bgOpacity),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Transform.translate(
              offset: Offset(0, _dragOffsetY),
              child: Transform.scale(
                scale: scaleFactor,
                child: PageView.builder(
                  controller: _pageCtrl,
                  physics: _isZoomed
                      ? const NeverScrollableScrollPhysics()
                      : const PageScrollPhysics(),
                  itemCount: widget.items.length,
                  onPageChanged: (idx) {
                    _zoomAnimCtrl.stop();
                    _zoomCtrls[_index]?.value = Matrix4.identity();
                    setState(() {
                      _index = idx;
                      _isZoomed = false;
                      _currentScale = 1.0;
                    });
                    _syncFilmstripScroll(idx);
                  },
                  itemBuilder: (ctx, idx) {
                    final item = widget.items[idx];
                    final zoomCtrl = _zoomCtrlFor(idx);
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _chromeVisible = !_chromeVisible),
                      onDoubleTapDown: (d) => _lastDoubleTapDown = d,
                      onDoubleTap: () => _toggleDoubleTapZoom(idx),
                      onVerticalDragUpdate: _isZoomed
                          ? null
                          : (d) {
                              if (d.delta.dy > 0 || _dragOffsetY > 0) {
                                setState(() {
                                  _dragOffsetY = (_dragOffsetY + d.delta.dy).clamp(0.0, 320.0);
                                });
                              }
                            },
                      onVerticalDragEnd: _isZoomed
                          ? null
                          : (_) {
                              if (_dragOffsetY > 110) {
                                Navigator.of(context).maybePop();
                              } else {
                                setState(() => _dragOffsetY = 0.0);
                              }
                            },
                      onVerticalDragCancel: _isZoomed
                          ? null
                          : () => setState(() => _dragOffsetY = 0.0),
                      child: InteractiveViewer(
                        transformationController: zoomCtrl,
                        minScale: 1.0,
                        maxScale: 4.0,
                        onInteractionUpdate: (_) => _syncZoomState(idx),
                        onInteractionEnd: (_) => _syncZoomState(idx),
                        child: Center(
                          child: PluginCoverImage(
                            pluginKey: widget.pluginKey,
                            url: item.displayUrl,
                            fallbackUrls: item.preview.isNotEmpty &&
                                    item.preview != item.displayUrl
                                ? [item.preview]
                                : const [],
                            borderRadius: 0,
                            fit: BoxFit.contain,
                            tapToPreview: true,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),

            // Top bar with animated fade & slide
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(
                ignoring: !_chromeVisible,
                child: AnimatedOpacity(
                  opacity: _chromeVisible ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: AnimatedSlide(
                    offset: _chromeVisible ? Offset.zero : const Offset(0, -0.3),
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: SafeArea(
                      bottom: false,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0xC2000000), Color(0x00000000)],
                          ),
                        ),
                        child: Row(
                          children: [
                            _buildGlassCircleButton(
                              key: const ValueKey('plugin_lightbox_close_btn'),
                              icon: CupertinoIcons.xmark,
                              onPressed: () => Navigator.of(context).maybePop(),
                            ),
                            const Spacer(),
                            if (widget.items.length > 1)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0x8A0F1920),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: CupertinoColors.white.withValues(alpha: 0.2),
                                    width: 0.7,
                                  ),
                                ),
                                child: Text(
                                  '${_index + 1} / ${widget.items.length}',
                                  style: const TextStyle(
                                    color: CupertinoColors.white,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ),
                            if (_isZoomed) ...[
                              const SizedBox(width: 8),
                              MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  key: const ValueKey('plugin_lightbox_zoom_reset_btn'),
                                  onTap: _resetCurrentZoom,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: LiquidTokens.lightIce.withValues(alpha: 0.22),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: LiquidTokens.lightIce.withValues(alpha: 0.5),
                                        width: 0.7,
                                      ),
                                    ),
                                    child: Text(
                                      '${_currentScale.toStringAsFixed(1)}x · 复原',
                                      style: const TextStyle(
                                        color: CupertinoColors.white,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        fontFeatures: [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            const Spacer(),
                            if (current.onOpenDetail != null)
                              MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: CupertinoButton(
                                  key: const ValueKey('plugin_lightbox_detail_btn'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 6,
                                  ),
                                  minimumSize: Size.zero,
                                  color: const Color(0x8A0F1920),
                                  borderRadius: BorderRadius.circular(999),
                                  onPressed: () {
                                    Navigator.of(context).pop();
                                    current.onOpenDetail!();
                                  },
                                  child: const Text(
                                    '详情',
                                    style: TextStyle(
                                      color: CupertinoColors.white,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              )
                            else
                              const SizedBox(width: 36),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Left / right arrows
            if (widget.items.length > 1 && _index > 0)
              Positioned(
                left: 14,
                top: 0,
                bottom: 0,
                child: IgnorePointer(
                  ignoring: !_chromeVisible,
                  child: AnimatedOpacity(
                    opacity: _chromeVisible ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: Center(
                      child: _buildGlassCircleButton(
                        icon: CupertinoIcons.chevron_left,
                        size: 40,
                        iconSize: 20,
                        onPressed: () => _goTo(_index - 1),
                      ),
                    ),
                  ),
                ),
              ),
            if (widget.items.length > 1 && _index < widget.items.length - 1)
              Positioned(
                right: 14,
                top: 0,
                bottom: 0,
                child: IgnorePointer(
                  ignoring: !_chromeVisible,
                  child: AnimatedOpacity(
                    opacity: _chromeVisible ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: Center(
                      child: _buildGlassCircleButton(
                        icon: CupertinoIcons.chevron_right,
                        size: 40,
                        iconSize: 20,
                        onPressed: () => _goTo(_index + 1),
                      ),
                    ),
                  ),
                ),
              ),

            // Bottom caption + multi-image thumbnail filmstrip
            if (hasCaption || widget.items.length > 1)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  ignoring: !_chromeVisible,
                  child: AnimatedOpacity(
                    opacity: _chromeVisible ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: AnimatedSlide(
                      offset: _chromeVisible ? Offset.zero : const Offset(0, 0.3),
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      child: SafeArea(
                        top: false,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(16, 22, 16, 14),
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [Color(0xD9000000), Color(0x00000000)],
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (hasCaption) ...[
                                Text(
                                  current.title.isNotEmpty ? current.title : current.alt,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: CupertinoColors.white,
                                    fontSize: 13.5,
                                    height: 1.4,
                                  ),
                                ),
                                if (widget.items.length > 1) const SizedBox(height: 10),
                              ],
                              if (widget.items.length > 1)
                                SizedBox(
                                  key: const ValueKey('plugin_lightbox_filmstrip'),
                                  height: 46,
                                  child: Center(
                                    child: ListView.separated(
                                      controller: _stripCtrl,
                                      scrollDirection: Axis.horizontal,
                                      shrinkWrap: true,
                                      itemCount: widget.items.length,
                                      separatorBuilder: (_, __) => const SizedBox(width: 6),
                                      itemBuilder: (_, idx) {
                                        final active = idx == _index;
                                        final thumb = widget.items[idx];
                                        return MouseRegion(
                                          cursor: SystemMouseCursors.click,
                                          child: GestureDetector(
                                            onTap: () => _goTo(idx),
                                            child: AnimatedContainer(
                                              duration: const Duration(milliseconds: 160),
                                              width: active ? 46 : 40,
                                              height: active ? 46 : 40,
                                              margin: EdgeInsets.symmetric(
                                                vertical: active ? 0 : 3,
                                              ),
                                              decoration: BoxDecoration(
                                                borderRadius: BorderRadius.circular(7),
                                                border: Border.all(
                                                  color: active
                                                      ? CupertinoColors.white
                                                      : CupertinoColors.white
                                                          .withValues(alpha: 0.25),
                                                  width: active ? 1.8 : 0.7,
                                                ),
                                              ),
                                              child: Opacity(
                                                opacity: active ? 1.0 : 0.62,
                                                child: PluginCoverImage(
                                                  pluginKey: widget.pluginKey,
                                                  url: thumb.preview.isNotEmpty
                                                      ? thumb.preview
                                                      : thumb.displayUrl,
                                                  borderRadius: 5.5,
                                                  fit: BoxFit.cover,
                                                  allowPreview: false,
                                                ),
                                              ),
                                            ),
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
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
