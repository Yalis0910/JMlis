import 'dart:async';
import 'dart:convert';
import 'dart:io' show exit;
import 'dart:ui' show Brightness, Color, Offset, PlatformDispatcher, Rect;

import 'package:flutter/foundation.dart'
    show ValueNotifier, VoidCallback, visibleForTesting;
import 'package:flutter/services.dart' show PhysicalKeyboardKey;
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../platform/platform_capabilities.dart';
import 'desktop_window_state.dart';

class DesktopWindowService {
  DesktopWindowService._();

  static final DesktopWindowService instance = DesktopWindowService._();

  static const _kBoundsPrefKey = 'desktop_win_bounds_v1';
  static const _kHotkeyPrefKey = 'desktop_win_toggle_hotkey_v1';

  final ValueNotifier<bool> alwaysOnTopNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> maximizedNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> fullScreenNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> minimizeToTrayNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<DesktopHotkeyConfig> hotkeyNotifier =
      ValueNotifier<DesktopHotkeyConfig>(DesktopHotkeyConfig.defaultToggle);

  VoidCallback? onToggleCoverPrivacy;
  VoidCallback? onBossKeyHidden;
  final Set<VoidCallback> _bossKeyHiddenListeners = <VoidCallback>{};

  void addBossKeyHiddenListener(VoidCallback listener) {
    _bossKeyHiddenListeners.add(listener);
  }

  void removeBossKeyHiddenListener(VoidCallback listener) {
    _bossKeyHiddenListeners.remove(listener);
  }

  void _notifyBossKeyHidden() {
    try {
      onBossKeyHidden?.call();
    } catch (_) {}
    for (final listener in List<VoidCallback>.of(_bossKeyHiddenListeners)) {
      try {
        listener();
      } catch (_) {}
    }
  }

  @visibleForTesting
  void dispatchBossKeyHiddenForTesting() => _notifyBossKeyHidden();

  String _trayShowHideLabel = '显示 / 隐藏 JMlis';
  String _trayTopLabel = '窗口置顶';
  String _trayPrivacyLabel = '切换隐藏封面';
  String _trayQuitLabel = '退出 JMlis';

  bool _initialized = false;
  bool _quitting = false;
  bool _windowConfigured = false;
  bool? _lastBgDark;
  Timer? _persistDebounce;
  DateTime? _lastTrayClickAt;
  HotKey? _registeredToggleHotKey;
  DesktopWindowBounds _bounds = const DesktopWindowBounds();

  Window? _window;
  ListenerId? _windowListenerId;
  TrayIcon? _trayIcon;
  ListenerId? _trayListenerId;
  Menu? _trayMenu;
  final List<(MenuItem, ListenerId)> _trayItems = [];

