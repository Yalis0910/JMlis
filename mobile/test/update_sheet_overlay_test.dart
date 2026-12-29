import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/network/app_updater.dart';
import 'package:jmlis/data/repositories/hybrid_controller.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';
import 'package:jmlis/presentation/settings/update_sheet.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
import 'package:jmlis/presentation/widgets/liquid_glass.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubHybridController extends HybridController {
  _StubHybridController() {
    state = const HybridState(
      settings: HybridSettings(),
      activeMode: ActiveMode.directJm,
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('showAppUpdateSheet renders on root navigator above LiquidCapsuleNavBar', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final release = AppReleaseInfo(
      tagName: 'v3.2.0',
      version: '3.2.0',
      title: '测试更新',
      body: '更新日志\n' * 30,
      htmlUrl: 'https://github.com/example/repo/releases/tag/v3.2.0',
      publishedAt: DateTime(2026, 12, 29),
      apkName: 'app.apk',
      apkDownloadUrl: 'https://github.com/example/repo/releases/download/v3.2.0/app.apk',
      apkSizeBytes: 1024 * 1024 * 45,
      hasUpdate: true,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
        ],
        child: CupertinoApp(
          localizationsDelegates: const [
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            DefaultCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [
            Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
            Locale('en', 'US'),
          ],
          theme: CupertinoThemeData(
            textTheme: LiquidTokens.buildTextTheme(dark: false),
          ),
          home: Stack(
            children: [
              Positioned.fill(
                child: CupertinoTabView(
                  builder: (tabCtx) => CupertinoPageScaffold(
                    child: Center(
                      child: CupertinoButton(
                        onPressed: () => showAppUpdateSheet(
                          tabCtx,
                          release: release,
                          onIgnoreVersion: (_) async {},
                        ),
                        child: const Text('打开更新弹窗'),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LiquidCapsuleNavBar(
                  currentIndex: 3,
                  items: const [
                    (icon: CupertinoIcons.sparkles, activeIcon: CupertinoIcons.sparkles, label: '探索'),
                    (icon: CupertinoIcons.search, activeIcon: CupertinoIcons.search, label: '排行'),
                    (icon: CupertinoIcons.collections, activeIcon: CupertinoIcons.collections_solid, label: '书架'),
                    (icon: CupertinoIcons.person_crop_circle, activeIcon: CupertinoIcons.person_crop_circle_fill, label: '我的'),
                  ],
                  onTap: (_) {},
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开更新弹窗'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final ignoreBtn = find.text('忽略此版本');
    expect(ignoreBtn, findsOneWidget);

    // Hit-test must land on the update sheet's own widget, NOT on LiquidCapsuleNavBar below it.
    final navBarBox = tester.renderObject(find.byType(LiquidCapsuleNavBar)) as RenderBox;
    final ignoreCenter = tester.getCenter(ignoreBtn);
    final hitResult = tester.hitTestOnBinding(ignoreCenter);
    final hitNavBar = hitResult.path.any((entry) => identical(entry.target, navBarBox));
    expect(hitNavBar, isFalse, reason: 'Update sheet button must sit above LiquidCapsuleNavBar');
  });

  testWidgets('showAppUpdateSheet scrolls cleanly on short mobile screen without overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 480);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final release = AppReleaseInfo(
      tagName: 'v3.2.0',
      version: '3.2.0',
      title: '小屏测试',
      body: '更新说明内容\n' * 40,
      htmlUrl: 'https://github.com/example/repo/releases/tag/v3.2.0',
      publishedAt: DateTime(2026, 12, 29),
      apkName: 'app.apk',
      apkDownloadUrl: 'https://github.com/example/repo/releases/download/v3.2.0/app.apk',
      apkSizeBytes: 1024 * 1024 * 45,
      hasUpdate: true,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
        ],
        child: CupertinoApp(
          localizationsDelegates: const [
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            DefaultCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [
            Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
            Locale('en', 'US'),
          ],
          theme: CupertinoThemeData(
            textTheme: LiquidTokens.buildTextTheme(dark: false),
          ),
          home: Builder(
            builder: (ctx) => CupertinoPageScaffold(
              child: Center(
                child: CupertinoButton(
                  onPressed: () => showAppUpdateSheet(ctx, release: release),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('发现新版本 v3.2.0'), findsOneWidget);
  });

  testWidgets('showAppUpdateSheet scrolls cleanly in desktop dialog mode on short viewport', (tester) async {
    tester.view.physicalSize = const Size(960, 420);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final release = AppReleaseInfo(
      tagName: 'v3.2.0',
      version: '3.2.0',
      title: '矮桌面窗口测试',
      body: '更新说明内容\n' * 40,
      htmlUrl: 'https://github.com/example/repo/releases/tag/v3.2.0',
      publishedAt: DateTime(2026, 12, 29),
      apkName: 'app.apk',
      apkDownloadUrl: 'https://github.com/example/repo/releases/download/v3.2.0/app.apk',
      apkSizeBytes: 1024 * 1024 * 45,
      hasUpdate: true,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
        ],
        child: CupertinoApp(
          localizationsDelegates: const [
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            DefaultCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [
            Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
            Locale('en', 'US'),
          ],
          theme: CupertinoThemeData(
            textTheme: LiquidTokens.buildTextTheme(dark: false),
          ),
          home: Builder(
            builder: (ctx) => CupertinoPageScaffold(
              child: Center(
                child: CupertinoButton(
                  onPressed: () => showAppUpdateSheet(ctx, release: release),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('发现新版本 v3.2.0'), findsOneWidget);
  });
}
