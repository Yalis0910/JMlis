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
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/presentation/plugins/plugin_aggregate_search_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_browse_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_detail_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_widgets.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubHybridController extends HybridController {
  _StubHybridController({List<String> blockedTags = const [], int gridColumns = 0}) {
    state = HybridState(
      settings: HybridSettings(blockedTags: blockedTags, gridColumns: gridColumns),
      activeMode: ActiveMode.directJm,
    );
  }
}

class _RecordedSearchCall {
  final String keyword;
  final Map<String, dynamic> filters;
  final int page;

  const _RecordedSearchCall({
    required this.keyword,
    required this.filters,
    required this.page,
  });
}

class _RecordedCommentCall {
  final String workId;
  final int page;
  final String? parentId;

  const _RecordedCommentCall({
    required this.workId,
    required this.page,
    this.parentId,
  });
}

class _RecordedInteractionCall {
  final String workId;
  final String type;
  final dynamic value;
  final String? folder;

  const _RecordedInteractionCall({
    required this.workId,
    required this.type,
    this.value,
    this.folder,
  });
}

class _StubVideoPluginController extends PluginController {
  final InstalledPluginRecord plugin;
  final List<_RecordedSearchCall> searchCalls = [];
  final List<_RecordedCommentCall> commentCalls = [];
  final List<_RecordedInteractionCall> interactionCalls = [];
  final List<int> relatedPages = [];
  final List<String> suggestionQueries = [];
  final List<({String url, List<String> fallbacks})> coverRequests = [];
  final Future<PluginWorkPage> Function(String feedKey, int page)? onFetchFeed;
  final Future<PluginWorkPage> Function(_RecordedSearchCall call)? onSearch;
  final Future<PluginWorkDetail> Function(String workId)? onFetchDetail;
  final Future<PluginCommentPage> Function(_RecordedCommentCall call)?
      onFetchComments;
  final Future<PluginWorkPage> Function(int page)? onFetchRelated;
  final Future<List<String>> Function(String keyword)? onSearchSuggestions;
  final Future<List<PluginFavoriteFolder>> Function()? onFetchFolders;
  final Future<PluginInteractionResult> Function(_RecordedInteractionCall call)?
      onInteraction;

  _StubVideoPluginController._({
    required this.plugin,
    required super.runtimePool,
    this.onFetchFeed,
    this.onSearch,
    this.onFetchDetail,
    this.onFetchComments,
    this.onFetchRelated,
    this.onSearchSuggestions,
    this.onFetchFolders,
    this.onInteraction,
  }) : super.forTesting(
          repoManager: PluginRepositoryManager(runtimePool: runtimePool),
          initialState: PluginState(initialized: true, plugins: [plugin]),
        );

  factory _StubVideoPluginController({
    required InstalledPluginRecord plugin,
    Future<PluginWorkPage> Function(String feedKey, int page)? onFetchFeed,
    Future<PluginWorkPage> Function(_RecordedSearchCall call)? onSearch,
    Future<PluginWorkDetail> Function(String workId)? onFetchDetail,
    Future<PluginCommentPage> Function(_RecordedCommentCall call)?
        onFetchComments,
    Future<PluginWorkPage> Function(int page)? onFetchRelated,
    Future<List<String>> Function(String keyword)? onSearchSuggestions,
    Future<List<PluginFavoriteFolder>> Function()? onFetchFolders,
    Future<PluginInteractionResult> Function(_RecordedInteractionCall call)?
        onInteraction,
  }) {
    return _StubVideoPluginController._(
      plugin: plugin,
      runtimePool: PluginRuntimePool(),
      onFetchFeed: onFetchFeed,
      onSearch: onSearch,
      onFetchDetail: onFetchDetail,
      onFetchComments: onFetchComments,
      onFetchRelated: onFetchRelated,
      onSearchSuggestions: onSearchSuggestions,
      onFetchFolders: onFetchFolders,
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
    if (onFetchFeed != null) return onFetchFeed!(feedKey, page);
    return Future.value(
      PluginWorkPage(items: const [], page: page, hasNext: false),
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
  }) {
    final call = _RecordedSearchCall(
      keyword: keyword,
      filters: Map<String, dynamic>.from(filters),
      page: page,
    );
    searchCalls.add(call);
    if (onSearch != null) return onSearch!(call);
    return Future.value(
      PluginWorkPage(items: const [], page: page, hasNext: false),
    );
  }

  @override
  Future<PluginWorkDetail> fetchDetail(
    String pluginKey,
    String workId, {
    CancelToken? cancelToken,
  }) {
    if (onFetchDetail != null) return onFetchDetail!(workId);
    return Future.value(
      PluginWorkDetail(id: workId, title: '测试视频详情', mediaKind: 'video'),
    );
  }

  @override
  Future<PluginCommentPage> fetchComments(
    String pluginKey,
    String workId, {
    int page = 1,
    String? cursor,
    String? parentId,
    CancelToken? cancelToken,
  }) {
    final call = _RecordedCommentCall(
      workId: workId,
      page: page,
      parentId: parentId,
    );
    commentCalls.add(call);
    if (onFetchComments != null) return onFetchComments!(call);
    return Future.value(const PluginCommentPage(items: [], hasNext: false));
  }

  @override
  Future<PluginWorkPage> fetchRelated(
    String pluginKey,
    String workId, {
    int page = 1,
    String? cursor,
    CancelToken? cancelToken,
  }) {
    relatedPages.add(page);
    if (onFetchRelated != null) return onFetchRelated!(page);
    return Future.value(PluginWorkPage(items: const [], page: page, hasNext: false));
  }

  @override
  Future<List<String>> fetchSearchSuggestions(
    String pluginKey,
    String keyword, {
    CancelToken? cancelToken,
  }) {
    suggestionQueries.add(keyword);
    if (onSearchSuggestions != null) return onSearchSuggestions!(keyword);
    return Future.value(const []);
  }

  @override
  Future<File?> fetchCoverFile({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
  }) async {
    coverRequests.add((url: coverUrl, fallbacks: List<String>.from(fallbackUrls)));
    return null;
  }

  @override
  Future<List<PluginFavoriteFolder>> fetchFavoriteFolders(
    String pluginKey, {
    CancelToken? cancelToken,
  }) {
    if (onFetchFolders != null) return onFetchFolders!();
    return Future.value(const []);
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
      workId: workId,
      type: type,
      value: value,
      folder: folder,
    );
    interactionCalls.add(call);
    if (onInteraction != null) return onInteraction!(call);
    return Future.value(const PluginInteractionResult(ok: true));
  }
}

