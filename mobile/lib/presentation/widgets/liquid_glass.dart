import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../core/platform/platform_capabilities.dart';
import '../theme/liquid_glass_theme.dart';
import 'desktop_ui.dart';

enum LiquidGlassVariant { clear, tinted }

/// Liquid Glass operational surface with BackdropFilter + directional 1px specular rim.
class LiquidGlassSurface extends StatelessWidget {
  final Widget child;
  final LiquidGlassVariant variant;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final bool onDarkScene;
  final double? blurSigma;
  final double glintShiftX;

  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.variant = LiquidGlassVariant.clear,
    this.borderRadius = LiquidTokens.radiusCard,
    this.padding,
    this.onDarkScene = false,
    this.blurSigma,
    this.glintShiftX = 0.0,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context) || onDarkScene;
    final sigma = blurSigma ?? (variant == LiquidGlassVariant.clear ? 14.0 : 20.0);
    final fillColor = variant == LiquidGlassVariant.tinted
        ? LiquidTokens.tintedGlassFill(context)
        : LiquidTokens.clearGlassFill(context, onDarkScene: onDarkScene);

    final effectiveBorderRadius = BorderRadius.circular(borderRadius);
    final innerSurface = CustomPaint(
      foregroundPainter: _LiquidRimPainter(
        radius: borderRadius,
        isDark: isDark,
        variant: variant,
        glintShiftX: glintShiftX,
      ),
      child: Container(
        padding: padding,
        color: isDesktopPlatform
            ? (onDarkScene
                ? const Color(0x880F1920)
                : (variant == LiquidGlassVariant.tinted
                    ? (isDark ? const Color(0xF0111D25) : const Color(0xF2F2F5F2))
                    : (isDark ? const Color(0xE016242A) : const Color(0xE8F7F9F7))))
            : fillColor,
        child: child,
      ),
    );

    return Container(
      decoration: BoxDecoration(
        borderRadius: effectiveBorderRadius,
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF132529).withValues(alpha: isDark ? 0.36 : 0.12),
            blurRadius: variant == LiquidGlassVariant.tinted ? 32 : 22,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: effectiveBorderRadius,
        child: isDesktopPlatform
            ? innerSurface
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                child: innerSurface,
              ),
      ),
    );
  }
}

class _LiquidRimPainter extends CustomPainter {
  final double radius;
  final bool isDark;
  final LiquidGlassVariant variant;
  final double glintShiftX;

  const _LiquidRimPainter({
    required this.radius,
    required this.isDark,
    required this.variant,
    required this.glintShiftX,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final clampedRadius = radius.clamp(0.0, size.shortestSide / 2);
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect.deflate(0.5), Radius.circular(clampedRadius));

    // Directional 1px specular rim gradient (glint along top & lit edge)
    final topGlint = isDark
        ? CupertinoColors.white.withValues(alpha: variant == LiquidGlassVariant.clear ? 0.38 : 0.24)
        : CupertinoColors.white.withValues(alpha: variant == LiquidGlassVariant.clear ? 0.82 : 0.72);
    final sideRim = isDark
        ? CupertinoColors.white.withValues(alpha: 0.12)
        : CupertinoColors.white.withValues(alpha: 0.30);
    final bottomRim = isDark
        ? CupertinoColors.white.withValues(alpha: 0.06)
        : const Color(0xFF132529).withValues(alpha: 0.08);

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..shader = LinearGradient(
        begin: Alignment(glintShiftX.clamp(-0.6, 0.6) - 0.15, -1.0),
        end: const Alignment(0.15, 1.0),
        colors: [topGlint, sideRim, bottomRim],
        stops: const [0.0, 0.45, 1.0],
      ).createShader(rect);

    canvas.drawRRect(rrect, rimPaint);

    // Subtle upper curvature sheen (keeps center flat & legible)
    final sheenRect = Rect.fromLTWH(0, 0, size.width, size.height * 0.35);
    final sheenPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          CupertinoColors.white.withValues(alpha: isDark ? 0.09 : 0.22),
          CupertinoColors.white.withValues(alpha: 0.0),
        ],
      ).createShader(sheenRect);

    canvas.save();
    canvas.clipRRect(rrect);
    canvas.drawRect(sheenRect, sheenPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LiquidRimPainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.isDark != isDark ||
      oldDelegate.variant != variant ||
      oldDelegate.glintShiftX != glintShiftX;
}

