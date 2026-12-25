import 'package:flutter/cupertino.dart';

import '../../core/desktop/desktop_window_state.dart';
import '../theme/liquid_glass_theme.dart';

typedef DesktopNavItem = ({IconData icon, IconData activeIcon, String label});

class DesktopNavRail extends StatefulWidget {
  final int currentIndex;
  final List<DesktopNavItem> items;
  final List<({int tabIndex, DesktopNavItem item, String shortcut})> zoneItems;
  final DesktopNavItem? settingsItem;
  final int settingsIndex;
  final bool settingsHasDot;
  final Widget? accountCard;
  final Widget? compactAccountButton;
  final String? browseHeader;
  final String? zoneHeader;
  final ValueChanged<int> onTap;
  final double viewportWidth;

  const DesktopNavRail({
    super.key,
    required this.currentIndex,
    required this.items,
    required this.onTap,
    required this.viewportWidth,
    this.zoneItems = const [],
    this.settingsItem,
    this.settingsIndex = 3,
    this.settingsHasDot = false,
    this.accountCard,
    this.compactAccountButton,
    this.browseHeader,
    this.zoneHeader,
  });

  @override
  State<DesktopNavRail> createState() => _DesktopNavRailState();
}

class _DesktopNavRailState extends State<DesktopNavRail> {
  bool? _manualExpanded;

  bool get _expanded =>
      _manualExpanded ?? (widget.viewportWidth >= kDesktopExpandedRailBreakpoint);

