import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/i18n/app_i18n.dart';
import 'core/network/app_proxy.dart';
import 'core/storage/media_disk_cache.dart';
import 'core/utils/opencc_converter.dart';
import 'data/repositories/hybrid_controller.dart';
import 'data/sources/comic_data_source.dart';
import 'presentation/explore/explore_screen.dart';
import 'presentation/home/home_screen.dart';
import 'presentation/library/library_screen.dart';
import 'presentation/settings/settings_screen.dart';
import 'presentation/settings/update_sheet.dart';
import 'presentation/theme/liquid_glass_theme.dart';
import 'presentation/widgets/app_lock_gate.dart';
import 'presentation/widgets/liquid_glass.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final appLockEnabled = prefs.getBool('hybrid_app_lock_enabled') ?? false;
  final appLockTimeoutSeconds =
      (prefs.getInt('hybrid_app_lock_timeout_seconds') ?? 60).clamp(0, 3600);
  HybridController.bootstrapAppLock(
    enabled: appLockEnabled,
    timeoutSeconds: appLockTimeoutSeconds,
  );
  final langIdx = prefs.getInt('hybrid_app_language') ?? 0;
  final modeIdx = prefs.getInt('hybrid_remote_conversion_mode') ?? 0;
  final shouldPrewarmOpenCc = (modeIdx == 1) || (modeIdx == 0 && langIdx == 0);
  if (shouldPrewarmOpenCc) {
    await Future.wait([
      AppProxyManager.instance.loadFromPrefs(),
      OpenCcManager.instance.ensureInitialized(),
    ]);
  } else {
    await AppProxyManager.instance.loadFromPrefs();
  }
  // 异步预热磁盘媒体缓存索引，不阻塞首帧渲染
  unawaited(MediaDiskCache.instance.ensureInitialized());
  runApp(
    ProviderScope(
      child: JmlisApp(
        initialAppLockEnabled: appLockEnabled,
        initialAppLockTimeoutSeconds: appLockTimeoutSeconds,
      ),
    ),
  );
}

class JmlisApp extends ConsumerWidget {
  final bool initialAppLockEnabled;
  final int initialAppLockTimeoutSeconds;

  const JmlisApp({
    super.key,
    this.initialAppLockEnabled = false,
    this.initialAppLockTimeoutSeconds = 60,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(hybridControllerProvider.select((s) => s.settings.themeMode));
    final platformDark = WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark;
    final dark = switch (themeMode) {
      AppThemeMode.dark => true,
      AppThemeMode.light => false,
      AppThemeMode.system => platformDark,
    };
    return CupertinoApp(
      title: 'JMlis',
      debugShowCheckedModeBanner: false,
      theme: CupertinoThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        primaryColor: dark ? LiquidTokens.darkIce : LiquidTokens.lightScene,
        scaffoldBackgroundColor: dark ? LiquidTokens.darkCanvas : LiquidTokens.lightPaper,
        barBackgroundColor: dark
            ? const Color(0xCC111D25)
            : const Color(0xCCE4EFEB),
      ),
      builder: (context, child) => AppLockGate(
        initialEnabled: initialAppLockEnabled,
        initialTimeoutSeconds: initialAppLockTimeoutSeconds,
        child: child ?? const SizedBox.shrink(),
      ),
      home: const _RootTabScaffold(),
    );
  }
}

class _RootTabScaffold extends ConsumerStatefulWidget {
  const _RootTabScaffold();

  @override
  ConsumerState<_RootTabScaffold> createState() => _RootTabScaffoldState();
}

class _RootTabScaffoldState extends ConsumerState<_RootTabScaffold> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _checkStartupUpdate();
  }

  Future<void> _checkStartupUpdate() async {
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (!mounted) return;
    final release = await ref
        .read(hybridControllerProvider.notifier)
        .checkForUpdates(silent: true);
    if (!mounted || release == null) return;
    await showAppUpdateSheet(
      context,
      release: release,
      onIgnoreVersion: (tag) =>
          ref.read(hybridControllerProvider.notifier).ignoreUpdateVersion(tag),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final tabs = [
      (icon: CupertinoIcons.sparkles, activeIcon: CupertinoIcons.sparkles, label: i18n.s.tabHome),
      (icon: CupertinoIcons.search, activeIcon: CupertinoIcons.search, label: i18n.s.tabExplore),
      (icon: CupertinoIcons.collections, activeIcon: CupertinoIcons.collections_solid, label: i18n.s.tabLibrary),
      (icon: CupertinoIcons.person_crop_circle, activeIcon: CupertinoIcons.person_crop_circle_fill, label: i18n.s.tabSettings),
    ];
    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: Stack(
        children: [
          for (int i = 0; i < 4; i++)
            TickerMode(
              enabled: i == _index,
              child: Offstage(
                offstage: i != _index,
                child: switch (i) {
                  0 => CupertinoTabView(
                      key: const ValueKey('tab_0'),
                      builder: (_) => HomeScreen(
                        onOpenExplore: () => setState(() => _index = 1),
                        onOpenSettings: () => setState(() => _index = 3),
                      ),
                    ),
                  1 => CupertinoTabView(
                      key: const ValueKey('tab_1'),
                      builder: (_) => const ExploreScreen(),
                    ),
                  2 => CupertinoTabView(
                      key: const ValueKey('tab_2'),
                      builder: (_) => const LibraryScreen(),
                    ),
                  _ => CupertinoTabView(
                      key: const ValueKey('tab_3'),
                      builder: (_) => const SettingsScreen(),
                    ),
                },
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: LiquidCapsuleNavBar(
              currentIndex: _index,
              items: tabs,
              onTap: (next) => setState(() => _index = next),
            ),
          ),
        ],
      ),
    );
  }
}
