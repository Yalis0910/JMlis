import 'dart:math' as math;

import 'package:flutter/cupertino.dart';

import '../../core/i18n/app_i18n.dart';
import '../../plugins/models/plugin_models.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import 'plugin_widgets.dart';

/// Interactive card shell shared across plugin surfaces.
///
/// Desktop gets crisp hover elevation + subtle accent hairline glow and passes
/// `hovered` to [builder] so covers can smoothly scale (`1.035x`).
/// Mobile uses tactile `LiquidSpringControl` compression when [onTap] is set.
/// Supports [borderless] gallery mode for the frameless Masonry waterfall.
class PluginInteractiveCard extends StatefulWidget {
  final Widget Function(BuildContext context, bool hovered) builder;
  final VoidCallback? onTap;
  final double? borderRadius;
  final EdgeInsetsGeometry? padding;
  final Color? color;
  final Color? accentGlowColor;
  final bool borderless;
  final bool enablePressSpring;

  const PluginInteractiveCard({
    super.key,
    required this.builder,
    this.onTap,
    this.borderRadius,
    this.padding,
    this.color,
    this.accentGlowColor,
    this.borderless = false,
    this.enablePressSpring = true,
  });

  factory PluginInteractiveCard.child({
    Key? key,
    required Widget child,
    VoidCallback? onTap,
    double? borderRadius,
    EdgeInsetsGeometry? padding,
    Color? color,
    Color? accentGlowColor,
    bool borderless = false,
    bool enablePressSpring = true,
  }) {
    return PluginInteractiveCard(
      key: key,
      onTap: onTap,
      borderRadius: borderRadius,
      padding: padding,
      color: color,
      accentGlowColor: accentGlowColor,
      borderless: borderless,
      enablePressSpring: enablePressSpring,
      builder: (_, __) => child,
    );
  }

  @override
  State<PluginInteractiveCard> createState() => _PluginInteractiveCardState();
}

class _PluginInteractiveCardState extends State<PluginInteractiveCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final desktop = isDesktopLayout(context);
    final radius = widget.borderRadius ?? LiquidTokens.cardRadius(context);
    final content = widget.builder(context, _hovered);
    final accent = widget.accentGlowColor ?? LiquidTokens.accent(context);

    Widget surface;
    if (widget.borderless) {
      surface = Padding(
        padding: widget.padding ?? EdgeInsets.zero,
        child: content,
      );
    } else {
      final borderColor = _hovered && desktop
          ? accent.withValues(alpha: isDark ? 0.36 : 0.32)
          : LiquidTokens.separator(context);
      surface = AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        transform: Matrix4.translationValues(0, (_hovered && desktop) ? -1.5 : 0, 0),
        padding: widget.padding,
        decoration: BoxDecoration(
          color: widget.color ?? LiquidTokens.solid(context),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: borderColor,
            width: (_hovered && desktop) ? 1.0 : 0.9,
          ),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF0E1B1F).withValues(
                alpha: _hovered && desktop
                    ? (isDark ? 0.42 : 0.10)
                    : (isDark ? 0.26 : (desktop ? 0.04 : 0.055)),
              ),
              blurRadius: _hovered && desktop ? 20 : (desktop ? 10 : 14),
              offset: Offset(0, _hovered && desktop ? 7 : (desktop ? 2.5 : 5)),
            ),
            if (_hovered && desktop && widget.accentGlowColor != null)
              BoxShadow(
                color: accent.withValues(alpha: isDark ? 0.14 : 0.10),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
          ],
        ),
        child: content,
      );
    }

    if (widget.onTap == null) {
      return MouseRegion(
        onEnter: desktop ? (_) => setState(() => _hovered = true) : null,
        onExit: desktop ? (_) => setState(() => _hovered = false) : null,
        child: surface,
      );
    }

    if (desktop) {
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: surface,
        ),
      );
    }

    if (widget.enablePressSpring) {
      return LiquidSpringControl(
        onTap: widget.onTap,
        child: surface,
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: surface,
    );
  }
}

/// Subtle bottom dark vignette so white overlay badges remain crisp over bright art.
class PluginCoverScrim extends StatelessWidget {
  final double height;
  final double bottomAlpha;

