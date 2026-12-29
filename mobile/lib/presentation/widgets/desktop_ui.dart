import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';

import '../../core/desktop/desktop_window_state.dart';
import '../theme/liquid_glass_theme.dart';

/// Global scroll behavior that keeps mouse/trackpad drag support while hiding
/// intrusive horizontal scrollbars on desktop platforms.
class JmlisScrollBehavior extends CupertinoScrollBehavior {
  const JmlisScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
      };

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (axisDirectionToAxis(details.direction) == Axis.horizontal) {
      return child;
    }
    return super.buildScrollbar(context, child, details);
  }
}

/// True when the viewport is wide enough to use the desktop workspace layout.
/// Keeping this viewport-driven ensures narrow windows and mobile devices keep
/// their compact layout while wide desktop windows and tests exercise the desktop UI.
bool isDesktopLayout(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= kDesktopWideBreakpoint;

/// True when `showAdaptiveSheet` presents its child as a centered dialog.
bool isAdaptiveDialogPresentation(BuildContext context) => isDesktopLayout(context);

/// Centers content inside a crisp maximum width with generous desktop margins.
class DesktopContentFrame extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  final EdgeInsetsGeometry padding;
  final AlignmentGeometry alignment;

  const DesktopContentFrame({
    super.key,
    required this.child,
    this.maxWidth = 1440,
    this.padding = const EdgeInsets.symmetric(horizontal: 28),
    this.alignment = Alignment.topCenter,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(
          padding: padding,
          child: child,
        ),
      ),
    );
  }
}

/// Wraps a sliver widget in centered max-width horizontal padding for desktop views.
class DesktopSliverContentFrame extends StatelessWidget {
  final Widget sliver;
  final double maxWidth;
  final double horizontalPadding;

  const DesktopSliverContentFrame({
    super.key,
    required this.sliver,
    this.maxWidth = 1440,
    this.horizontalPadding = 28,
  });

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
      builder: (ctx, constraints) {
        final available = constraints.crossAxisExtent;
        final minPad = horizontalPadding;
        final inner = available - minPad * 2;
        final padH = inner > maxWidth ? (available - maxWidth) / 2 : minPad;
        return SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: padH),
          sliver: sliver,
        );
      },
    );
  }
}

/// Non-bouncing desktop page header replacing iOS `CupertinoSliverNavigationBar`.
class DesktopPageHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? badge;
  final Widget? center;
  final List<Widget> actions;
  final bool showBack;
  final VoidCallback? onBack;
  final bool pinned;
  final double maxWidth;
  final double horizontalPadding;

  const DesktopPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.badge,
    this.center,
    this.actions = const [],
    this.showBack = false,
    this.onBack,
    this.pinned = true,
    this.maxWidth = 1440,
    this.horizontalPadding = 28,
  });

  Widget _buildBar(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final bg = LiquidTokens.canvas(context).withValues(alpha: isDark ? 0.94 : 0.95);
    return Container(
      height: 60,
      decoration: BoxDecoration(
        color: bg,
        border: Border(
          bottom: BorderSide(
            color: LiquidTokens.separator(context),
            width: 0.8,
          ),
        ),
      ),
      child: DesktopContentFrame(
        maxWidth: maxWidth,
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        alignment: Alignment.center,
        child: LayoutBuilder(
          builder: (ctx, constraints) {
            final compact = constraints.maxWidth < 740;
            return Row(
              children: [
                if (showBack) ...[
                  DesktopIconButton(
                    icon: CupertinoIcons.chevron_back,
                    size: 32,
                    iconSize: 16,
                    onTap: onBack ?? () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 8),
                ],
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: compact ? 150 : 300),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: compact ? 17.5 : 20,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0,
                                color: LiquidTokens.ink(context),
                              ),
                            ),
                          ),
                          if (badge != null) ...[
                            const SizedBox(width: 8),
                            badge!,
                          ],
                        ],
                      ),
                      if (subtitle != null && subtitle!.isNotEmpty)
                        Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: LiquidTokens.muted(context),
                          ),
                        ),
                    ],
                  ),
                ),
                if (center != null) ...[
                  SizedBox(width: compact ? 12 : 24),
                  Expanded(child: center!),
                ] else
                  const Spacer(),
                if (actions.isNotEmpty) ...[
                  SizedBox(width: compact ? 8 : 12),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (int i = 0; i < actions.length; i++) ...[
                        if (i > 0) const SizedBox(width: 8),
                        actions[i],
                      ],
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!pinned) {
      return SliverToBoxAdapter(child: _buildBar(context));
    }
    return SliverPersistentHeader(
      pinned: true,
      delegate: _DesktopHeaderDelegate(
        height: 60,
        child: _buildBar(context),
      ),
    );
  }
}

