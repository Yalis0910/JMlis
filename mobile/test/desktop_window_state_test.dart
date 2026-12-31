import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/desktop/desktop_window_state.dart';

void main() {
  group('clampWindowBoundsToDisplays', () {
    const primary = Rect.fromLTWH(0, 0, 1920, 1040);
    const secondary = Rect.fromLTWH(1920, 0, 1280, 720);

    test('preserves valid in-bounds position and size', () {
      const saved = DesktopWindowBounds(x: 120, y: 80, width: 1200, height: 800);
      final res = clampWindowBoundsToDisplays(saved, const [primary, secondary]);
      expect(res.x, 120);
      expect(res.y, 80);
      expect(res.width, 1200);
      expect(res.height, 800);
    });

    test('enforces minimum window size', () {
      const saved = DesktopWindowBounds(x: 100, y: 100, width: 200, height: 300);
      final res = clampWindowBoundsToDisplays(saved, const [primary]);
      expect(res.width, kMinWindowSize.width);
      expect(res.height, kMinWindowSize.height);
    });

    test('resets off-screen unplugged monitor position to centered', () {
      const saved = DesktopWindowBounds(x: 2400, y: 120, width: 1180, height: 780);
      final res = clampWindowBoundsToDisplays(saved, const [primary]);
      expect(res.x, isNull);
      expect(res.y, isNull);
      expect(res.width, 1180);
      expect(res.height, 780);
    });

    test('caps oversized window to primary display bounds', () {
      const saved = DesktopWindowBounds(x: 0, y: 0, width: 3200, height: 2200);
      final res = clampWindowBoundsToDisplays(saved, const [primary]);
      expect(res.width, 1920);
      expect(res.height, 1040);
      expect(res.x, 0);
      expect(res.y, 0);
    });

    test('preserves window placed on secondary monitor', () {
      const saved = DesktopWindowBounds(x: 2000, y: 40, width: 1000, height: 680);
      final res = clampWindowBoundsToDisplays(saved, const [primary, secondary]);
      expect(res.x, 2000);
      expect(res.y, 40);
      expect(res.width, 1000);
      expect(res.height, 680);
    });

    test('handles empty display list gracefully', () {
      const saved = DesktopWindowBounds(x: 10, y: 20, width: 300, height: 400);
      final res = clampWindowBoundsToDisplays(
        saved,
        const [],
        minSize: const Size(360, 560),
      );
      expect(res.x, 10);
      expect(res.y, 20);
      expect(res.width, 360);
      expect(res.height, 560);
    });
  });

  group('DesktopHotkeyConfig', () {
    test('defaults to Alt + Shift + J', () {
      expect(DesktopHotkeyConfig.defaultToggle.toDisplayLabel(), 'Alt + Shift + J');
    });

    test('round-trips through storage string and normalizes modifier order', () {
      const raw = DesktopHotkeyConfig(keyCode: 'KeyK', modifiers: ['shift', 'ctrl']);
      final encoded = raw.toStorageString();
      final decoded = DesktopHotkeyConfig.fromStorageString(encoded);
      expect(decoded.keyCode, 'KeyK');
      expect(decoded.modifiers, ['ctrl', 'shift']);
      expect(decoded.toDisplayLabel(), 'Ctrl + Shift + K');
    });

    test('falls back to default on malformed storage string', () {
      expect(DesktopHotkeyConfig.fromStorageString(null), DesktopHotkeyConfig.defaultToggle);
      expect(DesktopHotkeyConfig.fromStorageString(''), DesktopHotkeyConfig.defaultToggle);
      expect(DesktopHotkeyConfig.fromStorageString('not-json'), DesktopHotkeyConfig.defaultToggle);
      expect(
        DesktopHotkeyConfig.fromStorageString('{"keyCode":"KeyX","modifiers":[]}'),
        DesktopHotkeyConfig.defaultToggle,
      );
    });
  });

  group('isPersistableWindowGeometry', () {
    test('accepts normal desktop coordinates and dimensions', () {
      expect(
        isPersistableWindowGeometry(
          position: const Offset(120, 80),
          size: const Size(1180, 780),
        ),
        isTrue,
      );
    });

    test('rejects Win32 minimized sentinel coordinates', () {
      expect(
        isPersistableWindowGeometry(
          position: const Offset(-32000, -32000),
          size: const Size(1180, 780),
        ),
        isFalse,
      );
    });

    test('rejects undersized iconic dimensions', () {
      expect(
        isPersistableWindowGeometry(
          position: const Offset(100, 100),
          size: const Size(160, 28),
        ),
        isFalse,
      );
    });

    test('rejects non-finite coordinates and sizes', () {
      expect(
        isPersistableWindowGeometry(
          position: const Offset(double.nan, 0),
          size: const Size(1180, 780),
        ),
        isFalse,
      );
      expect(
        isPersistableWindowGeometry(
          position: const Offset(10, double.infinity),
          size: const Size(1180, 780),
        ),
        isFalse,
      );
      expect(
        isPersistableWindowGeometry(
          position: const Offset(10, 20),
          size: const Size(double.infinity, 780),
        ),
        isFalse,
      );
    });
  });
}
