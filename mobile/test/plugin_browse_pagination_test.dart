import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/data/repositories/hybrid_controller.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/providers/plugin_controller.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/presentation/plugins/plugin_browse_screen.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
import 'package:jmlis/presentation/widgets/comic_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubHybridController extends HybridController {
  _StubHybridController() {
    state = const HybridState(
      settings: HybridSettings(),
      activeMode: ActiveMode.directJm,
    );
  }
}

class _RecordedFeedCall {
  final String pluginKey;
  final String feedKey;
  final int page;
  final String? cursor;
  final Map<String, String> options;

  const _RecordedFeedCall({
    required this.pluginKey,
    required this.feedKey,
    required this.page,
    required this.cursor,
    required this.options,
  });
}

class _StubPluginController extends PluginController {
  final InstalledPluginRecord plugin;
  final List<_RecordedFeedCall> feedCalls = [];
  final Future<PluginWorkPage> Function(_RecordedFeedCall call) onFetchFeed;

  _StubPluginController._({
    required this.plugin,
    required this.onFetchFeed,
    required PluginRuntimePool runtimePool,
  }) : super.forTesting(
          runtimePool: runtimePool,
          repoManager: PluginRepositoryManager(runtimePool: runtimePool),
          initialState: PluginState(
            initialized: true,
            plugins: [plugin],
          ),
        );

  factory _StubPluginController({
    required InstalledPluginRecord plugin,
    required Future<PluginWorkPage> Function(_RecordedFeedCall call) onFetchFeed,
  }) {
    return _StubPluginController._(
      plugin: plugin,
      onFetchFeed: onFetchFeed,
      runtimePool: PluginRuntimePool(),
    );
  }

  @override
  InstalledPluginRecord? pluginByKey(String key) =>
      key == plugin.key ? plugin : null;

  @override
  Future<PluginWorkPage> fetchFeed(
    String pluginKey, {
    required String feedKey,
    int page = 1,
    String? cursor,
    Map<String, String> options = const {},
    CancelToken? cancelToken,
  }) {
    final call = _RecordedFeedCall(
      pluginKey: pluginKey,
      feedKey: feedKey,
      page: page,
      cursor: cursor,
      options: Map<String, String>.from(options),
    );
    feedCalls.add(call);
    return onFetchFeed(call);
  }
}

InstalledPluginRecord _makeTestPlugin({
  PluginMediaType type = PluginMediaType.novel,
  String browseLayout = 'list',
}) {
  return InstalledPluginRecord(
    key: 'demo_source',
    version: '1.0.0',
    originRepoUrl: 'https://example.com/index.json',
    enabled: true,
    sha256: 'abc123',
    installedAtMs: 0,
    updatedAtMs: 0,
    manifest: PluginManifest(
      apiVersion: 1,
      key: 'demo_source',
      name: '测试插件',
      version: '1.0.0',
      minAppVersion: '3.0.0',
      type: type,
      browseLayout: browseLayout,
      defaultFeed: 'latest',
      feeds: const [
        PluginFeedDef(key: 'latest', label: '最新'),
        PluginFeedDef(key: 'popular', label: '热门'),
      ],
      capabilities: const PluginCapabilities(
        feed: true,
        search: true,
        detail: true,
      ),
    ),
  );
}

List<PluginWorkItem> _makeItems(String feedKey, int page, {int count = 12}) {
  return List.generate(
    count,
    (i) => PluginWorkItem(
      id: '$feedKey-$page-$i',
      title: '$feedKey 第$page页 作品$i',
      authors: const ['测试作者'],
    ),
  );
}