InstalledPluginRecord _makeVideoPlugin({
  String category = '',
  bool comments = true,
  bool related = false,
  bool searchSuggestions = false,
  bool interaction = false,
  bool favoriteFolders = false,
}) {
  return InstalledPluginRecord(
    key: 'hanime_test',
    version: '1.3.0',
    originRepoUrl: 'https://example.com/index.json',
    enabled: true,
    sha256: 'abc',
    installedAtMs: 0,
    updatedAtMs: 0,
    manifest: PluginManifest(
      apiVersion: 1,
      key: 'hanime_test',
      name: 'HanimeTest',
      version: '1.3.0',
      minAppVersion: '3.0.0',
      type: PluginMediaType.video,
      category: category,
      browseLayout: 'grid',
      defaultFeed: 'ranking',
      feeds: const [
        PluginFeedDef(key: 'ranking', label: '排行榜'),
      ],
      searchFilters: const [
        PluginFilterDef(
          key: 'genre',
          label: '类型',
          defaultValue: '全部',
          options: [
            PluginOptionChoice(value: '全部', label: '全部'),
            PluginOptionChoice(value: '3DCG', label: '3DCG'),
          ],
        ),
      ],
      capabilities: PluginCapabilities(
        feed: true,
        search: true,
        searchSuggestions: searchSuggestions,
        detail: true,
        comments: comments,
        related: related,
        interaction: interaction,
        favoriteFolders: favoriteFolders,
      ),
    ),
  );
}