  const PluginCoverScrim({
    super.key,
    this.height = 40,
    this.bottomAlpha = 0.62,
  });

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Container(
          height: height,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                const Color(0x000B1216),
                Color(0xFF0B1216).withValues(alpha: bottomAlpha),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Unified crisp pill badge with optional leading icon and tabular numerals.
class PluginBadgePill extends StatelessWidget {
  final String label;
  final IconData? icon;
  final Color? tint;
  final Color? textColor;
  final bool darkOverlay;
  final bool compact;
  final bool monospace;

  const PluginBadgePill({
    super.key,
    required this.label,
    this.icon,
    this.tint,
    this.textColor,
    this.darkOverlay = false,
    this.compact = false,
    this.monospace = false,
  });

  @override
  Widget build(BuildContext context) {
    final accent = tint ?? LiquidTokens.accentStrong(context);
    final bg = darkOverlay
        ? const Color(0xA80F1920)
        : (tint != null ? accent.withValues(alpha: 0.13) : LiquidTokens.elevated(context));
    final fg = darkOverlay
        ? CupertinoColors.white
        : (textColor ?? (tint != null ? accent : LiquidTokens.muted(context)));
    final border = darkOverlay
        ? Border.all(color: CupertinoColors.white.withValues(alpha: 0.18), width: 0.6)
        : null;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 2 : 3,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(darkOverlay ? 6 : 999),
        border: border,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: compact ? 10 : 11.5, color: fg),
            SizedBox(width: compact ? 3 : 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: monospace ? 'Consolas' : null,
                fontFamilyFallback: monospace ? const ['Menlo', 'monospace'] : null,
                fontSize: compact ? 10 : 11,
                fontWeight: FontWeight.w600,
                height: 1.15,
                color: fg,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Dual-ring icon medallion + title + description + optional action slot.
class PluginEmptyStateView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? description;
  final Color? accentColor;
  final Widget? action;
  final EdgeInsetsGeometry padding;

  const PluginEmptyStateView({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.accentColor,
    this.action,
    this.padding = const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
  });

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final accent = accentColor ?? LiquidTokens.accentStrong(context);
    return Center(
      child: Padding(
        padding: padding,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: isDark ? 0.12 : 0.08),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: accent.withValues(alpha: isDark ? 0.22 : 0.14),
                    width: 0.9,
                  ),
                ),
                alignment: Alignment.center,
                child: Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: LiquidTokens.solid(context),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: LiquidTokens.separator(context),
                      width: 0.7,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF0E1B1F).withValues(alpha: isDark ? 0.28 : 0.06),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, size: 22, color: accent),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                  color: LiquidTokens.ink(context),
                ),
              ),
              if (description != null && description!.trim().isNotEmpty) ...[
                const SizedBox(height: 7),
                Text(
                  description!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: LiquidTokens.muted(context),
                  ),
                ),
              ],
              if (action != null) ...[
                const SizedBox(height: 18),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Editorial stat row replacing raw Unicode emoji with crisp Cupertino icons
/// and tabular numerals.
class PluginMetaStatItem {
  final IconData icon;
  final String text;
  final Color? color;

  const PluginMetaStatItem({
    required this.icon,
    required this.text,
    this.color,
  });
}

class PluginMetaStatRow extends StatelessWidget {
  final List<PluginMetaStatItem> items;
  final double fontSize;
  final double iconSize;
  final double spacing;

  const PluginMetaStatRow({
    super.key,
    required this.items,
    this.fontSize = 11.5,
    this.iconSize = 12,
    this.spacing = 10,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final muted = LiquidTokens.muted(context);
    return Wrap(
      spacing: spacing,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final it in items)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(it.icon, size: iconSize, color: it.color ?? muted),
              const SizedBox(width: 3.5),
              Text(
                it.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w500,
                  height: 1.2,
                  color: it.color ?? muted,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// Unified tinted-glass floating toast banner.
class PluginFloatingToast extends StatelessWidget {
  final String message;
  final IconData icon;
  final Color? iconColor;

  const PluginFloatingToast({
    super.key,
    required this.message,
    this.icon = CupertinoIcons.checkmark_circle_fill,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Center(
        child: LiquidGlassSurface(
          variant: LiquidGlassVariant.tinted,
          onDarkScene: true,
          borderRadius: 999,
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 15,
                color: iconColor ?? LiquidTokens.lightIce,
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: CupertinoColors.white,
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

/// Unified adaptive sheet/dialog scaffold with drag handle, header, hairline
/// divider, keyboard-safe bottom padding, and optional sticky footer.
///
/// Uses `CupertinoIcons.xmark_circle_fill` for the close action to maintain
/// consistent affordances and widget test compatibility.
class PluginSheetScaffold extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? headerTrailing;
  final Widget child;
  final Widget? footer;
  final bool expandBody;
  final double? fixedHeight;
  final VoidCallback? onClose;
  final String? closeLabel;
  final bool showHeader;
  final EdgeInsetsGeometry? bodyPadding;

  const PluginSheetScaffold({
    super.key,
    required this.title,
    this.subtitle,
    this.headerTrailing,
    required this.child,
    this.footer,
    this.expandBody = false,
    this.fixedHeight,
    this.onClose,
    this.closeLabel,
    this.showHeader = true,
    this.bodyPadding,
  });

  @override
  Widget build(BuildContext context) {
    final isDialog = isAdaptiveDialogPresentation(context);
    final media = MediaQuery.of(context);
    final maxViewport = math.max(0.0, media.size.height - media.viewInsets.bottom);
    final maxSheetH = isDialog
        ? math.min(720.0, media.size.height * 0.85)
        : (maxViewport * 0.88).clamp(math.min(240.0, maxViewport), maxViewport).toDouble();

    final bodyContent = bodyPadding != null
        ? Padding(padding: bodyPadding!, child: child)
        : child;

    final column = Column(
      mainAxisSize: (expandBody || fixedHeight != null) ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!isDialog) ...[
          const SizedBox(height: 10),
          Center(
            child: Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: LiquidTokens.muted(context).withValues(alpha: 0.30),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
        ],
        if (showHeader) ...[
          Padding(
            padding: EdgeInsets.fromLTRB(20, isDialog ? 16 : 12, 14, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isDialog ? 16.5 : 17,
                          fontWeight: FontWeight.w700,
                          color: LiquidTokens.ink(context),
                        ),
                      ),
                      if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                        const SizedBox(height: 2),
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
                    ],
                  ),
                ),
                if (headerTrailing != null) ...[
                  headerTrailing!,
                  const SizedBox(width: 4),
                ],
                Semantics(
                  button: true,
                  label: closeLabel ?? '关闭',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: CupertinoButton(
                      padding: closeLabel != null
                          ? const EdgeInsets.symmetric(horizontal: 6, vertical: 4)
                          : const EdgeInsets.all(4),
                      minimumSize: const Size(30, 30),
                      onPressed: onClose ?? () => Navigator.of(context).pop(),
                      child: closeLabel != null
                          ? Text(
                              closeLabel!,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: LiquidTokens.accentStrong(context),
                              ),
                            )
                          : Icon(
                              CupertinoIcons.xmark_circle_fill,
                              size: 22,
                              color: LiquidTokens.muted(context).withValues(alpha: 0.72),
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(height: 0.6, color: LiquidTokens.separator(context)),
        ],
        if (expandBody || fixedHeight != null)
          Expanded(child: bodyContent)
        else
          Flexible(child: bodyContent),
        if (footer != null) ...[
          Container(height: 0.6, color: LiquidTokens.separator(context)),
          Padding(
            padding: EdgeInsets.fromLTRB(18, 12, 18, isDialog ? 16 : 18),
            child: footer!,
          ),
        ],
      ],
    );

    final inner = SafeArea(
      top: false,
      child: fixedHeight != null
          ? SizedBox(height: math.min(fixedHeight!, maxSheetH), child: column)
          : ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxSheetH),
              child: column,
            ),
    );

    if (isDialog) return inner;

    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(LiquidTokens.radiusSheet),
        ),
        child: LiquidGlassSurface(
          variant: LiquidGlassVariant.tinted,
          borderRadius: LiquidTokens.radiusSheet,
          child: inner,
        ),
      ),
    );
  }
}

/// Subtle zero-dependency pulsing skeleton block. Only mount during genuine
/// loading states so `pumpAndSettle()` never stalls on settled screens.
class PluginShimmerBox extends StatefulWidget {
  final double? width;
  final double height;
  final double borderRadius;

  const PluginShimmerBox({
    super.key,
    this.width,
    required this.height,
    this.borderRadius = 8,
  });

  @override
  State<PluginShimmerBox> createState() => _PluginShimmerBoxState();
}

class _PluginShimmerBoxState extends State<PluginShimmerBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final base = isDark ? const Color(0xFF1A2A31) : const Color(0xFFE5EAE6);
    final glow = isDark ? const Color(0xFF233740) : const Color(0xFFEEF2EE);
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) {
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            color: Color.lerp(base, glow, Curves.easeInOut.transform(_ctrl.value)),
            borderRadius: BorderRadius.circular(widget.borderRadius),
          ),
        );
      },
    );
  }
}

