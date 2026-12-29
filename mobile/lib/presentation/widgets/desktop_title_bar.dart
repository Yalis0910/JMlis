import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/desktop/desktop_window_service.dart';
import '../../core/i18n/app_i18n.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../theme/liquid_glass_theme.dart';
import 'desktop_ui.dart';

class DesktopTitleBar extends ConsumerWidget {
  final VoidCallback onOpenSearch;
  final bool canGoBack;
  final VoidCallback? onBack;

  const DesktopTitleBar({
    super.key,
    required this.onOpenSearch,
    this.canGoBack = false,
    this.onBack,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final i18n = ref.watch(appI18nProvider);
    final activeMode = ref.watch(hybridControllerProvider.select((s) => s.activeMode));
    final connectedServerUrl = ref.watch(hybridControllerProvider.select((s) => s.connectedServerUrl));
    final lanSyncOnly = ref.watch(hybridControllerProvider.select((s) => s.lanSyncOnly));
    final pinAuthRequired = ref.watch(hybridControllerProvider.select((s) => s.pinAuthRequired));
    final desktopLanHost = ref.watch(hybridControllerProvider.select((s) => s.desktopLanHost));
    final probing = ref.watch(hybridControllerProvider.select((s) => s.probing));
    final lanLatencyMs = ref.watch(hybridControllerProvider.select((s) => s.lanLatencyMs));
    final privacy = ref.watch(hybridControllerProvider.select((s) => s.settings.coverPrivacyMode));
    final themeMode = ref.watch(hybridControllerProvider.select((s) => s.settings.themeMode));
    final isDark = LiquidTokens.isDark(context);
    final isHostSharing = desktopLanHost.running;
    final isLanMode = activeMode == ActiveMode.lanServer;
    final isConnectedAny = connectedServerUrl != null;
    final statusColor = (isHostSharing || isConnectedAny)
        ? (isDark ? LiquidTokens.successDark : LiquidTokens.successLight)
        : (isLanMode
            ? (pinAuthRequired
                ? const Color(0xFFD97706)
                : (isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight))
            : (isDark ? const Color(0xFF6BA6E8) : const Color(0xFF2B6CB0)));
    final statusLabel = isHostSharing
        ? '${i18n.s.statusHostSharingCompact} :${desktopLanHost.port}'
        : (isConnectedAny
            ? (lanSyncOnly
                ? (lanLatencyMs != null && lanLatencyMs > 0
                    ? i18n.fmt(i18n.s.statusDesktopSyncCompactMsTpl, {'ms': lanLatencyMs})
                    : i18n.s.statusDesktopSyncCompact)
                : (lanLatencyMs != null && lanLatencyMs > 0
                    ? '${i18n.s.statusLanCompact} · ${lanLatencyMs}ms'
                    : i18n.s.statusLanCompact))
            : (isLanMode
                ? (pinAuthRequired ? i18n.s.statusNeedPin : i18n.s.statusLanUnreachable)
                : i18n.s.statusDirectCompact));
    final privacyHidden = privacy != CoverPrivacyMode.show;

    void toggleTheme() {
      final ctrl = ref.read(hybridControllerProvider.notifier);
      final cur = ref.read(hybridControllerProvider).settings;
      final next = isDark ? AppThemeMode.light : AppThemeMode.dark;
      ctrl.updateSettings(cur.copyWith(themeMode: next));
    }

    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: LiquidTokens.chrome(context),
        border: Border(
          bottom: BorderSide(
            color: LiquidTokens.separator(context),
            width: 0.8,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final showBrandText = w >= 420;
          final showStatusChip = w >= 540;
          final showSearchPill = w >= 640;
          final showThemeToggle = w >= 680;
          final searchWidth = (w * 0.25).clamp(140.0, 360.0);
          final statusChipMaxWidth = !showSearchPill
              ? 128.0
              : (w < 760 ? 104.0 : (w < 840 ? 164.0 : 220.0));

          return Row(
            children: [
              // Left brand & back navigation
              Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.asset(
                        'assets/icon/app_icon_ui.png',
                        width: 20,
                        height: 20,
                        fit: BoxFit.cover,
                      ),
                    ),
                    if (showBrandText) ...[
                      const SizedBox(width: 8),
                      Text(
                        'JMlis',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: LiquidTokens.ink(context),
                          letterSpacing: 0,
                        ),
                      ),
                    ],
                    if (canGoBack && onBack != null) ...[
                      const SizedBox(width: 8),
                      _TitleBarActionButton(
                        icon: CupertinoIcons.chevron_back,
                        tooltip: i18n.s.back,
                        width: 30,
                        height: 30,
                        borderRadius: 7,
                        iconSize: 14,
                        onTap: onBack!,
                      ),
                    ],
                    if (!showSearchPill) ...[
                      const SizedBox(width: 4),
                      _TitleBarActionButton(
                        icon: CupertinoIcons.search,
                        tooltip: i18n.s.tabExplore,
                        width: 32,
                        height: 30,
                        borderRadius: 7,
                        iconSize: 14,
                        onTap: onOpenSearch,
                      ),
                    ],
                  ],
                ),
              ),
              // Left drag region
              Expanded(
                child: DragToMoveArea(
                  child: const SizedBox(height: 44),
                ),
              ),
              // Centered Command Search Pill
              if (showSearchPill) ...[
                _TitleBarSearchPill(
                  width: searchWidth,
                  placeholder: i18n.s.homeSearchHint,
                  onTap: onOpenSearch,
                ),
                // Right drag region
                Expanded(
                  child: DragToMoveArea(
                    child: const SizedBox(height: 44),
                  ),
                ),
              ],
              // Status & quick toggles
              if (showStatusChip) ...[
                _TitleBarStatusChip(
                  label: statusLabel,
                  color: statusColor,
                  probing: probing,
                  maxWidth: statusChipMaxWidth,
                  onTap: () => ref.read(hybridControllerProvider.notifier).probeAndSwitch(),
                ),
                const SizedBox(width: 6),
              ],
              if (showThemeToggle)
                _TitleBarActionButton(
                  icon: themeMode == AppThemeMode.system
                      ? (isDark ? CupertinoIcons.moon_stars : CupertinoIcons.sun_max)
                      : (isDark ? CupertinoIcons.moon_fill : CupertinoIcons.sun_max_fill),
                  tooltip: isDark ? i18n.s.themeLight : i18n.s.themeDark,
                  width: 34,
                  height: 32,
                  borderRadius: 7,
                  iconSize: 15,
                  onTap: toggleTheme,
                ),
              _TitleBarActionButton(
                icon: privacyHidden ? CupertinoIcons.eye_slash_fill : CupertinoIcons.eye,
                tooltip: i18n.s.desktopPrivacyTip,
                active: privacyHidden,
                width: 34,
                height: 32,
                borderRadius: 7,
                iconSize: 15,
                onTap: () {
                  final ctrl = ref.read(hybridControllerProvider.notifier);
                  final cur = ref.read(hybridControllerProvider).settings;
                  final next = cur.coverPrivacyMode == CoverPrivacyMode.show
                      ? CoverPrivacyMode.hide
                      : CoverPrivacyMode.show;
                  ctrl.updateSettings(cur.copyWith(coverPrivacyMode: next));
                },
              ),
              ValueListenableBuilder<bool>(
                valueListenable: DesktopWindowService.instance.alwaysOnTopNotifier,
                builder: (context, pinned, _) => _TitleBarActionButton(
                  icon: pinned ? CupertinoIcons.pin_fill : CupertinoIcons.pin,
                  tooltip: i18n.s.desktopPinTip,
                  active: pinned,
                  width: 34,
                  height: 32,
                  borderRadius: 7,
                  iconSize: 14.5,
                  onTap: () => DesktopWindowService.instance.setAlwaysOnTop(!pinned),
                ),
              ),
              Container(
                width: 0.8,
                height: 16,
                margin: const EdgeInsets.symmetric(horizontal: 6),
                color: LiquidTokens.separator(context),
              ),
              // Native-style Fluent Windows caption controls
              _CaptionButton(
                tooltip: i18n.s.desktopMinimizeTip,
                onTap: () => DesktopWindowService.instance.minimize(),
                glyphBuilder: (color) => _CaptionGlyph(type: _GlyphType.minimize, color: color),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: DesktopWindowService.instance.maximizedNotifier,
                builder: (context, maximized, _) => _CaptionButton(
                  tooltip: maximized ? i18n.s.desktopRestoreTip : i18n.s.desktopMaximizeTip,
                  onTap: () => DesktopWindowService.instance.toggleMaximize(),
                  glyphBuilder: (color) => _CaptionGlyph(
                    type: maximized ? _GlyphType.restore : _GlyphType.maximize,
                    color: color,
                  ),
                ),
              ),
              _CaptionButton(
                tooltip: i18n.s.desktopCloseTip,
                isDestructive: true,
                onTap: () => DesktopWindowService.instance.closeRequested(),
                glyphBuilder: (color) => _CaptionGlyph(type: _GlyphType.close, color: color),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _TitleBarSearchPill extends StatefulWidget {
  final double width;
  final String placeholder;
  final VoidCallback onTap;

  const _TitleBarSearchPill({
    required this.width,
    required this.placeholder,
    required this.onTap,
  });

  @override
  State<_TitleBarSearchPill> createState() => _TitleBarSearchPillState();
}

class _TitleBarSearchPillState extends State<_TitleBarSearchPill> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          width: widget.width,
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: _hover
                ? LiquidTokens.solid(context)
                : LiquidTokens.solid(context).withValues(alpha: isDark ? 0.72 : 0.80),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: _hover
                  ? LiquidTokens.accent(context).withValues(alpha: 0.45)
                  : LiquidTokens.separator(context),
              width: 0.9,
            ),
          ),
          child: Row(
            children: [
              Icon(
                CupertinoIcons.search,
                size: 13.5,
                color: _hover ? LiquidTokens.ink(context) : LiquidTokens.muted(context),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  widget.placeholder,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: LiquidTokens.muted(context),
                  ),
                ),
              ),
              if (widget.width >= 240) ...[
                const SizedBox(width: 6),
                const DesktopKeycapBadge(label: 'Ctrl K'),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TitleBarStatusChip extends StatefulWidget {
  final String label;
  final Color color;
  final bool probing;
  final double maxWidth;
  final VoidCallback onTap;

  const _TitleBarStatusChip({
    required this.label,
    required this.color,
    required this.probing,
    this.maxWidth = 220.0,
    required this.onTap,
  });

  @override
  State<_TitleBarStatusChip> createState() => _TitleBarStatusChipState();
}

class _TitleBarStatusChipState extends State<_TitleBarStatusChip> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.probing ? null : widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          constraints: BoxConstraints(maxWidth: widget.maxWidth),
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: widget.color.withValues(alpha: _hover ? (isDark ? 0.26 : 0.19) : (isDark ? 0.16 : 0.11)),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: widget.color.withValues(alpha: _hover ? 0.45 : 0.24),
              width: 0.7,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.probing)
                CupertinoActivityIndicator(radius: 5, color: widget.color)
              else
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: widget.color,
                    shape: BoxShape.circle,
                  ),
                ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: widget.color,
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