  @override
  Widget build(BuildContext context) {
    final expanded = _expanded;
    final width = expanded ? 216.0 : 68.0;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      width: width,
      decoration: BoxDecoration(
        color: LiquidTokens.chrome(context),
        border: Border(
          right: BorderSide(
            color: LiquidTokens.separator(context),
            width: 0.8,
          ),
        ),
      ),
      child: ClipRect(
        child: LayoutBuilder(
          builder: (ctx, constraints) {
            final showExpanded = constraints.maxWidth >= 164.0;
            return Padding(
              padding: EdgeInsets.fromLTRB(
                showExpanded ? 12 : 10,
                14,
                showExpanded ? 12 : 10,
                12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showExpanded && widget.browseHeader != null) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                      child: Text(
                        widget.browseHeader!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: LiquidTokens.muted(context).withValues(alpha: 0.72),
                        ),
                      ),
                    ),
                  ],
                  for (var i = 0; i < widget.items.length; i++) ...[
                    _RailNavButton(
                      item: widget.items[i],
                      shortcutLabel: 'Ctrl+${i + 1}',
                      selected: i == widget.currentIndex,
                      expanded: showExpanded,
                      onTap: () => widget.onTap(i),
                    ),
                    if (i < widget.items.length - 1) const SizedBox(height: 3),
                  ],
                  if (widget.zoneItems.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
                      child: Container(height: 0.8, color: LiquidTokens.separator(context)),
                    ),
                    if (showExpanded && widget.zoneHeader != null) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                        child: Text(
                          widget.zoneHeader!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.muted(context).withValues(alpha: 0.72),
                          ),
                        ),
                      ),
                    ],
                    for (var i = 0; i < widget.zoneItems.length; i++) ...[
                      _RailNavButton(
                        item: widget.zoneItems[i].item,
                        shortcutLabel: widget.zoneItems[i].shortcut,
                        selected: widget.zoneItems[i].tabIndex == widget.currentIndex,
                        expanded: showExpanded,
                        onTap: () => widget.onTap(widget.zoneItems[i].tabIndex),
                      ),
                      if (i < widget.zoneItems.length - 1) const SizedBox(height: 3),
                    ],
                  ],
                  const Spacer(),
                  if (showExpanded && widget.accountCard != null) ...[
                    widget.accountCard!,
                    const SizedBox(height: 8),
                  ] else if (!showExpanded && widget.compactAccountButton != null) ...[
                    Center(child: widget.compactAccountButton!),
                    const SizedBox(height: 8),
                  ],
                  Container(
                    height: 0.8,
                    margin: const EdgeInsets.only(bottom: 8, left: 4, right: 4),
                    color: LiquidTokens.separator(context),
                  ),
                  if (widget.settingsItem != null)
                    Row(
                      children: [
                        Expanded(
                          child: _RailNavButton(
                            item: widget.settingsItem!,
                            shortcutLabel: 'Ctrl+4',
                            selected: widget.currentIndex == widget.settingsIndex,
                            expanded: showExpanded,
                            showDot: widget.settingsHasDot,
                            onTap: () => widget.onTap(widget.settingsIndex),
                          ),
                        ),
                        if (showExpanded) ...[
                          const SizedBox(width: 6),
                          _RailCollapseButton(
                            expanded: true,
                            onTap: () => setState(() => _manualExpanded = !expanded),
                          ),
                        ],
                      ],
                    )
                  else
                    _RailCollapseButton(
                      expanded: showExpanded,
                      onTap: () => setState(() => _manualExpanded = !expanded),
                    ),
                  if (!showExpanded && widget.settingsItem != null) ...[
                    const SizedBox(height: 6),
                    _RailCollapseButton(
                      expanded: false,
                      onTap: () => setState(() => _manualExpanded = !expanded),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _RailNavButton extends StatefulWidget {
  final DesktopNavItem item;
  final String shortcutLabel;
  final bool selected;
  final bool expanded;
  final bool showDot;
  final VoidCallback onTap;

  const _RailNavButton({
    required this.item,
    required this.shortcutLabel,
    required this.selected,
    required this.expanded,
    required this.onTap,
    this.showDot = false,
  });

  @override
  State<_RailNavButton> createState() => _RailNavButtonState();
}

class _RailNavButtonState extends State<_RailNavButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final selectedBg = LiquidTokens.solid(context);
    final hoverBg = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.06)
        : const Color(0xFF132529).withValues(alpha: 0.055);
    final activeColor = LiquidTokens.accentStrong(context);

    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.shortcutLabel.isNotEmpty
          ? '${widget.item.label} (${widget.shortcutLabel})'
          : widget.item.label,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            height: 38,
            padding: EdgeInsets.symmetric(horizontal: widget.expanded ? 10 : 0),
            decoration: BoxDecoration(
              color: widget.selected
                  ? selectedBg
                  : (_hover ? hoverBg : const Color(0x00000000)),
              borderRadius: BorderRadius.circular(10),
              border: widget.selected
                  ? Border.all(
                      color: LiquidTokens.separator(context),
                      width: 0.8,
                    )
                  : null,
              boxShadow: widget.selected
                  ? [
                      BoxShadow(
                        color: const Color(0xFF0E1D22)
                            .withValues(alpha: isDark ? 0.28 : 0.06),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (widget.selected && widget.expanded)
                  Positioned(
                    left: -10,
                    child: Container(
                      width: 3,
                      height: 18,
                      decoration: BoxDecoration(
                        color: activeColor,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                widget.expanded
                    ? Row(
                        children: [
                          Icon(
                            widget.selected ? widget.item.activeIcon : widget.item.icon,
                            size: 18,
                            color: widget.selected ? activeColor : LiquidTokens.muted(context),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    widget.item.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
                                      color: widget.selected
                                          ? LiquidTokens.ink(context)
                                          : LiquidTokens.muted(context),
                                    ),
                                  ),
                                ),
                                if (widget.showDot) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      )
                    : Stack(
                        clipBehavior: Clip.none,
                        alignment: Alignment.center,
                        children: [
                          Icon(
                            widget.selected ? widget.item.activeIcon : widget.item.icon,
                            size: 19,
                            color: widget.selected ? activeColor : LiquidTokens.muted(context),
                          ),
                          if (widget.showDot)
                            Positioned(
                              right: -4,
                              top: -2,
                              child: Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight,
                                  shape: BoxShape.circle,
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
    );
  }
}

class _RailCollapseButton extends StatefulWidget {
  final bool expanded;
  final VoidCallback onTap;

  const _RailCollapseButton({
    required this.expanded,
    required this.onTap,
  });

  @override
  State<_RailCollapseButton> createState() => _RailCollapseButtonState();
}

class _RailCollapseButtonState extends State<_RailCollapseButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          width: widget.expanded ? 36 : double.infinity,
          height: 36,
          decoration: BoxDecoration(
            color: _hover
                ? (isDark
                    ? const Color(0xFFFFFFFF).withValues(alpha: 0.08)
                    : const Color(0xFF132529).withValues(alpha: 0.06))
                : const Color(0x00000000),
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: Alignment.center,
          child: Icon(
            widget.expanded ? CupertinoIcons.sidebar_left : CupertinoIcons.sidebar_right,
            size: 17,
            color: LiquidTokens.muted(context),
          ),
        ),
      ),
    );
  }
}
