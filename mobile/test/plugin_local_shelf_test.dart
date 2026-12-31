import 'dart:async';
import 'dart:io';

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
import 'package:jmlis/plugins/runtime/js_engine.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/plugins/security/plugin_secure_storage.dart';
import 'package:jmlis/plugins/storage/plugin_library_store.dart';
import 'package:jmlis/presentation/plugins/plugin_browse_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_detail_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_manager_screen.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopJsEngine implements JsEngine {
  @override
  Future<void> initialize() async {}
  @override
  void registerAsyncHandler(String name, Future<String> Function(String) handler) {}
  @override
  Future<String> evaluate(String code, {String? sourceUrl}) async => 'null';
  @override
  Future<String> evaluateAsyncResult(
    String expression, {
    Duration timeout = const Duration(seconds: 15),
    Future<void>? cancelFuture,
  }) async =>
      '{}';
  @override
  Future<void> dispose() async {}
}

class _StubHybridController extends HybridController {
  _StubHybridController() {
    state = const HybridState(
      settings: HybridSettings(),
      activeMode: ActiveMode.directJm,
    );
  }
}

class _StubPluginController extends PluginController {
  final Map<String, InstalledPluginRecord> pluginMap;
  int feedCallCount = 0;
  int favCallCount = 0;
  int searchCallCount = 0;
  final List<({String feedKey, int page, String? cursor})> feedCalls = [];
  final List<({String key, bool clearLibraryData})> uninstallCalls = [];
  final Future<PluginWorkDetail> Function(String pluginKey, String workId)? onFetchDetail;
  final Future<PluginWorkPage> Function(
    String feedKey,
    int page,
    String? cursor,
    CancelToken? cancelToken,
  )? onFetchFeed;
  final Future<PluginWorkPage> Function(
    String? folder,
    int page,
    String? cursor,
    CancelToken? cancelToken,
  )? onFetchFavorites;
  final Future<PluginWorkPage> Function(
    String keyword,
    int page,
    String? cursor,
    Map<String, dynamic> filters,
    CancelToken? cancelToken,
  )? onSearch;

  _StubPluginController._({
    required this.pluginMap,
    required super.runtimePool,
    required super.repoManager,
    this.onFetchDetail,
    this.onFetchFeed,
    this.onFetchFavorites,
    this.onSearch,
  }) : super.forTesting(
          initialState: PluginState(
            initialized: true,
            plugins: pluginMap.values.toList(growable: false),
          ),
        );

  factory _StubPluginController({
    required List<InstalledPluginRecord> plugins,
    Directory? baseDir,
    Future<PluginWorkDetail> Function(String pluginKey, String workId)? onFetchDetail,
    Future<PluginWorkPage> Function(
      String feedKey,
      int page,
      String? cursor,
      CancelToken? cancelToken,
    )? onFetchFeed,
    Future<PluginWorkPage> Function(
      String? folder,
      int page,
      String? cursor,
      CancelToken? cancelToken,
    )? onFetchFavorites,
    Future<PluginWorkPage> Function(
      String keyword,
      int page,
      String? cursor,
      Map<String, dynamic> filters,
      CancelToken? cancelToken,
    )? onSearch,
  }) {
    final pool = PluginRuntimePool(
      engineFactory: () => _NoopJsEngine(),
      secureStorage: InMemoryPluginSecureStorage(),
      runtimeSourceLoader: () async => '',
    );
    final repo = PluginRepositoryManager(baseDir: baseDir, runtimePool: pool);
    final map = {for (final p in plugins) p.key: p};
    return _StubPluginController._(
      pluginMap: map,
      runtimePool: pool,
      repoManager: repo,
      onFetchDetail: onFetchDetail,
      onFetchFeed: onFetchFeed,
      onFetchFavorites: onFetchFavorites,
      onSearch: onSearch,
    );
  }

  @override
  InstalledPluginRecord? pluginByKey(String key) => pluginMap[key];