Widget _buildTestApp({
  required _StubPluginController pluginController,
  required String pluginKey,
}) {
  return ProviderScope(
    overrides: [
      hybridControllerProvider.overrideWith((_) => _StubHybridController()),
      pluginControllerProvider.overrideWith((_) => pluginController),
    ],
    child: CupertinoApp(
      localizationsDelegates: const [
        GlobalCupertinoLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      theme: CupertinoThemeData(
        textTheme: LiquidTokens.buildTextTheme(dark: false),
      ),
      home: PluginBrowseScreen(pluginKey: pluginKey),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PluginWorkPage.fromJson', () {
    test('parses totalPages, pageCount, and maxPage aliases and ignores non-positive', () {
      expect(
        PluginWorkPage.fromJson({'items': [], 'page': 1, 'totalPages': 8, 'hasNext': true})
            .totalPages,
        8,
      );
      expect(
        PluginWorkPage.fromJson({'items': [], 'page': 1, 'pageCount': 12, 'hasNext': true})
            .totalPages,
        12,
      );
      expect(
        PluginWorkPage.fromJson({'items': [], 'page': 1, 'maxPage': 5, 'hasNext': true})
            .totalPages,
        5,
      );
      expect(
        PluginWorkPage.fromJson({'items': [], 'page': 1, 'totalPages': 0, 'hasNext': false})
            .totalPages,
        isNull,
      );
      expect(
        PluginWorkPage.fromJson({'items': [], 'page': 1, 'pageCount': -3, 'hasNext': false})
            .totalPages,
        isNull,
      );
      expect(
        PluginWorkPage.fromJson({'items': [], 'page': 1, 'maxPage': 'bad', 'hasNext': false})
            .totalPages,
        isNull,
      );
    });

    test('uses fallbackPage when page is missing or non-positive and prefers explicit positive page', () {
      expect(
        PluginWorkPage.fromJson({'items': [], 'hasNext': true}, fallbackPage: 4).page,
        4,
      );
      expect(
        PluginWorkPage.fromJson({'items': [], 'page': 0, 'hasNext': true}, fallbackPage: 3).page,
        3,
      );
      expect(
        PluginWorkPage.fromJson({'items': [], 'page': -2, 'hasNext': true}, fallbackPage: 5).page,
        5,
      );
      expect(
        PluginWorkPage.fromJson({'items': [], 'page': 7, 'hasNext': true}, fallbackPage: 2).page,
        7,
      );
    });
  });

  group('PluginBrowseScreen pagination', () {
    for (final viewport in [const Size(400, 800), const Size(1280, 800)]) {
      testWidgets('renders LiquidPaginationBar without overflow at ${viewport.width.toInt()}x${viewport.height.toInt()}',
          (tester) async {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = _StubPluginController(
          plugin: _makeTestPlugin(),
          onFetchFeed: (call) async => PluginWorkPage(
            items: _makeItems(call.feedKey, call.page, count: 6),
            page: call.page,
            totalPages: 10,
            hasNext: call.page < 10,
            cursor: 'cursor-${call.page + 1}',
          ),
        );

        await tester.pumpWidget(_buildTestApp(
          pluginController: controller,
          pluginKey: 'demo_source',
        ));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(LiquidPaginationBar), findsOneWidget);
        expect(find.text('1 / 10'), findsOneWidget);
        expect(find.text('latest 第1页 作品0'), findsOneWidget);
        expect(controller.feedCalls.length, 1);

        // Scroll to the very bottom: infinite scroll must NOT fire.
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -1200));
        await tester.pumpAndSettle();
        expect(controller.feedCalls.length, 1);
      });
    }

    testWidgets('supports next, jump, prev, cursor caching, and feed reset', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = _StubPluginController(
        plugin: _makeTestPlugin(),
        onFetchFeed: (call) async => PluginWorkPage(
          items: _makeItems(call.feedKey, call.page, count: 3),
          page: call.page,
          totalPages: 8,
          hasNext: call.page < 8,
          cursor: '${call.feedKey}-cursor-for-${call.page + 1}',
        ),
      );

      await tester.pumpWidget(_buildTestApp(
        pluginController: controller,
        pluginKey: 'demo_source',
      ));
      await tester.pumpAndSettle();

      expect(controller.feedCalls.last.page, 1);
      expect(controller.feedCalls.last.cursor, isNull);
      expect(find.text('latest 第1页 作品0'), findsOneWidget);

      // Next page uses cached cursor from page 1 and replaces items.
      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();

      expect(controller.feedCalls.last.page, 2);
      expect(controller.feedCalls.last.cursor, 'latest-cursor-for-2');
      expect(find.text('latest 第2页 作品0'), findsOneWidget);
      expect(find.text('latest 第1页 作品0'), findsNothing);
      expect(find.text('2 / 8'), findsOneWidget);

      // Jump directly to page 5 with no cursor cached for page 5.
      final jumpField = find.descendant(
        of: find.byType(LiquidPaginationBar),
        matching: find.byType(CupertinoTextField),
      );
      await tester.enterText(jumpField, '5');
      await tester.tap(find.text('跳转'));
      await tester.pumpAndSettle();

      expect(controller.feedCalls.last.page, 5);
      expect(controller.feedCalls.last.cursor, isNull);
      expect(find.text('latest 第5页 作品0'), findsOneWidget);
      expect(find.text('latest 第2页 作品0'), findsNothing);
      expect(find.text('5 / 8'), findsOneWidget);

      // Previous page moves to page 4.
      await tester.tap(find.text('上一页'));
      await tester.pumpAndSettle();

      expect(controller.feedCalls.last.page, 4);
      expect(find.text('latest 第4页 作品0'), findsOneWidget);
      expect(find.text('4 / 8'), findsOneWidget);

      // Switching feed resets back to page 1 and clears cached cursors.
      await tester.tap(find.text('热门'));
      await tester.pumpAndSettle();

      expect(controller.feedCalls.last.feedKey, 'popular');
      expect(controller.feedCalls.last.page, 1);
      expect(controller.feedCalls.last.cursor, isNull);
      expect(find.text('popular 第1页 作品0'), findsOneWidget);
      expect(find.text('1 / 8'), findsOneWidget);

      // Next page on the new feed uses the new feed's cursor, not the old one.
      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();

      expect(controller.feedCalls.last.feedKey, 'popular');
      expect(controller.feedCalls.last.page, 2);
      expect(controller.feedCalls.last.cursor, 'popular-cursor-for-2');
    });

    testWidgets('empty page > 1 still renders pagination bar to recover', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = _StubPluginController(
        plugin: _makeTestPlugin(),
        onFetchFeed: (call) async {
          if (call.page == 2) {
            return const PluginWorkPage(items: [], page: 2, hasNext: false);
          }
          return PluginWorkPage(
            items: _makeItems(call.feedKey, call.page, count: 2),
            page: call.page,
            hasNext: true,
          );
        },
      );

      await tester.pumpWidget(_buildTestApp(
        pluginController: controller,
        pluginKey: 'demo_source',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(LiquidPaginationBar), findsOneWidget);
      expect(find.text('本页暂无更多作品'), findsOneWidget);

      await tester.tap(find.text('上一页'));
      await tester.pumpAndSettle();

      expect(controller.feedCalls.last.page, 1);
      expect(find.text('latest 第1页 作品0'), findsOneWidget);
    });

    testWidgets('error on page > 1 still renders pagination bar to recover', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = _StubPluginController(
        plugin: _makeTestPlugin(),
        onFetchFeed: (call) async {
          if (call.page == 2) {
            throw const PluginException(PluginErrorCode.http, '页码超出范围');
          }
          return PluginWorkPage(
            items: _makeItems(call.feedKey, call.page, count: 2),
            page: call.page,
            hasNext: true,
          );
        },
      );

      await tester.pumpWidget(_buildTestApp(
        pluginController: controller,
        pluginKey: 'demo_source',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('页码超出范围'), findsOneWidget);
      expect(find.byType(LiquidPaginationBar), findsOneWidget);

      await tester.tap(find.text('上一页'));
      await tester.pumpAndSettle();

      expect(controller.feedCalls.last.page, 1);
      expect(find.text('latest 第1页 作品0'), findsOneWidget);
    });
  });
}
