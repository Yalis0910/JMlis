import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart' show DragToResizeArea, ResizeEdge;

import 'core/desktop/desktop_window_service.dart';
import 'core/desktop/desktop_window_state.dart';
import 'core/i18n/app_i18n.dart';
import 'core/network/app_proxy.dart';
import 'core/platform/platform_capabilities.dart';
import 'core/storage/media_disk_cache.dart';
import 'core/utils/opencc_converter.dart';
import 'data/repositories/hybrid_controller.dart';
import 'data/sources/comic_data_source.dart';
import 'plugins/offline/plugin_offline_downloader.dart';
import 'plugins/providers/plugin_controller.dart';
import 'presentation/creator/creators_screen.dart';
import 'presentation/explore/explore_screen.dart';
import 'presentation/home/home_screen.dart';
import 'presentation/library/library_screen.dart';
import 'presentation/novel/novel_list_screen.dart';
import 'presentation/plugins/plugin_hub_screen.dart';
import 'presentation/settings/settings_screen.dart';
import 'presentation/settings/update_sheet.dart';
import 'presentation/theme/liquid_glass_theme.dart';
import 'presentation/widgets/app_lock_gate.dart';
import 'presentation/widgets/comic_widgets.dart';
import 'presentation/widgets/desktop_nav_rail.dart';
import 'presentation/widgets/desktop_title_bar.dart';
import 'presentation/widgets/desktop_ui.dart';
import 'presentation/widgets/liquid_glass.dart';

class _NavStackObserver extends NavigatorObserver {
  final VoidCallback onChanged;
  _NavStackObserver(this.onChanged);

  void _notify() {
    WidgetsBinding.instance.addPostFrameCallback((_) => onChanged());
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _notify();

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _notify();

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _notify();

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _notify();
}

class _QuickSearchIntent extends Intent {
  const _QuickSearchIntent();
}

class _SwitchTabIntent extends Intent {
  final int index;
  const _SwitchTabIntent(this.index);
}

class _PopRouteIntent extends Intent {
  const _PopRouteIntent();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (isDesktopPlatform) {
    PaintingBinding.instance.imageCache.maximumSize = 400;
    PaintingBinding.instance.imageCache.maximumSizeBytes = 256 << 20;
    await DesktopWindowService.instance.ensureInitialized();
  } else {
    PaintingBinding.instance.imageCache.maximumSize = 300;
    PaintingBinding.instance.imageCache.maximumSizeBytes = 150 << 20;
  }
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

final _rootTabIndexProvider = StateProvider<int>((ref) => 0);

class JmlisApp extends ConsumerStatefulWidget {
  final bool initialAppLockEnabled;
  final int initialAppLockTimeoutSeconds;

  const JmlisApp({
    super.key,
    this.initialAppLockEnabled = false,
    this.initialAppLockTimeoutSeconds = 60,
  });

  @override
  ConsumerState<JmlisApp> createState() => _JmlisAppState();
}

class _JmlisAppState extends ConsumerState<JmlisApp> {
  final GlobalKey<NavigatorState> _rootNavigatorKey =
      GlobalKey<NavigatorState>(debugLabel: 'root_nav');
  final List<GlobalKey<NavigatorState>> _tabNavKeys = List.generate(
    7,
    (i) => GlobalKey<NavigatorState>(debugLabel: 'tab_nav_$i'),
  );
  final ValueNotifier<int> _navRevision = ValueNotifier<int>(0);
  late final _NavStackObserver _rootNavObserver = _NavStackObserver(_bumpNavRevision);
  late final List<_NavStackObserver> _tabNavObservers = List.generate(
    7,
    (_) => _NavStackObserver(_bumpNavRevision),
  );

  void _bumpNavRevision() {
    if (!mounted) return;
    _navRevision.value++;
  }

  @override
  void initState() {
    super.initState();
    if (isDesktopPlatform) {
      DesktopWindowService.instance.onToggleCoverPrivacy = _toggleCoverPrivacy;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pluginCtrl = ref.read(pluginControllerProvider.notifier);
      ref.read(hybridControllerProvider.notifier).attachPluginDownloadDelegate(
            PluginOfflineDownloader(pluginCtrl),
          );
      unawaited(pluginCtrl.ensureInitialized());
    });
  }

  @override
  void dispose() {
    _navRevision.dispose();
    if (isDesktopPlatform &&
        identical(DesktopWindowService.instance.onToggleCoverPrivacy, _toggleCoverPrivacy)) {
      DesktopWindowService.instance.onToggleCoverPrivacy = null;
    }
    super.dispose();
  }