class _TitleBarActionButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;
  final double width;
  final double height;
  final double iconSize;
  final double borderRadius;

  const _TitleBarActionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.width = 34,
    this.height = 32,
    this.iconSize = 14.5,
    this.borderRadius = 7,
  });

  @override
  State<_TitleBarActionButton> createState() => _TitleBarActionButtonState();
}

class _TitleBarActionButtonState extends State<_TitleBarActionButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final hoverBg = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.09)
        : const Color(0xFF132529).withValues(alpha: 0.07);
    final fg = widget.active
        ? LiquidTokens.accentStrong(context)
        : LiquidTokens.ink(context).withValues(alpha: _hover ? 0.96 : 0.72);

    return Semantics(
      button: true,
      label: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: widget.width,
            height: widget.height,
            decoration: BoxDecoration(
              color: widget.active
                  ? LiquidTokens.accentSoft(context)
                  : (_hover ? hoverBg : const Color(0x00000000)),
              borderRadius: BorderRadius.circular(widget.borderRadius),
            ),
            alignment: Alignment.center,
            child: Icon(widget.icon, size: widget.iconSize, color: fg),
          ),
        ),
      ),
    );
  }
}

class _CaptionButton extends StatefulWidget {
  final String tooltip;
  final VoidCallback onTap;
  final bool isDestructive;
  final Widget Function(Color color) glyphBuilder;

