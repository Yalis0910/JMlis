import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/desktop/desktop_lan_server.dart';
import 'package:jmlis/core/network/app_updater.dart';
import 'package:jmlis/core/platform/platform_capabilities.dart';
import 'package:jmlis/data/repositories/hybrid_controller.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';
import 'package:jmlis/presentation/settings/settings_screen.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
import 'package:jmlis/presentation/widgets/comic_widgets.dart';
import 'package:jmlis/presentation/widgets/desktop_nav_rail.dart';
import 'package:jmlis/presentation/widgets/desktop_title_bar.dart';
import 'package:jmlis/presentation/widgets/desktop_ui.dart';
import 'package:jmlis/presentation/widgets/qr_code_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubHybridController extends HybridController {
  _StubHybridController(HybridState initial) {
    state = initial;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('LiquidTokens.buildTextTheme defines platform-consistent typography', () {
    final light = LiquidTokens.buildTextTheme(dark: false);
    final dark = LiquidTokens.buildTextTheme(dark: true);

    if (isWindowsPlatform) {
      expect(light.textStyle.fontFamily, 'Microsoft YaHei UI');
      expect(light.navTitleTextStyle.fontFamily, 'Microsoft YaHei UI');
      expect(light.navLargeTitleTextStyle.fontFamily, 'Microsoft YaHei UI');
      expect(dark.textStyle.fontFamily, 'Microsoft YaHei UI');
      expect(light.textStyle.fontFamilyFallback, contains('Microsoft YaHei'));
    }
    expect(light.textStyle.color, LiquidTokens.lightInk);
    expect(dark.textStyle.color, LiquidTokens.darkInk);
  });

  testWidgets('DesktopTitleBar renders without overflow across narrow and wide widths', (tester) async {
    for (final sz in [
      const Size(360, 640),
      const Size(420, 640),
      const Size(480, 640),
      const Size(540, 640),
      const Size(560, 640),
      const Size(640, 640),
      const Size(680, 700),
      const Size(720, 700),
      const Size(760, 700),
      const Size(840, 700),
      const Size(900, 700),
      const Size(1280, 800),
    ]) {
      tester.view.physicalSize = sz;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(sz),
          child: CupertinoApp(
            theme: CupertinoThemeData(
              textTheme: LiquidTokens.buildTextTheme(dark: false),
            ),
            home: CupertinoPageScaffold(
              child: Column(
                children: [
                  DesktopTitleBar(
                    onOpenSearch: () {},
                    canGoBack: true,
                    onBack: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'Overflow in DesktopTitleBar at $sz');
      if (sz.width >= 420) {
        expect(find.text('JMlis'), findsOneWidget);
      }
      expect(find.byIcon(CupertinoIcons.eye), findsOneWidget, reason: 'Privacy toggle missing at $sz');
      expect(find.byIcon(CupertinoIcons.pin), findsOneWidget, reason: 'Always-on-top pin missing at $sz');
    }
  });

  testWidgets('DesktopTitleBar privacy toggle works at minimum width', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith(
            (ref) => _StubHybridController(
              const HybridState(
                settings: HybridSettings(),
                activeMode: ActiveMode.directJm,
              ),
            ),
          ),
        ],
        child: CupertinoApp(
          theme: CupertinoThemeData(
            textTheme: LiquidTokens.buildTextTheme(dark: false),
          ),
          home: CupertinoPageScaffold(
            child: Column(
              children: [
                DesktopTitleBar(
                  onOpenSearch: () {},
                  canGoBack: true,
                  onBack: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byIcon(CupertinoIcons.eye), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.pin), findsOneWidget);

    await tester.tap(find.byIcon(CupertinoIcons.eye));
    await tester.pumpAndSettle();
    expect(find.byIcon(CupertinoIcons.eye_slash_fill), findsOneWidget);

    await tester.tap(find.byIcon(CupertinoIcons.eye_slash_fill));
    await tester.pumpAndSettle();
    expect(find.byIcon(CupertinoIcons.eye), findsOneWidget);
  });

  testWidgets('DesktopTitleBar handles long status chip without overflow across widths', (tester) async {
    for (final w in [360.0, 540.0, 640.0, 680.0, 760.0, 840.0]) {
      final sz = Size(w, 640);
      tester.view.physicalSize = sz;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey('long_status_$w'),
          overrides: [
            hybridControllerProvider.overrideWith(
              (ref) => _StubHybridController(
                const HybridState(
                  settings: HybridSettings(),
                  activeMode: ActiveMode.directJm,
                  desktopLanHost: DesktopLanHostStatus(
                    running: true,
                    port: 8800,
                    lanUrls: ['http://192.168.1.42:8800'],
                    pairingUri: 'jmlis://connect?url=http%3A%2F%2F192.168.1.42%3A8800',
                  ),
                ),
              ),
            ),
          ],
          child: CupertinoApp(
            theme: CupertinoThemeData(
              textTheme: LiquidTokens.buildTextTheme(dark: false),
            ),
            home: CupertinoPageScaffold(
              child: Column(
                children: [
                  DesktopTitleBar(
                    onOpenSearch: () {},
                    canGoBack: true,
                    onBack: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'Overflow in DesktopTitleBar with long status chip at $sz');
      expect(find.byIcon(CupertinoIcons.eye), findsOneWidget, reason: 'Privacy toggle missing at $sz');
      expect(find.byIcon(CupertinoIcons.pin), findsOneWidget, reason: 'Always-on-top pin missing at $sz');
    }
  });

  testWidgets('DesktopNavRail hides shortcut badges and animates without overflow', (tester) async {
    final primary = [
      (icon: CupertinoIcons.sparkles, activeIcon: CupertinoIcons.sparkles, label: '探索'),
      (icon: CupertinoIcons.search, activeIcon: CupertinoIcons.search, label: '排行'),
      (icon: CupertinoIcons.collections, activeIcon: CupertinoIcons.collections_solid, label: '书架'),
    ];
    final zones = [
      (
        tabIndex: 4,
        shortcut: 'Ctrl+5',
        item: (icon: CupertinoIcons.book, activeIcon: CupertinoIcons.book_fill, label: '轻小说'),
      ),
      (
        tabIndex: 5,
        shortcut: 'Ctrl+6',
        item: (icon: CupertinoIcons.person_2, activeIcon: CupertinoIcons.person_2_fill, label: '创作者'),
      ),
    ];
    final settings = (
      icon: CupertinoIcons.settings,
      activeIcon: CupertinoIcons.settings_solid,
      label: '设置',
    );

    for (final w in [1280.0, 900.0]) {
      tester.view.physicalSize = Size(w, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        CupertinoApp(
          home: CupertinoPageScaffold(
            child: Row(
              children: [
                DesktopNavRail(
                  currentIndex: 0,
                  items: primary,
                  zoneItems: zones,
                  settingsItem: settings,
                  settingsHasDot: true,
                  viewportWidth: w,
                  onTap: (_) {},
                  accountCard: const Text('User'),
                  compactAccountButton: const Text('U'),
                ),
                const Expanded(child: SizedBox()),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'Overflow in DesktopNavRail at width $w');
      expect(find.text('Ctrl+1'), findsNothing);
      expect(find.text('Ctrl+4'), findsNothing);
      expect(find.text('Ctrl+5'), findsNothing);
      expect(find.text('Ctrl+6'), findsNothing);
      if (w >= 1120) {
        expect(find.text('轻小说'), findsOneWidget);
        expect(find.text('创作者'), findsOneWidget);
      }

      // Toggle expand/collapse and verify every intermediate animation frame is overflow-free
      final toggleIcon = w >= 1120 ? CupertinoIcons.sidebar_left : CupertinoIcons.sidebar_right;
      await tester.tap(find.byIcon(toggleIcon));
      for (final ms in [20, 40, 50, 50, 80]) {
        await tester.pump(Duration(milliseconds: ms));
        expect(
          tester.takeException(),
          isNull,
          reason: 'Overflow during DesktopNavRail animation (+${ms}ms) at width $w',
        );
      }
    }
  });

  testWidgets('SettingsScreen adapts cleanly at narrow inner, medium, and wide desktop widths', (tester) async {
    for (final sz in [const Size(840, 700), const Size(1000, 750), const Size(1280, 800)]) {
      tester.view.physicalSize = sz;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(sz),
          child: CupertinoApp(
            theme: CupertinoThemeData(
              textTheme: LiquidTokens.buildTextTheme(dark: false),
            ),
            home: sz.width == 840
                ? const Row(
                    children: [
                      SizedBox(width: 216),
                      Expanded(child: SettingsScreen()),
                    ],
                  )
                : const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'Overflow in SettingsScreen at $sz');
    }

    // Switch through desktop preference categories at 1280x800
    for (final label in ['外观与阅读', '黑名单与标签', '局域网', '代理']) {
      await tester.tap(find.text(label).first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'Overflow in Settings tab $label');
    }
    expect(find.text('JMlis v$kAppVersion'), findsOneWidget);
  });

  testWidgets('showAccountLoginSheet opens cleanly under zh_Hans_CN locale', (tester) async {
    for (final sz in [const Size(1280, 800), const Size(400, 700)]) {
      tester.view.physicalSize = sz;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(sz),
          child: CupertinoApp(
            locale: const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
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
            theme: CupertinoThemeData(
              textTheme: LiquidTokens.buildTextTheme(dark: false),
            ),
            home: CupertinoPageScaffold(
              child: Consumer(
                builder: (ctx, ref, _) => Center(
                  child: CupertinoButton(
                    onPressed: () => showAccountLoginSheet(ctx, ref),
                    child: const Text('OPEN_LOGIN'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('OPEN_LOGIN'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'Login sheet crashed at $sz');
      expect(find.byType(CupertinoTextField), findsNWidgets(2));
      await tester.enterText(find.byType(CupertinoTextField).first, 'demo_user');
      await tester.pump();
      expect(find.text('demo_user'), findsOneWidget);
    }
  });

  testWidgets('DesktopHoverButton onDarkScene ghost renders white ink in light mode', (tester) async {
    await tester.pumpWidget(
      CupertinoApp(
        theme: CupertinoThemeData(
          brightness: Brightness.light,
          textTheme: LiquidTokens.buildTextTheme(dark: false),
        ),
        home: CupertinoPageScaffold(
          child: Center(
            child: DesktopHoverButton(
              label: '重新加载',
              variant: DesktopButtonVariant.ghost,
              onDarkScene: true,
              onTap: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final textWidget = tester.widget<Text>(find.text('重新加载'));
    expect(textWidget.style?.color, CupertinoColors.white);
  });

  testWidgets('DesktopHorizontalShelf and DesktopPageHeader render cleanly', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      CupertinoApp(
        home: CupertinoPageScaffold(
          child: CustomScrollView(
            slivers: [
              DesktopPageHeader(
                title: '排行与分类',
                showBack: true,
                actions: [
                  DesktopHoverButton(
                    label: '刷新',
                    icon: CupertinoIcons.refresh,
                    onTap: () {},
                  ),
                ],
              ),
              SliverToBoxAdapter(
                child: DesktopHorizontalShelf(
                  title: '热门推荐',
                  itemCount: 8,
                  height: 120,
                  moreLabel: '查看更多',
                  onMore: () {},
                  itemBuilder: (ctx, idx) => Container(
                    width: 140,
                    color: LiquidTokens.solid(ctx),
                    alignment: Alignment.center,
                    child: Text('Item $idx'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('排行与分类'), findsOneWidget);
    expect(find.text('热门推荐'), findsOneWidget);
  });

  testWidgets('QrCodeView renders pairing URI cleanly', (tester) async {
    await tester.pumpWidget(
      const CupertinoApp(
        home: CupertinoPageScaffold(
          child: Center(
            child: QrCodeView(
              data: 'jmlis://connect?url=http://192.168.1.2:8800',
              size: 164,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(QrCodeView), findsOneWidget);
  });

  testWidgets('DesktopTitleBar shows disconnected LAN badge when connectedServerUrl is null', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith(
            (ref) => _StubHybridController(
              const HybridState(
                settings: HybridSettings(preference: ConnectionPreference.lanOnly),
                activeMode: ActiveMode.lanServer,
                connectedServerUrl: null,
              ),
            ),
          ),
        ],
        child: CupertinoApp(
          theme: CupertinoThemeData(
            textTheme: LiquidTokens.buildTextTheme(dark: false),
          ),
          home: CupertinoPageScaffold(
            child: Column(
              children: [
                DesktopTitleBar(onOpenSearch: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('局域网未连通'), findsOneWidget);
    expect(find.text('已连局域网'), findsNothing);
  });

  testWidgets('DesktopTitleBar shows sharing badge when desktopLanHost is running', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith(
            (ref) => _StubHybridController(
              const HybridState(
                settings: HybridSettings(),
                activeMode: ActiveMode.directJm,
                desktopLanHost: DesktopLanHostStatus(
                  running: true,
                  port: 8800,
                  lanUrls: ['http://192.168.1.42:8800'],
                  pairingUri: 'jmlis://connect?url=http%3A%2F%2F192.168.1.42%3A8800',
                ),
              ),
            ),
          ),
        ],
        child: CupertinoApp(
          theme: CupertinoThemeData(
            textTheme: LiquidTokens.buildTextTheme(dark: false),
          ),
          home: CupertinoPageScaffold(
            child: Column(
              children: [
                DesktopTitleBar(onOpenSearch: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('局域网共享中 :8800'), findsOneWidget);
  });

  testWidgets('DesktopTitleBar shows PC sync badge when lanSyncOnly is true', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith(
            (ref) => _StubHybridController(
              const HybridState(
                settings: HybridSettings(),
                activeMode: ActiveMode.directJm,
                connectedServerUrl: 'http://192.168.1.42:8800',
                lanSyncOnly: true,
                lanLatencyMs: 12,
              ),
            ),
          ),
        ],
        child: CupertinoApp(
          theme: CupertinoThemeData(
            textTheme: LiquidTokens.buildTextTheme(dark: false),
          ),
          home: CupertinoPageScaffold(
            child: Column(
              children: [
                DesktopTitleBar(onOpenSearch: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('电脑 · 12ms'), findsOneWidget);
  });

  testWidgets('SettingsScreen LAN tab renders desktop built-in LAN host card cleanly', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        child: CupertinoApp(
          theme: CupertinoThemeData(
            textTheme: LiquidTokens.buildTextTheme(dark: false),
          ),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('局域网').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    if (isDesktopPlatform) {
      expect(find.text('本机局域网共享（手机扫码直连电脑）'), findsOneWidget);
      expect(find.text('开启本机局域网服务'), findsAtLeastNWidgets(1));
      expect(find.text('连接外部局域网服务端（NAS / 独立服务端）'), findsOneWidget);
      expect(find.byType(CupertinoSwitch), findsOneWidget);
    }
  });

  testWidgets('SettingsScreen Appearance tab renders desktop storage card cleanly', (tester) async {
    final sampleDir = isWindowsPlatform ? r'D:\JMlis\offline' : '/tmp/jmlis/offline';
    SharedPreferences.setMockInitialValues({
      'hybrid_offline_download_dir': sampleDir,
    });
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        child: CupertinoApp(
          theme: CupertinoThemeData(
            textTheme: LiquidTokens.buildTextTheme(dark: false),
          ),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('外观与阅读').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    if (isDesktopPlatform) {
      expect(find.text('下载与存储'), findsOneWidget);
      expect(find.text('漫画离线下载目录'), findsOneWidget);
      expect(find.text(sampleDir), findsOneWidget);
      expect(find.text('自定义'), findsOneWidget);
      expect(find.text('更改目录'), findsOneWidget);
      expect(find.text('打开目录'), findsOneWidget);
      expect(find.text('恢复默认'), findsOneWidget);
      expect(find.text('隐藏封面样式'), findsOneWidget);
      expect(find.text('选择图片'), findsOneWidget);
    }
  });

  testWidgets('SettingsScreen LAN tab renders QR code and active switch when desktopLanHost is running', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith(
            (ref) => _StubHybridController(
              const HybridState(
                settings: HybridSettings(),
                activeMode: ActiveMode.directJm,
                desktopLanHost: DesktopLanHostStatus(
                  running: true,
                  port: 8800,
                  lanUrls: ['http://192.168.1.42:8800'],
                  pairingUri: 'jmlis://connect?url=http%3A%2F%2F192.168.1.42%3A8800',
                ),
              ),
            ),
          ),
        ],
        child: CupertinoApp(
          theme: CupertinoThemeData(
            textTheme: LiquidTokens.buildTextTheme(dark: false),
          ),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('局域网').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    if (isDesktopPlatform) {
      expect(find.byType(QrCodeView), findsOneWidget);
      expect(tester.widget<CupertinoSwitch>(find.byType(CupertinoSwitch)).value, isTrue);
      expect(find.text('http://192.168.1.42:8800'), findsOneWidget);
      expect(find.text('局域网共享中 :8800'), findsOneWidget);
    }
  });

  testWidgets('HiddenCoverView renders default artwork across tiny and normal sizes without overflow', (tester) async {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      for (final sz in [const Size(48, 66), const Size(180, 240)]) {
        await tester.pumpWidget(
          CupertinoApp(
            key: ValueKey('${brightness.name}_${sz.width}x${sz.height}'),
            theme: CupertinoThemeData(
              brightness: brightness,
              textTheme: LiquidTokens.buildTextTheme(dark: brightness == Brightness.dark),
            ),
            home: CupertinoPageScaffold(
              child: Center(
                child: HiddenCoverView(
                  customCoverPath: '',
                  width: sz.width,
                  height: sz.height,
                  borderRadius: sz.width < 80 ? 8 : 14,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'HiddenCoverView overflow at $brightness $sz');
        if (sz.width >= 96 && sz.height >= 130) {
          expect(find.text('JMLIS'), findsOneWidget);
        } else {
          expect(find.text('JMLIS'), findsNothing);
        }
        expect(find.byIcon(CupertinoIcons.eye_slash), findsOneWidget);
      }
    }
  });

  testWidgets('HiddenCoverView renders custom image file and falls back cleanly when missing', (tester) async {
    final tmpDir = Directory.systemTemp.createTempSync('jmlis_hidden_cover_test_');
    addTearDown(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });
    final imgFile = File('${tmpDir.path}${Platform.pathSeparator}custom.png');
    imgFile.writeAsBytesSync(
      base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='),
    );

    await tester.pumpWidget(
      CupertinoApp(
        theme: CupertinoThemeData(
          textTheme: LiquidTokens.buildTextTheme(dark: false),
        ),
        home: CupertinoPageScaffold(
          child: Center(
            child: HiddenCoverView(
              customCoverPath: imgFile.path,
              width: 160,
              height: 220,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(Image), findsOneWidget);

    await tester.pumpWidget(
      CupertinoApp(
        key: const ValueKey('missing_cover'),
        theme: CupertinoThemeData(
          textTheme: LiquidTokens.buildTextTheme(dark: false),
        ),
        home: CupertinoPageScaffold(
          child: Center(
            child: HiddenCoverView(
              customCoverPath: '${tmpDir.path}${Platform.pathSeparator}does_not_exist.png',
              width: 160,
              height: 220,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'JmlisScrollBehavior hides horizontal scrollbars while keeping vertical scrollbars and mouse drag',
    (tester) async {
      tester.view.physicalSize = const Size(600, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final horizCtrl = ScrollController();
      addTearDown(horizCtrl.dispose);

      await tester.pumpWidget(
        CupertinoApp(
          scrollBehavior: const JmlisScrollBehavior(),
          home: CupertinoPageScaffold(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 48,
                  child: SingleChildScrollView(
                    key: const ValueKey('h_single'),
                    controller: horizCtrl,
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (int i = 0; i < 20; i++)
                          SizedBox(width: 80, child: Text('Chip $i')),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  height: 60,
                  child: ListView(
                    key: const ValueKey('h_list'),
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (int i = 0; i < 20; i++)
                        SizedBox(width: 80, child: Text('Item $i')),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    key: const ValueKey('v_single'),
                    scrollDirection: Axis.vertical,
                    child: Column(
                      children: [
                        for (int i = 0; i < 30; i++)
                          SizedBox(height: 40, child: Text('Row $i')),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('h_single')),
          matching: find.byType(CupertinoScrollbar),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('h_list')),
          matching: find.byType(CupertinoScrollbar),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('v_single')),
          matching: find.byType(CupertinoScrollbar),
        ),
        findsOneWidget,
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('h_single'))),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(-200, 0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(horizCtrl.offset, greaterThan(0));
    },
    variant: TargetPlatformVariant.desktop(),
  );

  testWidgets(
    'DesktopHorizontalShelf hides horizontal scrollbar without JmlisScrollBehavior',
    (tester) async {
      tester.view.physicalSize = const Size(600, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        CupertinoApp(
          home: CupertinoPageScaffold(
            child: DesktopHorizontalShelf(
              title: 'Shelf',
              itemCount: 12,
              height: 120,
              itemBuilder: (_, idx) => SizedBox(
                width: 120,
                child: Text('Card $idx'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.descendant(
          of: find.byType(DesktopHorizontalShelf),
          matching: find.byType(CupertinoScrollbar),
        ),
        findsNothing,
      );
    },
    variant: TargetPlatformVariant.desktop(),
  );
}
