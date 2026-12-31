import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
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

    expect(find.text('GitHub Raw 加速镜像前缀'), findsNothing);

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

  testWidgets('compact viewport keeps cache visible with long domains and hides log chip when empty on non-dev plugin',
      (tester) async {
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);

    const longDomainPlugin = InstalledPluginRecord(
      key: 'feedmrds',
      version: '1.1.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'abc',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest(
        apiVersion: 1,
        key: 'feedmrds',
        name: '每日大赛',
        version: '1.1.0',
        minAppVersion: '1.0.0',
        type: PluginMediaType.comic,
        domains: [
          'mrds66.com',
          'mrdsk.com',
          'cqfdkkcg.cc',
          'rgvidcdn.example.com',
          'extra-long.example.org',
        ],
      ),
    );
    const devPlugin = InstalledPluginRecord(
      key: 'dev_demo',
      version: '0.1.0',
      originRepoUrl: '',
      localDevDir: '/tmp/dev_plugin',
      enabled: true,
      sha256: 'def',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest(
        apiVersion: 1,
        key: 'dev_demo',
        name: '本地调试插件',
        version: '0.1.0',
        minAppVersion: '1.0.0',
        type: PluginMediaType.comic,
        domains: ['dev.example.com'],
      ),
    );

    final controller = PluginController.forTesting(
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
      initialState: const PluginState(
        initialized: true,
        plugins: [longDomainPlugin, devPlugin],
        cacheBytes: {'feedmrds': 646144, 'dev_demo': 0},
      ),
    );

    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => controller),
        ],
        child: _wrapApp(const PluginManagerScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final cacheFinder = find.text('缓存：631.0 KB');
    expect(cacheFinder, findsOneWidget);
    final cacheRect = tester.getRect(cacheFinder);
    expect(cacheRect.width, greaterThan(0));
    expect(cacheRect.right, lessThanOrEqualTo(360));
    expect(find.text('日志'), findsOneWidget);
  });

  testWidgets('plugin log sheet formats timestamps, copies logs, and hides chip after clearing',
      (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('jmlis_log_test_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    final pool = PluginRuntimePool(resolveDataRoot: () async => tempDir);
    addTearDown(pool.disposeAll);

    const plugin = InstalledPluginRecord(
      key: 'warn_demo',
      version: '1.0.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'abc',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest(
        apiVersion: 1,
        key: 'warn_demo',
        name: '日志测试插件',
        version: '1.0.0',
        minAppVersion: '1.0.0',
        type: PluginMediaType.comic,
        domains: ['example.com'],
      ),
    );

    final bridge = await pool.bridgeFor(plugin);
    bridge.appendLog('warn', 'sample error payload');

    String? copiedText;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments as Map<dynamic, dynamic>?;
        copiedText = args?['text']?.toString();
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    final controller = PluginController.forTesting(
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
      initialState: const PluginState(
        initialized: true,
        plugins: [plugin],
      ),
    );

    tester.view.physicalSize = const Size(420, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => controller),
        ],
        child: _wrapApp(const PluginManagerScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('日志'), findsOneWidget);
    await tester.tap(find.text('日志'));
    await tester.pumpAndSettle();

    final logPattern = RegExp(r'\[\d{2}:\d{2}:\d{2}\] \[WARN\] sample error payload');
    expect(find.textContaining(logPattern), findsOneWidget);

    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(find.text('已复制'), findsOneWidget);
    expect(copiedText, isNotNull);
    expect(logPattern.hasMatch(copiedText!), isTrue);

    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(find.text('日志测试插件 · 诊断日志（已脱敏）'), findsNothing);
    expect(find.text('日志'), findsNothing);
  });

  testWidgets('repo install sheet supports category pills, category search, installed lock, and upgrade selection',
      (tester) async {
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);

    const installedAlice = InstalledPluginRecord(
      key: 'alice',
      version: '1.2.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'a1',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest(
        apiVersion: 1,
        key: 'alice',
        name: '爱丽丝书屋',
        version: '1.2.0',
        minAppVersion: '1.0.0',
        type: PluginMediaType.novel,
        category: 'novel',
        domains: ['www.alicesw.com'],
      ),
    );
    const installedHanime = InstalledPluginRecord(
      key: 'hanime1',
      version: '1.3.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'h1',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest(
        apiVersion: 1,
        key: 'hanime1',
        name: 'Hanime1',
        version: '1.3.0',
        minAppVersion: '1.0.0',
        type: PluginMediaType.video,
        category: 'anime',
        domains: ['hanime1.me'],
      ),
    );

    final controller = PluginController.forTesting(
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
      initialState: const PluginState(
        initialized: true,
        plugins: [installedAlice, installedHanime],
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
                  key: 'alice',
                  name: '爱丽丝书屋',
                  version: '1.2.0',
                  minAppVersion: '1.0.0',
                  type: PluginMediaType.novel,
                  category: 'novel',
                  file: 'alice.js',
                  sha256: 'a1',
                  domains: ['www.alicesw.com'],
                ),
                PluginRepoEntry(
                  key: 'hanime1',
                  name: 'Hanime1',
                  version: '1.4.0',
                  minAppVersion: '1.0.0',
                  type: PluginMediaType.video,
                  category: 'anime',
                  file: 'hanime1.js',
                  sha256: 'h2',
                  domains: ['hanime1.me'],
                ),
                PluginRepoEntry(
                  key: 'wnacg',
                  name: '绅士漫画',
                  version: '1.2.0',
                  minAppVersion: '1.0.0',
                  type: PluginMediaType.comic,
                  category: 'doujin',
                  file: 'wnacg.js',
                  sha256: 'w1',
                  domains: ['wnacg.com'],
                ),
                PluginRepoEntry(
                  key: 'cam4',
                  name: 'CAM4',
                  version: '1.1.0',
                  minAppVersion: '1.0.0',
                  type: PluginMediaType.video,
                  category: 'live',
                  file: 'cam4.js',
                  sha256: 'c1',
                  domains: ['cam4.com'],
                ),
              ],
            ),
          ),
        ],
      ),
    );

    tester.view.physicalSize = const Size(420, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => controller),
        ],
        child: _wrapApp(const PluginManagerScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('浏览'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.byKey(const ValueKey('repo_install_cat_all')), findsOneWidget);
    expect(find.byKey(const ValueKey('repo_install_cat_novel')), findsOneWidget);
    expect(find.byKey(const ValueKey('repo_install_cat_anime')), findsOneWidget);
    expect(find.byKey(const ValueKey('repo_install_cat_doujin')), findsOneWidget);
    expect(find.byKey(const ValueKey('repo_install_cat_live')), findsOneWidget);

    expect(find.text('已安装'), findsOneWidget);
    expect(find.text('可升级'), findsOneWidget);

    final aliceTile = find.descendant(
      of: find.byType(ListView),
      matching: find.textContaining('爱丽丝书屋'),
    );
    await tester.tap(aliceTile);
    await tester.pumpAndSettle();
    expect(find.text('安装所选 (0)'), findsOneWidget);

    final hanimeTile = find.descendant(
      of: find.byType(ListView),
      matching: find.textContaining('Hanime1'),
    );
    await tester.tap(hanimeTile);
    await tester.pumpAndSettle();
    expect(find.text('安装所选 (1)'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('repo_install_cat_doujin')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(ListView), matching: find.textContaining('绅士漫画')), findsOneWidget);
    expect(find.descendant(of: find.byType(ListView), matching: find.textContaining('CAM4')), findsNothing);

    await tester.tap(find.descendant(of: find.byType(ListView), matching: find.textContaining('绅士漫画')));
    await tester.pumpAndSettle();
    expect(find.text('安装所选 (2)'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('repo_install_cat_all')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('repo_install_search_field')), '直播');
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(ListView), matching: find.textContaining('CAM4')), findsOneWidget);
    expect(find.descendant(of: find.byType(ListView), matching: find.textContaining('绅士漫画')), findsNothing);
  });

  testWidgets('installed plugins section supports type, category, search, and reset filtering',
      (tester) async {
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);

    const alice = InstalledPluginRecord(
      key: 'alice',
      version: '1.2.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'a1',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest(
        apiVersion: 1,
        key: 'alice',
        name: '爱丽丝书屋',
        version: '1.2.0',
        minAppVersion: '1.0.0',
        type: PluginMediaType.novel,
        category: 'novel',
        domains: ['www.alicesw.com'],
      ),
    );
    const hanime = InstalledPluginRecord(
      key: 'hanime1',
      version: '1.4.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'h1',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest(
        apiVersion: 1,
        key: 'hanime1',
        name: 'Hanime1',
        version: '1.4.0',
        minAppVersion: '1.0.0',
        type: PluginMediaType.video,
        category: 'anime',
        domains: ['hanime1.me'],
      ),
    );
    const wnacg = InstalledPluginRecord(
      key: 'wnacg',
      version: '1.2.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'w1',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest(
        apiVersion: 1,
        key: 'wnacg',
        name: '绅士漫画',
        version: '1.2.0',
        minAppVersion: '1.0.0',
        type: PluginMediaType.comic,
        category: 'doujin',
        domains: ['wnacg.com'],
      ),
    );

    final controller = PluginController.forTesting(
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
      initialState: const PluginState(
        initialized: true,
        plugins: [alice, hanime, wnacg],
      ),
    );

    tester.view.physicalSize = const Size(420, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => controller),
        ],
        child: _wrapApp(const PluginManagerScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('已安装插件 (3)'), findsOneWidget);
    expect(find.byKey(const ValueKey('plugin_manager_cat_all')), findsOneWidget);
    expect(find.byKey(const ValueKey('plugin_manager_cat_novel')), findsOneWidget);
    expect(find.byKey(const ValueKey('plugin_manager_cat_anime')), findsOneWidget);
    expect(find.byKey(const ValueKey('plugin_manager_cat_doujin')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('plugin_manager_cat_anime')));
    await tester.pumpAndSettle();
    expect(find.text('已安装插件 (1 / 3)'), findsOneWidget);
    expect(find.textContaining('Hanime1'), findsOneWidget);
    expect(find.textContaining('爱丽丝书屋'), findsNothing);

    await tester.tap(find.text('漫画'));
    await tester.pumpAndSettle();
    expect(find.text('已安装插件 (1 / 3)'), findsOneWidget);
    expect(find.textContaining('绅士漫画'), findsOneWidget);
    expect(find.textContaining('Hanime1'), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('plugin_manager_search_field')), 'no_match_xyz');
    await tester.pumpAndSettle();
    expect(find.text('未找到匹配的已安装插件'), findsOneWidget);
    expect(find.text('重置筛选'), findsOneWidget);

    await tester.tap(find.text('重置筛选'));
    await tester.pumpAndSettle();
    expect(find.text('已安装插件 (3)'), findsOneWidget);
    expect(find.textContaining('爱丽丝书屋'), findsOneWidget);
    expect(find.textContaining('Hanime1'), findsOneWidget);
    expect(find.textContaining('绅士漫画'), findsOneWidget);
  });
}