  bool _canPopCurrent() {
    final rootNav = _rootNavigatorKey.currentState;
    if (rootNav != null && rootNav.canPop()) return true;
    final idx = ref.read(_rootTabIndexProvider).clamp(0, _tabNavKeys.length - 1);
    final tabNav = _tabNavKeys[idx].currentState;
    return tabNav != null && tabNav.canPop();
  }

  void _toggleCoverPrivacy() {
    if (!mounted) return;
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final cur = ref.read(hybridControllerProvider).settings;
    final next = cur.coverPrivacyMode == CoverPrivacyMode.show
        ? CoverPrivacyMode.hide
        : CoverPrivacyMode.show;
    unawaited(ctrl.updateSettings(cur.copyWith(coverPrivacyMode: next)));
  }

  void _triggerQuickSearch() {
    if (!mounted) return;
    _rootNavigatorKey.currentState?.popUntil((r) => r.isFirst);
    ref.read(_rootTabIndexProvider.notifier).state = 1;
    _tabNavKeys[1].currentState?.popUntil((r) => r.isFirst);
    ref.read(exploreSearchFocusTriggerProvider.notifier).state++;
    _bumpNavRevision();
  }

  void _switchTab(int index) {
    if (!mounted) return;
    final safeIdx = index.clamp(0, _tabNavKeys.length - 1);
    _rootNavigatorKey.currentState?.popUntil((r) => r.isFirst);
    ref.read(_rootTabIndexProvider.notifier).state = safeIdx;
    _bumpNavRevision();
  }

  void _handlePopRoute() {
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus != null &&
        primaryFocus.context?.findAncestorWidgetOfExactType<EditableText>() != null) {
      primaryFocus.unfocus();
      return;
    }
    if (isDesktopPlatform && DesktopWindowService.instance.fullScreenNotifier.value) {
      unawaited(DesktopWindowService.instance.exitFullScreenIfNeeded());
      return;
    }
    final rootNav = _rootNavigatorKey.currentState;
    if (rootNav != null && rootNav.canPop()) {
      unawaited(rootNav.maybePop());
      return;
    }
    final idx = ref.read(_rootTabIndexProvider).clamp(0, _tabNavKeys.length - 1);
    final tabNav = _tabNavKeys[idx].currentState;
    if (tabNav != null && tabNav.canPop()) {
      unawaited(tabNav.maybePop());
    }
  }

