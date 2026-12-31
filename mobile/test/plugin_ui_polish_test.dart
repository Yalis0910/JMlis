import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/data/repositories/hybrid_controller.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';
import 'package:jmlis/plugins/media/local_media_proxy_server.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/providers/plugin_controller.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/plugin_host_bridge.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/plugins/security/plugin_secure_storage.dart';
import 'package:jmlis/presentation/plugins/plugin_aggregate_search_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_detail_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_feed_player_controller.dart';
import 'package:jmlis/presentation/plugins/plugin_lightbox_viewer.dart';
import 'package:jmlis/presentation/plugins/plugin_short_video_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_timeline_view.dart';
import 'package:jmlis/presentation/plugins/plugin_ui_primitives.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubHybridController extends HybridController {
  _StubHybridController({CoverPrivacyMode privacy = CoverPrivacyMode.show}) {
    state = HybridState(
      settings: HybridSettings(coverPrivacyMode: privacy),
      activeMode: ActiveMode.directJm,
    );
  }

  @override
  Future<void> refreshOfflineState({bool normalizeInterruptedTasks = false}) async {}
}

class _PolishStubController extends PluginController {
  final List<InstalledPluginRecord> records;
  final Directory tempDir;
  int commentFetchCount = 0;

  _PolishStubController({
    required this.records,
    required this.tempDir,
    required super.runtimePool,
    required super.repoManager,
  }) : super.forTesting(
          initialState: PluginState(
            initialized: true,
            plugins: records,
          ),
        );

  @override
  InstalledPluginRecord? pluginByKey(String key) =>
      records.where((r) => r.key == key).firstOrNull;

  @override
  Future<PluginHostBridge> bridgeFor(String pluginKey) async {
    return PluginHostBridge(
      pluginKey: pluginKey,
      allowedDomains: const ['example.com'],
      storeDir: tempDir,
      secureStorage: InMemoryPluginSecureStorage(),
    );
  }

  @override
  Future<File?> fetchCoverFile({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
  }) async =>
      null;

  @override
  Future<List<PluginVideoSource>> fetchVideoSources(
    String pluginKey, {
    required String workId,
    required String episodeId,
    CancelToken? cancelToken,
  }) async {
    return [
      PluginVideoSource(
        quality: '720p',
        label: '720P',
        url: 'http://127.0.0.1:9999/$workId.mp4',
        format: 'mp4',
        preferred: true,
      ),
    ];
  }

  @override
  Future<PluginCommentPage> fetchComments(
    String pluginKey,
    String workId, {
    int page = 1,
    String? cursor,
    String? parentId,
    CancelToken? cancelToken,
  }) async {
    commentFetchCount++;
    return PluginCommentPage(
      items: [
        PluginComment(
          id: 'c_${workId}_$page',
          authorName: '剧场观众',
          body: '桌面侧栏评论内容 $workId',
          likes: 42,
        ),
      ],
      hasNext: false,
      total: 1,
    );
  }

