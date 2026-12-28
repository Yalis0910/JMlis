import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/providers/plugin_controller.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/presentation/plugins/plugin_manager_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_widgets.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
import 'package:jmlis/presentation/widgets/desktop_ui.dart';
import 'package:jmlis/presentation/widgets/liquid_glass.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrapApp(Widget home) {
  return CupertinoApp(
    locale: const Locale.fromSubtags(
      languageCode: 'zh',
      scriptCode: 'Hans',
      countryCode: 'CN',
    ),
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
    home: home,
  );
}

PluginController _makeStubController(PluginRuntimePool pool) {
  return PluginController.forTesting(
    runtimePool: pool,
    repoManager: PluginRepositoryManager(runtimePool: pool),
    initialState: const PluginState(
      initialized: true,
      repos: [
        PluginRepoSubscription(
          normalizedUrl: 'https://example.com/index.json',
          name: 'JMlis 插件仓库',
          lastIndex: PluginRepoIndex(
            apiVersion: 1,
            repoId: 'test',
            name: 'JMlis 插件仓库',
            plugins: [
              PluginRepoEntry(
                key: 'demo',
                name: '示例插件',
                version: '1.0.0',
                minAppVersion: '1.0.0',
                type: PluginMediaType.comic,
                file: 'demo.js',
                sha256: 'abc',
                domains: ['example.com'],
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('PluginManagerScreen sheets use LiquidGlassSurface on compact and no double-wrap on desktop',
      (tester) async {
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);

    // Compact viewport (narrow PC window / mobile phone)
    tester.view.physicalSize = const Size(420, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('compact_scope'),
        overrides: [
          pluginControllerProvider.overrideWith((_) => _makeStubController(pool)),
        ],
        child: _wrapApp(const PluginManagerScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Repo browser sheet on compact
    await tester.tap(find.text('浏览'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('安装所选 (0)'), findsOneWidget);
    expect(find.byType(CupertinoSearchTextField), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('筛选插件名或说明'),
        matching: find.byType(LiquidGlassSurface),
      ),
      findsOneWidget,
    );

    // Dismiss repo browser sheet
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('安装所选 (0)'), findsNothing);

    // Export sheet on compact
    await tester.tap(find.text('脱敏导出'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('脱敏配置导出'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('脱敏配置导出'),
        matching: find.byType(LiquidGlassSurface),
      ),
      findsOneWidget,
    );

    // Desktop viewport (wide window)
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;

    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('desktop_scope'),
        overrides: [
          pluginControllerProvider.overrideWith((_) => _makeStubController(pool)),
        ],
        child: _wrapApp(const PluginManagerScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('浏览'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('安装所选 (0)'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('筛选插件名或说明'),
        matching: find.byType(LiquidGlassSurface),
      ),
      findsNothing,
    );
  });

  testWidgets('showAdaptiveSheet opens above a floating bottom navigation bar by default on compact viewports',
      (tester) async {
    tester.view.physicalSize = const Size(420, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var sheetActionTapped = false;
    var bottomBarTapped = false;

    await tester.pumpWidget(
      _wrapApp(
        CupertinoPageScaffold(
          child: Stack(
            children: [
              Positioned.fill(
                child: CupertinoTabView(
                  builder: (tabCtx) => CupertinoPageScaffold(
                    child: Center(
                      child: CupertinoButton(
                        onPressed: () {
                          showAdaptiveSheet<void>(
                            context: tabCtx,
                            builder: (_) => Align(
                              alignment: Alignment.bottomCenter,
                              child: SizedBox(
                                height: 84,
                                width: double.infinity,
                                child: CupertinoButton(
                                  onPressed: () => sheetActionTapped = true,
                                  child: const Text('SHEET_BOTTOM_ACTION'),
                                ),
                              ),
                            ),
                          );
                        },
                        child: const Text('OPEN_SHEET'),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => bottomBarTapped = true,
                  child: const SizedBox(
                    height: 84,
                    width: double.infinity,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('OPEN_SHEET'));
    await tester.pumpAndSettle();
    expect(find.text('SHEET_BOTTOM_ACTION'), findsOneWidget);

    await tester.tap(find.text('SHEET_BOTTOM_ACTION'));
    await tester.pump();
    expect(sheetActionTapped, isTrue);
    expect(bottomBarTapped, isFalse);
  });

  testWidgets('showPluginAccountSheet stays above floating bottom bar and handles keyboard insets',
      (tester) async {
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);

    final plugin = const InstalledPluginRecord(
      key: 'alice',
      version: '1.0.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'abc',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest(
        apiVersion: 1,
        key: 'alice',
        name: '爱丽丝书屋',
        version: '1.0.0',
        minAppVersion: '1.0.0',
        type: PluginMediaType.novel,
        domains: ['www.alicesw.com'],
        homepage: 'https://www.alicesw.com',
      ),
    );

    tester.view.physicalSize = const Size(420, 740);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewInsets = FakeViewPadding.zero;
    addTearDown(tester.view.reset);

    var bottomBarTapped = false;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => _makeStubController(pool)),
        ],
        child: _wrapApp(
          CupertinoPageScaffold(
            child: Stack(
              children: [
                Positioned.fill(
                  child: CupertinoTabView(
                    builder: (tabCtx) => CupertinoPageScaffold(
                      child: Center(
                        child: Consumer(
                          builder: (ctx, ref, _) => CupertinoButton(
                            onPressed: () => showPluginAccountSheet(ctx, ref, plugin),
                            child: const Text('OPEN_ACCOUNT'),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => bottomBarTapped = true,
                    child: const SizedBox(
                      height: 84,
                      width: double.infinity,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('OPEN_ACCOUNT'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.ancestor(
        of: find.text('爱丽丝书屋 · 站点账号'),
        matching: find.byType(LiquidGlassSurface),
      ),
      findsOneWidget,
    );

    // Bottom buttons must be hit-testable above the floating bottom nav bar
    await tester.tap(find.text('导入 Cookie'));
    await tester.pumpAndSettle();
    expect(bottomBarTapped, isFalse);
    expect(find.text('退出清零'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('退出清零'),
        matching: find.byType(LiquidGlassSurface),
      ),
      findsOneWidget,
    );

    // Simulate soft keyboard opening
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('showPluginSettingsSheet scrolls without overflow with many settings and keyboard insets',
      (tester) async {
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);

    final settings = [
      for (var i = 0; i < 4; i++) ...[
        PluginSettingDef(
          key: 'sw_$i',
          type: 'switch',
          label: '开关选项 $i',
          description: '说明文字 $i',
          defaultValue: i.isEven,
        ),
        PluginSettingDef(
          key: 'sel_$i',
          type: 'select',
          label: '单选选项 $i',
          defaultValue: 'a',
          options: const [
            PluginOptionChoice(value: 'a', label: '线路 A'),
            PluginOptionChoice(value: 'b', label: '线路 B'),
          ],
        ),
        PluginSettingDef(
          key: 'txt_$i',
          type: 'text',
          label: '文本选项 $i',
          description: '输入配置 $i',
          defaultValue: '',
        ),
      ],
    ];

    final plugin = InstalledPluginRecord(
      key: 'demo_settings',
      version: '1.0.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'abc',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest(
        apiVersion: 1,
        key: 'demo_settings',
        name: '多设置插件',
        version: '1.0.0',
        minAppVersion: '1.0.0',
        type: PluginMediaType.video,
        domains: const ['example.com'],
        settings: settings,
      ),
    );

    tester.view.physicalSize = const Size(420, 620);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => _makeStubController(pool)),
        ],
        child: _wrapApp(
          CupertinoPageScaffold(
            child: Center(
              child: Consumer(
                builder: (ctx, ref, _) => CupertinoButton(
                  onPressed: () => showPluginSettingsSheet(ctx, ref, plugin),
                  child: const Text('OPEN_SETTINGS'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('OPEN_SETTINGS'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.ancestor(
        of: find.text('多设置插件 · 设置'),
        matching: find.byType(LiquidGlassSurface),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: find.text('多设置插件 · 设置'),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: find.text('多设置插件 · 设置'),
        matching: find.byType(ConstrainedBox),
      ),
      findsWidgets,
    );
  });
}