  @override
  Future<PluginWorkPage> fetchFeed(
    String pluginKey, {
    required String feedKey,
    int page = 1,
    String? cursor,
    Map<String, String> options = const {},
    CancelToken? cancelToken,
  }) async {
    feedCallCount++;
    feedCalls.add((feedKey: feedKey, page: page, cursor: cursor));
    if (onFetchFeed != null) {
      return onFetchFeed!(feedKey, page, cursor, cancelToken);
    }
    return PluginWorkPage(
      items: [PluginWorkItem(id: 'f1', title: '远程列表作品')],
      page: page,
      hasNext: false,
    );
  }

  @override
  Future<PluginWorkPage> fetchFavorites(
    String pluginKey, {
    String? folder,
    int page = 1,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    favCallCount++;
    if (onFetchFavorites != null) {
      return onFetchFavorites!(folder, page, cursor, cancelToken);
    }
    return PluginWorkPage(
      items: [PluginWorkItem(id: 'o1', title: '原站收藏作品')],
      page: page,
      hasNext: false,
    );
  }

  @override
  Future<PluginWorkPage> search(
    String pluginKey, {
    required String keyword,
    int page = 1,
    String? cursor,
    Map<String, dynamic> filters = const {},
    String? mediaType,
    CancelToken? cancelToken,
  }) async {
    searchCallCount++;
    if (onSearch != null) {
      return onSearch!(keyword, page, cursor, filters, cancelToken);
    }
    return PluginWorkPage(items: const [], page: page, hasNext: false);
  }

  @override
  Future<PluginWorkDetail> fetchDetail(
    String pluginKey,
    String workId, {
    CancelToken? cancelToken,
  }) async {
    if (onFetchDetail != null) return onFetchDetail!(pluginKey, workId);
    return PluginWorkDetail(id: workId, title: '测试详情作品');
  }

  @override
  Future<void> uninstallPlugin(
    String key, {
    bool clearLibraryData = false,
    PluginLibraryStore? libraryStore,
  }) async {
    uninstallCalls.add((key: key, clearLibraryData: clearLibraryData));
    if (clearLibraryData) {
      await (libraryStore ?? PluginLibraryStore.instance).clearPluginData(key);
    }
    pluginMap.remove(key);
    state = state.copyWith(
      plugins: pluginMap.values.toList(growable: false),
    );
  }
}

InstalledPluginRecord _makePlugin({
  required String key,
  String name = '演示插件',
  PluginMediaType type = PluginMediaType.novel,
  String browseLayout = 'list',
  PluginPaginationMode? pagination,
  bool favorites = false,
  bool search = false,
  bool interaction = false,
  List<PluginFeedDef> feeds = const [
    PluginFeedDef(key: 'latest', label: '最新'),
  ],
}) {
  return InstalledPluginRecord(
    key: key,
    version: '1.0.0',
    originRepoUrl: 'https://example.com/index.json',
    enabled: true,
    sha256: 'abc',
    installedAtMs: 0,
    updatedAtMs: 0,
    manifest: PluginManifest(
      apiVersion: 1,
      key: key,
      name: name,
      version: '1.0.0',
      minAppVersion: '3.0.0',
      type: type,
      browseLayout: browseLayout,
      pagination: pagination,
      defaultFeed: feeds.isNotEmpty ? feeds.first.key : '',
      feeds: feeds,
      capabilities: PluginCapabilities(
        feed: feeds.isNotEmpty,
        detail: true,
        search: search,
        favorites: favorites,
        interaction: interaction,
      ),
    ),
  );
}

Widget _wrapApp({
  required _StubPluginController controller,
  required PluginLibraryStore libStore,
  required Widget home,
}) {
  return ProviderScope(
    overrides: [
      hybridControllerProvider.overrideWith((_) => _StubHybridController()),
      pluginControllerProvider.overrideWith((_) => controller),
      pluginLibraryProvider.overrideWith((_) => PluginLibraryNotifier(store: libStore)),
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
      home: home,
    ),
  );
}

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jmlis_local_shelf_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('PluginLibraryStore per-plugin operations & tombstones', () {
    test('favoritesForPlugin and countsForPlugin isolate plugins strictly', () async {
      final store = PluginLibraryStore();
      await store.toggleFavorite(
        sourceKey: 'plugin_a',
        workId: '1',
        mediaType: PluginMediaType.comic,
        title: 'A-1',
        nowMs: 100,
      );
      await store.toggleFavorite(
        sourceKey: 'plugin_a',
        workId: '2',
        mediaType: PluginMediaType.comic,
        title: 'A-2',
        nowMs: 200,
      );
      await store.toggleFavorite(
        sourceKey: 'plugin_b',
        workId: '1',
        mediaType: PluginMediaType.novel,
        title: 'B-1',
        nowMs: 300,
      );
      await store.recordProgress(
        const PluginProgressRecord(
          sourceKey: 'plugin_a',
          workId: '1',
          mediaType: PluginMediaType.comic,
          title: 'A-1',
          pageIndex: 4,
          updatedAtMs: 250,
        ),
      );
      await store.upsertBookmark(
        PluginBookmarkRecord.make(
          sourceKey: 'plugin_a',
          workId: '1',
          mediaType: PluginMediaType.comic,
          title: 'A-1',
          pageIndex: 4,
          updatedAtMs: 260,
        ),
      );

      final aFavs = store.favoritesForPlugin('plugin_a');
      expect(aFavs.map((e) => e.workId).toList(), ['2', '1']);
      expect(store.favoritesForPlugin('plugin_b').map((e) => e.workId).toList(), ['1']);
      expect(store.countsForPlugin('plugin_a'), (favorites: 2, progress: 1, bookmarks: 1));
      expect(store.countsForPlugin('plugin_b'), (favorites: 1, progress: 0, bookmarks: 0));
    });

    test('removeFavorite tombstones only targeted workId', () async {
      final store = PluginLibraryStore();
      await store.toggleFavorite(
        sourceKey: 'plugin_a',
        workId: '1',
        mediaType: PluginMediaType.comic,
        title: 'A-1',
        nowMs: 100,
      );
      await store.toggleFavorite(
        sourceKey: 'plugin_b',
        workId: '1',
        mediaType: PluginMediaType.comic,
        title: 'B-1',
        nowMs: 100,
      );

      final removed = await store.removeFavorite('plugin_a', '1', nowMs: 200);
      expect(removed, isTrue);
      expect(await store.removeFavorite('plugin_a', '1', nowMs: 250), isFalse);
      expect(store.isFavorite('plugin_a', '1'), isFalse);
      expect(store.isFavorite('plugin_b', '1'), isTrue);

      final tombstone = store.rawFavorites.firstWhere((r) => r.contentKey == 'plugin_a::1');
      expect(tombstone.deleted, isTrue);
      expect(tombstone.updatedAtMs, 200);
    });

    test('clearPluginData writes tombstones that block older/tied LAN sync resurrection', () async {
      final store = PluginLibraryStore();
      await store.toggleFavorite(
        sourceKey: 'plugin_a',
        workId: '1',
        mediaType: PluginMediaType.novel,
        title: 'A-1',
        nowMs: 1000,
      );
      await store.recordProgress(
        const PluginProgressRecord(
          sourceKey: 'plugin_a',
          workId: '1',
          mediaType: PluginMediaType.novel,
          title: 'A-1',
          pageIndex: 2,
          updatedAtMs: 1000,
        ),
      );
      await store.upsertBookmark(
        PluginBookmarkRecord.make(
          sourceKey: 'plugin_a',
          workId: '1',
          mediaType: PluginMediaType.novel,
          title: 'A-1',
          pageIndex: 2,
          updatedAtMs: 1000,
        ),
      );
      await store.toggleFavorite(
        sourceKey: 'plugin_b',
        workId: '9',
        mediaType: PluginMediaType.comic,
        title: 'B-9',
        nowMs: 1000,
      );

      final cleared = await store.clearPluginData('plugin_a', nowMs: 2000);
      expect(cleared, 3);
      expect(store.countsForPlugin('plugin_a'), (favorites: 0, progress: 0, bookmarks: 0));
      expect(store.countsForPlugin('plugin_b'), (favorites: 1, progress: 0, bookmarks: 0));

      // Attempt to resurrect via older & exact-timestamp-tied incoming LAN payload.
      await store.mergeSyncPayload({
        'favorites': [
          const PluginFavoriteRecord(
            sourceKey: 'plugin_a',
            workId: '1',
            mediaType: PluginMediaType.novel,
            title: 'A-1',
            updatedAtMs: 2000,
            deleted: false,
          ).toJson(),
        ],
        'progress': [
          const PluginProgressRecord(
            sourceKey: 'plugin_a',
            workId: '1',
            mediaType: PluginMediaType.novel,
            title: 'A-1',
            pageIndex: 5,
            updatedAtMs: 1500,
          ).toJson(),
        ],
        'bookmarks': [
          PluginBookmarkRecord.make(
            sourceKey: 'plugin_a',
            workId: '1',
            mediaType: PluginMediaType.novel,
            title: 'A-1',
            pageIndex: 2,
            updatedAtMs: 2000,
          ).toJson(),
        ],
      });

      expect(store.countsForPlugin('plugin_a'), (favorites: 0, progress: 0, bookmarks: 0));
      expect(store.countsForPlugin('plugin_b'), (favorites: 1, progress: 0, bookmarks: 0));
    });
  });