/// Layout-matched skeleton slivers for `PluginBrowseScreen`.
class PluginBrowseSkeletonSliver extends StatelessWidget {
  final PluginBrowseLayout layout;
  final bool desktop;
  final bool landscape;

  const PluginBrowseSkeletonSliver({
    super.key,
    required this.layout,
    required this.desktop,
    this.landscape = false,
  });

  @override
  Widget build(BuildContext context) {
    if (layout == PluginBrowseLayout.timeline) {
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(desktop ? 0 : 12, 4, desktop ? 0 : 12, 24),
        sliver: SliverList.separated(
          itemCount: 3,
          separatorBuilder: (_, __) => const SizedBox(height: 12),
          itemBuilder: (_, __) {
            final card = LiquidSolidCard(
              borderRadius: 16,
              padding: const EdgeInsets.all(14),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      PluginShimmerBox(width: 34, height: 34, borderRadius: 999),
                      SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          PluginShimmerBox(width: 120, height: 12, borderRadius: 6),
                          SizedBox(height: 6),
                          PluginShimmerBox(width: 72, height: 10, borderRadius: 5),
                        ],
                      ),
                    ],
                  ),
                  SizedBox(height: 12),
                  PluginShimmerBox(height: 12, borderRadius: 6),
                  SizedBox(height: 7),
                  PluginShimmerBox(width: 220, height: 12, borderRadius: 6),
                  SizedBox(height: 12),
                  PluginShimmerBox(height: 190, borderRadius: 12),
                ],
              ),
            );
            return desktop
                ? Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 680),
                      child: card,
                    ),
                  )
                : card;
          },
        ),
      );
    }

    if (layout == PluginBrowseLayout.list) {
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(desktop ? 0 : 16, 4, desktop ? 0 : 16, 24),
        sliver: SliverList.separated(
          itemCount: 6,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (_, __) => const LiquidSolidCard(
            borderRadius: 14,
            padding: EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                PluginShimmerBox(width: 72, height: 98, borderRadius: 10),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      PluginShimmerBox(height: 14, borderRadius: 6),
                      SizedBox(height: 8),
                      PluginShimmerBox(width: 140, height: 11, borderRadius: 5),
                      SizedBox(height: 10),
                      PluginShimmerBox(height: 11, borderRadius: 5),
                      SizedBox(height: 6),
                      PluginShimmerBox(width: 190, height: 11, borderRadius: 5),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Grid / Masonry skeleton
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(desktop ? 0 : 16, 4, desktop ? 0 : 16, 24),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: desktop ? (landscape ? 320 : 220) : 200,
          mainAxisSpacing: 12,
          crossAxisSpacing: 10,
          childAspectRatio: landscape ? 1.05 : 0.68,
        ),
        delegate: SliverChildBuilderDelegate(
          (_, __) => const Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: PluginShimmerBox(height: 180, borderRadius: 11)),
              SizedBox(height: 7),
              PluginShimmerBox(height: 12, borderRadius: 5),
              SizedBox(height: 5),
              PluginShimmerBox(width: 96, height: 10, borderRadius: 5),
            ],
          ),
          childCount: desktop ? 10 : 6,
        ),
      ),
    );
  }
}