/// Tactile press (110ms -> 0.96), drag-direction stretch, and 420ms spring release.
class LiquidSpringControl extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final bool enableDragStretch;

  const LiquidSpringControl({
    super.key,
    required this.child,
    this.onTap,
    this.enableDragStretch = false,
  });

  @override
  State<LiquidSpringControl> createState() => _LiquidSpringControlState();
}

class _LiquidSpringControlState extends State<LiquidSpringControl>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  double _scaleX = 1.0;
  double _scaleY = 1.0;
  Offset _dragOffset = Offset.zero;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(vsync: this, value: 1.0)
      ..addListener(() {
        if (!_pressed && mounted) {
          setState(() {
            _scaleX = _controller.value;
            _scaleY = _controller.value;
          });
        }
      });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDown() {
    _controller.stop();
    setState(() {
      _pressed = true;
      _scaleX = 0.96;
      _scaleY = 0.96;
      _dragOffset = Offset.zero;
    });
  }

  void _onRelease() {
    if (!_pressed) return;
    setState(() {
      _pressed = false;
      _dragOffset = Offset.zero;
    });
    final avgScale = (_scaleX + _scaleY) * 0.5;
    final sim = SpringSimulation(LiquidTokens.springPhysics, avgScale, 1.0, 0.0);
    _controller.animateWith(sim);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _onDown(),
      onTapUp: (_) {
        _onRelease();
        widget.onTap?.call();
      },
      onTapCancel: _onRelease,
      onPanUpdate: widget.enableDragStretch
          ? (details) {
              setState(() {
                _dragOffset += details.delta;
                final stretchX = (_dragOffset.dx.abs() / 360).clamp(0.0, 0.04);
                final stretchY = (_dragOffset.dy.abs() / 360).clamp(0.0, 0.03);
                _scaleX = 0.96 + stretchX - stretchY * 0.3;
                _scaleY = 0.96 + stretchY - stretchX * 0.3;
              });
            }
          : null,
      onPanEnd: widget.enableDragStretch ? (_) => _onRelease() : null,
      onPanCancel: widget.enableDragStretch ? _onRelease : null,
      child: AnimatedScale(
        scale: _pressed ? 0.96 : 1.0,
        duration: LiquidTokens.pressDuration,
        curve: Curves.easeOut,
        child: Transform.translate(
          offset: Offset(
            (_dragOffset.dx * 0.08).clamp(-5.0, 5.0),
            (_dragOffset.dy * 0.06).clamp(-3.0, 3.0),
          ),
          child: Transform.scale(
            scaleX: _pressed ? _scaleX / 0.96 : _scaleX,
            scaleY: _pressed ? _scaleY / 0.96 : _scaleY,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Level 3 Solid Content Card (warm paper #FCFCFA / desktop pure white / dark slate).
class LiquidSolidCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final double? borderRadius;
  final Color? color;

  const LiquidSolidCard({
    super.key,
    required this.child,
    this.padding,
    this.borderRadius,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final effectiveRadius = borderRadius ?? LiquidTokens.cardRadius(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? LiquidTokens.solid(context),
        borderRadius: BorderRadius.circular(effectiveRadius),
        border: Border.all(color: LiquidTokens.separator(context), width: isDesktopPlatform ? 0.9 : 1.0),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF132529).withValues(alpha: isDark ? 0.30 : (isDesktopPlatform ? 0.045 : 0.06)),
            blurRadius: isDesktopPlatform ? 12 : 18,
            offset: Offset(0, isDesktopPlatform ? 3 : 6),
          ),
        ],
      ),
      child: child,
    );
  }
}

/// Floating capsule segmented control with spring-sliding glass thumb.
class LiquidSegmentedPill<T> extends StatelessWidget {
  final List<({T value, String label})> items;
  final T value;
  final ValueChanged<T> onChanged;
  final bool onDarkScene;

  const LiquidSegmentedPill({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
    this.onDarkScene = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context) || onDarkScene;
    final selectedIdx = items.indexWhere((e) => e.value == value).clamp(0, items.length - 1);
    final segHeight = isDesktopPlatform && !onDarkScene ? 36.0 : 44.0;
    final segRadius = isDesktopPlatform && !onDarkScene ? 10.0 : LiquidTokens.radiusPill;
    final thumbRadius = isDesktopPlatform && !onDarkScene ? 7.0 : LiquidTokens.radiusPill;

    return Container(
      height: segHeight,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: onDarkScene
            ? CupertinoColors.white.withValues(alpha: 0.14)
            : (isDark
                ? const Color(0xFF1D2D33).withValues(alpha: 0.85)
                : const Color(0xFF202929).withValues(alpha: 0.06)),
        borderRadius: BorderRadius.circular(segRadius),
        border: Border.all(
          color: onDarkScene
              ? CupertinoColors.white.withValues(alpha: 0.20)
              : LiquidTokens.separator(context),
        ),
      ),
      child: LayoutBuilder(
        builder: (ctx, constraints) {
          final itemWidth = constraints.maxWidth / items.length;
          return Stack(
            children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOutCubic,
                left: selectedIdx * itemWidth,
                top: 0,
                bottom: 0,
                width: itemWidth,
                child: IgnorePointer(
                  child: Container(
                    decoration: BoxDecoration(
                      color: onDarkScene
                          ? CupertinoColors.white.withValues(alpha: 0.24)
                          : (isDark ? const Color(0xFF25414A) : CupertinoColors.white),
                      borderRadius: BorderRadius.circular(thumbRadius),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF132529).withValues(alpha: isDark ? 0.26 : 0.08),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  for (final item in items)
                    Expanded(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => onChanged(item.value),
                          child: Center(
                            child: Text(
                              item.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: isDesktopPlatform && !onDarkScene ? 12.5 : 13,
                                fontWeight: item.value == value ? FontWeight.w600 : FontWeight.w500,
                                color: onDarkScene
                                    ? (item.value == value
                                        ? CupertinoColors.white
                                        : CupertinoColors.white.withValues(alpha: 0.72))
                                    : (item.value == value
                                        ? LiquidTokens.ink(ctx)
                                        : LiquidTokens.muted(ctx)),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _HorizontalFadeEdge extends StatelessWidget {
  final Widget child;
  final double fadeStart;

  const _HorizontalFadeEdge({
    required this.child,
    this.fadeStart = 0.88,
  });

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      shaderCallback: (bounds) => LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          CupertinoColors.white,
          CupertinoColors.white,
          CupertinoColors.white.withValues(alpha: 0.0),
        ],
        stops: [0.0, fadeStart, 1.0],
      ).createShader(bounds),
      blendMode: BlendMode.dstIn,
      child: child,
    );
  }
}

/// Borderless editorial typography tab bar with spring-sliding glow indicator.
class LiquidEditorialTabBar<T> extends StatefulWidget {
  final List<({T value, String label})> items;
  final T value;
  final ValueChanged<T> onChanged;
  final Set<T> dotValues;

  const LiquidEditorialTabBar({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
    this.dotValues = const {},
  });

  @override
  State<LiquidEditorialTabBar<T>> createState() => _LiquidEditorialTabBarState<T>();
}

class _LiquidEditorialTabBarState<T> extends State<LiquidEditorialTabBar<T>> {
  final GlobalKey _rowKey = GlobalKey();
  late List<GlobalKey> _itemKeys;
  double? _indLeft;
  double? _indWidth;

  @override
  void initState() {
    super.initState();
    _syncKeys();
    _scheduleMeasure();
  }

  @override
  void didUpdateWidget(covariant LiquidEditorialTabBar<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      _syncKeys();
    }
    _scheduleMeasure(scrollToActive: oldWidget.value != widget.value);
  }

  void _syncKeys() {
    _itemKeys = List.generate(widget.items.length, (_) => GlobalKey());
  }

  void _scheduleMeasure({bool scrollToActive = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final idx = widget.items.indexWhere((e) => e.value == widget.value);
      if (idx < 0 || idx >= _itemKeys.length) return;
      final rowObj = _rowKey.currentContext?.findRenderObject();
      final itemCtx = _itemKeys[idx].currentContext;
      final itemObj = itemCtx?.findRenderObject();
      if (rowObj is RenderBox && itemObj is RenderBox && rowObj.attached && itemObj.attached) {
        final offset = itemObj.localToGlobal(Offset.zero, ancestor: rowObj);
        final tabW = itemObj.size.width;
        final capW = tabW * 0.62 < 24.0 ? tabW * 0.62 : 24.0;
        final capLeft = offset.dx + (tabW - capW) / 2;
        if (_indLeft != capLeft || _indWidth != capW) {
          setState(() {
            _indLeft = capLeft;
            _indWidth = capW;
          });
        }
        if (scrollToActive && itemCtx != null) {
          Scrollable.ensureVisible(
            itemCtx,
            alignment: 0.35,
            duration: LiquidTokens.releaseDuration,
            curve: Curves.easeOutCubic,
          );
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.7),
        ),
      ),
      child: _HorizontalFadeEdge(
        fadeStart: 0.90,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.only(right: 22),
          child: Stack(
            key: _rowKey,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (int i = 0; i < widget.items.length; i++) ...[
                    if (i > 0) const SizedBox(width: 20),
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        key: _itemKeys[i],
                        behavior: HitTestBehavior.opaque,
                        onTap: () => widget.onChanged(widget.items[i].value),
                        child: Padding(
                          padding: const EdgeInsets.only(top: 4, bottom: 10, left: 2, right: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                widget.items[i].label,
                                style: TextStyle(
                                  fontSize: isDesktopPlatform ? 14 : 15,
                                  height: 1.2,
                                  fontWeight: widget.items[i].value == widget.value
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: widget.items[i].value == widget.value
                                      ? LiquidTokens.ink(context)
                                      : LiquidTokens.muted(context),
                                ),
                              ),
                              if (widget.dotValues.contains(widget.items[i].value)) ...[
                                const SizedBox(width: 5),
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: LiquidTokens.dangerDark,
                                    shape: BoxShape.circle,
                                    boxShadow: [
                                      BoxShadow(
                                        color: LiquidTokens.dangerDark.withValues(alpha: 0.65),
                                        blurRadius: 6,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (_indLeft != null && _indWidth != null)
                AnimatedPositioned(
                  duration: LiquidTokens.releaseDuration,
                  curve: const Cubic(0.26, 1.32, 0.52, 1.0),
                  left: _indLeft!,
                  bottom: 0,
                  width: _indWidth!,
                  height: 2.5,
                  child: IgnorePointer(
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        gradient: LinearGradient(
                          colors: isDark
                              ? [LiquidTokens.darkFocus, LiquidTokens.darkIce]
                              : [LiquidTokens.lightFocus, LiquidTokens.lightScene],
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: LiquidTokens.accent(context).withValues(alpha: isDark ? 0.45 : 0.25),
                            blurRadius: 8,
                            offset: const Offset(0, -1),
                          ),
                        ],
                      ),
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

/// Unified tinted Liquid Glass dock grouping multi-row filter controls with hairline dividers.
class LiquidGlassDock extends StatelessWidget {
  final List<Widget> rows;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  const LiquidGlassDock({
    super.key,
    required this.rows,
    this.borderRadius = 20.0,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
  });

  @override
  Widget build(BuildContext context) {
    return LiquidGlassSurface(
      variant: LiquidGlassVariant.tinted,
      borderRadius: borderRadius,
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Container(
                height: 0.5,
                margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
                color: LiquidTokens.separator(context),
              ),
            rows[i],
          ],
        ],
      ),
    );
  }
}

/// Horizontally scrollable sliding-pill selector for use inside a LiquidGlassDock.
class LiquidSlidingRail<T> extends StatefulWidget {
  final List<({T value, String label})> items;
  final T value;
  final ValueChanged<T> onChanged;

  const LiquidSlidingRail({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
  });

  @override
  State<LiquidSlidingRail<T>> createState() => _LiquidSlidingRailState<T>();
}

class _LiquidSlidingRailState<T> extends State<LiquidSlidingRail<T>> {
  final GlobalKey _rowKey = GlobalKey();
  late List<GlobalKey> _itemKeys;
  double? _thumbLeft;
  double? _thumbWidth;

  @override
  void initState() {
    super.initState();
    _syncKeys();
    _scheduleMeasure();
  }

  @override
  void didUpdateWidget(covariant LiquidSlidingRail<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      _syncKeys();
    }
    _scheduleMeasure(scrollToActive: oldWidget.value != widget.value);
  }

  void _syncKeys() {
    _itemKeys = List.generate(widget.items.length, (_) => GlobalKey());
  }

  void _scheduleMeasure({bool scrollToActive = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final idx = widget.items.indexWhere((e) => e.value == widget.value);
      if (idx < 0 || idx >= _itemKeys.length) return;
      final rowObj = _rowKey.currentContext?.findRenderObject();
      final itemCtx = _itemKeys[idx].currentContext;
      final itemObj = itemCtx?.findRenderObject();
      if (rowObj is RenderBox && itemObj is RenderBox && rowObj.attached && itemObj.attached) {
        final offset = itemObj.localToGlobal(Offset.zero, ancestor: rowObj);
        final w = itemObj.size.width;
        if (_thumbLeft != offset.dx || _thumbWidth != w) {
          setState(() {
            _thumbLeft = offset.dx;
            _thumbWidth = w;
          });
        }
        if (scrollToActive && itemCtx != null) {
          Scrollable.ensureVisible(
            itemCtx,
            alignment: 0.35,
            duration: LiquidTokens.releaseDuration,
            curve: Curves.easeOutCubic,
          );
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    return _HorizontalFadeEdge(
      fadeStart: 0.90,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.only(right: 18),
        child: Stack(
          key: _rowKey,
          alignment: Alignment.centerLeft,
          children: [
            if (_thumbLeft != null && _thumbWidth != null)
              AnimatedPositioned(
                duration: LiquidTokens.releaseDuration,
                curve: const Cubic(0.26, 1.32, 0.52, 1.0),
                left: _thumbLeft!,
                top: 0,
                bottom: 0,
                width: _thumbWidth!,
                child: IgnorePointer(
                  child: Container(
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF25414A) : CupertinoColors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: CupertinoColors.white.withValues(alpha: isDark ? 0.14 : 0.65),
                        width: 0.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF132529).withValues(alpha: isDark ? 0.28 : 0.09),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (int i = 0; i < widget.items.length; i++) ...[
                  if (i > 0) const SizedBox(width: 2),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: _itemKeys[i],
                      behavior: HitTestBehavior.opaque,
                      onTap: () => widget.onChanged(widget.items[i].value),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        child: Text(
                          widget.items[i].label,
                          textHeightBehavior: const TextHeightBehavior(
                            applyHeightToFirstAscent: false,
                            applyHeightToLastDescent: false,
                          ),
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.15,
                            fontWeight: widget.items[i].value == widget.value
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: widget.items[i].value == widget.value
                                ? LiquidTokens.ink(context)
                                : LiquidTokens.muted(context),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Soft-tinted tag chip for secondary rows inside LiquidGlassDock,
/// or outlined pill chip when [pill] is true (e.g. inside multi-line Wrap).
class LiquidSoftTag extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool compact;
  final bool pill;

  const LiquidSoftTag({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
    this.onLongPress,
    this.compact = false,
    this.pill = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onLongPress: onLongPress,
        child: LiquidSpringControl(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 10 : 12,
              vertical: compact ? 5 : 6,
            ),
            decoration: BoxDecoration(
              color: active
                  ? LiquidTokens.accentSoft(context)
                  : (pill ? LiquidTokens.solid(context) : const Color(0x00000000)),
              borderRadius: BorderRadius.circular(isDesktopPlatform ? 8 : 999),
              border: Border.all(
                color: active
                    ? (isDark ? LiquidTokens.darkIce : LiquidTokens.lightScene).withValues(alpha: 0.28)
                    : (pill ? LiquidTokens.separator(context) : const Color(0x00000000)),
                width: 0.8,
              ),
            ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                textHeightBehavior: const TextHeightBehavior(
                  applyHeightToFirstAscent: false,
                  applyHeightToLastDescent: false,
                ),
                style: TextStyle(
                  fontSize: compact ? 12 : 12.5,
                  height: 1.15,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active
                      ? LiquidTokens.accentStrong(context)
                      : (pill ? LiquidTokens.ink(context) : LiquidTokens.muted(context)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Horizontally scrollable row of soft tags with right-edge fade mask.
class LiquidSoftTagScrollRow extends StatelessWidget {
  final List<Widget> children;
  final double height;

  const LiquidSoftTagScrollRow({
    super.key,
    required this.children,
    this.height = 31,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: _HorizontalFadeEdge(
        fadeStart: 0.90,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.only(right: 18),
          child: Row(
            children: children,
          ),
        ),
      ),
    );
  }
}

/// Pill-shaped selector button that opens a tinted Liquid Glass sheet
/// automatically scrolled to the currently selected item.
class LiquidPillSelect<T> extends ConsumerWidget {
  final List<({T value, String label})> items;
  final T value;
  final ValueChanged<T> onChanged;
  final String? placeholder;
  final String? sheetTitle;

  const LiquidPillSelect({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
    this.placeholder,
    this.sheetTitle,
  });

  Future<void> _openSelector(BuildContext context, String resolvedPlaceholder) async {
    if (items.isEmpty) return;
    final selected = await showAdaptiveSheet<T>(
      context: context,
      maxWidth: 440,
      builder: (_) => _LiquidPillSelectSheet<T>(
        items: items,
        value: value,
        title: sheetTitle ?? resolvedPlaceholder,
      ),
    );
    if (selected != null && selected != value) {
      onChanged(selected);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final i18n = ref.watch(appI18nProvider);
    final resolvedPlaceholder = placeholder ?? i18n.s.selectPlaceholder;
    final isDark = LiquidTokens.isDark(context);
    final selectedIdx = items.indexWhere((e) => e.value == value);
    final currentLabel = selectedIdx >= 0 ? items[selectedIdx].label : resolvedPlaceholder;

    return LiquidSpringControl(
      onTap: items.isEmpty ? null : () => _openSelector(context, resolvedPlaceholder),
      child: Container(
        constraints: const BoxConstraints(minHeight: 42),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
        decoration: BoxDecoration(
          color: LiquidTokens.solid(context),
          borderRadius: BorderRadius.circular(LiquidTokens.radiusPill),
          border: Border.all(color: LiquidTokens.separator(context)),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF132529).withValues(alpha: isDark ? 0.28 : 0.06),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                currentLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: LiquidTokens.ink(context),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              CupertinoIcons.chevron_down,
              size: 15,
              color: LiquidTokens.muted(context),
            ),
          ],
        ),
      ),
    );
  }
}

class _LiquidPillSelectSheet<T> extends ConsumerStatefulWidget {
  final List<({T value, String label})> items;
  final T value;
  final String title;

  const _LiquidPillSelectSheet({
    required this.items,
    required this.value,
    required this.title,
  });

  @override
  ConsumerState<_LiquidPillSelectSheet<T>> createState() => _LiquidPillSelectSheetState<T>();
}

class _LiquidPillSelectSheetState<T> extends ConsumerState<_LiquidPillSelectSheet<T>> {
  static const double _itemExtent = 48.0;
  ScrollController? _scrollCtrl;

  double _computeListHeight(BuildContext context) {
    final screenH = MediaQuery.sizeOf(context).height;
    final maxH = (screenH * 0.52).clamp(220.0, 440.0);
    final contentH = widget.items.length * _itemExtent + 8.0;
    return contentH < maxH ? contentH.clamp(_itemExtent + 8.0, maxH) : maxH;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scrollCtrl == null) {
      final listHeight = _computeListHeight(context);
      final viewportH = (listHeight - 8.0).clamp(_itemExtent, listHeight);
      final selectedIdx = widget.items.indexWhere((e) => e.value == widget.value);
      final totalHeight = widget.items.length * _itemExtent;
      final maxScroll = (totalHeight - viewportH).clamp(0.0, double.infinity);
      final initialOffset = selectedIdx >= 0
          ? (selectedIdx * _itemExtent - viewportH / 2 + _itemExtent / 2).clamp(0.0, maxScroll)
          : 0.0;
      _scrollCtrl = ScrollController(initialScrollOffset: initialOffset);
    }
  }

  @override
  void dispose() {
    _scrollCtrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final listHeight = _computeListHeight(context);
    final isDialog = isAdaptiveDialogPresentation(context);
    final inner = SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, isDialog ? 16 : 12, 16, 16),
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
                    color: LiquidTokens.separator(context),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    widget.title,
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w600,
                      color: LiquidTokens.ink(context),
                    ),
                  ),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: () => Navigator.pop(context),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
                        decoration: BoxDecoration(
                          color: LiquidTokens.accentSoft(context),
                          borderRadius: BorderRadius.circular(isDialog ? 8 : 999),
                        ),
                        child: Text(
                          ref.watch(appI18nProvider).s.done,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.accentStrong(context),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: listHeight,
              child: LiquidSolidCard(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(LiquidTokens.cardRadius(context) - 4),
                  child: ListView.builder(
                    controller: _scrollCtrl,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    physics: const BouncingScrollPhysics(),
                    itemExtent: _itemExtent,
                    itemCount: widget.items.length,
                    itemBuilder: (ctx, idx) {
                      final item = widget.items[idx];
                      final active = item.value == widget.value;
                      return MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => Navigator.pop(ctx, item.value),
                          child: Container(
                            margin: const EdgeInsets.symmetric(vertical: 2),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            decoration: BoxDecoration(
                              color: active ? LiquidTokens.accentSoft(ctx) : null,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    item.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                                      color: active
                                          ? LiquidTokens.accentStrong(ctx)
                                          : LiquidTokens.ink(ctx),
                                    ),
                                  ),
                                ),
                                if (active) ...[
                                  const SizedBox(width: 8),
                                  Icon(
                                    CupertinoIcons.check_mark,
                                    size: 16,
                                    color: LiquidTokens.accentStrong(ctx),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (isDialog) {
      return inner;
    }
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
      child: LiquidGlassSurface(
        variant: LiquidGlassVariant.tinted,
        borderRadius: LiquidTokens.radiusSheet,
        child: inner,
      ),
    );
  }
}

/// Floating Liquid Glass Capsule Bottom Navigation Bar with spring-sliding active pill.
class LiquidCapsuleNavBar extends StatefulWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;
  final List<({IconData icon, IconData activeIcon, String label})> items;

  const LiquidCapsuleNavBar({
    super.key,
    required this.currentIndex,
    required this.onTap,
    required this.items,
  });

  @override
  State<LiquidCapsuleNavBar> createState() => _LiquidCapsuleNavBarState();
}

class _LiquidCapsuleNavBarState extends State<LiquidCapsuleNavBar> {
  double _glintShift = 0.0;

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final bottomInset = MediaQuery.of(context).padding.bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, bottomInset > 0 ? bottomInset + 6 : 14),
      child: LiquidSpringControl(
        enableDragStretch: true,
        child: LiquidGlassSurface(
          variant: LiquidGlassVariant.clear,
          borderRadius: LiquidTokens.radiusPill,
          glintShiftX: _glintShift,
          padding: const EdgeInsets.all(5),
          child: SizedBox(
            height: 54,
            child: LayoutBuilder(
              builder: (ctx, constraints) {
                final tabWidth = constraints.maxWidth / widget.items.length;
                return GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragUpdate: (details) {
                    final localX = details.localPosition.dx.clamp(0.0, constraints.maxWidth - 1);
                    setState(() => _glintShift = (localX / constraints.maxWidth) * 2 - 1);
                    final target = (localX / tabWidth).floor().clamp(0, widget.items.length - 1);
                    if (target != widget.currentIndex) {
                      widget.onTap(target);
                    }
                  },
                  onHorizontalDragEnd: (_) => setState(() => _glintShift = 0.0),
                  child: Stack(
                    children: [
                      AnimatedPositioned(
                        duration: LiquidTokens.releaseDuration,
                        curve: const Cubic(0.26, 1.32, 0.52, 1.0),
                        left: widget.currentIndex * tabWidth,
                        top: 0,
                        bottom: 0,
                        width: tabWidth,
                        child: Container(
                          decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFF25414A).withValues(alpha: 0.92)
                                : CupertinoColors.white.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(LiquidTokens.radiusPill),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFF132529).withValues(alpha: isDark ? 0.34 : 0.11),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          for (int i = 0; i < widget.items.length; i++)
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => widget.onTap(i),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      i == widget.currentIndex
                                          ? widget.items[i].activeIcon
                                          : widget.items[i].icon,
                                      size: 20,
                                      color: i == widget.currentIndex
                                          ? (isDark ? LiquidTokens.darkIce : LiquidTokens.lightScene)
                                          : LiquidTokens.muted(ctx),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      widget.items[i].label,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: i == widget.currentIndex ? FontWeight.w600 : FontWeight.w500,
                                        color: i == widget.currentIndex
                                            ? LiquidTokens.ink(ctx)
                                            : LiquidTokens.muted(ctx),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