class _DesktopHeaderDelegate extends SliverPersistentHeaderDelegate {
  final double height;
  final Widget child;

  const _DesktopHeaderDelegate({
    required this.height,
    required this.child,
  });

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) => child;

  @override
  bool shouldRebuild(covariant _DesktopHeaderDelegate oldDelegate) =>
      oldDelegate.height != height || oldDelegate.child != child;
}

enum DesktopButtonVariant { primary, secondary, ghost, danger }

/// Crisp desktop button with hover feedback and focus/cursor affordances.
class DesktopHoverButton extends StatefulWidget {
  final String label;
  final IconData? icon;
  final IconData? trailingIcon;
  final VoidCallback? onTap;
  final DesktopButtonVariant variant;
  final double height;
  final EdgeInsetsGeometry? padding;
  final double borderRadius;
  final double fontSize;
  final bool loading;
  final bool active;
  final bool onDarkScene;

  const DesktopHoverButton({
    super.key,
    required this.label,
    this.icon,
    this.trailingIcon,
    this.onTap,
    this.variant = DesktopButtonVariant.secondary,
    this.height = 34,
    this.padding,
    this.borderRadius = LiquidTokens.desktopRadiusControl,
    this.fontSize = 13,
    this.loading = false,
    this.active = false,
    this.onDarkScene = false,
  });

  @override
  State<DesktopHoverButton> createState() => _DesktopHoverButtonState();
}

