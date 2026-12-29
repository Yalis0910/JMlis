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
import 'package:jmlis/presentation/plugins/plugin_detail_screen.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubHybridController extends HybridController {
  _StubHybridController() {
    state = const HybridState(
      settings: HybridSettings(),
      activeMode: ActiveMode.directJm,
    );
  }
}

class _RecordedFavCall {
  final String pluginKey;
  final String? folder;
  final int page;
  final String? cursor;

  const _RecordedFavCall({
    required this.pluginKey,
    this.folder,
    required this.page,
    this.cursor,
  });
}

class _RecordedInteractionCall {
  final String pluginKey;
  final String workId;
  final String type;
  final dynamic value;
  final String? folder;

  const _RecordedInteractionCall({
    required this.pluginKey,
    required this.workId,
    required this.type,
    this.value,
    this.folder,
  });
}

class _StubOriginPluginController extends PluginController {
  final InstalledPluginRecord plugin;
  final List<String> feedCalls = [];
  final List<_RecordedFavCall> favCalls = [];
  int folderCalls = 0;
  final List<_RecordedInteractionCall> interactionCalls = [];

  final Future<PluginWorkPage> Function(String feedKey, int page)? onFetchFeed;
  final Future<PluginWorkPage> Function(_RecordedFavCall call)? onFetchFavorites;
  final Future<List<PluginFavoriteFolder>> Function()? onFetchFolders;
  final Future<PluginWorkDetail> Function(String workId)? onFetchDetail;
  final Future<PluginInteractionResult> Function(_RecordedInteractionCall call)?
      onInteraction;

  _StubOriginPluginController._({
    required this.plugin,
    required super.runtimePool,
    this.onFetchFeed,
    this.onFetchFavorites,
    this.onFetchFolders,
    this.onFetchDetail,
    this.onInteraction,
  }) : super.forTesting(
          repoManager: PluginRepositoryManager(runtimePool: runtimePool),
          initialState: PluginState(initialized: true, plugins: [plugin]),
        );