/// Editorial skeleton for `PluginDetailScreen`.
class PluginDetailSkeleton extends StatelessWidget {
  final bool desktop;

  const PluginDetailSkeleton({super.key, required this.desktop});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(desktop ? 28 : 16, 20, desktop ? 28 : 16, 48),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PluginShimmerBox(
                    width: desktop ? 168 : 112,
                    height: desktop ? 232 : 156,
                    borderRadius: 14,
                  ),
                  const SizedBox(width: 16),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        PluginShimmerBox(height: 22, borderRadius: 6),
                        SizedBox(height: 8),
                        PluginShimmerBox(width: 180, height: 18, borderRadius: 6),
                        SizedBox(height: 14),
                        PluginShimmerBox(width: 130, height: 24, borderRadius: 999),
                        SizedBox(height: 12),
                        PluginShimmerBox(width: 220, height: 12, borderRadius: 5),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              const PluginShimmerBox(height: 86, borderRadius: 14),
              const SizedBox(height: 16),
              const Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  PluginShimmerBox(width: 68, height: 26, borderRadius: 999),
                  PluginShimmerBox(width: 84, height: 26, borderRadius: 999),
                  PluginShimmerBox(width: 72, height: 26, borderRadius: 999),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Miniature wireframe preview drawn with clean Flex primitives for the layout
/// picker sheet.
class PluginLayoutWireframeIcon extends StatelessWidget {
  final PluginBrowseLayout layout;
  final bool active;