  Locale _localeForLanguage(AppLanguage lang) => switch (lang) {
        AppLanguage.zhHans => const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
        AppLanguage.zhHant => const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'TW'),
        AppLanguage.en => const Locale('en', 'US'),
      };

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(hybridControllerProvider.select((s) => s.settings.themeMode));
    final appLanguage = ref.watch(hybridControllerProvider.select((s) => s.settings.language));
    final platformDark = WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark;
    final dark = switch (themeMode) {
      AppThemeMode.dark => true,
      AppThemeMode.light => false,
      AppThemeMode.system => platformDark,
    };
    if (isDesktopPlatform) {
      DesktopWindowService.instance.syncThemeBackground(dark);
    }
    final appLocale = _localeForLanguage(appLanguage);
    final shortcuts = <ShortcutActivator, Intent>{
      const SingleActivator(LogicalKeyboardKey.keyK, control: true): const _QuickSearchIntent(),
      if (isMacOSPlatform)
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): const _QuickSearchIntent(),
      const SingleActivator(LogicalKeyboardKey.digit1, control: true): const _SwitchTabIntent(0),
      const SingleActivator(LogicalKeyboardKey.digit2, control: true): const _SwitchTabIntent(1),
      const SingleActivator(LogicalKeyboardKey.digit3, control: true): const _SwitchTabIntent(2),
      const SingleActivator(LogicalKeyboardKey.digit4, control: true): const _SwitchTabIntent(3),
      const SingleActivator(LogicalKeyboardKey.digit5, control: true): const _SwitchTabIntent(4),
      const SingleActivator(LogicalKeyboardKey.digit6, control: true): const _SwitchTabIntent(5),
      const SingleActivator(LogicalKeyboardKey.digit7, control: true): const _SwitchTabIntent(6),
      const SingleActivator(LogicalKeyboardKey.escape): const _PopRouteIntent(),
    };
    return CupertinoApp(
      navigatorKey: _rootNavigatorKey,
      navigatorObservers: [_rootNavObserver],
      title: 'JMlis',
      debugShowCheckedModeBanner: false,
      locale: appLocale,
      localizationsDelegates: const [
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        DefaultCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'TW'),
        Locale('en', 'US'),
      ],
      scrollBehavior: const JmlisScrollBehavior(),
      theme: CupertinoThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        primaryColor: dark ? LiquidTokens.darkIce : LiquidTokens.lightScene,
        scaffoldBackgroundColor: dark
            ? (isDesktopPlatform ? LiquidTokens.darkCanvasDesktop : LiquidTokens.darkCanvas)
            : (isDesktopPlatform ? LiquidTokens.lightCanvasDesktop : LiquidTokens.lightPaper),
        barBackgroundColor: dark
            ? const Color(0xCC101A20)
            : const Color(0xCCE8ECE7),
        textTheme: LiquidTokens.buildTextTheme(dark: dark),
      ),
      builder: (context, child) {
        Widget appChild = AppLockGate(
          initialEnabled: widget.initialAppLockEnabled,
          initialTimeoutSeconds: widget.initialAppLockTimeoutSeconds,
          child: child ?? const SizedBox.shrink(),
        );
        if (isDesktopPlatform) {
          appChild = _DesktopAppChrome(
            onOpenSearch: _triggerQuickSearch,
            navRevision: _navRevision,
            canGoBack: _canPopCurrent,
            onBack: _handlePopRoute,
            child: appChild,
          );
        }
        return DefaultTextStyle.merge(
          style: TextStyle(
            fontFamily: LiquidTokens.primaryFontFamily,
            fontFamilyFallback: LiquidTokens.fontFamilyFallback,
            decoration: TextDecoration.none,
          ),
          child: Shortcuts(
            shortcuts: shortcuts,
            child: Actions(
              actions: <Type, Action<Intent>>{
                _QuickSearchIntent: CallbackAction<_QuickSearchIntent>(
                  onInvoke: (_) {
                    _triggerQuickSearch();
                    return null;
                  },
                ),
                _SwitchTabIntent: CallbackAction<_SwitchTabIntent>(
                  onInvoke: (intent) {
                    _switchTab(intent.index);
                    return null;
                  },
                ),
                _PopRouteIntent: CallbackAction<_PopRouteIntent>(
                  onInvoke: (_) {
                    _handlePopRoute();
                    return null;
                  },
                ),
              },
              child: appChild,
            ),
          ),
        );
      },
      home: _RootTabScaffold(
        tabNavKeys: _tabNavKeys,
        tabNavObservers: _tabNavObservers,
        onTabChanged: _bumpNavRevision,
      ),
    );
  }
}

class _DesktopAppChrome extends ConsumerWidget {
  final VoidCallback onOpenSearch;
  final ValueNotifier<int> navRevision;
  final bool Function() canGoBack;
  final VoidCallback onBack;
  final Widget child;

  const _DesktopAppChrome({
    required this.onOpenSearch,
    required this.navRevision,
    required this.canGoBack,
    required this.onBack,
    required this.child,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final i18n = ref.watch(appI18nProvider);
    DesktopWindowService.instance.updateTrayLabels(
      showHide: i18n.s.desktopTrayShowHide,
      alwaysOnTop: i18n.s.desktopAlwaysOnTopTitle,
      togglePrivacy: i18n.s.desktopPrivacyTip,
      quit: i18n.s.desktopTrayQuit,
    );

    return ListenableBuilder(
      listenable: Listenable.merge([
        DesktopWindowService.instance.maximizedNotifier,
        DesktopWindowService.instance.fullScreenNotifier,
        navRevision,
      ]),
      builder: (context, _) {
        final isMax = DesktopWindowService.instance.maximizedNotifier.value;
        final isFull = DesktopWindowService.instance.fullScreenNotifier.value;
        final isFilling = isMax || isFull;

        final chrome = Column(
          children: [
            if (!isFull)
              RepaintBoundary(
                child: DesktopTitleBar(
                  onOpenSearch: onOpenSearch,
                  canGoBack: canGoBack(),
                  onBack: onBack,
                ),
              ),
            Expanded(child: RepaintBoundary(child: child)),
          ],
        );

        if (isMacOSPlatform) return chrome;

        return DragToResizeArea(
          resizeEdgeSize: 5,
          enableResizeEdges: isFilling
              ? const []
              : (isWindowsPlatform
                  ? const [
                      ResizeEdge.topLeft,
                      ResizeEdge.top,
                      ResizeEdge.topRight,
                    ]
                  : null),
          child: chrome,
        );
      },
    );
  }
}

class _RootTabScaffold extends ConsumerStatefulWidget {
  final List<GlobalKey<NavigatorState>> tabNavKeys;
  final List<NavigatorObserver> tabNavObservers;
  final VoidCallback onTabChanged;

