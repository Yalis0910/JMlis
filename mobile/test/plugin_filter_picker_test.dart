import 'dart:async';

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
  final String feedKey;
  final Map<String, String> options;

  const _RecordedFeedCall(this.feedKey, this.options);
}

class _RecordedSearchCall {
  final String keyword;
  final Map<String, dynamic> filters;

  const _RecordedSearchCall(this.keyword, this.filters);
}

class _StubFilterPluginController extends PluginController {
  final InstalledPluginRecord plugin;
  final List<_RecordedFeedCall> feedCalls = [];
  final List<_RecordedSearchCall> searchCalls = [];
  final Future<List<PluginOptionChoice>> Function(
    String scope,
    String? feed,
    String filter,
  )? onFetchFilterOptions;

  _StubFilterPluginController._({
    required this.plugin,
    required super.runtimePool,
    this.onFetchFilterOptions,
  }) : super.forTesting(
          repoManager: PluginRepositoryManager(runtimePool: runtimePool),
          initialState: PluginState(initialized: true, plugins: [plugin]),
        );

  factory _StubFilterPluginController({
    required InstalledPluginRecord plugin,
    Future<List<PluginOptionChoice>> Function(
      String scope,
      String? feed,
      String filter,
    )? onFetchFilterOptions,
  }) {
    return _StubFilterPluginController._(
      plugin: plugin,
      runtimePool: PluginRuntimePool(),
      onFetchFilterOptions: onFetchFilterOptions,
    );
  }

  @override
  InstalledPluginRecord? pluginByKey(String key) => key == plugin.key ? plugin : null;

  @override
  Future<PluginWorkPage> fetchFeed(
    String pluginKey, {
    required String feedKey,
    int page = 1,
    String? cursor,
    Map<String, String> options = const {},
    CancelToken? cancelToken,
  }) async {
    feedCalls.add(_RecordedFeedCall(feedKey, Map<String, String>.from(options)));
    return PluginWorkPage(
      items: [PluginWorkItem(id: 'f-$page', title: '测试作品 $page')],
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
    searchCalls.add(_RecordedSearchCall(keyword, Map<String, dynamic>.from(filters)));
    return PluginWorkPage(
      items: [PluginWorkItem(id: 's-$page', title: '搜索结果 $page')],
      page: page,
      hasNext: false,
    );
  }

  @override
  Future<List<PluginOptionChoice>> fetchFilterOptions(
    String pluginKey, {
    required String scope,
    String? feed,
    required String filter,
    CancelToken? cancelToken,
  }) async {
    if (onFetchFilterOptions != null) {
      return onFetchFilterOptions!(scope, feed, filter);
    }
    return const [];
  }
}

InstalledPluginRecord _makePlugin({
  required String key,
  required List<PluginFeedDef> feeds,
  List<PluginFilterDef> searchFilters = const [],
  bool filterOptions = false,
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
      name: '筛选测试源',
      version: '1.0.0',
      minAppVersion: '3.0.0',
      type: PluginMediaType.comic,
      browseLayout: 'list',
      defaultFeed: feeds.first.key,
      feeds: feeds,
      searchFilters: searchFilters,
      capabilities: PluginCapabilities(
        feed: true,
        search: true,
        filterOptions: filterOptions,
        detail: true,
      ),
    ),
  );
}

