import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

const Size kDefaultWindowSize = Size(1180, 780);
const Size kMinWindowSize = Size(360, 560);
const double kDesktopWideBreakpoint = 840.0;
const double kDesktopExpandedRailBreakpoint = 1120.0;

class DesktopWindowBounds {
  final double? x;
  final double? y;
  final double width;
  final double height;
  final bool maximized;
  final bool alwaysOnTop;
  final bool minimizeToTray;

  const DesktopWindowBounds({
    this.x,
    this.y,
    this.width = 1180,
    this.height = 780,
    this.maximized = false,
    this.alwaysOnTop = false,
    this.minimizeToTray = true,
  });

  Size get size => Size(width, height);

  DesktopWindowBounds copyWith({
    double? x,
    double? y,
    bool clearPosition = false,
    double? width,
    double? height,
    bool? maximized,
    bool? alwaysOnTop,
    bool? minimizeToTray,
  }) {
    return DesktopWindowBounds(
      x: clearPosition ? null : (x ?? this.x),
      y: clearPosition ? null : (y ?? this.y),
      width: width ?? this.width,
      height: height ?? this.height,
      maximized: maximized ?? this.maximized,
      alwaysOnTop: alwaysOnTop ?? this.alwaysOnTop,
      minimizeToTray: minimizeToTray ?? this.minimizeToTray,
    );
  }

  Map<String, dynamic> toJson() => {
        if (x != null) 'x': x,
        if (y != null) 'y': y,
        'width': width,
        'height': height,
        'maximized': maximized,
        'alwaysOnTop': alwaysOnTop,
        'minimizeToTray': minimizeToTray,
      };

  static DesktopWindowBounds fromJson(Map<String, dynamic>? json) {
    if (json == null) return const DesktopWindowBounds();
    double? toDouble(dynamic v) {
      if (v is num && v.isFinite) return v.toDouble();
      if (v is String) {
        final parsed = double.tryParse(v);
        if (parsed != null && parsed.isFinite) return parsed;
      }
      return null;
    }

    final width = toDouble(json['width']) ?? kDefaultWindowSize.width;
    final height = toDouble(json['height']) ?? kDefaultWindowSize.height;
    return DesktopWindowBounds(
      x: toDouble(json['x']),
      y: toDouble(json['y']),
      width: width,
      height: height,
      maximized: json['maximized'] == true,
      alwaysOnTop: json['alwaysOnTop'] == true,
      minimizeToTray: json['minimizeToTray'] is bool
          ? json['minimizeToTray'] as bool
          : true,
    );
  }
}

/// Returns true only when [position] and [size] look like real, normal
/// desktop window geometry rather than Win32 iconic/minimized sentinel values
/// (e.g. (-32000, -32000) / 160x28).
bool isPersistableWindowGeometry({
  required Offset position,
  required Size size,
  Size minSize = kMinWindowSize,
}) {
  if (!position.dx.isFinite ||
      !position.dy.isFinite ||
      !size.width.isFinite ||
      !size.height.isFinite) {
    return false;
  }
  if (position.dx <= -10000 || position.dy <= -10000) {
    return false;
  }
  if (size.width < minSize.width || size.height < minSize.height) {
    return false;
  }
  return true;
}

/// Clamps saved desktop window bounds against minimum size and visible displays.
///
/// If the saved position no longer intersects any connected display (for example
/// after unplugging an external monitor), `x` and `y` are cleared so the window
/// re-centers cleanly on the primary display.
DesktopWindowBounds clampWindowBoundsToDisplays(
  DesktopWindowBounds saved,
  List<Rect> visibleDisplayRects, {
  Size minSize = kMinWindowSize,
  Size defaultSize = kDefaultWindowSize,
}) {
  var width = saved.width.isFinite ? saved.width : defaultSize.width;
  var height = saved.height.isFinite ? saved.height : defaultSize.height;
  width = math.max(minSize.width, width);
  height = math.max(minSize.height, height);

  if (visibleDisplayRects.isEmpty) {
    return saved.copyWith(width: width, height: height);
  }

  final primary = visibleDisplayRects.first;
  final maxPrimaryWidth = math.max(minSize.width, primary.width);
  final maxPrimaryHeight = math.max(minSize.height, primary.height);

  if (saved.x == null || saved.y == null) {
    return saved.copyWith(
      clearPosition: true,
      width: math.min(width, maxPrimaryWidth),
      height: math.min(height, maxPrimaryHeight),
    );
  }

  final candidate = Rect.fromLTWH(saved.x!, saved.y!, width, height);
  // Require at least a small usable slice of the titlebar / top area to sit
  // inside a connected display so the user can always drag the window back.
  final titleBand = Rect.fromLTWH(
    saved.x!,
    saved.y!,
    width,
    math.min(height, 64.0),
  );

  Rect? containingDisplay;
  for (final display in visibleDisplayRects) {
    final overlap = titleBand.intersect(display);
    if (!overlap.isEmpty && overlap.width >= 80 && overlap.height >= 24) {
      containingDisplay = display;
      break;
    }
  }

  if (containingDisplay == null) {
    // Also fallback if substantial center overlap exists on any display.
    for (final display in visibleDisplayRects) {
      if (display.contains(candidate.center)) {
        containingDisplay = display;
        break;
      }
    }
  }

  if (containingDisplay == null) {
    return saved.copyWith(
      clearPosition: true,
      width: math.min(width, maxPrimaryWidth),
      height: math.min(height, maxPrimaryHeight),
    );
  }

  final cappedWidth =
      math.min(width, math.max(minSize.width, containingDisplay.width));
  final cappedHeight =
      math.min(height, math.max(minSize.height, containingDisplay.height));
  final maxX = containingDisplay.right - cappedWidth;
  final maxY = containingDisplay.bottom - cappedHeight;
  final clampedX = maxX >= containingDisplay.left
      ? saved.x!.clamp(containingDisplay.left, maxX).toDouble()
      : containingDisplay.left;
  final clampedY = maxY >= containingDisplay.top
      ? saved.y!.clamp(containingDisplay.top, maxY).toDouble()
      : containingDisplay.top;

  return saved.copyWith(
    x: clampedX,
    y: clampedY,
    width: cappedWidth,
    height: cappedHeight,
  );
}