  const PluginLayoutWireframeIcon({
    super.key,
    required this.layout,
    required this.active,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final color = active
        ? LiquidTokens.accentStrong(context)
        : LiquidTokens.muted(context).withValues(alpha: 0.8);
    final dim = color.withValues(alpha: active ? 0.34 : 0.22);

    Widget block({double? w, double? h, double r = 2.5, Color? c}) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: c ?? dim,
            borderRadius: BorderRadius.circular(r),
          ),
        );

    final Widget inner = switch (layout) {
      PluginBrowseLayout.grid => Column(
          children: [
            Expanded(
              child: Row(
                children: [
                  Expanded(child: block(c: color.withValues(alpha: 0.72))),
                  const SizedBox(width: 3),
                  Expanded(child: block()),
                ],
              ),
            ),
            const SizedBox(height: 3),
            Expanded(
              child: Row(
                children: [
                  Expanded(child: block()),
                  const SizedBox(width: 3),
                  Expanded(child: block(c: color.withValues(alpha: 0.55))),
                ],
              ),
            ),
          ],
        ),
      PluginBrowseLayout.list => Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (var i = 0; i < 3; i++)
              Row(
                children: [
                  block(w: 9, h: 7, r: 2, c: i == 0 ? color.withValues(alpha: 0.75) : dim),
                  const SizedBox(width: 3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        block(h: 2.5, r: 2, c: i == 0 ? color.withValues(alpha: 0.7) : dim),
                        const SizedBox(height: 2),
                        block(w: i == 1 ? 14 : 18, h: 2, r: 2),
                      ],
                    ),
                  ),
                ],
              ),
          ],
        ),
      PluginBrowseLayout.timeline => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                block(w: 6, h: 6, r: 99, c: color.withValues(alpha: 0.85)),
                const SizedBox(width: 3),
                block(w: 14, h: 2.5, r: 2),
              ],
            ),
            const SizedBox(height: 3),
            Expanded(child: block(r: 3, c: color.withValues(alpha: 0.55))),
            const SizedBox(height: 3),
            Row(
              children: [
                block(w: 6, h: 2, r: 2),
                const SizedBox(width: 4),
                block(w: 6, h: 2, r: 2),
              ],
            ),
          ],
        ),
      PluginBrowseLayout.masonry => Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Column(
                children: [
                  Expanded(flex: 3, child: block(c: color.withValues(alpha: 0.72))),
                  const SizedBox(height: 3),
                  Expanded(flex: 2, child: block()),
                ],
              ),
            ),
            const SizedBox(width: 3),
            Expanded(
              child: Column(
                children: [
                  Expanded(flex: 2, child: block()),
                  const SizedBox(height: 3),
                  Expanded(flex: 3, child: block(c: color.withValues(alpha: 0.55))),
                ],
              ),
            ),
          ],
        ),
      PluginBrowseLayout.shortVideo => Stack(
          children: [
            Center(
              child: FractionallySizedBox(
                widthFactor: 0.62,
                child: block(r: 3.5, c: color.withValues(alpha: 0.65)),
              ),
            ),
            Positioned(
              right: 2,
              bottom: 3,
              child: Column(
                children: [
                  block(w: 4, h: 4, r: 99, c: color),
                  const SizedBox(height: 2.5),
                  block(w: 4, h: 4, r: 99, c: color.withValues(alpha: 0.7)),
                ],
              ),
            ),
          ],
        ),
    };

    return Container(
      width: 44,
      height: 36,
      padding: const EdgeInsets.all(4.5),
      decoration: BoxDecoration(
        color: active ? LiquidTokens.solid(context) : LiquidTokens.elevated(context),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: active
              ? LiquidTokens.accent(context).withValues(alpha: isDark ? 0.34 : 0.26)
              : LiquidTokens.separator(context),
          width: 0.85,
        ),
      ),
      child: inner,
    );
  }
}