Widget _wrapApp({
  required _StubVideoPluginController controller,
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

  group('Extended plugin models', () {
    test('PluginTagItem.fromJson preserves empty keyword when filters exist', () {
      final t1 = PluginTagItem.fromJson({
        'name': '内射',
        'keyword': '',
        'filters': {
          'tags': ['内射'],
          'genre': '全部',
        },
      });
      expect(t1.name, '内射');
      expect(t1.keyword, '');
      expect(t1.filters['tags'], ['内射']);
      expect(t1.filters['genre'], '全部');

      final t2 = PluginTagItem.fromJson({
        'name': '旧标签',
      });
      expect(t2.keyword, '旧标签');
      expect(t2.filters, isEmpty);

      final t3 = PluginTagItem.fromJson({
        'name': '#鸣潮',
        'keyword': '鸣潮',
        'filters': {'genre': '全部'},
      });
      expect(t3.keyword, '鸣潮');
      expect(t3.filters['genre'], '全部');
    });

    test('PluginComment.fromJson parses replyCount and repliesAvailable', () {
      final c = PluginComment.fromJson({
        'id': '101',
        'author': {'name': '测试用户'},
        'body': '第一行\n第二行',
        'date': '2026-11-10',
        'likes': 42,
        'replyCount': 3,
        'repliesAvailable': true,
      });
      expect(c.id, '101');
      expect(c.likes, 42);
      expect(c.replyCount, 3);
      expect(c.repliesAvailable, isTrue);

      final legacy = PluginComment.fromJson({
        'id': '102',
        'author': {'name': '老用户'},
        'body': '兼容旧格式',
      });
      expect(legacy.replyCount, 0);
      expect(legacy.repliesAvailable, isFalse);
    });

    test('PluginWorkDetail.fromJson parses video metadata, series, and related', () {
      final d = PluginWorkDetail.fromJson({
        'id': '109242',
        'title': '测试标题',
        'subtitle': '副标题',
        'coverAspect': 1.7777,
        'authors': ['kamihikoki_mmd'],
        'uploader': '上传者A',
        'category': '3DCG',
        'views': 620000,
        'uploaded': '2026-11-10',
        'likes': '99% (9113)',
        'authorSearch': {
          'keyword': 'kamihikoki_mmd',
          'filters': {'genre': '全部'},
        },
        'seriesTitle': '社團 kamihikoki_mmd',
        'series': [
          {
            'id': '1001',
            'title': '同系列作品1',
            'coverAspect': 1.7777,
            'duration': '06:22',
            'authors': ['kamihikoki_mmd'],
          },
        ],
        'related': [
          {
            'id': '2001',
            'title': '推荐作品1',
            'duration': '09:52',
          },
        ],
      });
      expect(d.subtitle, '副标题');
      expect(d.coverAspect, closeTo(1.7777, 0.001));
      expect(d.uploader, '上传者A');
      expect(d.category, '3DCG');
      expect(d.views, 620000);
      expect(d.uploaded, '2026-11-10');
      expect(d.likes, '99% (9113)');
      expect(d.authorSearch?.keyword, 'kamihikoki_mmd');
      expect(d.authorSearch?.filters['genre'], '全部');
      expect(d.seriesTitle, '社團 kamihikoki_mmd');
      expect(d.series.length, 1);
      expect(d.series.first.duration, '06:22');
      expect(d.related.length, 1);
      expect(d.related.first.id, '2001');
    });
  });

  group('Duration badge & tag filters in PluginBrowseScreen', () {
    testWidgets('places duration badge on cover bottom-right instead of subMeta',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = _StubVideoPluginController(
        plugin: _makeVideoPlugin(),
        onFetchFeed: (_, page) async => PluginWorkPage(
          items: const [
            PluginWorkItem(
              id: 'v1',
              title: 'Danica',
              duration: '10:16',
              authors: ['kamihikoki_mmd'],
              category: '3DCG',
            ),
          ],
          page: page,
          hasNext: false,
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginBrowseScreen(pluginKey: 'hanime_test'),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(PluginCoverDurationBadge), findsOneWidget);
      expect(find.text('10:16'), findsOneWidget);
      expect(find.text('kamihikoki_mmd · 3DCG'), findsOneWidget);
      expect(find.textContaining('· 10:16'), findsNothing);
    });

    testWidgets('supports initialFilters tags chip and dismissal',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = _StubVideoPluginController(
        plugin: _makeVideoPlugin(),
        onSearch: (call) async => PluginWorkPage(
          items: const [
            PluginWorkItem(id: 'v2', title: '标签筛选结果'),
          ],
          page: call.page,
          hasNext: false,
        ),
        onFetchFeed: (_, page) async => PluginWorkPage(
          items: const [
            PluginWorkItem(id: 'f1', title: '排行榜作品'),
          ],
          page: page,
          hasNext: false,
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginBrowseScreen(
            pluginKey: 'hanime_test',
            initialFilters: {
              'tags': ['内射'],
              'genre': '全部',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(controller.searchCalls.length, 1);
      expect(controller.searchCalls.last.filters['tags'], ['内射']);
      expect(find.text('筛选标签：'), findsOneWidget);
      expect(find.text('内射'), findsOneWidget);
      expect(find.text('标签筛选结果'), findsOneWidget);

      await tester.tap(find.text('内射'));
      await tester.pumpAndSettle();
      expect(find.text('筛选标签：'), findsNothing);
      expect(find.text('排行榜作品'), findsOneWidget);
    });
  });

  group('PluginDetailScreen rich metadata, recommendations, and replies', () {
    for (final viewport in [const Size(400, 800), const Size(1280, 800)]) {
      testWidgets(
          'renders author chip, tag filters, series, related, and lazy comment replies at ${viewport.width.toInt()}x${viewport.height.toInt()}',
          (tester) async {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = _StubVideoPluginController(
          plugin: _makeVideoPlugin(comments: true),
          onFetchDetail: (id) async => const PluginWorkDetail(
            id: '109242',
            title: '[kamihikoki_mmd] Lynae 4K',
            subtitle: '完整字幕版',
            coverAspect: 1.7777,
            authors: ['kamihikoki_mmd'],
            uploader: '都市之星',
            category: '3DCG',
            views: 620000,
            uploaded: '2026-11-10',
            likes: '99% (9113)',
            description: '视频简介内容',
            tags: [
              PluginTagGroup(
                namespace: 'tag',
                label: '标签',
                tags: [
                  PluginTagItem(
                    name: '内射',
                    keyword: '',
                    filters: {
                      'tags': ['内射'],
                      'genre': '全部',
                    },
                  ),
                ],
              ),
            ],
            authorSearch: PluginSearchTarget(
              keyword: 'kamihikoki_mmd',
              filters: {'genre': '全部'},
            ),
            seriesTitle: '社團 kamihikoki_mmd',
            series: [
              PluginWorkItem(
                id: '109242',
                title: '当前视频',
                duration: '05:00',
              ),
              PluginWorkItem(
                id: '109200',
                title: '同作者另一部',
                duration: '06:22',
                authors: ['kamihikoki_mmd'],
              ),
            ],
            related: [
              PluginWorkItem(
                id: '200001',
                title: '相关推荐视频',
                duration: '08:15',
                authors: ['banana.'],
              ),
            ],
          ),
          onFetchComments: (call) async {
            if (call.parentId == 'c1') {
              return const PluginCommentPage(
                items: [
                  PluginComment(
                    id: 'r1',
                    authorName: '回复者',
                    body: '这是一条子回复',
                    date: '1天前',
                    likes: 2,
                  ),
                ],
                hasNext: false,
              );
            }
            return const PluginCommentPage(
              items: [
                PluginComment(
                  id: 'c1',
                  authorName: '观众甲',
                  body: '第一行\n第二行',
                  date: '2天前',
                  likes: 12,
                  replyCount: 1,
                  repliesAvailable: true,
                ),
              ],
              hasNext: false,
            );
          },
          onSearch: (call) async => PluginWorkPage(
            items: const [
              PluginWorkItem(id: 's1', title: '搜索跳转结果'),
            ],
            page: call.page,
            hasNext: false,
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            controller: controller,
            home: const PluginDetailScreen(
              pluginKey: 'hanime_test',
              workId: '109242',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('完整字幕版'), findsOneWidget);
        expect(find.text('kamihikoki_mmd'), findsWidgets);
        expect(find.text('上传：都市之星'), findsOneWidget);
        expect(find.textContaining('62.0万次观看'), findsOneWidget);
        expect(find.textContaining('99% (9113)'), findsOneWidget);
        expect(find.text('社團 kamihikoki_mmd (2)'), findsOneWidget);
        expect(find.text('当前'), findsOneWidget);
        expect(find.text('同作者另一部'), findsOneWidget);
        expect(find.text('相关推荐 (1)'), findsOneWidget);
        expect(find.text('相关推荐视频'), findsOneWidget);
        expect(find.text('评论 (1)'), findsOneWidget);
        expect(find.text('观众甲'), findsOneWidget);

        // Expand lazy comment replies
        await tester.ensureVisible(find.text('查看 1 条回复'));
        await tester.tap(find.text('查看 1 条回复'));
        await tester.pumpAndSettle();
        expect(controller.commentCalls.last.parentId, 'c1');
        expect(find.text('回复者'), findsOneWidget);
        expect(find.text('这是一条子回复'), findsOneWidget);

        // Tap tag chip -> pushes PluginBrowseScreen with filters
        await tester.ensureVisible(find.text('内射'));
        await tester.tap(find.text('内射'));
        await tester.pumpAndSettle();
        expect(controller.searchCalls.last.keyword, '');
        expect(controller.searchCalls.last.filters['tags'], ['内射']);
        expect(find.text('搜索跳转结果'), findsOneWidget);
        Navigator.of(tester.element(find.byType(PluginBrowseScreen))).pop();
        await tester.pumpAndSettle();

        // Tap author chip -> pushes PluginBrowseScreen with authorSearch
        await tester.ensureVisible(find.text('查看作者全部'));
        await tester.tap(find.text('查看作者全部'));
        await tester.pumpAndSettle();
        expect(controller.searchCalls.last.keyword, 'kamihikoki_mmd');
        expect(controller.searchCalls.last.filters['genre'], '全部');
      });
    }

    test('parses PluginWorkItem views/likes, detail isSubscribed, and interaction subscribed', () {
      final item = PluginWorkItem.fromJson({
        'id': '1',
        'title': '卡片测试',
        'coverAspect': 1.77,
        'views': 12345,
        'likes': '95%',
      });
      expect(item.views, 12345);
      expect(item.likes, '95%');
      expect(item.coverAspect, closeTo(1.77, 0.001));

      final negViews = PluginWorkItem.fromJson({
        'id': '2',
        'title': '负观看数',
        'views': -5,
      });
      expect(negViews.views, isNull);

      final detail = PluginWorkDetail.fromJson({
        'id': '10',
        'title': '详情',
        'isSubscribed': true,
      });
      expect(detail.isSubscribed, isTrue);

      final res = PluginInteractionResult.fromJson({
        'ok': true,
        'subscribed': false,
      });
      expect(res.ok, isTrue);
      expect(res.subscribed, isFalse);
    });

    testWidgets('PluginBrowseScreen uses landscape grid, shows views/likes, and debounces search suggestions', (tester) async {
      final controller = _StubVideoPluginController(
        plugin: _makeVideoPlugin(searchSuggestions: true),
        onFetchFeed: (_, page) async => PluginWorkPage(
          items: const [
            PluginWorkItem(
              id: 'v1',
              title: '横版视频',
              coverAspect: 16 / 9,
              duration: '09:52',
              views: 1763,
              likes: '92%',
            ),
          ],
          page: page,
          hasNext: false,
        ),
        onSearchSuggestions: (kw) async => ['$kw 1080p', '$kw 精选'],
        onSearch: (call) async => PluginWorkPage(
          items: const [
            PluginWorkItem(id: 's1', title: '联想搜索结果'),
          ],
          page: call.page,
          hasNext: false,
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginBrowseScreen(pluginKey: 'hanime_test'),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('1763次'), findsOneWidget);
      expect(find.textContaining('92%'), findsOneWidget);
      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      final delegate = grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 3);
      expect(delegate.childAspectRatio, closeTo(0.98, 0.01));

      await tester.enterText(find.byType(CupertinoSearchTextField), '原神');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(controller.suggestionQueries, ['原神']);
      expect(find.text('原神 1080p'), findsOneWidget);

      await tester.tap(find.text('原神 1080p'));
      await tester.pumpAndSettle();
      expect(controller.searchCalls.last.keyword, '原神 1080p');
      expect(find.text('联想搜索结果'), findsOneWidget);
    });

    testWidgets('PluginDetailScreen supports external url sheet, comments pagination/retry/avatar/2-level replies, related(), multi-folder, and subscribe', (tester) async {
      var failFirstComments = true;
      var failFirstReply = true;
      final controller = _StubVideoPluginController(
        plugin: _makeVideoPlugin(
          comments: true,
          related: true,
          interaction: true,
          favoriteFolders: true,
        ),
        onFetchDetail: (id) async => const PluginWorkDetail(
          id: 'w1',
          title: '全功能测试视频',
          url: 'https://hanime1.me/watch?v=12345',
          isFavorited: false,
          isSubscribed: false,
        ),
        onFetchFolders: () async => const [
          PluginFavoriteFolder(id: 'LL', name: '喜欢的影片', count: 2),
          PluginFavoriteFolder(id: 'WL', name: '稍后观看', count: 5),
        ],
        onFetchRelated: (page) async => PluginWorkPage(
          items: [
            PluginWorkItem(id: 'rel_$page', title: '独立推荐$page'),
          ],
          page: page,
          hasNext: page == 1,
        ),
        onFetchComments: (call) async {
          if (call.parentId == 'c1') {
            if (failFirstReply) {
              failFirstReply = false;
              throw const PluginException(PluginErrorCode.network, '回复网络失败');
            }
            return const PluginCommentPage(
              items: [
                PluginComment(
                  id: 'r1',
                  authorName: '一级回复',
                  body: '一级内容',
                  replyCount: 1,
                  repliesAvailable: true,
                ),
              ],
              hasNext: false,
            );
          }
          if (call.parentId == 'r1') {
            return const PluginCommentPage(
              items: [
                PluginComment(
                  id: 'r2',
                  authorName: '二级回复',
                  body: '二级内容',
                ),
              ],
              hasNext: false,
            );
          }
          if (call.page == 1 && failFirstComments) {
            failFirstComments = false;
            throw const PluginException(PluginErrorCode.network, '评论拉取失败');
          }
          if (call.page == 1) {
            return const PluginCommentPage(
              items: [
                PluginComment(
                  id: 'c1',
                  authorName: '楼主',
                  authorAvatar: 'https://example.com/avatar.png',
                  body: '首条评论',
                  replyCount: 1,
                  repliesAvailable: true,
                ),
              ],
              hasNext: true,
            );
          }
          return const PluginCommentPage(
            items: [
              PluginComment(
                id: 'c2',
                authorName: '二楼',
                body: '第二页评论',
              ),
            ],
            hasNext: false,
          );
        },
        onInteraction: (call) async {
          if (call.type == 'subscribe') {
            return PluginInteractionResult(ok: true, subscribed: call.value as bool);
          }
          return PluginInteractionResult(ok: true, favorited: call.value as bool);
        },
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginDetailScreen(pluginKey: 'hanime_test', workId: 'w1'),
        ),
      );
      await tester.pumpAndSettle();

      // External url button present for valid https url
      expect(find.byIcon(CupertinoIcons.ellipsis_circle), findsOneWidget);
      await tester.tap(find.byIcon(CupertinoIcons.ellipsis_circle));
      await tester.pumpAndSettle();
      expect(find.text('在浏览器中打开原网页'), findsOneWidget);
      expect(find.text('复制原站链接'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // Subscribe button toggles cleanly
      await tester.tap(find.text('订阅作者'));
      await tester.pumpAndSettle();
      expect(controller.interactionCalls.last.type, 'subscribe');
      expect(controller.interactionCalls.last.value, isTrue);
      expect(find.text('已订阅'), findsOneWidget);

      // Multi-folder management sheet
      await tester.tap(find.text('管理收藏夹'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('稍后观看 (5)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入「稍后观看」'));
      await tester.pumpAndSettle();
      expect(controller.interactionCalls.last.type, 'favorite');
      expect(controller.interactionCalls.last.folder, 'WL');
      expect(controller.interactionCalls.last.value, isTrue);

      // Independent related() + pagination
      expect(find.text('独立推荐1'), findsOneWidget);
      await tester.ensureVisible(find.text('加载更多推荐'));
      await tester.tap(find.text('加载更多推荐'));
      await tester.pumpAndSettle();
      expect(controller.relatedPages, [1, 2]);
      expect(find.text('独立推荐2'), findsOneWidget);

      // Comments error + retry
      expect(find.text('评论拉取失败'), findsOneWidget);
      await tester.ensureVisible(find.text('重试'));
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('楼主'), findsOneWidget);

      // Reply error + retry + 2-level nested reply
      await tester.ensureVisible(find.text('查看 1 条回复'));
      await tester.tap(find.text('查看 1 条回复'));
      await tester.pumpAndSettle();
      expect(find.text('回复加载失败 · 重试'), findsOneWidget);
      await tester.tap(find.text('回复加载失败 · 重试'));
      await tester.pumpAndSettle();
      expect(find.text('一级回复'), findsOneWidget);
      await tester.ensureVisible(find.text('查看 1 条回复'));
      await tester.tap(find.text('查看 1 条回复'));
      await tester.pumpAndSettle();
      expect(find.text('二级回复'), findsOneWidget);

      // Comments pagination
      await tester.ensureVisible(find.text('加载更多评论'));
      await tester.tap(find.text('加载更多评论'));
      await tester.pumpAndSettle();
      expect(find.text('第二页评论'), findsOneWidget);

      // Wait out transient action banner timer so no pending timer remains
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('PluginDetailScreen hides external url action for non-http URL', (tester) async {
      final controller = _StubVideoPluginController(
        plugin: _makeVideoPlugin(comments: false),
        onFetchDetail: (id) async => const PluginWorkDetail(
          id: 'w2',
          title: '非法链接测试',
          url: 'javascript:alert(1)',
        ),
      );
      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginDetailScreen(pluginKey: 'hanime_test', workId: 'w2'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(CupertinoIcons.ellipsis_circle), findsNothing);
    });
  });

  group('PluginAggregateSearchScreen card aspect ratio & tag blocking', () {
    testWidgets(
        'uses wide card for landscape covers, narrow card for portrait, and filters blocked tags',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        'hybrid_blocked_tags': ['重口'],
      });
      final controller = _StubVideoPluginController(
        plugin: _makeVideoPlugin(comments: false),
        onSearch: (call) async => PluginWorkPage(
          items: const [
            PluginWorkItem(
              id: 'land_1',
              title: '横版视频结果',
              coverAspect: 16 / 9,
              duration: '08:21',
            ),
            PluginWorkItem(
              id: 'port_1',
              title: '竖版封面结果',
              coverAspect: 268 / 394,
            ),
            PluginWorkItem(
              id: 'blk_1',
              title: '应被屏蔽结果',
              tags: ['重口'],
              coverAspect: 16 / 9,
            ),
          ],
          page: call.page,
          hasNext: false,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hybridControllerProvider
                .overrideWith((_) => _StubHybridController(blockedTags: const ['重口'])),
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
            home: const PluginAggregateSearchScreen(initialQuery: '测试'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('横版视频结果'), findsOneWidget);
      expect(find.text('竖版封面结果'), findsOneWidget);
      expect(find.text('应被屏蔽结果'), findsNothing);
      expect(find.text('08:21'), findsOneWidget);
      expect(find.byType(PluginCoverDurationBadge), findsOneWidget);

      final landCardSize = tester.getSize(
        find.ancestor(
          of: find.text('横版视频结果'),
          matching: find.byType(GestureDetector),
        ).first,
      );
      final portCardSize = tester.getSize(
        find.ancestor(
          of: find.text('竖版封面结果'),
          matching: find.byType(GestureDetector),
        ).first,
      );
      expect(landCardSize.width, 168);
      expect(portCardSize.width, 108);
    });
  });

  group('Plugin grid columns & compact detail layout regressions', () {
    test('resolvePluginGridMetrics respects portrait and landscape overrides', () {
      expect(
        resolvePluginGridMetrics(
          viewportWidth: 360,
          contentWidth: 328,
          gridColumns: 0,
          desktop: false,
          landscape: false,
        ).crossAxisCount,
        2,
      );
      for (final cols in [2, 3, 4, 5, 6]) {
        expect(
          resolvePluginGridMetrics(
            viewportWidth: 360,
            contentWidth: 328,
            gridColumns: cols,
            desktop: false,
            landscape: false,
          ).crossAxisCount,
          cols,
        );
        expect(
          resolvePluginGridMetrics(
            viewportWidth: 360,
            contentWidth: 328,
            gridColumns: cols,
            desktop: false,
            landscape: true,
          ).crossAxisCount,
          cols,
        );
      }
      expect(
        resolvePluginGridMetrics(
          viewportWidth: 1280,
          contentWidth: 1160,
          gridColumns: 0,
          desktop: true,
          landscape: true,
        ).crossAxisCount,
        4,
      );
    });

    testWidgets('PluginBrowseScreen applies gridColumns 2/3/4 on 360px screen without overflow',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final items = List.generate(
        8,
        (i) => PluginWorkItem(
          id: 'item_$i',
          title: '超长插件作品标题用于验证窄屏多列排版不会产生溢出 $i',
          cover: '',
          pages: 20 + i,
          category: '同人志',
        ),
      );
      final plugin = InstalledPluginRecord(
        key: 'comic_grid',
        version: '1.0.0',
        originRepoUrl: 'https://example.com/index.json',
        enabled: true,
        sha256: 'abc',
        installedAtMs: 0,
        updatedAtMs: 0,
        manifest: const PluginManifest(
          apiVersion: 1,
          key: 'comic_grid',
          name: '网格测试源',
          version: '1.0.0',
          minAppVersion: '3.0.0',
          type: PluginMediaType.comic,
          browseLayout: 'grid',
          defaultFeed: 'latest',
          feeds: [PluginFeedDef(key: 'latest', label: '最新')],
          capabilities: PluginCapabilities(feed: true, detail: true),
        ),
      );

      for (final cols in [2, 3, 4]) {
        SharedPreferences.setMockInitialValues({'hybrid_grid_columns': cols});
        final controller = _StubVideoPluginController(
          plugin: plugin,
          onFetchFeed: (_, page) async => PluginWorkPage(
            items: items,
            page: page,
            hasNext: false,
          ),
        );
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey('browse_cols_$cols'),
            overrides: [
              hybridControllerProvider
                  .overrideWith((_) => _StubHybridController(gridColumns: cols)),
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
              home: const PluginBrowseScreen(pluginKey: 'comic_grid'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'Overflow at $cols columns');
        final grid = tester.widget<SliverGrid>(find.byType(SliverGrid).first);
        final delegate = grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
        expect(delegate.crossAxisCount, cols);
      }
    });

    testWidgets('PluginDetailScreen renders aligned full-width CTA and secondary grid on compact viewports, and passes preview cover fallback',
        (tester) async {
      for (final sz in [const Size(360, 800), const Size(520, 700)]) {
        tester.view.physicalSize = sz;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = _StubVideoPluginController(
          plugin: _makeVideoPlugin(
            comments: false,
            interaction: true,
            favoriteFolders: true,
          ),
          onFetchDetail: (id) async => PluginWorkDetail(
            id: id,
            title: '移动端按钮布局与封面回退验证标题非常长',
            cover: 'https://cdn.example.com/detail-cover.jpg',
            chapters: const [PluginChapter(id: 'c1', title: '第 1 话')],
            isFavorited: false,
            isSubscribed: false,
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey('detail_${sz.width}'),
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
              home: const PluginDetailScreen(
                pluginKey: 'hanime_test',
                workId: 'w_compact',
                preview: PluginWorkItem(
                  id: 'w_compact',
                  title: '预览标题',
                  cover: 'https://cdn.example.com/preview-cover.jpg',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull, reason: 'Overflow in compact detail at $sz');
        expect(find.text('播放'), findsOneWidget);
        expect(find.text('本地收藏'), findsOneWidget);
        expect(find.text('下载'), findsOneWidget);
        expect(find.text('原站收藏'), findsOneWidget);
        expect(find.text('管理收藏夹'), findsOneWidget);
        expect(find.text('订阅作者'), findsOneWidget);
        expect(
          controller.coverRequests.any(
            (r) =>
                r.url == 'https://cdn.example.com/detail-cover.jpg' &&
                r.fallbacks.contains('https://cdn.example.com/preview-cover.jpg'),
          ),
          isTrue,
        );
      }
    });

    testWidgets('PluginBrowseScreen keeps sibling cover heights identical in portrait and landscape grids', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final isLandscape in [false, true]) {
        final controller = _StubVideoPluginController(
          plugin: _makeVideoPlugin(comments: false),
          onFetchFeed: (_, __) async => PluginWorkPage(
            items: [
              PluginWorkItem(
                id: 'a',
                title: '短标题',
                cover: 'https://cdn.example.com/a.jpg',
                coverAspect: isLandscape ? 16 / 9 : 268 / 394,
              ),
              PluginWorkItem(
                id: 'b',
                title: '这是一个非常非常长一定会换行显示为两行甚至截断的作品标题示例文本',
                cover: 'https://cdn.example.com/b.jpg',
                coverAspect: isLandscape ? 16 / 9 : 268 / 394,
                authors: isLandscape ? const ['作者B'] : const [],
              ),
            ],
            page: 1,
            hasNext: false,
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey('cover_height_$isLandscape'),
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
              home: const PluginBrowseScreen(pluginKey: 'hanime_test'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull, reason: 'Overflow in landscape=$isLandscape');
        final h0 = tester.getSize(find.byType(PluginCoverImage).at(0)).height;
        final h1 = tester.getSize(find.byType(PluginCoverImage).at(1)).height;
        expect(h0, closeTo(h1, 0.01), reason: 'Cover heights differ for landscape=$isLandscape');
      }
    });

    testWidgets('PluginDetailScreen renders article body with expand/collapse, live UX, and ASMR UX',
        (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // 1) Long multi-paragraph feed article
      final longParagraph1 = '第一段内容' * 40;
      final longParagraph2 = '第二段内容' * 60;
      final longParagraph3 = '结尾独有标记XYZ' * 40;
      final feedCtrl = _StubVideoPluginController(
        plugin: _makeVideoPlugin(category: 'feed', comments: false),
        onFetchDetail: (id) async => PluginWorkDetail(
          id: id,
          title: '吃瓜长图文测试',
          description: '$longParagraph1\n\n$longParagraph2\n\n$longParagraph3',
          chapters: const [PluginChapter(id: 'c1', title: '正文')],
        ),
      );
      await tester.pumpWidget(
        _wrapApp(
          controller: feedCtrl,
          home: const PluginDetailScreen(pluginKey: 'hanime_test', workId: 'feed_1'),
        ),
      );
      await tester.pumpAndSettle();

      // `feed` category uses `post` detail layout without a redundant "正文内容" box header.
      expect(find.text('正文内容'), findsNothing);
      expect(find.byType(SelectableRegion), findsOneWidget);
      expect(find.text('展开全文'), findsOneWidget);
      expect(find.textContaining('结尾独有标记XYZ'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('plugin_detail_description_toggle')));
      await tester.pumpAndSettle();
      expect(find.text('收起'), findsOneWidget);
      expect(find.textContaining('结尾独有标记XYZ'), findsOneWidget);

      // 1b) Mixed plugin (non-feed category) long description also uses '正文内容'
      final mixedPlugin = InstalledPluginRecord(
        key: 'mixed_doc_test',
        version: '1.0.0',
        originRepoUrl: 'https://example.com',
        enabled: true,
        sha256: 'abc',
        installedAtMs: 0,
        updatedAtMs: 0,
        manifest: const PluginManifest(
          apiVersion: 1,
          key: 'mixed_doc_test',
          name: 'Mixed Doc',
          version: '1.0.0',
          minAppVersion: '3.1.1',
          type: PluginMediaType.mixed,
          mediaTypes: [PluginMediaType.comic, PluginMediaType.video],
          category: 'other',
          domains: ['example.com'],
          capabilities: PluginCapabilities(detail: true, chapter: true, videos: true),
        ),
      );
      final mixedCtrl = _StubVideoPluginController(
        plugin: mixedPlugin,
        onFetchDetail: (id) async => const PluginWorkDetail(
          id: 'comic:1',
          mediaType: PluginMediaType.comic,
          title: '混合源长文测试',
          description: '第一段\n\n第二段',
          chapters: [PluginChapter(id: 'c1', title: '图集')],
        ),
      );
      await tester.pumpWidget(
        KeyedSubtree(
          key: const ValueKey('mixed_scope'),
          child: _wrapApp(
            controller: mixedCtrl,
            home: const PluginDetailScreen(
              key: ValueKey('mixed_detail'),
              pluginKey: 'mixed_doc_test',
              workId: 'comic:1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('正文内容'), findsOneWidget);
      expect(find.byType(SelectableRegion), findsOneWidget);
      // 2) Live category hides download button & shows live button/icon
      final liveCtrl = _StubVideoPluginController(
        plugin: _makeVideoPlugin(category: 'live', comments: false),
        onFetchDetail: (id) async => const PluginWorkDetail(
          id: 'live_1',
          title: '直播间测试',
          chapters: [PluginChapter(id: 'room1', title: '主线')],
        ),
      );
      await tester.pumpWidget(
        KeyedSubtree(
          key: const ValueKey('live_scope'),
          child: _wrapApp(
            controller: liveCtrl,
            home: const PluginDetailScreen(
              key: ValueKey('live_detail'),
              pluginKey: 'hanime_test',
              workId: 'live_1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('进入直播间'), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.dot_radiowaves_left_right), findsOneWidget);
      expect(find.text('下载'), findsNothing);

      // 3) ASMR category shows listening button/icon & track heading
      final asmrCtrl = _StubVideoPluginController(
        plugin: _makeVideoPlugin(category: 'asmr', comments: false),
        onFetchDetail: (id) async => const PluginWorkDetail(
          id: 'asmr_1',
          title: 'ASMR 音声测试',
          chapters: [
            PluginChapter(id: 't1', title: '音轨 1'),
            PluginChapter(id: 't2', title: '音轨 2'),
          ],
        ),
      );
      await tester.pumpWidget(
        KeyedSubtree(
          key: const ValueKey('asmr_scope'),
          child: _wrapApp(
            controller: asmrCtrl,
            home: const PluginDetailScreen(
              key: ValueKey('asmr_detail'),
              pluginKey: 'hanime_test',
              workId: 'asmr_1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('开始收听'), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.headphones), findsOneWidget);
      expect(find.text('音轨 / 分集 (2)'), findsOneWidget);
    });

    testWidgets(
        'description card hides toggle when only blank lines exceed 600 chars and truncates emojis safely',
        (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // 1) Over 600 raw chars due to blank lines/spaces, but trimmed paragraphs <= 600 chars.
      final whitespaceHeavy = List.generate(40, (i) => '   第$i段短文本   ').join('\n\n\n\n\n');
      expect(whitespaceHeavy.length, greaterThan(600));
      final wsCtrl = _StubVideoPluginController(
        plugin: _makeVideoPlugin(category: 'FEED', comments: false),
        onFetchDetail: (id) async => PluginWorkDetail(
          id: id,
          title: '空白折叠边界测试',
          description: whitespaceHeavy,
          chapters: const [PluginChapter(id: 'c1', title: '正文')],
        ),
      );
      await tester.pumpWidget(
        KeyedSubtree(
          key: const ValueKey('ws_scope'),
          child: _wrapApp(
            controller: wsCtrl,
            home: const PluginDetailScreen(
              key: ValueKey('ws_detail'),
              pluginKey: 'hanime_test',
              workId: 'ws_1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // `feed` category uses `post` detail layout without a redundant "正文内容" box header.
      expect(find.text('正文内容'), findsNothing);
      expect(find.byKey(const ValueKey('plugin_detail_description_toggle')), findsNothing);
      expect(find.textContaining('第39段短文本'), findsOneWidget);

      // 2) Single paragraph with surrogate-pair emoji right around the 600-grapheme boundary.
      final emojiLong = '${'a' * 599}😀${'z' * 50}';
      final emojiCtrl = _StubVideoPluginController(
        plugin: _makeVideoPlugin(category: 'feed', comments: false),
        onFetchDetail: (id) async => PluginWorkDetail(
          id: id,
          title: 'Emoji 截断边界测试',
          description: emojiLong,
          chapters: const [PluginChapter(id: 'c1', title: '正文')],
        ),
      );
      await tester.pumpWidget(
        KeyedSubtree(
          key: const ValueKey('emoji_scope'),
          child: _wrapApp(
            controller: emojiCtrl,
            home: const PluginDetailScreen(
              key: ValueKey('emoji_detail'),
              pluginKey: 'hanime_test',
              workId: 'emoji_1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('plugin_detail_description_toggle')), findsOneWidget);
      expect(find.text('${'a' * 599}😀…'), findsOneWidget);
      expect(find.textContaining('z' * 50), findsNothing);

      await tester.tap(find.byKey(const ValueKey('plugin_detail_description_toggle')));
      await tester.pumpAndSettle();
      expect(find.text(emojiLong), findsOneWidget);
    });
  });
}