class DesktopHotkeyConfig {
  static const DesktopHotkeyConfig defaultToggle = DesktopHotkeyConfig(
    keyCode: 'KeyJ',
    modifiers: ['alt', 'shift'],
  );

  static const List<String> _modifierOrder = ['ctrl', 'alt', 'shift', 'meta'];

  final String keyCode;
  final List<String> modifiers;

  const DesktopHotkeyConfig({
    required this.keyCode,
    required this.modifiers,
  });

  DesktopHotkeyConfig normalized() {
    final seen = <String>{};
    for (final raw in modifiers) {
      final m = raw.trim().toLowerCase();
      if (_modifierOrder.contains(m)) {
        seen.add(m);
      }
    }
    final ordered = _modifierOrder.where(seen.contains).toList(growable: false);
    final code = keyCode.trim();
    if (ordered.isEmpty || code.isEmpty) {
      return defaultToggle;
    }
    return DesktopHotkeyConfig(keyCode: code, modifiers: ordered);
  }

  String toDisplayLabel() {
    final n = normalized();
    final modLabels = n.modifiers.map((m) => switch (m) {
          'ctrl' => 'Ctrl',
          'alt' => 'Alt',
          'shift' => 'Shift',
          'meta' => 'Win',
          _ => m,
        });
    return [...modLabels, _formatKeyLabel(n.keyCode)].join(' + ');
  }

  String toStorageString() {
    final n = normalized();
    return jsonEncode({
      'keyCode': n.keyCode,
      'modifiers': n.modifiers,
    });
  }

  static DesktopHotkeyConfig fromStorageString(String? raw) {
    if (raw == null || raw.trim().isEmpty) return defaultToggle;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return defaultToggle;
      final keyCode = '${decoded['keyCode'] ?? ''}'.trim();
      final rawMods = decoded['modifiers'];
      if (keyCode.isEmpty || rawMods is! List) return defaultToggle;
      final mods = rawMods
          .map((e) => '$e'.trim().toLowerCase())
          .where((e) => _modifierOrder.contains(e))
          .toList();
      if (mods.isEmpty) return defaultToggle;
      return DesktopHotkeyConfig(keyCode: keyCode, modifiers: mods).normalized();
    } catch (_) {
      return defaultToggle;
    }
  }

  static String _formatKeyLabel(String code) {
    if (code.startsWith('Key') && code.length == 4) {
      return code.substring(3).toUpperCase();
    }
    if (code.startsWith('Digit') && code.length == 6) {
      return code.substring(5);
    }
    return switch (code) {
      'Space' => 'Space',
      'Backquote' => '`',
      'Minus' => '-',
      'Equal' => '=',
      'BracketLeft' => '[',
      'BracketRight' => ']',
      'Backslash' => '\\',
      'Semicolon' => ';',
      'Quote' => "'",
      'Comma' => ',',
      'Period' => '.',
      'Slash' => '/',
      _ => code,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! DesktopHotkeyConfig) return false;
    final a = normalized();
    final b = other.normalized();
    if (a.keyCode != b.keyCode || a.modifiers.length != b.modifiers.length) {
      return false;
    }
    for (var i = 0; i < a.modifiers.length; i++) {
      if (a.modifiers[i] != b.modifiers[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode {
    final n = normalized();
    return Object.hash(n.keyCode, Object.hashAll(n.modifiers));
  }
}