  factory _StubOriginPluginController({
    required InstalledPluginRecord plugin,
    Future<PluginWorkPage> Function(String feedKey, int page)? onFetchFeed,
    Future<PluginWorkPage> Function(_RecordedFavCall call)? onFetchFavorites,
    Future<List<PluginFavoriteFolder>> Function()? onFetchFolders,
    Future<PluginWorkDetail> Function(String workId)? onFetchDetail,
    Future<PluginInteractionResult> Function(_RecordedInteractionCall call)?
        onInteraction,
  }) {
    return _StubOriginPluginController._(
      plugin: plugin,
      runtimePool: PluginRuntimePool(),
      onFetchFeed: onFetchFeed,
      onFetchFavorites: onFetchFavorites,
      onFetchFolders: onFetchFolders,
      onFetchDetail: onFetchDetail,
      onInteraction: onInteraction,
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
    feedCalls.add('$feedKey:$page');
    if (onFetchFeed != null) return onFetchFeed!(feedKey, page);
    return Future.value(
      PluginWorkPage(
        items: [
          PluginWorkItem(id: 'feed-1', title: '常规列表作品'),
        ],
        page: page,
        hasNext: false,
      ),
    );
  }

  @override
  Future<PluginWorkPage> fetchFavorites(
    String pluginKey, {
    String? folder,
    int page = 1,
    String? cursor,
    CancelToken? cancelToken,
  }) {
    final call = _RecordedFavCall(
      pluginKey: pluginKey,
      folder: folder,
      page: page,
      cursor: cursor,
    );
    favCalls.add(call);
    if (onFetchFavorites != null) return onFetchFavorites!(call);
    return Future.value(
      PluginWorkPage(
        items: [
          PluginWorkItem(id: 'fav-1', title: '原站收藏作品'),
        ],
        page: page,
        hasNext: false,
      ),
    );
  }

  @override
  Future<List<PluginFavoriteFolder>> fetchFavoriteFolders(
    String pluginKey, {
    CancelToken? cancelToken,
  }) {
    folderCalls++;
    if (onFetchFolders != null) return onFetchFolders!();
    return Future.value(const []);
  }

  @override
  Future<PluginWorkDetail> fetchDetail(
    String pluginKey,
    String workId, {
    CancelToken? cancelToken,
  }) {
    if (onFetchDetail != null) return onFetchDetail!(workId);
    return Future.value(
      PluginWorkDetail(
        id: workId,
        title: '测试作品详情',
        isFavorited: false,
      ),
    );
  }

  @override
  Future<PluginInteractionResult> invokeInteraction(
    String pluginKey, {
    required String workId,
    required String type,
    dynamic value,
    String? folder,
  }) {
    final call = _RecordedInteractionCall(
      pluginKey: pluginKey,
      workId: workId,
      type: type,
      value: value,
      folder: folder,
    );
    interactionCalls.add(call);
    if (onInteraction != null) return onInteraction!(call);
    return Future.value(
      PluginInteractionResult(
        ok: true,
        favorited: value is bool ? value : null,
      ),
    );
  }
}

InstalledPluginRecord _makePlugin({
  bool favorites = false,
  bool favoriteFolders = false,
  bool interaction = false,
  List<PluginFeedDef> feeds = const [
    PluginFeedDef(key: 'hot', label: '热门'),
  ],
}) {
  return InstalledPluginRecord(
    key: 'origin_demo',
    version: '1.0.0',
    originRepoUrl: 'https://example.com/index.json',
    enabled: true,
    sha256: 'abc',
    installedAtMs: 0,
    updatedAtMs: 0,
    manifest: PluginManifest(
      apiVersion: 1,
      key: 'origin_demo',
      name: '原站演示源',
      version: '1.0.0',
      minAppVersion: '3.0.0',
      type: PluginMediaType.novel,
      browseLayout: 'list',
      defaultFeed: feeds.isNotEmpty ? feeds.first.key : '',
      feeds: feeds,
      capabilities: PluginCapabilities(
        feed: feeds.isNotEmpty,
        detail: true,
        favorites: favorites,
        favoriteFolders: favoriteFolders,
        interaction: interaction,
      ),
    ),
  );
}

Widget _wrapApp({
  required _StubOriginPluginController controller,
  required Widget home,
}) {
  return ProviderScope(
    overrides: [
      hybridControllerProvider.overrideWith((_) => _StubHybridController()),
      pluginControllerProvider.overrideWith((_) => controller),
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
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Origin favorites models', () {
    test('PluginFavoriteFolder.fromJson parses aliases, count, and fallback name', () {
      final f1 = PluginFavoriteFolder.fromJson({'id': 'f1', 'name': '常看', 'count': 12});
      expect(f1.id, 'f1');
      expect(f1.name, '常看');
      expect(f1.count, 12);

      final f2 = PluginFavoriteFolder.fromJson({'key': 'later', 'label': '稍后看'});
      expect(f2.id, 'later');
      expect(f2.name, '稍后看');
      expect(f2.count, isNull);

      final f3 = PluginFavoriteFolder.fromJson({'value': 'v_only'});
      expect(f3.id, 'v_only');
      expect(f3.name, 'v_only');

      final f4 = PluginFavoriteFolder.fromJson({'id': 't1', 'title': '标题夹', 'count': 'bad'});
      expect(f4.id, 't1');
      expect(f4.name, '标题夹');
      expect(f4.count, isNull);
    });

    test('PluginInteractionResult.fromJson parses ok, favorited aliases, and defaults', () {
      final r1 = PluginInteractionResult.fromJson({});
      expect(r1.ok, isTrue);
      expect(r1.favorited, isNull);
      expect(r1.message, '');

      final r2 = PluginInteractionResult.fromJson({
        'ok': false,
        'isFavorited': true,
        'message': '受限',
      });
      expect(r2.ok, isFalse);
      expect(r2.favorited, isTrue);
      expect(r2.message, '受限');

      final r3 = PluginInteractionResult.fromJson({'favorited': false});
      expect(r3.ok, isTrue);
      expect(r3.favorited, isFalse);
    });

    test('PluginWorkDetail.fromJson parses optional isFavorited and favoriteFolderId', () {
      final d0 = PluginWorkDetail.fromJson({'id': 'w0', 'title': '无字段'});
      expect(d0.isFavorited, isNull);
      expect(d0.favoriteFolderId, isNull);

      final d1 = PluginWorkDetail.fromJson({
        'id': 'w1',
        'title': '已收藏',
        'isFavorited': true,
        'favoriteFolderId': 'folder_a',
      });
      expect(d1.isFavorited, isTrue);
      expect(d1.favoriteFolderId, 'folder_a');

      final d2 = PluginWorkDetail.fromJson({
        'id': 'w2',
        'title': '别名字段',
        'favorited': false,
        'folderId': '  folder_b  ',
      });
      expect(d2.isFavorited, isFalse);
      expect(d2.favoriteFolderId, 'folder_b');
    });
  });

  group('PluginBrowseScreen origin favorites', () {
    testWidgets('hides origin favorites chip and bookmark icon when capability is false',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = _StubOriginPluginController(
        plugin: _makePlugin(favorites: false),
      );
      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginBrowseScreen(pluginKey: 'origin_demo'),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('原站收藏'), findsNothing);
      expect(find.byIcon(CupertinoIcons.bookmark), findsNothing);
      expect(find.byIcon(CupertinoIcons.bookmark_fill), findsNothing);
      expect(controller.favCalls, isEmpty);
    });

    for (final viewport in [const Size(400, 800), const Size(1280, 800)]) {
      testWidgets('switches to origin favorites, filters folders, paginates with cursor, and returns to feed at ${viewport.width.toInt()}x${viewport.height.toInt()}',
          (tester) async {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = _StubOriginPluginController(
          plugin: _makePlugin(favorites: true, favoriteFolders: true),
          onFetchFolders: () async => const [
            PluginFavoriteFolder(id: 'f1', name: '默认书架', count: 3),
            PluginFavoriteFolder(id: 'f2', name: '精选收藏', count: 5),
          ],
          onFetchFavorites: (call) async => PluginWorkPage(
            items: [
              PluginWorkItem(
                id: 'fav-${call.folder ?? "all"}-${call.page}',
                title: '收藏_${call.folder ?? "all"}_第${call.page}页',
              ),
            ],
            page: call.page,
            totalPages: 3,
            hasNext: call.page < 3,
            cursor: 'cur-${call.page + 1}',
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            controller: controller,
            home: const PluginBrowseScreen(pluginKey: 'origin_demo'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('常规列表作品'), findsOneWidget);
        expect(find.text('原站收藏'), findsNothing);
        expect(find.byIcon(CupertinoIcons.bookmark), findsOneWidget);

        // Tap origin favorites top-bar icon
        await tester.tap(find.byIcon(CupertinoIcons.bookmark));
        await tester.pumpAndSettle();
        expect(find.byIcon(CupertinoIcons.bookmark_fill), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(controller.favCalls.length, 1);
        expect(controller.favCalls.last.folder, isNull);
        expect(controller.favCalls.last.page, 1);
        expect(controller.folderCalls, 1);
        expect(find.text('收藏_all_第1页'), findsOneWidget);
        expect(find.text('全部'), findsOneWidget);
        expect(find.text('默认书架 (3)'), findsOneWidget);
        expect(find.text('精选收藏 (5)'), findsOneWidget);

        // Switch folder
        await tester.tap(find.text('精选收藏 (5)'));
        await tester.pumpAndSettle();
        expect(controller.favCalls.last.folder, 'f2');
        expect(controller.favCalls.last.page, 1);
        expect(find.text('收藏_f2_第1页'), findsOneWidget);

        // Paginate forward with cursor
        await tester.ensureVisible(find.text('下一页'));
        await tester.tap(find.text('下一页'));
        await tester.pumpAndSettle();
        expect(controller.favCalls.last.folder, 'f2');
        expect(controller.favCalls.last.page, 2);
        expect(controller.favCalls.last.cursor, 'cur-2');
        expect(find.text('收藏_f2_第2页'), findsOneWidget);

        // Return to regular feed
        await tester.ensureVisible(find.text('热门'));
        await tester.tap(find.text('热门'));
        await tester.pumpAndSettle();
        expect(find.text('常规列表作品'), findsOneWidget);
        expect(controller.feedCalls.length, 2);
      });
    }

    testWidgets('shows login prompt cleanly when fetchFavorites throws LOGIN_REQUIRED',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = _StubOriginPluginController(
        plugin: _makePlugin(favorites: true, favoriteFolders: true),
        onFetchFolders: () async =>
            throw const PluginException(PluginErrorCode.loginRequired, '请先登录'),
        onFetchFavorites: (_) async =>
            throw const PluginException(PluginErrorCode.loginRequired, '请先登录'),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginBrowseScreen(
            pluginKey: 'origin_demo',
            initialFavorites: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('需要登录站点账号'), findsOneWidget);
      expect(find.text('账号 / 导入 Cookie'), findsOneWidget);
    });
  });

  group('PluginDetailScreen origin favorite interaction', () {
    testWidgets('hides origin favorite button when interaction capability is false',
        (tester) async {
      final controller = _StubOriginPluginController(
        plugin: _makePlugin(interaction: false),
      );
      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginDetailScreen(pluginKey: 'origin_demo', workId: 'w1'),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('本地收藏'), findsOneWidget);
      expect(find.text('原站收藏'), findsNothing);
    });

    testWidgets('supports folder selection, cancel, toggle off, and LOGIN_REQUIRED handling',
        (tester) async {
      var failWithLogin = false;
      final controller = _StubOriginPluginController(
        plugin: _makePlugin(
          favorites: true,
          favoriteFolders: true,
          interaction: true,
        ),
        onFetchDetail: (id) async => PluginWorkDetail(
          id: id,
          title: '互动测试作品',
          isFavorited: false,
        ),
        onFetchFolders: () async => const [
          PluginFavoriteFolder(id: 'f1', name: '默认夹', count: 1),
          PluginFavoriteFolder(id: 'f2', name: '置顶夹', count: 4),
        ],
        onInteraction: (call) async {
          if (failWithLogin) {
            throw const PluginException(PluginErrorCode.loginRequired, '登录已过期');
          }
          return PluginInteractionResult(
            ok: true,
            favorited: call.value as bool,
          );
        },
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginDetailScreen(pluginKey: 'origin_demo', workId: 'w1'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('原站收藏'), findsOneWidget);

      // Open folder picker and cancel -> must NOT call invokeInteraction
      await tester.tap(find.text('原站收藏'));
      await tester.pumpAndSettle();
      expect(find.text('选择原站收藏夹'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(controller.interactionCalls, isEmpty);
      expect(find.text('原站收藏'), findsOneWidget);

      // Pick f2 -> calls invokeInteraction and toggles to 已原站收藏
      await tester.tap(find.text('原站收藏'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('置顶夹 (4)'));
      await tester.pumpAndSettle();
      expect(controller.interactionCalls.length, 1);
      expect(controller.interactionCalls.last.workId, 'w1');
      expect(controller.interactionCalls.last.type, 'favorite');
      expect(controller.interactionCalls.last.value, isTrue);
      expect(controller.interactionCalls.last.folder, 'f2');
      expect(find.text('已原站收藏'), findsOneWidget);

      // Toggle off -> does NOT open folder picker
      await tester.tap(find.text('已原站收藏'));
      await tester.pumpAndSettle();
      expect(find.text('选择原站收藏夹'), findsNothing);
      expect(controller.interactionCalls.length, 2);
      expect(controller.interactionCalls.last.value, isFalse);
      expect(find.text('原站收藏'), findsOneWidget);

      // LOGIN_REQUIRED on next tap -> shows login dialog and keeps state unchanged
      failWithLogin = true;
      await tester.tap(find.text('原站收藏'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('默认夹 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('需要登录站点账号'), findsOneWidget);
      expect(find.text('去登录'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('原站收藏'), findsOneWidget);
    });
  });
}