/// Single-source-of-truth comment thread renderer used by:
/// - `showPluginCommentsSheet` (bottom sheet / centered dialog)
/// - `PluginDetailScreen` (embedded inside scroll view)
/// - `PluginShortVideoFeedView` (desktop theater right sidebar)
class PluginCommentThreadView extends StatelessWidget {
  final String pluginKey;
  final List<PluginComment> items;
  final AppI18n i18n;
  final bool loading;
  final bool loadingMore;
  final bool hasNext;
  final Object? error;
  final Map<String, List<PluginComment>> loadedReplies;
  final Set<String> loadingReplyIds;
  final Map<String, Object> replyErrors;
  final VoidCallback? onRetry;
  final VoidCallback? onLoadMore;
  final ValueChanged<String>? onLoadReplies;
  final bool scrollable;
  final EdgeInsetsGeometry padding;
  final String emptyText;

  const PluginCommentThreadView({
    super.key,
    required this.pluginKey,
    required this.items,
    required this.i18n,
    this.loading = false,
    this.loadingMore = false,
    this.hasNext = false,
    this.error,
    this.loadedReplies = const {},
    this.loadingReplyIds = const {},
    this.replyErrors = const {},
    this.onRetry,
    this.onLoadMore,
    this.onLoadReplies,
    this.scrollable = false,
    this.padding = EdgeInsets.zero,
    this.emptyText = '暂无评论',
  });

