import 'dart:convert';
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
import 'package:jmlis/presentation/plugins/plugin_aggregate_search_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_browse_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_detail_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_hub_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_widgets.dart';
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

class _FakeJsEngine implements JsEngine {
  final Map<String, dynamic> manifestOverride;

  _FakeJsEngine(this.manifestOverride);

  @override
  Future<void> initialize() async {}

  @override
  void registerAsyncHandler(String name, Future<String> Function(String) handler) {}

  @override
  Future<String> evaluate(String code, {String? sourceUrl}) async {
    if (code.contains('__inspectManifest')) {
      return jsonEncode(manifestOverride);
    }
    return 'null';
  }

  @override
  Future<String> evaluateAsyncResult(
    String expression, {
    Duration timeout = const Duration(seconds: 15),
    Future<void>? cancelFuture,
  }) async {
    return jsonEncode({'ok': true, 'data': null});
  }

  @override
  Future<void> dispose() async {}
}

class _StubHttpAdapter implements HttpClientAdapter {
  final Map<String, ({int status, String body})> routes;

  _StubHttpAdapter(this.routes);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final hit = routes[options.uri.toString()];
    if (hit == null) return ResponseBody.fromString('not found', 404);
    return ResponseBody.fromString(hit.body, hit.status);
  }

  @override
  void close({bool force = false}) {}
}

class _MixedPluginController extends PluginController {
  final InstalledPluginRecord plugin;
  final List<String?> searchMediaTypes = [];
  final Future<PluginWorkPage> Function(String feedKey, int page)? onFetchFeed;
  final Future<PluginWorkPage> Function(String keyword, String? mediaType)? onSearch;
  final Future<PluginWorkDetail> Function(String workId)? onFetchDetail;

  _MixedPluginController._({
    required this.plugin,
    required super.runtimePool,
    this.onFetchFeed,
    this.onSearch,
    this.onFetchDetail,
  }) : super.forTesting(
          repoManager: PluginRepositoryManager(runtimePool: runtimePool),
          initialState: PluginState(initialized: true, plugins: [plugin]),
        );

  factory _MixedPluginController({
    required InstalledPluginRecord plugin,
    Future<PluginWorkPage> Function(String feedKey, int page)? onFetchFeed,
    Future<PluginWorkPage> Function(String keyword, String? mediaType)? onSearch,
    Future<PluginWorkDetail> Function(String workId)? onFetchDetail,
  }) {
    return _MixedPluginController._(
      plugin: plugin,
      runtimePool: PluginRuntimePool(),
      onFetchFeed: onFetchFeed,
      onSearch: onSearch,
      onFetchDetail: onFetchDetail,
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
  }) async {
    if (onFetchFeed != null) return onFetchFeed!(feedKey, page);
    return const PluginWorkPage(items: [], page: 1, hasNext: false);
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
    searchMediaTypes.add(mediaType);
    if (onSearch != null) return onSearch!(keyword, mediaType);
    return const PluginWorkPage(items: [], page: 1, hasNext: false);
  }

  @override
  Future<PluginWorkDetail> fetchDetail(
    String pluginKey,
    String workId, {
    CancelToken? cancelToken,
  }) async {
    if (onFetchDetail != null) return onFetchDetail!(workId);
    return PluginWorkDetail(id: workId, title: workId);
  }
}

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