class _DesktopHoverButtonState extends State<DesktopHoverButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final enabled = widget.onTap != null && !widget.loading;

    Color bg;
    Color fg;
    BorderSide borderSide = BorderSide.none;

    if (widget.onDarkScene) {
      switch (widget.variant) {
        case DesktopButtonVariant.primary:
        case DesktopButtonVariant.secondary:
          if (widget.active && enabled) {
            bg = _hover ? const Color(0xFFD9EEEE) : LiquidTokens.lightIce;
            fg = LiquidTokens.lightSceneDeep;
          } else {
            bg = enabled
                ? (_hover ? const Color(0xFFEAF4F4) : CupertinoColors.white)
                : CupertinoColors.white.withValues(alpha: 0.22);
            fg = enabled
                ? LiquidTokens.lightSceneDeep
                : CupertinoColors.white.withValues(alpha: 0.55);
          }
          borderSide = BorderSide.none;
        case DesktopButtonVariant.ghost:
          bg = widget.active
              ? CupertinoColors.white.withValues(alpha: _hover && enabled ? 0.32 : 0.26)
              : CupertinoColors.white.withValues(alpha: _hover && enabled ? 0.22 : 0.12);
          fg = enabled
              ? (widget.active ? LiquidTokens.lightIce : CupertinoColors.white)
              : CupertinoColors.white.withValues(alpha: 0.48);
          borderSide = BorderSide(
            color: CupertinoColors.white.withValues(alpha: _hover && enabled ? 0.36 : 0.22),
            width: 0.8,
          );
        case DesktopButtonVariant.danger:
          bg = CupertinoColors.systemRed.withValues(alpha: _hover && enabled ? 0.34 : 0.22);
          fg = CupertinoColors.white;
          borderSide = BorderSide(
            color: CupertinoColors.systemRed.withValues(alpha: 0.50),
            width: 0.8,
          );
      }
    } else {
      switch (widget.variant) {
        case DesktopButtonVariant.primary:
          final base = isDark ? const Color(0xFF28505C) : LiquidTokens.lightScene;
          final hov = isDark ? const Color(0xFF316170) : const Color(0xFF1D353C);
          bg = enabled ? (_hover ? hov : base) : LiquidTokens.elevated(context);
          fg = enabled ? CupertinoColors.white : LiquidTokens.muted(context);
        case DesktopButtonVariant.secondary:
          bg = widget.active
              ? LiquidTokens.accentSoft(context)
              : (_hover && enabled ? LiquidTokens.hover(context) : LiquidTokens.solid(context));
          fg = widget.active
              ? LiquidTokens.accentStrong(context)
              : (enabled ? LiquidTokens.ink(context) : LiquidTokens.muted(context));
          borderSide = BorderSide(
            color: widget.active
                ? LiquidTokens.accent(context).withValues(alpha: 0.45)
                : (_hover && enabled
                    ? LiquidTokens.accent(context).withValues(alpha: 0.35)
                    : LiquidTokens.separator(context)),
            width: 0.9,
          );
        case DesktopButtonVariant.ghost:
          bg = widget.active
              ? LiquidTokens.accentSoft(context)
              : (_hover && enabled
                  ? (isDark
                      ? CupertinoColors.white.withValues(alpha: 0.08)
                      : const Color(0xFF132529).withValues(alpha: 0.06))
                  : const Color(0x00000000));
          fg = widget.active
              ? LiquidTokens.accentStrong(context)
              : (enabled ? LiquidTokens.ink(context) : LiquidTokens.muted(context));
        case DesktopButtonVariant.danger:
          final baseDanger = isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight;
          bg = _hover && enabled
              ? baseDanger.withValues(alpha: isDark ? 0.24 : 0.16)
              : baseDanger.withValues(alpha: isDark ? 0.14 : 0.09);
          fg = baseDanger;
          borderSide = BorderSide(
            color: baseDanger.withValues(alpha: _hover && enabled ? 0.45 : 0.25),
            width: 0.9,
          );
      }
    }

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? widget.onTap : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          height: widget.height,
          padding: widget.padding ?? const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(widget.borderRadius),
            border: borderSide == BorderSide.none ? null : Border.fromBorderSide(borderSide),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (widget.loading) ...[
                CupertinoActivityIndicator(radius: 6.5, color: fg),
                const SizedBox(width: 6),
              ] else if (widget.icon != null) ...[
                Icon(widget.icon, size: widget.fontSize + 2, color: fg),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: widget.fontSize,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
              if (widget.trailingIcon != null) ...[
                const SizedBox(width: 4),
                Icon(widget.trailingIcon, size: widget.fontSize + 1, color: fg),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Square icon button with smooth desktop hover feedback.
class DesktopIconButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final double size;
  final double iconSize;
  final bool active;
  final Color? color;
  final double borderRadius;

  const DesktopIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.tooltip,
    this.size = 32,
    this.iconSize = 16,
    this.active = false,
    this.color,
    this.borderRadius = 8,
  });

  @override
  State<DesktopIconButton> createState() => _DesktopIconButtonState();
}

class _DesktopIconButtonState extends State<DesktopIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final enabled = widget.onTap != null;
    final hoverBg = isDark
        ? CupertinoColors.white.withValues(alpha: 0.09)
        : const Color(0xFF132529).withValues(alpha: 0.07);
    final fg = widget.color ??
        (widget.active
            ? LiquidTokens.accentStrong(context)
            : (enabled
                ? LiquidTokens.ink(context).withValues(alpha: _hover ? 0.96 : 0.76)
                : LiquidTokens.muted(context).withValues(alpha: 0.42)));

    final button = Semantics(
      button: true,
      label: widget.tooltip,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              color: widget.active
                  ? LiquidTokens.accentSoft(context)
                  : (_hover && enabled ? hoverBg : const Color(0x00000000)),
              borderRadius: BorderRadius.circular(widget.borderRadius),
            ),
            alignment: Alignment.center,
            child: Icon(widget.icon, size: widget.iconSize, color: fg),
          ),
        ),
      ),
    );
    return button;
  }
}