  Widget _buildAvatar(BuildContext context, PluginComment c, double size) {
    if (c.authorAvatar.isNotEmpty) {
      return Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: LiquidTokens.separator(context), width: 0.7),
        ),
        child: PluginCoverImage(
          pluginKey: pluginKey,
          url: c.authorAvatar,
          width: size,
          height: size,
          borderRadius: 999,
          fallbackIcon: CupertinoIcons.person_circle,
          allowPreview: false,
        ),
      );
    }
    final initial = c.authorName.trim().isNotEmpty
        ? c.authorName.trim().characters.first.toUpperCase()
        : '?';
    final tint = LiquidTokens.accentStrong(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.13),
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        initial,
        style: TextStyle(
          fontSize: size * 0.44,
          fontWeight: FontWeight.w700,
          color: tint,
        ),
      ),
    );
  }

  Widget _buildCommentNode(BuildContext context, PluginComment c, {int depth = 0}) {
    final isReply = depth > 0;
    final fetchedReplies = loadedReplies[c.id];
    final replies = fetchedReplies ?? c.replies;
    final isLoadingReply = loadingReplyIds.contains(c.id);
    final hasReplyError = replyErrors.containsKey(c.id);
    final canFetchReplies = depth < 4 &&
        onLoadReplies != null &&
        c.id.trim().isNotEmpty &&
        c.repliesAvailable &&
        c.replyCount > 0 &&
        fetchedReplies == null &&
        c.replies.isEmpty;
    final avatarSize = isReply ? 22.0 : 28.0;
    final dateLabel = formatPluginRelativeTime(c.date);

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _buildAvatar(context, c, avatarSize),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                c.authorName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: isReply ? 12 : 13,
                  fontWeight: FontWeight.w600,
                  color: LiquidTokens.ink(context),
                ),
              ),
            ),
            if (c.likes > 0) ...[
              Icon(
                CupertinoIcons.heart,
                size: 11.5,
                color: LiquidTokens.muted(context),
              ),
              const SizedBox(width: 3),
              Text(
                formatPluginCount(c.likes),
                style: TextStyle(
                  fontSize: 11,
                  color: LiquidTokens.muted(context),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 8),
            ],
            if (dateLabel.isNotEmpty)
              Text(
                dateLabel,
                style: TextStyle(
                  fontSize: 11,
                  color: LiquidTokens.muted(context).withValues(alpha: 0.85),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Padding(
          padding: EdgeInsets.only(left: isReply ? 0 : avatarSize + 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.td(c.body),
                style: TextStyle(
                  fontSize: isReply ? 12.5 : 13.5,
                  height: 1.5,
                  color: LiquidTokens.ink(context),
                ),
              ),
              if (canFetchReplies) ...[
                const SizedBox(height: 6),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                    minimumSize: Size.zero,
                    color: hasReplyError
                        ? LiquidTokens.elevated(context)
                        : LiquidTokens.accentSoft(context),
                    borderRadius: BorderRadius.circular(999),
                    onPressed: isLoadingReply ? null : () => onLoadReplies!(c.id),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isLoadingReply) ...[
                          const CupertinoActivityIndicator(radius: 6),
                          const SizedBox(width: 5),
                        ],
                        Text(
                          isLoadingReply
                              ? '加载回复中…'
                              : (hasReplyError
                                  ? '回复加载失败 · 重试'
                                  : '查看 ${c.replyCount} 条回复'),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: hasReplyError
                                ? CupertinoColors.destructiveRed
                                : LiquidTokens.accentStrong(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (replies.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
                  decoration: BoxDecoration(
                    color: LiquidTokens.elevated(context).withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Stack(
                    children: [
                      Positioned(
                        left: 0,
                        top: 2,
                        bottom: 8,
                        child: Container(
                          width: 2,
                          decoration: BoxDecoration(
                            color: LiquidTokens.accent(context).withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(left: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final r in replies)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: _buildCommentNode(context, r, depth: depth + 1),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );

    if (isReply) return body;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: body,
    );
  }

  Widget _buildLoadMoreButton(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: MouseRegion(
          cursor: loadingMore ? SystemMouseCursors.basic : SystemMouseCursors.click,
          child: CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
            minimumSize: Size.zero,
            color: LiquidTokens.elevated(context),
            borderRadius: BorderRadius.circular(999),
            onPressed: loadingMore ? null : onLoadMore,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (loadingMore) ...[
                  const CupertinoActivityIndicator(radius: 7),
                  const SizedBox(width: 6),
                ],
                Text(
                  loadingMore ? '加载中…' : '加载更多评论',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: LiquidTokens.accentStrong(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return Padding(
        padding: padding == EdgeInsets.zero
            ? const EdgeInsets.symmetric(vertical: 12)
            : padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++) ...[
              if (i > 0) const SizedBox(height: 14),
              const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PluginShimmerBox(width: 28, height: 28, borderRadius: 999),
                  SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        PluginShimmerBox(width: 96, height: 11, borderRadius: 5),
                        SizedBox(height: 7),
                        PluginShimmerBox(height: 12, borderRadius: 5),
                        SizedBox(height: 5),
                        PluginShimmerBox(width: 180, height: 12, borderRadius: 5),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    }

    if (error != null) {
      return Padding(
        padding: padding,
        child: PluginErrorView(
          error: error!,
          onRetry: onRetry,
        ),
      );
    }

    if (items.isEmpty) {
      return Padding(
        padding: padding,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  CupertinoIcons.chat_bubble_2,
                  size: 28,
                  color: LiquidTokens.muted(context).withValues(alpha: 0.45),
                ),
                const SizedBox(height: 8),
                Text(
                  emptyText,
                  style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (scrollable) {
      return ListView.separated(
        padding: padding == EdgeInsets.zero
            ? const EdgeInsets.fromLTRB(16, 6, 16, 16)
            : padding,
        itemCount: items.length + (hasNext && onLoadMore != null ? 1 : 0),
        separatorBuilder: (_, idx) => idx < items.length - 1
            ? Container(height: 0.5, color: LiquidTokens.separator(context))
            : const SizedBox.shrink(),
        itemBuilder: (ctx, idx) {
          if (idx >= items.length) return _buildLoadMoreButton(ctx);
          return _buildCommentNode(ctx, items[idx]);
        },
      );
    }

    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Container(height: 0.5, color: LiquidTokens.separator(context)),
            _buildCommentNode(context, items[i]),
          ],
          if (hasNext && onLoadMore != null) _buildLoadMoreButton(context),
        ],
      ),
    );
  }
}
