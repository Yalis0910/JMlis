import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/providers/plugin_controller.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/presentation/plugins/plugin_hub_screen.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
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

InstalledPluginRecord _makePlugin({
  required String key,
  required String name,
  required PluginMediaType type,
  required bool enabled,
  String category = '',
  String description = '',
  List<String> domains = const ['example.com'],
  PluginCompatStatus compatStatus = PluginCompatStatus.compatible,
}) {
  return InstalledPluginRecord(
    key: key,
    version: '1.0.0',
    originRepoUrl: 'https://example.com/index.json',
    enabled: enabled,
    sha256: 'abc',
    installedAtMs: 1,
    updatedAtMs: 1,
    compatStatus: compatStatus,
    manifest: PluginManifest(
      apiVersion: 1,
      key: key,
      name: name,
      version: '1.0.0',
      minAppVersion: '1.0.0',
      type: type,
      category: category,
      description: description,
      domains: domains,
    ),
  );
}

PluginController _makeController(
  PluginRuntimePool pool,
  List<InstalledPluginRecord> plugins,
) {
  return PluginController.forTesting(
    runtimePool: pool,
    repoManager: PluginRepositoryManager(runtimePool: pool),
    initialState: PluginState(
      initialized: true,
      plugins: plugins,
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('compact PluginHubScreen hides disabled plugins and uses title 插件',
      (tester) async {
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);

    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final plugins = [
      _makePlugin(
        key: 'cool18',
        name: '禁忌书屋',
        type: PluginMediaType.novel,
        enabled: false,
        description: '禁忌书屋小说版',
      ),
      _makePlugin(
        key: 'alicesw',
        name: '爱丽丝书屋',
        type: PluginMediaType.novel,
        enabled: true,
        description: '爱丽丝书屋小说源',
      ),
      _makePlugin(
        key: 'wnacg',
        name: '绅士漫画',
        type: PluginMediaType.comic,
        enabled: true,
        description: '汉化漫画与图集',
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => _makeController(pool, plugins)),
        ],
        child: _wrapApp(const PluginHubScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('插件'), findsAtLeastNWidgets(1));
    expect(find.text('多源 / 插件'), findsNothing);
    expect(find.text('绅士漫画'), findsOneWidget);
    expect(find.text('爱丽丝书屋'), findsOneWidget);
    expect(find.text('禁忌书屋'), findsNothing);
    expect(find.text('已停用'), findsNothing);

    await tester.tap(find.text('小说').first);
    await tester.pumpAndSettle();

    expect(find.text('爱丽丝书屋'), findsOneWidget);
    expect(find.text('绅士漫画'), findsNothing);
    expect(find.text('禁忌书屋'), findsNothing);
  });

  testWidgets('desktop PluginHubScreen hides disabled plugins and uses title 插件',
      (tester) async {
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final plugins = [
      _makePlugin(
        key: 'cool18',
        name: '禁忌书屋',
        type: PluginMediaType.novel,
        enabled: false,
      ),
      _makePlugin(
        key: 'hanime1',
        name: 'Hanime1',
        type: PluginMediaType.video,
        enabled: true,
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => _makeController(pool, plugins)),
        ],
        child: _wrapApp(const PluginHubScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('插件'), findsAtLeastNWidgets(1));
    expect(find.text('多源 / 插件'), findsNothing);
    expect(find.text('Hanime1'), findsOneWidget);
    expect(find.text('禁忌书屋'), findsNothing);
    expect(find.text('已停用'), findsNothing);
  });

  testWidgets('PluginHubScreen shows empty-enabled state when all plugins are disabled',
      (tester) async {
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);

    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final plugins = [
      _makePlugin(
        key: 'cool18',
        name: '禁忌书屋',
        type: PluginMediaType.novel,
        enabled: false,
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => _makeController(pool, plugins)),
        ],
        child: _wrapApp(const PluginHubScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('禁忌书屋'), findsNothing);
    expect(find.text('当前暂无已启用的插件'), findsOneWidget);
    expect(find.text('前往插件管理'), findsOneWidget);
  });

  testWidgets('PluginHubScreen shows category badges and search/category chips when > 8 plugins',
      (tester) async {
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);

    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final plugins = [
      _makePlugin(
        key: 'live1',
        name: '直播源A',
        type: PluginMediaType.video,
        category: 'live',
        enabled: true,
        domains: const ['live.example.com'],
      ),
      _makePlugin(
        key: 'feed1',
        name: '吃瓜源B',
        type: PluginMediaType.mixed,
        category: 'feed',
        enabled: true,
        domains: const ['feed.example.com'],
      ),
      _makePlugin(
        key: 'asmr1',
        name: '音声源C',
        type: PluginMediaType.video,
        category: 'asmr',
        enabled: true,
      ),
      for (int i = 0; i < 6; i++)
        _makePlugin(
          key: 'jav_$i',
          name: '影片源$i',
          type: PluginMediaType.video,
          category: 'jav',
          enabled: true,
        ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => _makeController(pool, plugins)),
        ],
        child: _wrapApp(const PluginHubScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('plugin_hub_search_field')), findsOneWidget);
    expect(find.byKey(const ValueKey('plugin_hub_cat_live')), findsOneWidget);
    expect(find.byKey(const ValueKey('plugin_hub_cat_feed')), findsOneWidget);
    expect(find.text('直播'), findsWidgets);
    expect(find.text('吃瓜图文'), findsWidgets);
    expect(find.text('ASMR'), findsWidgets);

    // Filter by category chip
    await tester.tap(find.byKey(const ValueKey('plugin_hub_cat_live')));
    await tester.pumpAndSettle();
    expect(find.text('直播源A'), findsOneWidget);
    expect(find.text('吃瓜源B'), findsNothing);

    // Reset to all categories and search by domain
    await tester.tap(find.byKey(const ValueKey('plugin_hub_cat_all')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('plugin_hub_search_field')),
      'feed.example.com',
    );
    await tester.pumpAndSettle();
    expect(find.text('吃瓜源B'), findsOneWidget);
    expect(find.text('直播源A'), findsNothing);
  });
}