  Future<void> ensureInitialized() async {
    if (!isDesktopPlatform || _initialized) return;
    _initialized = true;

    try {
      await hotKeyManager.unregisterAll();
    } catch (_) {}

    await _loadPrefs();

    var resolved = _bounds;
    try {
      final displays = DisplayManager.instance.getAll();
      final rects = <Rect>[];
      for (final d in displays) {
        try {
          final work = d.workArea.toRect();
          if (work.width > 0 && work.height > 0) {
            rects.add(work);
          } else {
            final sz = d.size.toSize();
            final pos = d.position.toOffset();
            if (sz.width > 0 && sz.height > 0) {
              rects.add(Rect.fromLTWH(pos.dx, pos.dy, sz.width, sz.height));
            }
          }
        } finally {
          d.dispose();
        }
      }
      resolved = clampWindowBoundsToDisplays(_bounds, rects);
    } catch (_) {
      resolved = clampWindowBoundsToDisplays(_bounds, const []);
    }
    _bounds = resolved;

    alwaysOnTopNotifier.value = resolved.alwaysOnTop;
    maximizedNotifier.value = resolved.maximized;
    minimizeToTrayNotifier.value = resolved.minimizeToTray;

    if (!_attachAndConfigureWindow()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _attachAndConfigureWindow();
      });
    }

    _initTray();
    await _registerToggleHotkey(hotkeyNotifier.value);
  }

  Window? _resolveWindow() {
    if (_window != null) return _window;
    try {
      final current = WindowManager.instance.getCurrent();
      if (current != null) {
        _window = current;
        return current;
      }
      final all = WindowManager.instance.getAll();
      if (all.isNotEmpty) {
        _window = all.first;
        for (var i = 1; i < all.length; i++) {
          all[i].dispose();
        }
        return _window;
      }
    } catch (_) {}
    return null;
  }

  void syncThemeBackground(bool dark) {
    if (!isDesktopPlatform || _lastBgDark == dark) return;
    _lastBgDark = dark;
    try {
      final w = _resolveWindow();
      if (w == null) return;
      final bg = dark ? const Color(0xFF0B1216) : const Color(0xFFF5F6F4);
      w.backgroundColor = bg.toNative();
    } catch (_) {}
  }

  bool _attachAndConfigureWindow() {
    final w = _resolveWindow();
    if (w == null) return false;
    if (_windowConfigured) return true;
    _windowConfigured = true;

    try {
      w.title = 'JMlis';
      w.titleBarStyle = TitleBarStyle.hidden;
      final initBg =
          _initialDarkMode ? const Color(0xFF0B1216) : const Color(0xFFF5F6F4);
      _lastBgDark = _initialDarkMode;
      w.backgroundColor = initBg.toNative();
      w.minimumSize = kMinWindowSize.toNative();
      w.setSize(_bounds.size.toNative(), false);
      if (_bounds.x != null && _bounds.y != null) {
        w.position = Offset(_bounds.x!, _bounds.y!).toNative();
      } else {
        w.center();
      }
      w.isAlwaysOnTop = _bounds.alwaysOnTop;
      if (_bounds.maximized) {
        w.maximize();
      }
      w.show();
      w.focus();
      maximizedNotifier.value = w.isMaximized;
      fullScreenNotifier.value = w.isFullScreen;
      _windowListenerId = w.addListener(_onWindowEvent);
    } catch (_) {}
    return true;
  }

  Future<void> _onWindowEvent(WindowEvent event) async {
    final w = _resolveWindow();
    switch (event) {
      case WindowCloseRequestedEvent():
        if (!_quitting && minimizeToTrayNotifier.value) {
          event.request.cancel();
          _notifyBossKeyHidden();
          try {
            w?.hide();
          } catch (_) {}
        } else {
          _quitting = true;
          await _cleanupResources();
        }
      case WindowMovedEvent():
      case WindowResizedEvent():
        _schedulePersistBounds();
      case WindowMaximizedEvent():
        maximizedNotifier.value = true;
        _schedulePersistBounds();
      case WindowRestoredEvent():
        if (w != null) {
          try {
            maximizedNotifier.value = w.isMaximized;
          } catch (_) {}
        }
        _schedulePersistBounds();
      case WindowEnteredFullScreenEvent():
        fullScreenNotifier.value = true;
      case WindowExitedFullScreenEvent():
        fullScreenNotifier.value = false;
      default:
        break;
    }
  }

  bool _initialDarkMode = false;

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final themeIdx = prefs.getInt('hybrid_theme_mode');
      final platformDark =
          PlatformDispatcher.instance.platformBrightness == Brightness.dark;
      if (themeIdx == 1) {
        _initialDarkMode = false;
      } else if (themeIdx == 2) {
        _initialDarkMode = true;
      } else if (themeIdx == 0) {
        _initialDarkMode = platformDark;
      } else if (prefs.containsKey('hybrid_dark')) {
        _initialDarkMode = prefs.getBool('hybrid_dark') ?? platformDark;
      } else {
        _initialDarkMode = platformDark;
      }
      final rawBounds = prefs.getString(_kBoundsPrefKey);
      if (rawBounds != null && rawBounds.isNotEmpty) {
        final map = jsonDecode(rawBounds);
        if (map is Map<String, dynamic>) {
          _bounds = DesktopWindowBounds.fromJson(map);
        } else if (map is Map) {
          _bounds = DesktopWindowBounds.fromJson(Map<String, dynamic>.from(map));
        }
      }
      final rawHotkey = prefs.getString(_kHotkeyPrefKey);
      hotkeyNotifier.value = DesktopHotkeyConfig.fromStorageString(rawHotkey);
    } catch (_) {
      _bounds = const DesktopWindowBounds();
      hotkeyNotifier.value = DesktopHotkeyConfig.defaultToggle;
    }
  }

  Future<void> _persistPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kBoundsPrefKey, jsonEncode(_bounds.toJson()));
      await prefs.setString(_kHotkeyPrefKey, hotkeyNotifier.value.toStorageString());
    } catch (_) {}
  }

  void _schedulePersistBounds() {
    _persistDebounce?.cancel();
    _persistDebounce = Timer(const Duration(milliseconds: 400), () async {
      if (!isDesktopPlatform || _quitting) return;
      final w = _resolveWindow();
      if (w == null) return;
      try {
        if (w.isMinimized || !w.isVisible) return;
        final isMax = w.isMaximized;
        final isFull = w.isFullScreen;
        if (!isMax && !isFull) {
          final pos = w.position.toOffset();
          final size = w.size.toSize();
          if (!isPersistableWindowGeometry(position: pos, size: size)) {
            return;
          }
          _bounds = _bounds.copyWith(
            x: pos.dx,
            y: pos.dy,
            width: size.width,
            height: size.height,
            maximized: false,
            alwaysOnTop: alwaysOnTopNotifier.value,
            minimizeToTray: minimizeToTrayNotifier.value,
          );
        } else {
          _bounds = _bounds.copyWith(
            maximized: isMax,
            alwaysOnTop: alwaysOnTopNotifier.value,
            minimizeToTray: minimizeToTrayNotifier.value,
          );
        }
        await _persistPrefs();
      } catch (_) {}
    });
  }

  void _initTray() {
    try {
      final tray = TrayIcon.create();
      if (tray == null) return;
      _trayIcon = tray;
      final icon = ImageAsset.fromAsset('assets/icon/app_icon.ico') ??
          ImageAsset.fromAsset('assets/icon/app_icon_ui.png');
      if (icon != null) {
        tray.icon = icon;
      }
      tray.setTooltip('JMlis');
      tray.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
      _trayListenerId = tray.addListener((event) {
        if (event is TrayIconClickedEvent) {
          final now = DateTime.now();
          if (_lastTrayClickAt != null &&
              now.difference(_lastTrayClickAt!) < const Duration(milliseconds: 220)) {
            return;
          }
          _lastTrayClickAt = now;
          unawaited(toggleWindowVisibility(requireFocusToHide: false));
        }
      });
      _rebuildTrayMenu();
      tray.setVisible(true);
    } catch (_) {}
  }

  void _disposeTrayMenu() {
    for (final (item, id) in _trayItems) {
      try {
        item.removeListener(id);
      } catch (_) {}
      try {
        item.dispose();
      } catch (_) {}
    }
    _trayItems.clear();
    try {
      _trayMenu?.dispose();
    } catch (_) {}
    _trayMenu = null;
  }

  void _rebuildTrayMenu() {
    final tray = _trayIcon;
    if (!isDesktopPlatform || tray == null) return;
    try {
      final menu = Menu.create();
      if (menu == null) return;

      final toggleItem = MenuItem.createWithLabelAndType(
        '$_trayShowHideLabel (${hotkeyNotifier.value.toDisplayLabel()})',
        MenuItemType.normal,
      );
      ListenerId? toggleId;
      if (toggleItem != null) {
        toggleId = toggleItem.addListener((event) {
          if (event is MenuItemClickedEvent) {
            unawaited(toggleWindowVisibility(requireFocusToHide: false));
          }
        });
        menu.addItem(toggleItem);
      }

      menu.addSeparator();

      final topItem = MenuItem.createWithLabelAndType(
        _trayTopLabel,
        MenuItemType.checkbox,
      );
      ListenerId? topId;
      if (topItem != null) {
        topItem.state = alwaysOnTopNotifier.value
            ? MenuItemState.checked
            : MenuItemState.unchecked;
        topId = topItem.addListener((event) {
          if (event is MenuItemClickedEvent) {
            unawaited(setAlwaysOnTop(!alwaysOnTopNotifier.value));
          }
        });
        menu.addItem(topItem);
      }

      final privacyItem = MenuItem.createWithLabelAndType(
        _trayPrivacyLabel,
        MenuItemType.normal,
      );
      ListenerId? privacyId;
      if (privacyItem != null) {
        privacyId = privacyItem.addListener((event) {
          if (event is MenuItemClickedEvent) {
            onToggleCoverPrivacy?.call();
          }
        });
        menu.addItem(privacyItem);
      }

      menu.addSeparator();

      final quitItem = MenuItem.createWithLabelAndType(
        _trayQuitLabel,
        MenuItemType.normal,
      );
      ListenerId? quitId;
      if (quitItem != null) {
        quitId = quitItem.addListener((event) {
          if (event is MenuItemClickedEvent) {
            unawaited(quitApp());
          }
        });
        menu.addItem(quitItem);
      }

      tray.setContextMenu(menu);
      _disposeTrayMenu();
      _trayMenu = menu;
      if (toggleItem != null && toggleId != null) _trayItems.add((toggleItem, toggleId));
      if (topItem != null && topId != null) _trayItems.add((topItem, topId));
      if (privacyItem != null && privacyId != null) _trayItems.add((privacyItem, privacyId));
      if (quitItem != null && quitId != null) _trayItems.add((quitItem, quitId));
    } catch (_) {}
  }

  void updateTrayLabels({
    required String showHide,
    required String alwaysOnTop,
    required String togglePrivacy,
    required String quit,
  }) {
    if (_trayShowHideLabel == showHide &&
        _trayTopLabel == alwaysOnTop &&
        _trayPrivacyLabel == togglePrivacy &&
        _trayQuitLabel == quit) {
      return;
    }
    _trayShowHideLabel = showHide;
    _trayTopLabel = alwaysOnTop;
    _trayPrivacyLabel = togglePrivacy;
    _trayQuitLabel = quit;
    _rebuildTrayMenu();
  }

  Future<bool> _registerToggleHotkey(DesktopHotkeyConfig config) async {
    if (!isDesktopPlatform) return false;
    final normalized = config.normalized();
    final key = _physicalKeyFromCode(normalized.keyCode);
    if (key == null) return false;
    final mods = <HotKeyModifier>[
      for (final m in normalized.modifiers)
        switch (m) {
          'ctrl' => HotKeyModifier.control,
          'alt' => HotKeyModifier.alt,
          'shift' => HotKeyModifier.shift,
          'meta' => HotKeyModifier.meta,
          _ => HotKeyModifier.alt,
        },
    ];
    final hotKey = HotKey(
      key: key,
      modifiers: mods,
      scope: HotKeyScope.system,
    );
    try {
      final prev = _registeredToggleHotKey;
      if (prev != null) {
        try {
          await hotKeyManager.unregister(prev);
        } catch (_) {}
      }
      await hotKeyManager.register(
        hotKey,
        keyDownHandler: (_) {
          unawaited(toggleWindowVisibility());
        },
      );
      _registeredToggleHotKey = hotKey;
      return true;
    } catch (_) {
      final prev = _registeredToggleHotKey;
      if (prev != null) {
        try {
          await hotKeyManager.register(
            prev,
            keyDownHandler: (_) {
              unawaited(toggleWindowVisibility());
            },
          );
        } catch (_) {}
      }
      return false;
    }
  }

  Future<bool> updateToggleHotkey(DesktopHotkeyConfig config) async {
    final normalized = config.normalized();
    final ok = await _registerToggleHotkey(normalized);
    if (!ok) return false;
    hotkeyNotifier.value = normalized;
    await _persistPrefs();
    _rebuildTrayMenu();
    return true;
  }

  Future<void> suspendToggleHotkey() async {
    if (!isDesktopPlatform) return;
    final prev = _registeredToggleHotKey;
    if (prev != null) {
      try {
        await hotKeyManager.unregister(prev);
      } catch (_) {}
      _registeredToggleHotKey = null;
    }
  }

  Future<void> resumeToggleHotkey() async {
    if (!isDesktopPlatform || _quitting) return;
    if (_registeredToggleHotKey != null) return;
    await _registerToggleHotkey(hotkeyNotifier.value);
  }

  Future<void> toggleWindowVisibility({bool requireFocusToHide = true}) async {
    if (!isDesktopPlatform) return;
    final w = _resolveWindow();
    if (w == null) return;
    try {
      final shouldHide = w.isVisible &&
          !w.isMinimized &&
          (!requireFocusToHide || w.isFocused);
      if (shouldHide) {
        _notifyBossKeyHidden();
        w.hide();
      } else {
        if (w.isMinimized) {
          w.restore();
        }
        w.show();
        w.focus();
      }
    } catch (_) {}
  }

  Future<void> setAlwaysOnTop(bool enabled) async {
    if (!isDesktopPlatform) return;
    alwaysOnTopNotifier.value = enabled;
    _bounds = _bounds.copyWith(alwaysOnTop: enabled);
    try {
      _resolveWindow()?.isAlwaysOnTop = enabled;
    } catch (_) {}
    await _persistPrefs();
    _rebuildTrayMenu();
  }

  Future<void> setMinimizeToTray(bool enabled) async {
    minimizeToTrayNotifier.value = enabled;
    _bounds = _bounds.copyWith(minimizeToTray: enabled);
    await _persistPrefs();
  }

  Future<void> minimize() async {
    if (!isDesktopPlatform) return;
    try {
      _resolveWindow()?.minimize();
    } catch (_) {}
  }

  Future<void> toggleMaximize() async {
    if (!isDesktopPlatform) return;
    final w = _resolveWindow();
    if (w == null) return;
    try {
      if (w.isMaximized) {
        w.unmaximize();
        maximizedNotifier.value = false;
      } else {
        w.maximize();
        maximizedNotifier.value = true;
      }
    } catch (_) {}
  }

  Future<void> toggleFullScreen() async {
    if (!isDesktopPlatform) return;
    final w = _resolveWindow();
    if (w == null) return;
    try {
      final next = !w.isFullScreen;
      w.isFullScreen = next;
      fullScreenNotifier.value = next;
    } catch (_) {}
  }

  Future<bool> exitFullScreenIfNeeded() async {
    if (!isDesktopPlatform) return false;
    final w = _resolveWindow();
    if (w == null) return false;
    try {
      if (w.isFullScreen) {
        w.isFullScreen = false;
        fullScreenNotifier.value = false;
        return true;
      }
    } catch (_) {}
    return false;
  }

  Future<void> closeRequested() async {
    if (!isDesktopPlatform) return;
    if (minimizeToTrayNotifier.value) {
      try {
        _notifyBossKeyHidden();
        _resolveWindow()?.hide();
      } catch (_) {}
    } else {
      await quitApp();
    }
  }

  Future<void> resetWindowBounds() async {
    if (!isDesktopPlatform) return;
    _bounds = _bounds.copyWith(
      clearPosition: true,
      width: kDefaultWindowSize.width,
      height: kDefaultWindowSize.height,
      maximized: false,
    );
    final w = _resolveWindow();
    if (w != null) {
      try {
        if (w.isFullScreen) {
          w.isFullScreen = false;
          fullScreenNotifier.value = false;
        }
        if (w.isMaximized) {
          w.unmaximize();
        }
        w.setSize(kDefaultWindowSize.toNative(), false);
        w.center();
        w.show();
        w.focus();
      } catch (_) {}
    }
    maximizedNotifier.value = false;
    await _persistPrefs();
  }

  Future<void> _cleanupResources() async {
    _persistDebounce?.cancel();
    final tray = _trayIcon;
    _trayIcon = null;
    if (tray != null) {
      if (_trayListenerId != null) {
        try {
          tray.removeListener(_trayListenerId!);
        } catch (_) {}
        _trayListenerId = null;
      }
      try {
        tray.setVisible(false);
        tray.setContextMenu(null);
      } catch (_) {}
      _disposeTrayMenu();
      try {
        tray.dispose();
      } catch (_) {}
    } else {
      _disposeTrayMenu();
    }
    try {
      await hotKeyManager.unregisterAll();
    } catch (_) {}
  }

  Future<void> quitApp() async {
    if (_quitting) return;
    _quitting = true;
    await _cleanupResources();
    final w = _resolveWindow();
    if (w != null) {
      if (_windowListenerId != null) {
        try {
          w.removeListener(_windowListenerId!);
        } catch (_) {}
        _windowListenerId = null;
      }
      try {
        w.close();
      } catch (_) {}
      if (isWindowsPlatform) {
        Timer(const Duration(milliseconds: 1200), () => exit(0));
      }
    } else if (isWindowsPlatform) {
      exit(0);
    }
  }

  static PhysicalKeyboardKey? _physicalKeyFromCode(String code) {
    return switch (code) {
      'KeyA' => PhysicalKeyboardKey.keyA,
      'KeyB' => PhysicalKeyboardKey.keyB,
      'KeyC' => PhysicalKeyboardKey.keyC,
      'KeyD' => PhysicalKeyboardKey.keyD,
      'KeyE' => PhysicalKeyboardKey.keyE,
      'KeyF' => PhysicalKeyboardKey.keyF,
      'KeyG' => PhysicalKeyboardKey.keyG,
      'KeyH' => PhysicalKeyboardKey.keyH,
      'KeyI' => PhysicalKeyboardKey.keyI,
      'KeyJ' => PhysicalKeyboardKey.keyJ,
      'KeyK' => PhysicalKeyboardKey.keyK,
      'KeyL' => PhysicalKeyboardKey.keyL,
      'KeyM' => PhysicalKeyboardKey.keyM,
      'KeyN' => PhysicalKeyboardKey.keyN,
      'KeyO' => PhysicalKeyboardKey.keyO,
      'KeyP' => PhysicalKeyboardKey.keyP,
      'KeyQ' => PhysicalKeyboardKey.keyQ,
      'KeyR' => PhysicalKeyboardKey.keyR,
      'KeyS' => PhysicalKeyboardKey.keyS,
      'KeyT' => PhysicalKeyboardKey.keyT,
      'KeyU' => PhysicalKeyboardKey.keyU,
      'KeyV' => PhysicalKeyboardKey.keyV,
      'KeyW' => PhysicalKeyboardKey.keyW,
      'KeyX' => PhysicalKeyboardKey.keyX,
      'KeyY' => PhysicalKeyboardKey.keyY,
      'KeyZ' => PhysicalKeyboardKey.keyZ,
      'Digit0' => PhysicalKeyboardKey.digit0,
      'Digit1' => PhysicalKeyboardKey.digit1,
      'Digit2' => PhysicalKeyboardKey.digit2,
      'Digit3' => PhysicalKeyboardKey.digit3,
      'Digit4' => PhysicalKeyboardKey.digit4,
      'Digit5' => PhysicalKeyboardKey.digit5,
      'Digit6' => PhysicalKeyboardKey.digit6,
      'Digit7' => PhysicalKeyboardKey.digit7,
      'Digit8' => PhysicalKeyboardKey.digit8,
      'Digit9' => PhysicalKeyboardKey.digit9,
      'F1' => PhysicalKeyboardKey.f1,
      'F2' => PhysicalKeyboardKey.f2,
      'F3' => PhysicalKeyboardKey.f3,
      'F4' => PhysicalKeyboardKey.f4,
      'F5' => PhysicalKeyboardKey.f5,
      'F6' => PhysicalKeyboardKey.f6,
      'F7' => PhysicalKeyboardKey.f7,
      'F8' => PhysicalKeyboardKey.f8,
      'F9' => PhysicalKeyboardKey.f9,
      'F10' => PhysicalKeyboardKey.f10,
      'F11' => PhysicalKeyboardKey.f11,
      'F12' => PhysicalKeyboardKey.f12,
      'Space' => PhysicalKeyboardKey.space,
      'Backquote' => PhysicalKeyboardKey.backquote,
      'Minus' => PhysicalKeyboardKey.minus,
      'Equal' => PhysicalKeyboardKey.equal,
      'BracketLeft' => PhysicalKeyboardKey.bracketLeft,
      'BracketRight' => PhysicalKeyboardKey.bracketRight,
      'Backslash' => PhysicalKeyboardKey.backslash,
      'Semicolon' => PhysicalKeyboardKey.semicolon,
      'Quote' => PhysicalKeyboardKey.quote,
      'Comma' => PhysicalKeyboardKey.comma,
      'Period' => PhysicalKeyboardKey.period,
      'Slash' => PhysicalKeyboardKey.slash,
      _ => null,
    };
  }

  static String? codeFromPhysicalKey(PhysicalKeyboardKey key) {
    final map = <PhysicalKeyboardKey, String>{
      PhysicalKeyboardKey.keyA: 'KeyA',
      PhysicalKeyboardKey.keyB: 'KeyB',
      PhysicalKeyboardKey.keyC: 'KeyC',
      PhysicalKeyboardKey.keyD: 'KeyD',
      PhysicalKeyboardKey.keyE: 'KeyE',
      PhysicalKeyboardKey.keyF: 'KeyF',
      PhysicalKeyboardKey.keyG: 'KeyG',
      PhysicalKeyboardKey.keyH: 'KeyH',
      PhysicalKeyboardKey.keyI: 'KeyI',
      PhysicalKeyboardKey.keyJ: 'KeyJ',
      PhysicalKeyboardKey.keyK: 'KeyK',
      PhysicalKeyboardKey.keyL: 'KeyL',
      PhysicalKeyboardKey.keyM: 'KeyM',
      PhysicalKeyboardKey.keyN: 'KeyN',
      PhysicalKeyboardKey.keyO: 'KeyO',
      PhysicalKeyboardKey.keyP: 'KeyP',
      PhysicalKeyboardKey.keyQ: 'KeyQ',
      PhysicalKeyboardKey.keyR: 'KeyR',
      PhysicalKeyboardKey.keyS: 'KeyS',
      PhysicalKeyboardKey.keyT: 'KeyT',
      PhysicalKeyboardKey.keyU: 'KeyU',
      PhysicalKeyboardKey.keyV: 'KeyV',
      PhysicalKeyboardKey.keyW: 'KeyW',
      PhysicalKeyboardKey.keyX: 'KeyX',
      PhysicalKeyboardKey.keyY: 'KeyY',
      PhysicalKeyboardKey.keyZ: 'KeyZ',
      PhysicalKeyboardKey.digit0: 'Digit0',
      PhysicalKeyboardKey.digit1: 'Digit1',
      PhysicalKeyboardKey.digit2: 'Digit2',
      PhysicalKeyboardKey.digit3: 'Digit3',
      PhysicalKeyboardKey.digit4: 'Digit4',
      PhysicalKeyboardKey.digit5: 'Digit5',
      PhysicalKeyboardKey.digit6: 'Digit6',
      PhysicalKeyboardKey.digit7: 'Digit7',
      PhysicalKeyboardKey.digit8: 'Digit8',
      PhysicalKeyboardKey.digit9: 'Digit9',
      PhysicalKeyboardKey.f1: 'F1',
      PhysicalKeyboardKey.f2: 'F2',
      PhysicalKeyboardKey.f3: 'F3',
      PhysicalKeyboardKey.f4: 'F4',
      PhysicalKeyboardKey.f5: 'F5',
      PhysicalKeyboardKey.f6: 'F6',
      PhysicalKeyboardKey.f7: 'F7',
      PhysicalKeyboardKey.f8: 'F8',
      PhysicalKeyboardKey.f9: 'F9',
      PhysicalKeyboardKey.f10: 'F10',
      PhysicalKeyboardKey.f11: 'F11',
      PhysicalKeyboardKey.f12: 'F12',
      PhysicalKeyboardKey.space: 'Space',
      PhysicalKeyboardKey.backquote: 'Backquote',
      PhysicalKeyboardKey.minus: 'Minus',
      PhysicalKeyboardKey.equal: 'Equal',
      PhysicalKeyboardKey.bracketLeft: 'BracketLeft',
      PhysicalKeyboardKey.bracketRight: 'BracketRight',
      PhysicalKeyboardKey.backslash: 'Backslash',
      PhysicalKeyboardKey.semicolon: 'Semicolon',
      PhysicalKeyboardKey.quote: 'Quote',
      PhysicalKeyboardKey.comma: 'Comma',
      PhysicalKeyboardKey.period: 'Period',
      PhysicalKeyboardKey.slash: 'Slash',
    };
    return map[key];
  }
}