  const _RootTabScaffold({
    required this.tabNavKeys,
    required this.tabNavObservers,
    required this.onTabChanged,
  });

  @override
  ConsumerState<_RootTabScaffold> createState() => _RootTabScaffoldState();
}

class _RootTabScaffoldState extends ConsumerState<_RootTabScaffold> {
  final GlobalKey _tabStackKey = GlobalKey(debugLabel: 'root_tab_stack');
  final Set<int> _mountedTabs = <int>{0};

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
    final currentIndex = ref.watch(_rootTabIndexProvider);
    final account = ref.watch(hybridControllerProvider.select((s) => s.account));
    final hasUpdate = ref.watch(
      hybridControllerProvider.select((s) => s.latestRelease?.hasUpdate == true),
    );

    final primaryTabs = [
      (icon: CupertinoIcons.sparkles, activeIcon: CupertinoIcons.sparkles, label: i18n.s.tabHome),
      (icon: CupertinoIcons.search, activeIcon: CupertinoIcons.search, label: i18n.s.tabExplore),
      (icon: CupertinoIcons.collections, activeIcon: CupertinoIcons.collections_solid, label: i18n.s.tabLibrary),
    ];
    final settingsItem = (
      icon: CupertinoIcons.settings,
      activeIcon: CupertinoIcons.settings_solid,
      label: i18n.s.tabSettings,
    );
    final mobileTabs = [
      ...primaryTabs,
      (icon: CupertinoIcons.person_crop_circle, activeIcon: CupertinoIcons.person_crop_circle_fill, label: i18n.s.tabSettings),
    ];
    final zoneItems = [
      (
        tabIndex: 4,
        shortcut: 'Ctrl+5',
        item: (
          icon: CupertinoIcons.book,
          activeIcon: CupertinoIcons.book_fill,
          label: i18n.s.novelsTitle,
        ),
      ),
      (
        tabIndex: 5,
        shortcut: 'Ctrl+6',
        item: (
          icon: CupertinoIcons.person_2,
          activeIcon: CupertinoIcons.person_2_fill,
          label: i18n.s.creatorsTitle,
        ),
      ),
      (
        tabIndex: 6,
        shortcut: 'Ctrl+7',
        item: (
          icon: CupertinoIcons.cube_box,
          activeIcon: CupertinoIcons.cube_box_fill,
          label: '插件',
        ),
      ),
    ];

    void setTabIndex(int next) {
      ref.read(_rootTabIndexProvider.notifier).state = next;
      widget.onTabChanged();
    }

    final safeIndex = currentIndex.clamp(0, 6);
    _mountedTabs.add(safeIndex);

    final tabStack = KeyedSubtree(
      key: _tabStackKey,
      child: Stack(
        children: [
          for (int i = 0; i < 7; i++)
            if (_mountedTabs.contains(i))
              TickerMode(
                enabled: i == safeIndex,
                child: Offstage(
                  offstage: i != safeIndex,
                  child: RepaintBoundary(
                    child: switch (i) {
                      0 => CupertinoTabView(
                          key: const ValueKey('tab_0'),
                          navigatorKey: widget.tabNavKeys[0],
                          navigatorObservers: [widget.tabNavObservers[0]],
                          builder: (_) => HomeScreen(
                            onOpenExplore: () => setTabIndex(1),
                            onOpenSettings: () => setTabIndex(3),
                          ),
                        ),
                      1 => CupertinoTabView(
                          key: const ValueKey('tab_1'),
                          navigatorKey: widget.tabNavKeys[1],
                          navigatorObservers: [widget.tabNavObservers[1]],
                          builder: (_) => const ExploreScreen(),
                        ),
                      2 => CupertinoTabView(
                          key: const ValueKey('tab_2'),
                          navigatorKey: widget.tabNavKeys[2],
                          navigatorObservers: [widget.tabNavObservers[2]],
                          builder: (_) => const LibraryScreen(),
                        ),
                      3 => CupertinoTabView(
                          key: const ValueKey('tab_3'),
                          navigatorKey: widget.tabNavKeys[3],
                          navigatorObservers: [widget.tabNavObservers[3]],
                          builder: (_) => const SettingsScreen(),
                        ),
                      4 => CupertinoTabView(
                          key: const ValueKey('tab_4'),
                          navigatorKey: widget.tabNavKeys[4],
                          navigatorObservers: [widget.tabNavObservers[4]],
                          builder: (_) => const NovelListScreen(),
                        ),
                      5 => CupertinoTabView(
                          key: const ValueKey('tab_5'),
                          navigatorKey: widget.tabNavKeys[5],
                          navigatorObservers: [widget.tabNavObservers[5]],
                          builder: (_) => const CreatorsScreen(),
                        ),
                      _ => CupertinoTabView(
                          key: const ValueKey('tab_6'),
                          navigatorKey: widget.tabNavKeys[6],
                          navigatorObservers: [widget.tabNavObservers[6]],
                          builder: (_) => const PluginHubScreen(),
                        ),
                    },
                  ),
                ),
              ),
        ],
      ),
    );