/// Horizontal desktop shelf with header, item count badge, arrow navigation,
/// and smooth mouse-wheel horizontal scrolling.
class DesktopHorizontalShelf extends StatefulWidget {
  final String title;
  final int itemCount;
  final double height;
  final IndexedWidgetBuilder itemBuilder;
  final double itemSpacing;
  final String? moreLabel;
  final VoidCallback? onMore;
  final Widget? trailing;
  final EdgeInsetsGeometry headerPadding;
  final EdgeInsetsGeometry listPadding;

  const DesktopHorizontalShelf({
    super.key,
    required this.title,
    required this.itemCount,
    required this.height,
    required this.itemBuilder,
    this.itemSpacing = 14,
    this.moreLabel,
    this.onMore,
    this.trailing,
    this.headerPadding = const EdgeInsets.only(bottom: 12),
    this.listPadding = EdgeInsets.zero,
  });

  @override
  State<DesktopHorizontalShelf> createState() => _DesktopHorizontalShelfState();
}

class _DesktopHorizontalShelfState extends State<DesktopHorizontalShelf> {
  final ScrollController _scrollCtrl = ScrollController();
  bool _canPrev = false;
  bool _canNext = true;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_syncButtons);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncButtons());
  }

  @override
  void didUpdateWidget(covariant DesktopHorizontalShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.itemCount != widget.itemCount) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncButtons());
    }
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_syncButtons);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _syncButtons() {
    if (!mounted || !_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final nextCanPrev = pos.pixels > 2;
    final nextCanNext = pos.pixels < pos.maxScrollExtent - 2;
    if (nextCanPrev != _canPrev || nextCanNext != _canNext) {
      setState(() {
        _canPrev = nextCanPrev;
        _canNext = nextCanNext;
      });
    }
  }

  void _scrollByFactor(double factor) {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final step = (pos.viewportDimension * factor).clamp(240.0, 960.0);
    final target = (pos.pixels + step).clamp(0.0, pos.maxScrollExtent);
    _scrollCtrl.animateTo(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: widget.headerPadding,
          child: Row(
            children: [
              Container(
                width: 3.5,
                height: 18,
                decoration: BoxDecoration(
                  color: LiquidTokens.accentStrong(context),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              const SizedBox(width: 9),
              Flexible(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0,
                    color: LiquidTokens.ink(context),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: LiquidTokens.elevated(context),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${widget.itemCount}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: LiquidTokens.muted(context),
                  ),
                ),
              ),
              const Spacer(),
              if (widget.trailing != null) ...[
                widget.trailing!,
                const SizedBox(width: 8),
              ],
              DesktopIconButton(
                icon: CupertinoIcons.chevron_left,
                size: 28,
                iconSize: 14,
                onTap: _canPrev ? () => _scrollByFactor(-0.72) : null,
              ),
              const SizedBox(width: 4),
              DesktopIconButton(
                icon: CupertinoIcons.chevron_right,
                size: 28,
                iconSize: 14,
                onTap: _canNext ? () => _scrollByFactor(0.72) : null,
              ),
              if (widget.onMore != null && widget.moreLabel != null) ...[
                const SizedBox(width: 8),
                DesktopHoverButton(
                  label: widget.moreLabel!,
                  trailingIcon: CupertinoIcons.chevron_right,
                  variant: DesktopButtonVariant.ghost,
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  fontSize: 12.5,
                  onTap: widget.onMore,
                ),
              ],
            ],
          ),
        ),
        SizedBox(
          height: widget.height,
          child: Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent && _scrollCtrl.hasClients) {
                final dx = event.scrollDelta.dx;
                if (dx.abs() > 0) {
                  final next = (_scrollCtrl.offset + dx)
                      .clamp(0.0, _scrollCtrl.position.maxScrollExtent);
                  _scrollCtrl.jumpTo(next);
                }
              }
            },
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                scrollbars: false,
                dragDevices: {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.trackpad,
                },
              ),
              child: ListView.separated(
                controller: _scrollCtrl,
                scrollDirection: Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                padding: widget.listPadding,
                itemCount: widget.itemCount,
                separatorBuilder: (_, __) => SizedBox(width: widget.itemSpacing),
                itemBuilder: widget.itemBuilder,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Presents a centered, constrained dialog on desktop viewports and falls back
/// to a native bottom modal popup on compact / mobile viewports.
Future<T?> showAdaptiveSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double maxWidth = 540,
  double maxHeightFraction = 0.84,
  bool useRootNavigator = true,
  bool barrierDismissible = true,
}) {
  if (!isDesktopLayout(context)) {
    return showCupertinoModalPopup<T>(
      context: context,
      useRootNavigator: useRootNavigator,
      barrierDismissible: barrierDismissible,
      builder: builder,
    );
  }

  return showCupertinoDialog<T>(
    context: context,
    useRootNavigator: useRootNavigator,
    barrierDismissible: barrierDismissible,
    builder: (dialogCtx) {
      final isDark = LiquidTokens.isDark(dialogCtx);
      final screenH = MediaQuery.sizeOf(dialogCtx).height;
      final maxH = (screenH * maxHeightFraction).clamp(240.0, 780.0);
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: maxWidth,
              maxHeight: maxH,
            ),
            child: Container(
              decoration: BoxDecoration(
                color: LiquidTokens.solid(dialogCtx),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: LiquidTokens.separator(dialogCtx),
                  width: 0.9,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF000000)
                        .withValues(alpha: isDark ? 0.52 : 0.20),
                    blurRadius: 36,
                    offset: const Offset(0, 16),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: CupertinoTheme(
                data: CupertinoTheme.of(dialogCtx),
                child: DefaultTextStyle.merge(
                  style: TextStyle(
                    fontFamily: LiquidTokens.primaryFontFamily,
                    fontFamilyFallback: LiquidTokens.fontFamilyFallback,
                    color: LiquidTokens.ink(dialogCtx),
                    decoration: TextDecoration.none,
                  ),
                  child: builder(dialogCtx),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Clean desktop form row aligning label + bordered text field cleanly.
class DesktopFormRow extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final String placeholder;
  final bool obscureText;
  final TextInputType? keyboardType;
  final bool autocorrect;
  final Widget? trailing;
  final double labelWidth;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  const DesktopFormRow({
    super.key,
    required this.label,
    required this.controller,
    this.placeholder = '',
    this.obscureText = false,
    this.keyboardType,
    this.autocorrect = true,
    this.trailing,
    this.labelWidth = 108,
    this.onChanged,
    this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: LiquidTokens.ink(context),
              ),
            ),
          ),
          Expanded(
            child: SizedBox(
              height: 36,
              child: CupertinoTextField(
                controller: controller,
                placeholder: placeholder,
                obscureText: obscureText,
                keyboardType: keyboardType,
                autocorrect: autocorrect,
                onChanged: onChanged,
                onSubmitted: onSubmitted,
                style: TextStyle(
                  fontSize: 13.5,
                  color: LiquidTokens.ink(context),
                ),
                placeholderStyle: TextStyle(
                  fontSize: 13,
                  color: LiquidTokens.muted(context).withValues(alpha: 0.65),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration: BoxDecoration(
                  color: LiquidTokens.elevated(context).withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: LiquidTokens.separator(context),
                    width: 0.9,
                  ),
                ),
                suffix: trailing,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact keycap hint badge (e.g. `Ctrl+K`, `Ctrl+1`).
class DesktopKeycapBadge extends StatelessWidget {
  final String label;

  const DesktopKeycapBadge({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2),
      decoration: BoxDecoration(
        color: isDark
            ? CupertinoColors.white.withValues(alpha: 0.08)
            : const Color(0xFF132529).withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: LiquidTokens.separator(context),
          width: 0.7,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: LiquidTokens.muted(context),
          height: 1.1,
        ),
      ),
    );
  }
}