  group('PluginBrowseScreen built-in local shelf', () {
    testWidgets('shows local shelf without origin favorites capability, zero network calls, and isolates plugins',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = PluginLibraryStore();
      await store.toggleFavorite(
        sourceKey: 'plugin_a',
        workId: 'a1',
        mediaType: PluginMediaType.novel,
        title: 'Beta 作品',
        nowMs: 100,
      );
      await store.toggleFavorite(
        sourceKey: 'plugin_a',
        workId: 'a2',
        mediaType: PluginMediaType.novel,
        title: 'Alpha 作品',
        nowMs: 200,
      );
      await store.recordProgress(
        const PluginProgressRecord(
          sourceKey: 'plugin_a',
          workId: 'a1',
          mediaType: PluginMediaType.novel,
          title: 'Beta 作品',
          pageIndex: 2,
          updatedAtMs: 500,
        ),
      );
      await store.toggleFavorite(
        sourceKey: 'plugin_b',
        workId: 'b1',
        mediaType: PluginMediaType.novel,
        title: '其他插件作品',
        nowMs: 999,
      );

      final controller = _StubPluginController(
        plugins: [
          _makePlugin(key: 'plugin_a', name: '插件A', favorites: false),
        ],
        baseDir: tempDir,
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          libStore: store,
          home: const PluginBrowseScreen(pluginKey: 'plugin_a'),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('本地书架'), findsNothing);
      expect(find.text('原站收藏'), findsNothing);
      expect(find.byIcon(CupertinoIcons.collections), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.bookmark), findsNothing);
      final feedCallsBeforeShelf = controller.feedCallCount;

      // Switch to local shelf -> zero new network calls
      await tester.tap(find.byIcon(CupertinoIcons.collections));
      await tester.pumpAndSettle();
      expect(find.byIcon(CupertinoIcons.collections_solid), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(controller.feedCallCount, feedCallsBeforeShelf);
      expect(controller.favCallCount, 0);
      expect(controller.searchCallCount, 0);
      expect(find.text('仅存本地 · 无需登录'), findsOneWidget);
      expect(find.text('Alpha 作品'), findsOneWidget);
      expect(find.text('Beta 作品'), findsOneWidget);
      expect(find.text('第 3 章'), findsOneWidget);
      expect(find.text('其他插件作品'), findsNothing);

      // Default sort: 最近收藏 -> Alpha (200) before Beta (100)
      expect(
        tester.getTopLeft(find.text('Alpha 作品')).dy <
            tester.getTopLeft(find.text('Beta 作品')).dy,
        isTrue,
      );

      // Sort by 最近进度 -> Beta (500) before Alpha (0)
      await tester.tap(find.text('最近进度'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Beta 作品')).dy <
            tester.getTopLeft(find.text('Alpha 作品')).dy,
        isTrue,
      );

      // Sort by 标题 -> Alpha before Beta
      await tester.tap(find.text('标题'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Alpha 作品')).dy <
            tester.getTopLeft(find.text('Beta 作品')).dy,
        isTrue,
      );

      // Quick remove first item (Alpha)
      final removeBtns = find.byIcon(CupertinoIcons.xmark_circle_fill);
      expect(removeBtns, findsNWidgets(2));
      await tester.tap(removeBtns.first);
      await tester.pumpAndSettle();
      expect(find.text('Alpha 作品'), findsNothing);
      expect(find.text('Beta 作品'), findsOneWidget);
      expect(store.isFavorite('plugin_a', 'a2'), isFalse);
      expect(store.isFavorite('plugin_b', 'b1'), isTrue);
    });

    for (final viewport in [const Size(400, 800), const Size(1280, 800)]) {
      testWidgets('coexists with origin favorites and renders grid remove button at ${viewport.width.toInt()}x${viewport.height.toInt()}',
          (tester) async {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final store = PluginLibraryStore();
        await store.toggleFavorite(
          sourceKey: 'plugin_g',
          workId: 'g1',
          mediaType: PluginMediaType.comic,
          title: '本地漫画',
          nowMs: 100,
        );
        final controller = _StubPluginController(
          plugins: [
            _makePlugin(
              key: 'plugin_g',
              name: '插件G',
              type: PluginMediaType.comic,
              browseLayout: 'grid',
              favorites: true,
            ),
          ],
          baseDir: tempDir,
        );

        await tester.pumpWidget(
          _wrapApp(
            controller: controller,
            libStore: store,
            home: const PluginBrowseScreen(pluginKey: 'plugin_g'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('本地书架'), findsNothing);
        expect(find.text('原站收藏'), findsNothing);
        expect(find.byIcon(CupertinoIcons.collections), findsOneWidget);
        expect(find.byIcon(CupertinoIcons.bookmark), findsOneWidget);

        await tester.tap(find.byIcon(CupertinoIcons.collections));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byIcon(CupertinoIcons.collections_solid), findsOneWidget);
        expect(find.text('本地漫画'), findsOneWidget);
        expect(find.byIcon(CupertinoIcons.xmark), findsOneWidget);

        await tester.tap(find.byIcon(CupertinoIcons.bookmark));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byIcon(CupertinoIcons.bookmark_fill), findsOneWidget);
        expect(find.text('原站收藏作品'), findsOneWidget);
        expect(controller.favCallCount, 1);

        await tester.tap(find.byIcon(CupertinoIcons.collections));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(CupertinoIcons.xmark));
        await tester.pumpAndSettle();
        expect(find.text('本地书架暂无收藏'), findsOneWidget);
        expect(store.isFavorite('plugin_g', 'g1'), isFalse);
      });
    }

    testWidgets('restores feed items, page, and scroll offset without reloading on exit, and pagination still works',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = PluginLibraryStore();
      final controller = _StubPluginController(
        plugins: [_makePlugin(key: 'plugin_restore', name: '恢复测试源', pagination: PluginPaginationMode.paged)],
        baseDir: tempDir,
        onFetchFeed: (feedKey, page, cursor, cancelToken) async => PluginWorkPage(
          items: [
            for (var i = 0; i < 12; i++)
              PluginWorkItem(id: 'p${page}_$i', title: '第$page页_作品$i'),
          ],
          page: page,
          totalPages: 3,
          hasNext: page < 3,
          cursor: 'cur-${page + 1}',
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          libStore: store,
          home: const PluginBrowseScreen(pluginKey: 'plugin_restore'),
        ),
      );
      await tester.pumpAndSettle();

      expect(controller.feedCallCount, 1);
      expect(find.text('第1页_作品0'), findsOneWidget);

      // Go to page 2
      final nextBtn = find.text('下一页');
      await tester.scrollUntilVisible(
        nextBtn,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(nextBtn);
      await tester.pumpAndSettle();
      expect(controller.feedCallCount, 2);
      expect(controller.feedCalls.last.page, 2);
      expect(find.text('第2页_作品0'), findsOneWidget);

      // Scroll down on page 2
      final scrollView = tester.widget<CustomScrollView>(find.byType(CustomScrollView));
      final scrollCtrl = scrollView.controller!;
      scrollCtrl.jumpTo(320);
      await tester.pumpAndSettle();
      final savedOffset = scrollCtrl.offset;
      expect(savedOffset, greaterThan(100));

      // Enter local shelf and exit back via top local shelf button
      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      expect(find.byIcon(CupertinoIcons.collections_solid), findsOneWidget);
      expect(find.text('仅存本地 · 无需登录'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();

      // Zero reload, page 2 items and scroll offset preserved
      expect(controller.feedCallCount, 2);
      expect(find.byIcon(CupertinoIcons.collections), findsOneWidget);
      expect(scrollCtrl.offset, closeTo(savedOffset, 1.0));

      // Paginate forward to page 3 with preserved cursor
      await tester.scrollUntilVisible(
        find.text('下一页'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();
      expect(controller.feedCallCount, 3);
      expect(controller.feedCalls.last.page, 3);
      expect(controller.feedCalls.last.cursor, 'cur-3');
      expect(find.text('第3页_作品0'), findsOneWidget);
    });

    testWidgets('restores infinite scroll feed and allows _loadMore after exiting local shelf',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = PluginLibraryStore();
      final controller = _StubPluginController(
        plugins: [_makePlugin(key: 'plugin_inf', name: '无限流测试', pagination: PluginPaginationMode.infinite)],
        baseDir: tempDir,
        onFetchFeed: (feedKey, page, cursor, cancelToken) async {
          expect(cancelToken?.isCancelled, isFalse);
          return PluginWorkPage(
            items: [
              for (var i = 0; i < 8; i++)
                PluginWorkItem(id: 'inf_${page}_$i', title: '流_${page}_$i'),
            ],
            page: page,
            hasNext: page < 2,
            cursor: 'inf-cur-${page + 1}',
          );
        },
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          libStore: store,
          home: const PluginBrowseScreen(pluginKey: 'plugin_inf'),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.feedCallCount, 1);

      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();

      expect(controller.feedCallCount, 1);
      expect(find.text('流_1_0'), findsOneWidget);

      // Load more must still work via infinite scroll (fresh non-cancelled CancelToken)
      final scrollView = tester.widget<CustomScrollView>(find.byType(CustomScrollView));
      final scrollCtrl = scrollView.controller!;
      scrollCtrl.jumpTo(scrollCtrl.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(controller.feedCallCount, 2);
      expect(controller.feedCalls.last.page, 2);
      expect(controller.feedCalls.last.cursor, 'inf-cur-2');
      expect(find.text('流_1_0'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('流_2_0'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('流_2_0'), findsOneWidget);
    });

    testWidgets('tapping same feed chip restores without reload, while tapping different feed loads it',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = PluginLibraryStore();
      final controller = _StubPluginController(
        plugins: [
          _makePlugin(
            key: 'plugin_feeds',
            name: '多频道源',
            feeds: const [
              PluginFeedDef(key: 'feed_a', label: '频道A'),
              PluginFeedDef(key: 'feed_b', label: '频道B'),
            ],
          ),
        ],
        baseDir: tempDir,
        onFetchFeed: (feedKey, page, cursor, cancelToken) async => PluginWorkPage(
          items: [PluginWorkItem(id: '${feedKey}_1', title: '内容_$feedKey')],
          page: page,
          hasNext: false,
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          libStore: store,
          home: const PluginBrowseScreen(pluginKey: 'plugin_feeds'),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.feedCallCount, 1);
      expect(find.text('内容_feed_a'), findsOneWidget);

      // Enter local shelf, tap same feed chip (频道A) -> zero new fetchFeed calls
      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('频道A'));
      await tester.pumpAndSettle();
      expect(controller.feedCallCount, 1);
      expect(find.text('内容_feed_a'), findsOneWidget);

      // Enter local shelf again, tap different feed chip (频道B) -> fetches feed B
      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('频道B'));
      await tester.pumpAndSettle();
      expect(controller.feedCallCount, 2);
      expect(controller.feedCalls.last.feedKey, 'feed_b');
      expect(find.text('内容_feed_b'), findsOneWidget);
    });

    testWidgets('restores search mode and originFavorites mode without reloading',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = PluginLibraryStore();
      final controller = _StubPluginController(
        plugins: [
          _makePlugin(
            key: 'plugin_modes',
            name: '多模式源',
            favorites: true,
            search: true,
          ),
        ],
        baseDir: tempDir,
        onSearch: (keyword, page, cursor, filters, cancelToken) async => PluginWorkPage(
          items: [PluginWorkItem(id: 's1', title: '搜索结果_$keyword')],
          page: page,
          hasNext: false,
        ),
        onFetchFavorites: (folder, page, cursor, cancelToken) async => PluginWorkPage(
          items: [PluginWorkItem(id: 'fav1', title: '原站收藏内容')],
          page: page,
          hasNext: false,
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          libStore: store,
          home: const PluginBrowseScreen(pluginKey: 'plugin_modes'),
        ),
      );
      await tester.pumpAndSettle();

      // Search mode round-trip via local shelf button
      await tester.enterText(find.byType(CupertinoSearchTextField), '猫咪');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(controller.searchCallCount, 1);
      expect(find.text('搜索结果_猫咪'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      expect(find.text('仅存本地 · 无需登录'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      expect(controller.searchCallCount, 1);
      expect(find.text('搜索结果_猫咪'), findsOneWidget);
      final searchField = tester.widget<CupertinoSearchTextField>(find.byType(CupertinoSearchTextField));
      expect(searchField.controller?.text, '猫咪');

      // Origin favorites round-trip via local shelf button
      await tester.tap(find.byKey(const ValueKey('plugin_top_origin_favorites_btn')));
      await tester.pumpAndSettle();
      expect(controller.favCallCount, 1);
      expect(find.text('原站收藏内容'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      expect(controller.favCallCount, 1);
      expect(find.byIcon(CupertinoIcons.bookmark_fill), findsOneWidget);
      expect(find.text('原站收藏内容'), findsOneWidget);

      // Origin favorites round-trip via origin favorites button
      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugin_top_origin_favorites_btn')));
      await tester.pumpAndSettle();
      expect(controller.favCallCount, 1);
      expect(find.byIcon(CupertinoIcons.bookmark_fill), findsOneWidget);
      expect(find.text('原站收藏内容'), findsOneWidget);
    });

    testWidgets('cancels pending feed request on enter and reloads it when exiting local shelf',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = PluginLibraryStore();
      final firstCompleter = Completer<PluginWorkPage>();
      CancelToken? firstToken;
      var callIdx = 0;

      final controller = _StubPluginController(
        plugins: [_makePlugin(key: 'plugin_pending', name: '加载中断源')],
        baseDir: tempDir,
        onFetchFeed: (feedKey, page, cursor, cancelToken) {
          callIdx++;
          if (callIdx == 1) {
            firstToken = cancelToken;
            return firstCompleter.future;
          }
          return Future.value(
            PluginWorkPage(
              items: [PluginWorkItem(id: 'reloaded_1', title: '重新加载完成')],
              page: page,
              hasNext: false,
            ),
          );
        },
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          libStore: store,
          home: const PluginBrowseScreen(pluginKey: 'plugin_pending'),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(controller.feedCallCount, 1);

      // Enter local shelf while first request is still pending
      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      expect(firstToken?.isCancelled, isTrue);

      // Complete stale request after cancel
      firstCompleter.complete(
        PluginWorkPage(
          items: [PluginWorkItem(id: 'stale', title: '过期结果')],
          page: 1,
          hasNext: false,
        ),
      );
      await tester.pumpAndSettle();

      // Exit local shelf -> must reload instead of staying empty
      await tester.tap(find.byKey(const ValueKey('plugin_top_local_shelf_btn')));
      await tester.pumpAndSettle();
      expect(controller.feedCallCount, 2);
      expect(find.text('重新加载完成'), findsOneWidget);
      expect(find.text('过期结果'), findsNothing);
    });
  });

  group('PluginDetailScreen local favorite button', () {
    testWidgets('toggles 本地收藏 / 已本地收藏 with preview fallback', (tester) async {
      final store = PluginLibraryStore();
      final controller = _StubPluginController(
        plugins: [
          _makePlugin(key: 'plugin_d', name: '详情源', interaction: true),
        ],
        baseDir: tempDir,
        onFetchDetail: (key, id) async => PluginWorkDetail(
          id: id,
          title: '详情无封面作品',
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          libStore: store,
          home: PluginDetailScreen(
            pluginKey: 'plugin_d',
            workId: 'w42',
            preview: PluginWorkItem(
              id: 'w42',
              title: '预览标题',
              cover: 'https://example.com/cover.jpg',
              authors: const ['预览作者'],
              category: '短篇',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('本地收藏'), findsOneWidget);
      expect(find.text('原站收藏'), findsOneWidget);

      await tester.tap(find.text('本地收藏'));
      await tester.pumpAndSettle();

      expect(find.text('已本地收藏'), findsOneWidget);
      final saved = store.favoritesForPlugin('plugin_d').single;
      expect(saved.workId, 'w42');
      expect(saved.cover, 'https://example.com/cover.jpg');
      expect(saved.authors, ['预览作者']);
      expect(saved.category, '短篇');

      await tester.tap(find.text('已本地收藏'));
      await tester.pumpAndSettle();
      expect(find.text('本地收藏'), findsOneWidget);
      expect(store.isFavorite('plugin_d', 'w42'), isFalse);
    });
  });

  group('PluginManagerScreen uninstall policy & orphan cleanup', () {
    testWidgets('keep option preserves data and surfaces orphan cleanup section', (tester) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = PluginLibraryStore();
      await store.toggleFavorite(
        sourceKey: 'plugin_k',
        workId: 'k1',
        mediaType: PluginMediaType.novel,
        title: '保留作品',
        nowMs: 100,
      );
      final controller = _StubPluginController(
        plugins: [_makePlugin(key: 'plugin_k', name: '待卸载插件K')],
        baseDir: tempDir,
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          libStore: store,
          home: const PluginManagerScreen(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('卸载'));
      await tester.pumpAndSettle();
      expect(find.text('仅卸载（保留书架数据）'), findsOneWidget);
      expect(find.text('卸载并清空书架数据'), findsOneWidget);

      await tester.tap(find.text('仅卸载（保留书架数据）'));
      await tester.pumpAndSettle();

      expect(controller.uninstallCalls.single, (key: 'plugin_k', clearLibraryData: false));
      expect(store.isFavorite('plugin_k', 'k1'), isTrue);
      expect(find.text('已卸载插件保留的书架数据 (1)'), findsOneWidget);
      expect(find.text('plugin_k'), findsOneWidget);

      // Clear orphan data via UI
      await tester.tap(find.text('清理'));
      await tester.pumpAndSettle();
      expect(find.text('清理「plugin_k」书架数据'), findsOneWidget);
      await tester.tap(find.widgetWithText(CupertinoDialogAction, '清理'));
      await tester.pumpAndSettle();

      expect(store.countsForPlugin('plugin_k'), (favorites: 0, progress: 0, bookmarks: 0));
      expect(find.text('已卸载插件保留的书架数据 (1)'), findsNothing);
    });

    testWidgets('clear option tombstones uninstalled plugin only and leaves other plugins intact',
        (tester) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = PluginLibraryStore();
      await store.toggleFavorite(
        sourceKey: 'plugin_x',
        workId: 'x1',
        mediaType: PluginMediaType.comic,
        title: '将被清空',
        nowMs: 100,
      );
      await store.toggleFavorite(
        sourceKey: 'plugin_y',
        workId: 'y1',
        mediaType: PluginMediaType.comic,
        title: '保持不变',
        nowMs: 100,
      );
      final controller = _StubPluginController(
        plugins: [
          _makePlugin(key: 'plugin_x', name: '插件X'),
          _makePlugin(key: 'plugin_y', name: '插件Y'),
        ],
        baseDir: tempDir,
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          libStore: store,
          home: const PluginManagerScreen(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('卸载').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('卸载并清空书架数据'));
      await tester.pumpAndSettle();

      expect(controller.uninstallCalls.single, (key: 'plugin_x', clearLibraryData: true));
      expect(store.isFavorite('plugin_x', 'x1'), isFalse);
      expect(store.rawFavorites.firstWhere((r) => r.contentKey == 'plugin_x::x1').deleted, isTrue);
      expect(store.isFavorite('plugin_y', 'y1'), isTrue);
    });
  });
}