  @override
  Future<PluginWorkDetail> fetchDetail(
    String pluginKey,
    String workId, {
    CancelToken? cancelToken,
  }) async {
    return PluginWorkDetail(
      id: workId,
      title: '长章节漫画测试',
      cover: 'https://cdn.example.com/cover.jpg',
      authors: const ['作者甲'],
      chapters: [
        for (var i = 1; i <= 30; i++)
          PluginChapter(id: 'ch_$i', title: '第 $i 话', mediaType: PluginMediaType.comic),
      ],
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
    if (pluginKey == 'empty_src') {
      return const PluginWorkPage(items: [], page: 1, hasNext: false);
    }
    return PluginWorkPage(
      items: [
        PluginWorkItem(
          id: 'hit_1',
          title: '命中作品 $keyword',
          mediaType: PluginMediaType.comic,
        ),
      ],
      page: 1,
      hasNext: false,
    );
  }
}

InstalledPluginRecord _makeRecord({
  required String key,
  required String name,
  String type = 'mixed',
  String category = 'feed',
  bool comments = true,
  bool search = true,
}) {
  return InstalledPluginRecord(
    key: key,
    version: '1.0.0',
    originRepoUrl: 'https://example.com/index.json',
    enabled: true,
    sha256: 'abc',
    installedAtMs: 0,
    updatedAtMs: 0,
    manifest: PluginManifest.fromJson({
      'apiVersion': 1,
      'key': key,
      'name': name,
      'version': '1.0.0',
      'minAppVersion': '3.0.0',
      'type': type,
      'mediaTypes': ['comic', 'video'],
      'category': category,
      'domains': ['example.com'],
      'capabilities': {
        'feed': true,
        'search': search,
        'chapter': true,
        'videos': true,
        'comments': comments,
      },
    }),
  );
}

Widget _wrapTestApp({
  required List<Override> overrides,
  required Widget home,
  bool dark = false,
}) {
  return ProviderScope(
    overrides: overrides,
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
        brightness: dark ? Brightness.dark : Brightness.light,
        textTheme: LiquidTokens.buildTextTheme(dark: dark),
      ),
      home: home,
    ),
  );
}

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jmlis_ui_polish_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets('PluginInlineMediaCarousel stops active video when swiping away to image',
      (tester) async {
    final proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: true);
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final record = _makeRecord(key: 'car_src', name: '混排源');
    final stub = _PolishStubController(
      records: [record],
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
    );
    final feedPlayer = PluginFeedPlayerController(
      proxyServer: proxy,
      enableNativePlayer: false,
    );
    addTearDown(() async {
      feedPlayer.dispose();
      await proxy.close();
    });

    await tester.pumpWidget(
      _wrapTestApp(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        home: CupertinoPageScaffold(
          child: Center(
            child: SizedBox(
              width: 360,
              child: PluginInlineMediaCarousel(
                plugin: record,
                workId: 'w1',
                title: '混排帖',
                playerController: feedPlayer,
                attachments: const [
                  PluginMediaAttachment(
                    type: 'video',
                    preview: 'https://cdn.example.com/v.jpg',
                    chapterId: 'v:0',
                    aspect: 1.5,
                  ),
                  PluginMediaAttachment(
                    type: 'image',
                    url: 'https://cdn.example.com/p1.jpg',
                    preview: 'https://cdn.example.com/p1.jpg',
                    aspect: 1.5,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Start inline video on page 0.
    await tester.tap(find.byKey(const ValueKey('timeline_inline_play_w1_0')));
    await tester.pumpAndSettle();
    expect(feedPlayer.activeSlotId, 'car_src::w1::v:0');
    expect(feedPlayer.playing, isTrue);

    // Swipe left to page 1 (image) -> active video MUST stop immediately.
    await tester.drag(find.byType(PageView), const Offset(-320, 0));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    expect(feedPlayer.activeSlotId, isNull);
    expect(feedPlayer.playing, isFalse);
  });

  testWidgets('PluginInlineMediaCarousel renders collage for 2..4 pure images and carousel for 5',
      (tester) async {
    final proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: true);
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final record = _makeRecord(key: 'col_src', name: '拼图源');
    final stub = _PolishStubController(
      records: [record],
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
    );
    final feedPlayer = PluginFeedPlayerController(
      proxyServer: proxy,
      enableNativePlayer: false,
    );
    addTearDown(() async {
      feedPlayer.dispose();
      await proxy.close();
    });

    for (final count in [2, 3, 4]) {
      await tester.pumpWidget(
        _wrapTestApp(
          overrides: [
            hybridControllerProvider.overrideWith((_) => _StubHybridController()),
            pluginControllerProvider.overrideWith((_) => stub),
          ],
          home: CupertinoPageScaffold(
            child: Center(
              child: SizedBox(
                width: 360,
                child: PluginInlineMediaCarousel(
                  plugin: record,
                  workId: 'w_$count',
                  title: '拼图 $count',
                  playerController: feedPlayer,
                  attachments: [
                    for (var i = 0; i < count; i++)
                      PluginMediaAttachment(
                        type: 'image',
                        url: 'https://cdn.example.com/$i.jpg',
                        preview: 'https://cdn.example.com/$i.jpg',
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('timeline_collage_grid')), findsOneWidget);
      for (var i = 0; i < count; i++) {
        expect(find.byKey(ValueKey('timeline_collage_item_$i')), findsOneWidget);
      }
    }

    // Tap tile index 2 in the 4-image collage -> opens Lightbox at 3 / 4.
    await tester.tap(find.byKey(const ValueKey('timeline_collage_item_2')));
    await tester.pumpAndSettle();
    expect(find.byType(PluginLightboxViewer), findsOneWidget);
    expect(find.text('3 / 4'), findsOneWidget);
    expect(find.byKey(const ValueKey('plugin_lightbox_filmstrip')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('plugin_lightbox_close_btn')));
    await tester.pumpAndSettle();

    // 5 pure images -> renders horizontal carousel with "1/5".
    await tester.pumpWidget(
      _wrapTestApp(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        home: CupertinoPageScaffold(
          child: Center(
            child: SizedBox(
              width: 360,
              child: PluginInlineMediaCarousel(
                plugin: record,
                workId: 'w_5',
                title: '轮播 5',
                playerController: feedPlayer,
                attachments: [
                  for (var i = 0; i < 5; i++)
                    PluginMediaAttachment(
                      type: 'image',
                      url: 'https://cdn.example.com/$i.jpg',
                      preview: 'https://cdn.example.com/$i.jpg',
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('timeline_collage_grid')), findsNothing);
    expect(find.text('1/5'), findsOneWidget);
  });

  testWidgets('PluginShortVideoFeedView desktop theater sidebar loads real comments',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: true);
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final record = _makeRecord(
      key: 'sv_src',
      name: '短视频源',
      type: 'video',
      category: 'shortvideo',
    );
    final stub = _PolishStubController(
      records: [record],
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
    );
    final feedPlayer = PluginFeedPlayerController(
      proxyServer: proxy,
      enableNativePlayer: false,
    );
    addTearDown(() async {
      feedPlayer.dispose();
      await proxy.close();
    });

    await tester.pumpWidget(
      _wrapTestApp(
        overrides: [
          hybridControllerProvider.overrideWith(
            (_) => _StubHybridController(privacy: CoverPrivacyMode.blur),
          ),
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        home: PluginShortVideoFeedView(
          plugin: record,
          items: const [
            PluginWorkItem(
              id: 'vid_1',
              title: '剧场测试视频',
              cover: 'https://cdn.example.com/sv.jpg',
              author: PluginAuthorProfile(name: 'UP主'),
              mediaType: PluginMediaType.video,
            ),
          ],
          externalPlayerController: feedPlayer,
          enableNativePlayer: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Open desktop theater sidebar -> embeds PluginCommentThreadView & loads comments.
    await tester.tap(find.byKey(const ValueKey('short_video_sidebar_toggle_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('short_video_theater_sidebar')), findsOneWidget);
    expect(find.byType(PluginCommentThreadView), findsOneWidget);
    expect(find.text('桌面侧栏评论内容 vid_1'), findsOneWidget);
    expect(stub.commentFetchCount, 1);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('PluginDetailScreen collapses >24 chapters, toggles reverse and grid mode',
      (tester) async {
    for (final sz in const [Size(1280, 800), Size(390, 844)]) {
      tester.view.physicalSize = sz;
      tester.view.devicePixelRatio = 1.0;

      final pool = PluginRuntimePool();
      final record = _makeRecord(
        key: 'long_comic',
        name: '长篇漫画源',
        type: 'comic',
        category: 'doujin',
      );
      final stub = _PolishStubController(
        records: [record],
        tempDir: tempDir,
        runtimePool: pool,
        repoManager: PluginRepositoryManager(runtimePool: pool),
      );

      await tester.pumpWidget(
        _wrapTestApp(
          overrides: [
            hybridControllerProvider.overrideWith((_) => _StubHybridController()),
            pluginControllerProvider.overrideWith((_) => stub),
          ],
          home: PluginDetailScreen(
            key: ValueKey('detail_polish_${sz.width}'),
            pluginKey: 'long_comic',
            workId: 'w_long',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Collapsed to 24 chapters by default.
      expect(find.text('第 1 话'), findsOneWidget);
      expect(find.text('第 30 话'), findsNothing);
      expect(find.byKey(const ValueKey('detail_chapters_expand_btn')), findsOneWidget);

      // Toggle reverse -> chapter 30 appears at top!
      await tester.ensureVisible(find.byKey(const ValueKey('detail_chapters_reverse_btn')));
      await tester.tap(find.byKey(const ValueKey('detail_chapters_reverse_btn')));
      await tester.pumpAndSettle();
      expect(find.text('倒序'), findsOneWidget);
      expect(find.text('第 30 话'), findsOneWidget);

      // Expand all -> chapter 1 is visible too.
      await tester.ensureVisible(find.byKey(const ValueKey('detail_chapters_expand_btn')));
      await tester.tap(find.byKey(const ValueKey('detail_chapters_expand_btn')));
      await tester.pumpAndSettle();
      expect(find.text('第 1 话'), findsOneWidget);

      // Toggle grid mode -> zero overflow.
      await tester.ensureVisible(find.byKey(const ValueKey('detail_chapters_view_btn')));
      await tester.tap(find.byKey(const ValueKey('detail_chapters_view_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      pool.disposeAll();
    }
    addTearDown(tester.view.reset);
  });

  testWidgets('PluginAggregateSearchScreen supports hide-empty toggle and view-all entry',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final hitSrc = _makeRecord(key: 'hit_src', name: '命中源', type: 'comic');
    final emptySrc = _makeRecord(key: 'empty_src', name: '空结果源', type: 'comic');
    final stub = _PolishStubController(
      records: [emptySrc, hitSrc],
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
    );

    await tester.pumpWidget(
      _wrapTestApp(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        home: const PluginAggregateSearchScreen(initialQuery: '测试'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('已完成 2 / 2 个源 · 命中 1 条'), findsOneWidget);
    expect(find.text('命中源'), findsOneWidget);
    expect(find.text('空结果源'), findsOneWidget);
    expect(find.text('查看全部'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('aggregate_search_hide_empty_btn')));
    await tester.pumpAndSettle();
    expect(find.text('命中源'), findsOneWidget);
    expect(find.text('空结果源'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('PluginInteractiveCard light mode resting border preserves subtle separator alpha',
      (tester) async {
    late Color expectedSeparator;
    await tester.pumpWidget(
      ProviderScope(
        child: CupertinoApp(
          theme: const CupertinoThemeData(brightness: Brightness.light),
          home: Builder(
            builder: (ctx) {
              expectedSeparator = LiquidTokens.separator(ctx);
              return CupertinoPageScaffold(
                child: Center(
                  child: PluginInteractiveCard.child(
                    child: const SizedBox(width: 120, height: 80),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final animatedContainer = tester.widget<AnimatedContainer>(
      find.descendant(
        of: find.byType(PluginInteractiveCard),
        matching: find.byType(AnimatedContainer),
      ),
    );
    final decoration = animatedContainer.decoration! as BoxDecoration;
    final border = decoration.border! as Border;
    expect(border.top.color, expectedSeparator);
    expect(border.top.color.a, lessThanOrEqualTo(0.15));
  });
}