    final avatarInitial = account.isLoggedIn && account.username.isNotEmpty
        ? account.username.substring(0, 1).toUpperCase()
        : '';

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: LayoutBuilder(
        builder: (ctx, constraints) {
          final useRail = constraints.maxWidth >= kDesktopWideBreakpoint;
          if (useRail) {
            return Row(
              children: [
                RepaintBoundary(
                  child: DesktopNavRail(
                    currentIndex: safeIndex,
                    items: primaryTabs,
                    zoneItems: zoneItems,
                    settingsItem: settingsItem,
                    settingsIndex: 3,
                    settingsHasDot: hasUpdate,
                    viewportWidth: constraints.maxWidth,
                    onTap: setTabIndex,
                    accountCard: _RailAccountCard(
                      isLoggedIn: account.isLoggedIn,
                      username: account.username,
                      level: account.level > 0 ? '${account.level}' : '',
                      avatarInitial: avatarInitial,
                      loginLabel: i18n.s.login,
                      onTap: () {
                        if (account.isLoggedIn) {
                          setTabIndex(3);
                        } else {
                          showAccountLoginSheet(ctx, ref);
                        }
                      },
                    ),
                    compactAccountButton: _RailCompactAvatar(
                      isLoggedIn: account.isLoggedIn,
                      avatarInitial: avatarInitial,
                      onTap: () {
                        if (account.isLoggedIn) {
                          setTabIndex(3);
                        } else {
                          showAccountLoginSheet(ctx, ref);
                        }
                      },
                    ),
                  ),
                ),
                Expanded(child: tabStack),
              ],
            );
          }
          if (safeIndex > 3) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              if (ref.read(_rootTabIndexProvider) > 3) {
                setTabIndex(1);
              }
            });
          }
          final mobileIdx = safeIndex > 3 ? 1 : safeIndex;
          return Stack(
            children: [
              Positioned.fill(child: tabStack),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LiquidCapsuleNavBar(
                  currentIndex: mobileIdx,
                  items: mobileTabs,
                  onTap: setTabIndex,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RailAccountCard extends StatefulWidget {
  final bool isLoggedIn;
  final String username;
  final String level;
  final String avatarInitial;
  final String loginLabel;
  final VoidCallback onTap;

  const _RailAccountCard({
    required this.isLoggedIn,
    required this.username,
    required this.level,
    required this.avatarInitial,
    required this.loginLabel,
    required this.onTap,
  });

  @override
  State<_RailAccountCard> createState() => _RailAccountCardState();
}

class _RailAccountCardState extends State<_RailAccountCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: _hover ? LiquidTokens.hover(context) : LiquidTokens.solid(context),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: LiquidTokens.separator(context),
              width: 0.8,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: widget.isLoggedIn
                      ? LiquidTokens.scene(context)
                      : LiquidTokens.elevated(context),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: widget.isLoggedIn
                    ? Text(
                        widget.avatarInitial,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: CupertinoColors.white,
                        ),
                      )
                    : Icon(
                        CupertinoIcons.person,
                        size: 14,
                        color: LiquidTokens.muted(context),
                      ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.isLoggedIn ? widget.username : widget.loginLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: LiquidTokens.ink(context),
                      ),
                    ),
                    if (widget.isLoggedIn && widget.level.isNotEmpty)
                      Text(
                        'Lv.${widget.level}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: LiquidTokens.muted(context),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RailCompactAvatar extends StatelessWidget {
  final bool isLoggedIn;
  final String avatarInitial;
  final VoidCallback onTap;

  const _RailCompactAvatar({
    required this.isLoggedIn,
    required this.avatarInitial,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: isLoggedIn ? LiquidTokens.scene(context) : LiquidTokens.elevated(context),
            shape: BoxShape.circle,
            border: Border.all(color: LiquidTokens.separator(context), width: 0.8),
          ),
          alignment: Alignment.center,
          child: isLoggedIn
              ? Text(
                  avatarInitial,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: CupertinoColors.white,
                  ),
                )
              : Icon(CupertinoIcons.person, size: 15, color: LiquidTokens.muted(context)),
        ),
      ),
    );
  }
}