InstalledPluginRecord _makeMixedPlugin({
  List<PluginMediaType> mediaTypes = const [
    PluginMediaType.comic,
    PluginMediaType.novel,
    PluginMediaType.video,
  ],
}) {
  return InstalledPluginRecord(
    key: 'demo_mixed',
    version: '1.0.0',
    originRepoUrl: 'https://example.com/index.json',
    enabled: true,
    sha256: 'abc',
    installedAtMs: 1,
    updatedAtMs: 1,
    manifest: PluginManifest(
      apiVersion: 1,
      key: 'demo_mixed',
      name: '综合示范站',
      version: '1.0.0',
      minAppVersion: '3.1.1',
      type: PluginMediaType.mixed,
      mediaTypes: mediaTypes,
      browseLayout: 'grid',
      defaultFeed: 'all',
      feeds: const [
        PluginFeedDef(key: 'all', label: '综合', layout: 'grid'),
        PluginFeedDef(key: 'comic', label: '漫画', mediaType: PluginMediaType.comic, layout: 'grid'),
        PluginFeedDef(key: 'novel', label: '小说', mediaType: PluginMediaType.novel, layout: 'list'),
        PluginFeedDef(key: 'video', label: '视频', mediaType: PluginMediaType.video, layout: 'grid'),
      ],
      domains: const ['example.com'],
      capabilities: const PluginCapabilities(
        feed: true,
        search: true,
        detail: true,
        chapter: true,
        textChapter: true,
        videos: true,
      ),
    ),
  );
}

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jmlis_mixed_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('PluginMediaType parsing and concrete guards work cleanly', () {
    expect(PluginMediaType.parse('mixed'), PluginMediaType.mixed);
    expect(PluginMediaType.mixed.isConcrete, isFalse);
    expect(PluginMediaType.tryParseConcrete('mixed'), isNull);
    expect(PluginMediaType.tryParseConcrete('novel'), PluginMediaType.novel);
    expect(
      PluginMediaType.parseConcrete('mixed', fallback: PluginMediaType.video),
      PluginMediaType.video,
    );
    expect(
      PluginMediaType.parseConcrete('unknown', fallback: PluginMediaType.mixed),
      PluginMediaType.comic,
    );
  });

  test('PluginManifest infers mediaTypes from capabilities and matches filters', () {
    final inferred = PluginManifest.fromJson({
      'apiVersion': 1,
      'key': 'mix_infer',
      'name': 'Mixed Infer',
      'version': '1.0.0',
      'minAppVersion': '3.1.1',
      'type': 'mixed',
      'domains': ['example.com'],
      'capabilities': {
        'feed': true,
        'chapter': false,
        'textChapter': true,
        'videos': true,
      },
    });
    expect(inferred.effectiveMediaTypes, [PluginMediaType.novel, PluginMediaType.video]);
    expect(inferred.matchesFilter('all'), isTrue);
    expect(inferred.matchesFilter('novel'), isTrue);
    expect(inferred.matchesFilter('video'), isTrue);
    expect(inferred.matchesFilter('comic'), isFalse);
    expect(inferred.defaultConcreteMediaType, PluginMediaType.novel);

    final serialized = inferred.toJson();
    expect(serialized['type'], 'mixed');
    expect(serialized['mediaTypes'], ['novel', 'video']);

    final repoEntry = PluginRepoEntry.fromJson({
      'key': 'mix_infer',
      'name': 'Mixed Infer',
      'version': '1.0.0',
      'minAppVersion': '3.1.1',
      'type': 'mixed',
      'mediaTypes': ['novel', 'video'],
      'file': 'plugins/mix_infer/main.js',
      'sha256': '0000',
    });
    expect(repoEntry.matchesFilter('novel'), isTrue);
    expect(repoEntry.matchesFilter('video'), isTrue);
    expect(repoEntry.matchesFilter('comic'), isFalse);
    expect(pluginRepoEntryTypeSummary(repoEntry), '综合 · 小说/视频');
  });

  test('resolvePluginWorkMediaType honors chapter > detail > preview > feed > manifest', () {
    final manifest = _makeMixedPlugin(mediaTypes: const [PluginMediaType.comic, PluginMediaType.novel]).manifest;
    final feed = const PluginFeedDef(key: 'f', label: '视频区', mediaType: PluginMediaType.video);
    final previewLegacy = PluginWorkItem.fromJson({
      'id': 'w1',
      'title': 'Legacy',
      'mediaKind': 'novel',
    });
    final detail = PluginWorkDetail.fromJson({
      'id': 'w1',
      'title': 'Detail',
      'mediaType': 'video',
    });
    final chapter = PluginChapter.fromJson({
      'id': 'ch1',
      'title': '番外小说',
      'mediaType': 'novel',
    });

    expect(
      resolvePluginWorkMediaType(
        manifest: manifest,
        detail: detail,
        preview: previewLegacy,
        chapter: chapter,
        feed: feed,
      ),
      PluginMediaType.novel,
    );
    expect(
      resolvePluginWorkMediaType(
        manifest: manifest,
        detail: detail,
        preview: previewLegacy,
        feed: feed,
      ),
      PluginMediaType.video,
    );
    expect(
      resolvePluginWorkMediaType(
        manifest: manifest,
        preview: previewLegacy,
        feed: feed,
      ),
      PluginMediaType.novel,
    );
    expect(
      resolvePluginWorkMediaType(manifest: manifest, feed: feed),
      PluginMediaType.video,
    );
    expect(
      resolvePluginWorkMediaType(manifest: manifest),
      PluginMediaType.comic,
    );
  });

  test('PluginRepositoryManager validates mixed mediaTypes against script manifest', () async {
    const scriptBody = 'Jmlis.register({ key: "mix_repo" });';
    final sha = PluginRepositoryManager.computeSha256Hex(scriptBody);
    final repoUrl = 'https://example.com/plugins/index.json';
    final scriptUrl = 'https://example.com/plugins/plugins/mix_repo/main.js';

    final badPool = PluginRuntimePool(
      engineFactory: () => _FakeJsEngine({
        'apiVersion': 1,
        'key': 'mix_repo',
        'name': 'Mix Repo',
        'version': '1.0.0',
        'minAppVersion': '3.1.1',
        'type': 'mixed',
        'mediaTypes': ['comic', 'novel'],
        'domains': ['example.com'],
        'capabilities': {'chapter': true, 'textChapter': true},
      }),
      secureStorage: InMemoryPluginSecureStorage(),
      runtimeSourceLoader: () async => '',
    );
    final dio = Dio()
      ..httpClientAdapter = _StubHttpAdapter({
        scriptUrl: (status: 200, body: scriptBody),
      });
    final mgr = PluginRepositoryManager(
      baseDir: tempDir,
      runtimePool: badPool,
      dio: dio,
      appVersion: '3.1.1',
    );
    await mgr.ensureInitialized();

    final mismatchedEntry = PluginRepoEntry(
      key: 'mix_repo',
      name: 'Mix Repo',
      version: '1.0.0',
      minAppVersion: '3.1.1',
      type: PluginMediaType.mixed,
      mediaTypes: const [PluginMediaType.comic, PluginMediaType.video],
      file: 'plugins/mix_repo/main.js',
      sha256: sha,
      domains: const ['example.com'],
    );
    await expectLater(
      () => mgr.installFromRepo(normalizedRepoUrl: repoUrl, entry: mismatchedEntry),
      throwsA(isA<PluginException>()),
    );

    final matchedEntry = PluginRepoEntry(
      key: 'mix_repo',
      name: 'Mix Repo',
      version: '1.0.0',
      minAppVersion: '3.1.1',
      type: PluginMediaType.mixed,
      mediaTypes: const [PluginMediaType.comic, PluginMediaType.novel],
      file: 'plugins/mix_repo/main.js',
      sha256: sha,
      domains: const ['example.com'],
    );
    final installed = await mgr.installFromRepo(normalizedRepoUrl: repoUrl, entry: matchedEntry);
    expect(installed.manifest.type, PluginMediaType.mixed);
    expect(
      installed.manifest.effectiveMediaTypes,
      [PluginMediaType.comic, PluginMediaType.novel],
    );
    await badPool.disposeAll();
  });

  test('PluginLibraryStore sanitizes mixed mediaType to concrete comic', () async {
    final favFromJson = PluginFavoriteRecord.fromJson({
      'sourceKey': 'demo_mixed',
      'workId': 'w1',
      'mediaType': 'mixed',
      'title': 'Bad',
      'updatedAtMs': 1,
    });
    expect(favFromJson.mediaType, PluginMediaType.comic);

    final progFromJson = PluginProgressRecord.fromJson({
      'sourceKey': 'demo_mixed',
      'workId': 'w1',
      'mediaType': 'mixed',
      'title': 'Bad',
      'updatedAtMs': 1,
    });
    expect(progFromJson.mediaType, PluginMediaType.comic);

    final bm = PluginBookmarkRecord.make(
      sourceKey: 'demo_mixed',
      workId: 'w1',
      mediaType: PluginMediaType.mixed,
      title: 'Bad',
    );
    expect(bm.mediaType, PluginMediaType.comic);

    final prefs = await SharedPreferences.getInstance();
    final store = PluginLibraryStore(prefs: prefs);
    await store.toggleFavorite(
      sourceKey: 'demo_mixed',
      workId: 'w1',
      mediaType: PluginMediaType.mixed,
      title: 'Sanitized',
    );
    expect(store.favoritesForPlugin('demo_mixed').single.mediaType, PluginMediaType.comic);

    await store.recordProgress(
      const PluginProgressRecord(
        sourceKey: 'demo_mixed',
        workId: 'w1',
        mediaType: PluginMediaType.mixed,
        title: 'Sanitized',
        updatedAtMs: 10,
      ),
    );
    expect(store.getProgress('demo_mixed', 'w1')!.mediaType, PluginMediaType.comic);
  });

  testWidgets('PluginHubScreen shows mixed plugin under all supported tabs', (tester) async {
    final mixed = _makeMixedPlugin(
      mediaTypes: const [PluginMediaType.comic, PluginMediaType.video],
    );
    final ctrl = _MixedPluginController(plugin: mixed);
    addTearDown(ctrl.runtimePool.disposeAll);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [pluginControllerProvider.overrideWith((_) => ctrl)],
        child: _wrapApp(const PluginHubScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('综合示范站'), findsOneWidget);
    expect(find.text('综合'), findsOneWidget);

    await tester.tap(find.text('漫画'));
    await tester.pumpAndSettle();
    expect(find.text('综合示范站'), findsOneWidget);

    await tester.tap(find.text('视频').first);
    await tester.pumpAndSettle();
    expect(find.text('综合示范站'), findsOneWidget);

    await tester.tap(find.text('小说'));
    await tester.pumpAndSettle();
    expect(find.text('综合示范站'), findsNothing);
  });

  testWidgets('PluginDetailScreen dispatches labels, badge, and local favorite by work mediaType',
      (tester) async {
    final mixed = _makeMixedPlugin();
    final prefs = await SharedPreferences.getInstance();
    final libStore = PluginLibraryStore(prefs: prefs);
    final ctrl = _MixedPluginController(
      plugin: mixed,
      onFetchDetail: (workId) async {
        if (workId == 'video:1') {
          return const PluginWorkDetail(
            id: 'video:1',
            title: '示例视频',
            mediaType: PluginMediaType.video,
            chapters: [PluginChapter(id: 'ep1', title: '正片')],
          );
        }
        return const PluginWorkDetail(
          id: 'mixed:1',
          title: '混合章节作品',
          mediaType: PluginMediaType.comic,
          chapters: [
            PluginChapter(id: 'c1', title: '正片漫画'),
            PluginChapter(id: 'n1', title: '番外小说', mediaType: PluginMediaType.novel),
          ],
        );
      },
    );
    addTearDown(ctrl.runtimePool.disposeAll);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => ctrl),
          pluginLibraryProvider.overrideWith((_) => PluginLibraryNotifier(store: libStore)),
        ],
        child: _wrapApp(
          const PluginDetailScreen(
            key: ValueKey('detail-video'),
            pluginKey: 'demo_mixed',
            workId: 'video:1',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('播放'), findsOneWidget);
    expect(find.text('视频'), findsWidgets);

    await tester.tap(find.text('本地收藏'));
    await tester.pumpAndSettle();
    expect(
      libStore.favoritesForPlugin('demo_mixed').single.mediaType,
      PluginMediaType.video,
    );

    // Mixed-chapter work shows chapter-level badge for the novel side chapter.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => ctrl),
          pluginLibraryProvider.overrideWith((_) => PluginLibraryNotifier(store: libStore)),
        ],
        child: _wrapApp(
          const PluginDetailScreen(
            key: ValueKey('detail-mixed'),
            pluginKey: 'demo_mixed',
            workId: 'mixed:1',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('开始浏览'), findsOneWidget);
    expect(find.text('含 图集 ×1 · 文章 ×1'), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.photo_on_rectangle), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.doc_text), findsOneWidget);
    expect(find.text('番外小说'), findsOneWidget);
    expect(find.text('小说'), findsOneWidget);
  });

  testWidgets('PluginAggregateSearchScreen forwards mediaType filter and hides non-matching items',
      (tester) async {
    final mixed = _makeMixedPlugin();
    final ctrl = _MixedPluginController(
      plugin: mixed,
      onSearch: (keyword, mediaType) async {
        // Deliberately return mixed items to verify client-side filtering too.
        return const PluginWorkPage(
          items: [
            PluginWorkItem(id: 'comic:1', title: '结果漫画', mediaType: PluginMediaType.comic),
            PluginWorkItem(id: 'video:1', title: '结果视频', mediaType: PluginMediaType.video),
          ],
          page: 1,
          hasNext: false,
        );
      },
    );
    addTearDown(ctrl.runtimePool.disposeAll);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => ctrl),
        ],
        child: _wrapApp(const PluginAggregateSearchScreen(initialQuery: '结果')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('结果漫画'), findsOneWidget);
    expect(find.text('结果视频'), findsOneWidget);
    expect(ctrl.searchMediaTypes.last, isNull);

    await tester.tap(find.text('视频').first);
    await tester.pumpAndSettle();

    expect(ctrl.searchMediaTypes.last, 'video');
    expect(find.text('结果视频'), findsOneWidget);
    expect(find.text('结果漫画'), findsNothing);
  });

  testWidgets('PluginBrowseScreen switches layout per feed for mixed plugin and shows item badges',
      (tester) async {
    final mixed = _makeMixedPlugin();
    final ctrl = _MixedPluginController(
      plugin: mixed,
      onFetchFeed: (feedKey, page) async {
        if (feedKey == 'novel') {
          return const PluginWorkPage(
            items: [
              PluginWorkItem(id: 'novel:1', title: '小说条目A', subtitle: '简介文本', mediaType: PluginMediaType.novel),
            ],
            page: 1,
            hasNext: false,
          );
        }
        return const PluginWorkPage(
          items: [
            PluginWorkItem(id: 'comic:1', title: '漫画条目A', mediaType: PluginMediaType.comic),
            PluginWorkItem(id: 'video:1', title: '视频条目A', mediaType: PluginMediaType.video),
          ],
          page: 1,
          hasNext: false,
        );
      },
    );
    addTearDown(ctrl.runtimePool.disposeAll);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => ctrl),
        ],
        child: _wrapApp(const PluginBrowseScreen(pluginKey: 'demo_mixed')),
      ),
    );
    await tester.pumpAndSettle();

    // Default mixed feed renders per-item badges.
    expect(find.byType(PluginMediaTypeBadge), findsNWidgets(2));

    // Switching to novel feed (layout: list) switches to editorial card & hides single-type badge.
    await tester.tap(find.text('小说').first);
    await tester.pumpAndSettle();

    expect(find.text('小说条目A'), findsOneWidget);
    expect(find.text('简介文本'), findsOneWidget);
    expect(find.byType(PluginMediaTypeBadge), findsNothing);
  });

  test('concrete type ignores mismatched mediaTypes in PluginManifest and PluginRepoEntry', () {
    final manifest = PluginManifest.fromJson({
      'apiVersion': 1,
      'key': 'strict_comic',
      'name': 'Strict Comic',
      'version': '1.0.0',
      'minAppVersion': '3.1.1',
      'type': 'comic',
      'mediaTypes': ['video'],
      'domains': ['example.com'],
    });
    expect(manifest.effectiveMediaTypes, [PluginMediaType.comic]);
    expect(manifest.supportsMediaType(PluginMediaType.comic), isTrue);
    expect(manifest.supportsMediaType(PluginMediaType.video), isFalse);

    final entry = PluginRepoEntry.fromJson({
      'key': 'strict_comic',
      'name': 'Strict Comic',
      'version': '1.0.0',
      'minAppVersion': '3.1.1',
      'type': 'comic',
      'mediaTypes': ['video'],
      'file': 'plugins/strict_comic/main.js',
      'sha256': '0000',
    });
    expect(entry.effectiveMediaTypes, [PluginMediaType.comic]);
    expect(entry.matchesFilter('comic'), isTrue);
    expect(entry.matchesFilter('video'), isFalse);
  });

  testWidgets('PluginAggregateSearchScreen keeps untagged items from mixed plugin when filtering by video',
      (tester) async {
    final mixed = _makeMixedPlugin();
    final ctrl = _MixedPluginController(
      plugin: mixed,
      onSearch: (keyword, mediaType) async {
        return const PluginWorkPage(
          items: [
            PluginWorkItem(id: 'video:untagged', title: '未打标视频结果'),
          ],
          page: 1,
          hasNext: false,
        );
      },
    );
    addTearDown(ctrl.runtimePool.disposeAll);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => ctrl),
        ],
        child: _wrapApp(const PluginAggregateSearchScreen(initialQuery: '测试')),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('视频').first);
    await tester.pumpAndSettle();

    expect(ctrl.searchMediaTypes.last, 'video');
    expect(find.text('未打标视频结果'), findsOneWidget);
    expect(find.text('无匹配结果'), findsNothing);
  });
}