Widget _wrapApp({
  required _StubFilterPluginController controller,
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

const _wnacgCategories = <PluginOptionChoice>[
  PluginOptionChoice(value: '5', label: '同人志'),
  PluginOptionChoice(value: '1', label: '同人志（汉化）'),
  PluginOptionChoice(value: '12', label: '同人志（日文）'),
  PluginOptionChoice(value: '16', label: '同人志（英文）'),
  PluginOptionChoice(value: '6', label: '单行本'),
  PluginOptionChoice(value: '9', label: '单行本（汉化）'),
  PluginOptionChoice(value: '13', label: '单行本（日文）'),
  PluginOptionChoice(value: '17', label: '单行本（英文）'),
  PluginOptionChoice(value: '7', label: '短篇'),
  PluginOptionChoice(value: '10', label: '短篇（汉化）'),
  PluginOptionChoice(value: '14', label: '短篇（日文）'),
  PluginOptionChoice(value: '18', label: '短篇（英文）'),
  PluginOptionChoice(value: '19', label: '韩漫'),
  PluginOptionChoice(value: '38', label: '韩漫合集'),
  PluginOptionChoice(value: '2', label: 'CG画集'),
  PluginOptionChoice(value: '37', label: 'AI图集'),
  PluginOptionChoice(value: '22', label: '3D漫画'),
  PluginOptionChoice(value: '3', label: 'Cosplay'),
];

const _hanimeGenres = <PluginOptionChoice>[
  PluginOptionChoice(value: '@setting', label: '跟随设置'),
  PluginOptionChoice(value: '全部', label: '全部'),
  PluginOptionChoice(value: '裏番', label: '裏番'),
  PluginOptionChoice(value: '泡麵番', label: '泡麵番'),
  PluginOptionChoice(value: 'Motion Anime', label: 'Motion Anime'),
  PluginOptionChoice(value: '3DCG', label: '3DCG'),
  PluginOptionChoice(value: '2.5D', label: '2.5D'),
  PluginOptionChoice(value: '2D動畫', label: '2D動畫'),
  PluginOptionChoice(value: 'AI生成', label: 'AI生成'),
  PluginOptionChoice(value: 'MMD', label: 'MMD'),
  PluginOptionChoice(value: 'Cosplay', label: 'Cosplay'),
];

const _hanimeSorts = <PluginOptionChoice>[
  PluginOptionChoice(value: '', label: '相关度'),
  PluginOptionChoice(value: '最新上市', label: '最新上市'),
  PluginOptionChoice(value: '最新上傳', label: '最新上传'),
  PluginOptionChoice(value: '本日排行', label: '今日热门'),
  PluginOptionChoice(value: '本週排行', label: '本周热门'),
  PluginOptionChoice(value: '本月排行', label: '本月热门'),
  PluginOptionChoice(value: '觀看次數', label: '观看最多'),
  PluginOptionChoice(value: '讚好比例', label: '好评最多'),
  PluginOptionChoice(value: '時長最長', label: '时长最长'),
];

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Adaptive plugin filter picker', () {
    testWidgets('single short filter (<= 6 choices) stays inline with 1-tap switching',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = _StubFilterPluginController(
        plugin: _makePlugin(
          key: 'short_filter',
          feeds: const [
            PluginFeedDef(
              key: 'rank',
              label: '排行榜',
              options: [
                PluginFilterDef(
                  key: 'period',
                  label: '周期',
                  defaultValue: 'week',
                  options: [
                    PluginOptionChoice(value: 'day', label: '今日'),
                    PluginOptionChoice(value: 'week', label: '本周'),
                    PluginOptionChoice(value: 'month', label: '本月'),
                    PluginOptionChoice(value: 'year', label: '今年'),
                  ],
                ),
              ],
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginBrowseScreen(pluginKey: 'short_filter'),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('plugin_filter_pill_feed_period')), findsNothing);
      expect(find.byKey(const ValueKey('plugin_filter_all_btn_feed')), findsNothing);
      expect(find.text('今日'), findsOneWidget);
      expect(find.text('本周'), findsOneWidget);
      expect(find.text('本月'), findsOneWidget);
      expect(find.text('今年'), findsOneWidget);
      expect(controller.feedCalls.length, 1);

      // Tapping already-selected chip must NOT trigger an extra request.
      await tester.tap(find.text('本周'));
      await tester.pumpAndSettle();
      expect(controller.feedCalls.length, 1);

      // Tapping another chip triggers 1 request immediately.
      await tester.tap(find.text('本月'));
      await tester.pumpAndSettle();
      expect(controller.feedCalls.length, 2);
      expect(controller.feedCalls.last.options['period'], 'month');
    });

    testWidgets('single long filter (> 6 choices) uses compact capsule + searchable sheet + reset',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = _StubFilterPluginController(
        plugin: _makePlugin(
          key: 'wnacg_filter',
          feeds: const [
            PluginFeedDef(
              key: 'category',
              label: '分类',
              options: [
                PluginFilterDef(
                  key: 'category',
                  label: '类别',
                  defaultValue: '1',
                  options: _wnacgCategories,
                ),
              ],
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginBrowseScreen(pluginKey: 'wnacg_filter'),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final pill = find.byKey(const ValueKey('plugin_filter_pill_feed_category'));
      expect(pill, findsOneWidget);
      expect(find.byKey(const ValueKey('plugin_filter_all_btn_feed')), findsNothing);
      expect(find.byKey(const ValueKey('plugin_filter_reset_btn_feed')), findsNothing);
      expect(find.text('类别：同人志（汉化）'), findsOneWidget);
      expect(find.text('Cosplay'), findsNothing);
      expect(controller.feedCalls.length, 1);

      // Open single-filter sheet (18 items -> shows search box).
      await tester.tap(pill);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('类别 (18)'), findsOneWidget);
      final sheetSearch = find.descendant(
        of: find.byType(CupertinoSearchTextField).last,
        matching: find.byType(CupertinoTextField),
      );
      expect(sheetSearch, findsOneWidget);

      await tester.enterText(sheetSearch, 'Cos');
      await tester.pumpAndSettle();
      expect(find.text('Cosplay'), findsOneWidget);
      expect(find.text('韩漫合集'), findsNothing);

      // Pick Cosplay -> sheet closes, 1 fetchFeed, pill updates, reset button appears.
      await tester.tap(find.text('Cosplay'));
      await tester.pumpAndSettle();
      expect(find.text('类别 (18)'), findsNothing);
      expect(find.text('类别：Cosplay'), findsOneWidget);
      expect(find.byKey(const ValueKey('plugin_filter_reset_btn_feed')), findsOneWidget);
      expect(controller.feedCalls.length, 2);
      expect(controller.feedCalls.last.options['category'], '3');

      // Re-open and pick already-selected Cosplay -> 0 extra requests.
      await tester.tap(pill);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cosplay').last);
      await tester.pumpAndSettle();
      expect(controller.feedCalls.length, 2);

      // Inline reset restores default.
      await tester.tap(find.byKey(const ValueKey('plugin_filter_reset_btn_feed')));
      await tester.pumpAndSettle();
      expect(find.text('类别：同人志（汉化）'), findsOneWidget);
      expect(find.byKey(const ValueKey('plugin_filter_reset_btn_feed')), findsNothing);
      expect(controller.feedCalls.length, 3);
      expect(controller.feedCalls.last.options['category'], '1');
    });

    for (final viewport in [const Size(400, 800), const Size(1280, 800)]) {
      testWidgets(
          'multi-filter feed merges capsules + combined sheet with batch apply at ${viewport.width.toInt()}x${viewport.height.toInt()}',
          (tester) async {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = _StubFilterPluginController(
          plugin: _makePlugin(
            key: 'hanime_filter',
            feeds: const [
              PluginFeedDef(
                key: 'browse',
                label: '分类',
                options: [
                  PluginFilterDef(
                    key: 'genre',
                    label: '类型',
                    defaultValue: '全部',
                    options: _hanimeGenres,
                  ),
                  PluginFilterDef(
                    key: 'sort',
                    label: '排序',
                    defaultValue: '',
                    options: _hanimeSorts,
                  ),
                ],
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            controller: controller,
            home: const PluginBrowseScreen(pluginKey: 'hanime_filter'),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('plugin_filter_pill_feed_genre')), findsOneWidget);
        expect(find.byKey(const ValueKey('plugin_filter_pill_feed_sort')), findsOneWidget);
        expect(find.byKey(const ValueKey('plugin_filter_all_btn_feed')), findsOneWidget);
        expect(find.text('类型：全部'), findsOneWidget);
        expect(find.text('排序：相关度'), findsOneWidget);
        expect(find.text('筛选'), findsOneWidget);
        expect(controller.feedCalls.length, 1);

        // Quick single-dimension pick via capsule.
        await tester.tap(find.byKey(const ValueKey('plugin_filter_pill_feed_genre')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('裏番'));
        await tester.pumpAndSettle();
        expect(find.text('类型：裏番'), findsOneWidget);
        expect(find.text('筛选 (1)'), findsOneWidget);
        expect(find.byKey(const ValueKey('plugin_filter_reset_btn_feed')), findsOneWidget);
        expect(controller.feedCalls.length, 2);
        expect(controller.feedCalls.last.options['genre'], '裏番');

        // Open combined sheet, edit BOTH dimensions, tap Apply -> only 1 fetchFeed.
        await tester.tap(find.byKey(const ValueKey('plugin_filter_all_btn_feed')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('筛选条件'), findsOneWidget);
        await tester.tap(find.text('3DCG'));
        await tester.tap(find.text('本周热门'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('plugin_multi_filter_sheet_apply_btn')));
        await tester.pumpAndSettle();
        expect(find.text('筛选条件'), findsNothing);
        expect(find.text('类型：3DCG'), findsOneWidget);
        expect(find.text('排序：本周热门'), findsOneWidget);
        expect(find.text('筛选 (2)'), findsOneWidget);
        expect(controller.feedCalls.length, 3);
        expect(controller.feedCalls.last.options['genre'], '3DCG');
        expect(controller.feedCalls.last.options['sort'], '本週排行');

        // Open combined sheet, tap Reset then Apply -> restores both defaults in 1 call.
        await tester.tap(find.byKey(const ValueKey('plugin_filter_all_btn_feed')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('plugin_multi_filter_sheet_reset_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('plugin_multi_filter_sheet_apply_btn')));
        await tester.pumpAndSettle();
        expect(find.text('类型：全部'), findsOneWidget);
        expect(find.text('排序：相关度'), findsOneWidget);
        expect(find.text('筛选'), findsOneWidget);
        expect(find.byKey(const ValueKey('plugin_filter_reset_btn_feed')), findsNothing);
        expect(controller.feedCalls.length, 4);
        expect(controller.feedCalls.last.options['genre'], '全部');
        expect(controller.feedCalls.last.options['sort'], '');
      });
    }

    testWidgets('search mode reset preserves active tag filters', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = _StubFilterPluginController(
        plugin: _makePlugin(
          key: 'search_filter',
          feeds: const [
            PluginFeedDef(key: 'latest', label: '最新'),
          ],
          searchFilters: const [
            PluginFilterDef(
              key: 'genre',
              label: '类型',
              defaultValue: '全部',
              options: _hanimeGenres,
            ),
            PluginFilterDef(
              key: 'sort',
              label: '排序',
              defaultValue: '',
              options: _hanimeSorts,
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginBrowseScreen(
            pluginKey: 'search_filter',
            initialFilters: {'tags': ['纯爱']},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('纯爱'), findsOneWidget);
      expect(find.byKey(const ValueKey('plugin_filter_pill_search_genre')), findsOneWidget);
      expect(find.byKey(const ValueKey('plugin_filter_pill_search_sort')), findsOneWidget);
      expect(controller.searchCalls.length, 1);

      // Change sort to 最新上市.
      await tester.tap(find.byKey(const ValueKey('plugin_filter_pill_search_sort')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('最新上市'));
      await tester.pumpAndSettle();
      expect(find.text('排序：最新上市'), findsOneWidget);
      expect(controller.searchCalls.length, 2);
      expect(controller.searchCalls.last.filters['sort'], '最新上市');
      expect(controller.searchCalls.last.filters['tags'], ['纯爱']);

      // Reset search filters -> tags MUST be preserved.
      await tester.tap(find.byKey(const ValueKey('plugin_filter_reset_btn_search')));
      await tester.pumpAndSettle();
      expect(find.text('纯爱'), findsOneWidget);
      expect(find.text('排序：相关度'), findsOneWidget);
      expect(controller.searchCalls.length, 3);
      expect(controller.searchCalls.last.filters['tags'], ['纯爱']);
      expect(controller.searchCalls.last.filters.containsKey('sort'), isFalse);
    });

    testWidgets('dynamic filter transitions cleanly to compact capsule when > 6 options load',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final completer = Completer<List<PluginOptionChoice>>();
      final controller = _StubFilterPluginController(
        plugin: _makePlugin(
          key: 'dyn_filter',
          filterOptions: true,
          feeds: const [
            PluginFeedDef(
              key: 'all',
              label: '全部',
              options: [
                PluginFilterDef(
                  key: 'cat',
                  label: '分类',
                  defaultValue: 'all',
                  isDynamic: true,
                  options: [PluginOptionChoice(value: 'all', label: '全部')],
                ),
              ],
            ),
          ],
        ),
        onFetchFilterOptions: (scope, feed, filter) => completer.future,
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginBrowseScreen(pluginKey: 'dyn_filter'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Before dynamic load completes, single static fallback option is inline.
      expect(find.byKey(const ValueKey('plugin_filter_pill_feed_cat')), findsNothing);

      // Complete dynamic options with 10 items.
      completer.complete([
        const PluginOptionChoice(value: 'all', label: '全部'),
        for (int i = 1; i <= 9; i++)
          PluginOptionChoice(value: 'c$i', label: '动态分类$i'),
      ]);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final pill = find.byKey(const ValueKey('plugin_filter_pill_feed_cat'));
      expect(pill, findsOneWidget);
      expect(find.text('分类：全部'), findsOneWidget);

      await tester.tap(pill);
      await tester.pumpAndSettle();
      await tester.tap(find.text('动态分类7'));
      await tester.pumpAndSettle();
      expect(find.text('分类：动态分类7'), findsOneWidget);
      expect(controller.feedCalls.last.options['cat'], 'c7');
    });

    testWidgets('open multi-filter sheet updates reactively when dynamic options finish loading',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final completer = Completer<List<PluginOptionChoice>>();
      final controller = _StubFilterPluginController(
        plugin: _makePlugin(
          key: 'dyn_multi_filter',
          filterOptions: true,
          feeds: const [
            PluginFeedDef(
              key: 'all',
              label: '全部',
              options: [
                PluginFilterDef(
                  key: 'sort',
                  label: '排序',
                  defaultValue: 'new',
                  options: [
                    PluginOptionChoice(value: 'new', label: '最新'),
                    PluginOptionChoice(value: 'hot', label: '最热'),
                  ],
                ),
                PluginFilterDef(
                  key: 'cat',
                  label: '分类',
                  defaultValue: 'all',
                  isDynamic: true,
                  options: [PluginOptionChoice(value: 'all', label: '全部')],
                ),
              ],
            ),
          ],
        ),
        onFetchFilterOptions: (scope, feed, filter) => completer.future,
      );

      await tester.pumpWidget(
        _wrapApp(
          controller: controller,
          home: const PluginBrowseScreen(pluginKey: 'dyn_multi_filter'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Open combined sheet BEFORE dynamic filter completes.
      await tester.tap(find.byKey(const ValueKey('plugin_filter_all_btn_feed')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('筛选条件'), findsOneWidget);
      expect(find.text('动态项X'), findsNothing);

      // Edit static sort draft while dynamic filter is still loading.
      await tester.tap(find.text('最热'));
      await tester.pump();

      // Complete dynamic options while sheet stays open.
      completer.complete(const [
        PluginOptionChoice(value: 'all', label: '全部'),
        PluginOptionChoice(value: 'x', label: '动态项X'),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('动态项X'), findsOneWidget);
      await tester.tap(find.text('动态项X'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('plugin_multi_filter_sheet_apply_btn')));
      await tester.pumpAndSettle();

      expect(controller.feedCalls.last.options['sort'], 'hot');
      expect(controller.feedCalls.last.options['cat'], 'x');
    });
  });
}