  const _CaptionButton({
    required this.tooltip,
    required this.onTap,
    required this.glyphBuilder,
    this.isDestructive = false,
  });

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final hoverBg = widget.isDestructive
        ? const Color(0xFFC42B1C)
        : (isDark
            ? const Color(0xFFFFFFFF).withValues(alpha: 0.09)
            : const Color(0xFF000000).withValues(alpha: 0.06));
    final fg = widget.isDestructive && _hover
        ? CupertinoColors.white
        : LiquidTokens.ink(context).withValues(alpha: _hover ? 0.96 : 0.78);

    return Semantics(
      button: true,
      label: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            width: 46,
            height: 44,
            color: _hover ? hoverBg : const Color(0x00000000),
            alignment: Alignment.center,
            child: widget.glyphBuilder(fg),
          ),
        ),
      ),
    );
  }
}

enum _GlyphType { minimize, maximize, restore, close }

class _CaptionGlyph extends StatelessWidget {
  final _GlyphType type;
  final Color color;

  const _CaptionGlyph({required this.type, required this.color});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(11, 11),
      painter: _CaptionGlyphPainter(type: type, color: color),
    );
  }
}

class _CaptionGlyphPainter extends CustomPainter {
  final _GlyphType type;
  final Color color;

  const _CaptionGlyphPainter({required this.type, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.05
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.square;

    switch (type) {
      case _GlyphType.minimize:
        final y = size.height * 0.52;
        canvas.drawLine(Offset(0.5, y), Offset(size.width - 0.5, y), paint);
      case _GlyphType.maximize:
        canvas.drawRect(
          Rect.fromLTWH(0.7, 0.7, size.width - 1.4, size.height - 1.4),
          paint,
        );
      case _GlyphType.restore:
        final front = Rect.fromLTWH(0.7, 2.7, size.width - 3.4, size.height - 3.4);
        canvas.drawRect(front, paint);
        final path = Path()
          ..moveTo(2.7, 2.7)
          ..lineTo(2.7, 0.7)
          ..lineTo(size.width - 0.7, 0.7)
          ..lineTo(size.width - 0.7, size.height - 2.7)
          ..lineTo(size.width - 2.7, size.height - 2.7);
        canvas.drawPath(path, paint);
      case _GlyphType.close:
        canvas.drawLine(const Offset(0.7, 0.7), Offset(size.width - 0.7, size.height - 0.7), paint);
        canvas.drawLine(Offset(size.width - 0.7, 0.7), Offset(0.7, size.height - 0.7), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _CaptionGlyphPainter oldDelegate) =>
      oldDelegate.type != type || oldDelegate.color != color;
}
