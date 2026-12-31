import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/desktop/desktop_window_service.dart';
import 'package:jmlis/data/repositories/hybrid_controller.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';
import 'package:jmlis/plugins/media/local_media_proxy_server.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/providers/plugin_controller.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/plugin_host_bridge.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/plugins/security/plugin_secure_storage.dart';
import 'package:jmlis/presentation/plugins/plugin_browse_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_detail_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_feed_player_controller.dart';
import 'package:jmlis/presentation/plugins/plugin_short_video_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_timeline_view.dart';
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

class _BugfixStubPluginController extends PluginController {
  final InstalledPluginRecord record;
  final Directory tempDir;

  int fetchVideoCalls = 0;
  final List<String> resolvedWorkIds = [];
  Future<List<PluginVideoSource>> Function(String workId, String episodeId)?
      onFetchVideoSources;

  int fetchFeedCalls = 0;
  final List<({int page, String? cursor})> feedCalls = [];
  Future<PluginWorkPage> Function(int page, String? cursor)? onFetchFeed;

  Future<PluginInteractionResult> Function(
    String workId,
    String type,
    dynamic value,
  )? onInvokeInteraction;

  Future<PluginWorkDetail> Function(String workId)? onFetchDetail;
  Future<PluginAccountStatus> Function(bool force)? onCheckAccount;

  _BugfixStubPluginController({
    required this.record,
    required this.tempDir,
    required super.runtimePool,
    required super.repoManager,
    PluginState? initialState,
  }) : super.forTesting(
          initialState: initialState ??
              PluginState(
                initialized: true,
                plugins: [record],
              ),
        );

  void setAccountStatusForTest(PluginAccountStatus? status) {
    final next = Map<String, PluginAccountStatus>.from(state.accountStatuses);
    if (status == null) {
      next.remove(record.key);
    } else {
      next[record.key] = status;
    }
    state = state.copyWith(accountStatuses: next);
  }

  @override
  InstalledPluginRecord? pluginByKey(String key) =>
      key == record.key ? record : null;

  @override
  Future<PluginHostBridge> bridgeFor(String pluginKey) async {
    return PluginHostBridge(
      pluginKey: record.key,
      allowedDomains: record.manifest.domains,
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
    fetchVideoCalls++;
    resolvedWorkIds.add(workId);
    if (onFetchVideoSources != null) {
      return onFetchVideoSources!(workId, episodeId);
    }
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
  Future<PluginWorkPage> fetchFeed(
    String pluginKey, {
    required String feedKey,
    int page = 1,
    String? cursor,
    Map<String, String> options = const {},
    CancelToken? cancelToken,
  }) async {
    fetchFeedCalls++;
    feedCalls.add((page: page, cursor: cursor));
    if (onFetchFeed != null) return onFetchFeed!(page, cursor);
    return PluginWorkPage(
      items: [
        PluginWorkItem(
          id: 'item_$page',
          title: '作品 $page',
          mediaType: PluginMediaType.comic,
        ),
      ],
      page: page,
      hasNext: page < 2,
      cursor: page < 2 ? 'cur_$page' : null,
    );
  }

  @override
  Future<PluginWorkDetail> fetchDetail(
    String pluginKey,
    String workId, {
    CancelToken? cancelToken,
  }) async {
    if (onFetchDetail != null) return onFetchDetail!(workId);
    return PluginWorkDetail(
      id: workId,
      title: '测试帖子',
      content: '正文',
      mediaType: PluginMediaType.comic,
      detailLayout: PluginDetailLayout.post,
      isLiked: false,
      isFavorited: false,
    );
  }

  @override
  Future<PluginInteractionResult> invokeInteraction(
    String pluginKey, {
    required String workId,
    required String type,
    dynamic value,
    String? folder,
  }) async {
    if (onInvokeInteraction != null) {
      return onInvokeInteraction!(workId, type, value);
    }
    return PluginInteractionResult(ok: true, liked: value == true);
  }

  @override
  Future<PluginAccountStatus> checkAccount(
    String pluginKey, {
    bool force = false,
  }) async {
    if (onCheckAccount != null) return onCheckAccount!(force);
    return state.accountStatuses[pluginKey] ??
        const PluginAccountStatus(loggedIn: false);
  }

  @override
  Future<void> logout(String pluginKey) async {
    clearVideoSourcePrefetchCache(pluginKey);
    final next = Map<String, PluginAccountStatus>.from(state.accountStatuses)
      ..remove(pluginKey);
    state = state.copyWith(accountStatuses: next);
  }
}

InstalledPluginRecord _makePluginRecord({
  String key = 'bugfix_demo',
  String type = 'video',
  String category = 'shortvideo',
  String layout = 'grid',
  String detailLayout = 'post',
  bool interaction = true,
  bool comments = false,
  bool account = false,
  List<Map<String, dynamic>> feeds = const [],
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
      'name': 'BugfixDemo',
      'version': '1.0.0',
      'minAppVersion': '3.1.1',
      'type': type,
      'category': category,
      'domains': ['example.com'],
      'layout': layout,
      'detailLayout': detailLayout,
      if (feeds.isNotEmpty) 'defaultFeed': feeds.first['key'],
      if (feeds.isNotEmpty) 'feeds': feeds,
      if (account)
        'account': {
          'type': 'cookies',
          'requiredCookies': ['session'],
        },
      'capabilities': {
        'feed': true,
        'videos': true,
        'detail': true,
        'comments': comments,
        'interaction': interaction,
        'checkAccount': account,
        'logout': account,
      },
    }),
  );
}

Widget _wrapApp({
  required List<Override> overrides,
  required Widget home,
}) {
  return ProviderScope(
    overrides: overrides,
    child: CupertinoApp(
      localizationsDelegates: const [
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      home: home,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('jmlis_review_bugfix_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
      'Issue 6: manual layout choice during in-flight SharedPreferences load is not overwritten',
      (tester) async {
    const channel = MethodChannel('plugins.flutter.io/shared_preferences');
    final getAllStarted = Completer<void>();
    final getAllRelease = Completer<Map<String, Object>>();
    final writtenPrefs = <String, Object>{};
    var firstGetAll = true;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getAll') {
        if (firstGetAll) {
          firstGetAll = false;
          if (!getAllStarted.isCompleted) getAllStarted.complete();
          return getAllRelease.future;
        }
        return Map<String, Object>.from(writtenPrefs);
      }
      if (call.method == 'setString') {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        writtenPrefs[args['key'] as String] = args['value'] as Object;
        return true;
      }
      if (call.method == 'remove') {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        writtenPrefs.remove(args['key'] as String);
        return true;
      }
      return true;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final record = _makePluginRecord(
      key: 'layout_race_src',
      type: 'mixed',
      category: 'feed',
      layout: 'timeline',
      feeds: [
        {'key': 'rec', 'label': '推荐', 'layout': 'timeline'},
      ],
    );
    final stub = _BugfixStubPluginController(
      record: record,
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
    )..onFetchFeed = (page, cursor) async => PluginWorkPage(
          items: [
            PluginWorkItem(
              id: 'post_$page',
              title: '帖子 $page',
              content: '内容 $page',
              mediaType: PluginMediaType.comic,
            ),
          ],
          page: page,
          hasNext: false,
        );

    await tester.pumpWidget(
      _wrapApp(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        home: const PluginBrowseScreen(pluginKey: 'layout_race_src'),
      ),
    );
    await tester.pump();
    await getAllStarted.future;
    await tester.pump();

    // While initial SharedPreferences.getInstance() is still pending,
    // user manually switches layout from timeline -> grid.
    await tester.tap(find.byKey(const ValueKey('plugin_top_layout_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('网格'));
    await tester.pump();

    // Now the stale initial load resolves with 'masonry'.
    getAllRelease.complete({
      'flutter.jmlis_plugin_layout_pref_v1_layout_race_src::rec': 'masonry',
    });
    await tester.pumpAndSettle();

    // Manual 'grid' selection must win and NOT be overwritten by stale 'masonry'.
    expect(find.byType(PluginTimelineSliver), findsNothing);
    expect(
      writtenPrefs['flutter.jmlis_plugin_layout_pref_v1_layout_race_src::rec'],
      'grid',
    );
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets(
      'Issue 1: short video re-activates after returning from detail route and on tap when inactive',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: true);
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final record = _makePluginRecord(
      key: 'sv_resume',
      type: 'video',
      category: 'shortvideo',
    );
    final stub = _BugfixStubPluginController(
      record: record,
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
      _wrapApp(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        home: PluginShortVideoFeedView(
          plugin: record,
          items: const [
            PluginWorkItem(id: 'v1', title: '视频1', mediaType: PluginMediaType.video),
          ],
          externalPlayerController: feedPlayer,
          enableNativePlayer: false,
        ),
      ),
    );

    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 120));
    });
    await tester.pump();
    expect(feedPlayer.isSlotActive('short::sv_resume::v1::0'), isTrue);
    expect(feedPlayer.playing, isTrue);

    // Open detail route -> stops playback.
    await tester.tap(find.text('详情'));
    await tester.pumpAndSettle();
    expect(find.byType(PluginDetailScreen), findsOneWidget);
    expect(feedPlayer.activeSlotId, isNull);

    // Pop back -> automatically re-activates the current slide.
    await tester.runAsync(() async {
      Navigator.of(tester.element(find.byType(PluginDetailScreen))).pop();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();
    expect(feedPlayer.isSlotActive('short::sv_resume::v1::0'), isTrue);
    expect(feedPlayer.playing, isTrue);

    // If slot becomes inactive externally while still on the same page, tapping re-activates it.
    await tester.runAsync(() async {
      await feedPlayer.stop();
    });
    await tester.pump();
    expect(feedPlayer.activeSlotId, isNull);
    await tester.tapAt(const Offset(200, 300));
    // Advance past double-tap disambiguation window so GestureDetector.onTap fires.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 120));
    });
    await tester.pump();
    expect(feedPlayer.isSlotActive('short::sv_resume::v1::0'), isTrue);
    expect(feedPlayer.playing, isTrue);
    await tester.pump(const Duration(seconds: 2));
  });

  test('Issue 2: boss-key pauses without revoking proxy and out-of-order dispose keeps listener alive',
      () async {
    SharedPreferences.setMockInitialValues({});
    final proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: true);
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final record = _makePluginRecord(key: 'boss_key_src');
    final stub = _BugfixStubPluginController(
      record: record,
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
    );
    final ctrlA = PluginFeedPlayerController(
      proxyServer: proxy,
      enableNativePlayer: false,
    );
    final ctrlB = PluginFeedPlayerController(
      proxyServer: proxy,
      enableNativePlayer: false,
    );
    addTearDown(() async {
      ctrlB.dispose();
      await proxy.close();
    });

    await ctrlA.activate(
      slotId: 'slotA',
      controller: stub,
      plugin: record,
      workId: 'wA',
      episodeId: 'wA',
    );
    await ctrlB.activate(
      slotId: 'slotB',
      controller: stub,
      plugin: record,
      workId: 'wB',
      episodeId: 'wB',
    );
    final tokenB = ctrlB.activeProxyToken;
    expect(tokenB, isNotNull);

    // Dispose ctrlA first (out of LIFO order) — ctrlB MUST still receive boss-key notifications.
    ctrlA.dispose();

    DesktopWindowService.instance.dispatchBossKeyHiddenForTesting();
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(ctrlB.playing, isFalse);
    expect(ctrlB.activeSlotId, 'slotB');
    expect(ctrlB.activeProxyToken, tokenB);

    // Resuming playback keeps the same valid proxy token and plays again.
    await ctrlB.togglePlayPause();
    expect(ctrlB.playing, isTrue);
    expect(ctrlB.activeProxyToken, tokenB);
  });

  testWidgets('Issue 3: like ok:false rolls back in detail, timeline, and short video',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: true);
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final record = _makePluginRecord(
      key: 'like_fail_src',
      type: 'mixed',
      category: 'feed',
      layout: 'timeline',
      detailLayout: 'post',
      interaction: true,
    );
    final stub = _BugfixStubPluginController(
      record: record,
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
    )..onInvokeInteraction = (workId, type, value) async =>
        const PluginInteractionResult(ok: false, message: '请先登录');

    // 1) Detail screen
    await tester.pumpWidget(
      _wrapApp(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        home: const PluginDetailScreen(
          pluginKey: 'like_fail_src',
          workId: 'd1',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('点赞'));
    await tester.pumpAndSettle();
    expect(find.text('点赞失败'), findsOneWidget);
    expect(find.text('请先登录'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('已点赞'), findsNothing);
    expect(find.text('点赞'), findsOneWidget);

    // 2) Timeline card
    final feedPlayer = PluginFeedPlayerController(
      proxyServer: proxy,
      enableNativePlayer: false,
    );
    addTearDown(() async {
      feedPlayer.dispose();
      await proxy.close();
    });
    await tester.pumpWidget(
      _wrapApp(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        home: CupertinoPageScaffold(
          child: CustomScrollView(
            slivers: [
              PluginTimelineSliver(
                plugin: record,
                items: const [
                  PluginWorkItem(
                    id: 't1',
                    title: '测试帖子',
                    content: '正文',
                    isLiked: false,
                  ),
                ],
                playerController: feedPlayer,
                onOpenDetail: (_) {},
                onOpenSearchTarget: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('timeline_like_t1')));
    await tester.pumpAndSettle();
    expect(find.text('点赞失败'), findsOneWidget);
    expect(find.text('请先登录'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('已赞'), findsNothing);
    expect(find.text('赞'), findsOneWidget);

    // 3) Short video view
    await tester.pumpWidget(
      _wrapApp(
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
              id: 's1',
              title: '短视频',
              mediaType: PluginMediaType.video,
              isLiked: false,
            ),
          ],
          externalPlayerController: feedPlayer,
          enableNativePlayer: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('赞'));
    await tester.pump();
    expect(find.text('请先登录'), findsOneWidget);
    expect(find.text('已赞'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
  });

  test('Issue 4: video prefetch cache isolates by account and drops stale in-flight results',
      () async {
    SharedPreferences.setMockInitialValues({});
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final record = _makePluginRecord(key: 'cache_iso', account: true);
    final stub = _BugfixStubPluginController(
      record: record,
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
    );
    addTearDown(stub.dispose);

    final firstCompleter = Completer<List<PluginVideoSource>>();
    var callNo = 0;
    stub.onFetchVideoSources = (workId, episodeId) {
      callNo++;
      if (callNo == 1) return firstCompleter.future;
      return Future.value([
        PluginVideoSource(
          quality: '720p',
          label: '720P',
          url: 'https://cdn.example.com/fresh_$callNo.mp4',
          format: 'mp4',
          preferred: true,
        ),
      ]);
    };

    // Start in-flight prefetch for user A.
    stub.setAccountStatusForTest(
      const PluginAccountStatus(loggedIn: true, username: 'alice', checkedAtMs: 1),
    );
    stub.prefetchVideoSources('cache_iso', workId: 'w1', episodeId: 'e1');
    expect(stub.fetchVideoCalls, 1);

    // Logout / clear cache before user A's prefetch finishes.
    await stub.logout('cache_iso');

    // Now complete the stale in-flight request from user A.
    firstCompleter.complete(const [
      PluginVideoSource(
        quality: '720p',
        label: '720P',
        url: 'https://cdn.example.com/stale_alice.mp4',
        format: 'mp4',
        preferred: true,
      ),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // Next fetch must NOT get stale alice URL.
    final res = await stub.fetchVideoSourcesCached(
      'cache_iso',
      workId: 'w1',
      episodeId: 'e1',
    );
    expect(stub.fetchVideoCalls, 2);
    expect(res.first.url, 'https://cdn.example.com/fresh_2.mp4');

    // Switching account username must isolate cache and trigger a fresh fetch.
    stub.setAccountStatusForTest(
      const PluginAccountStatus(loggedIn: true, username: 'bob', checkedAtMs: 2),
    );
    final resBob = await stub.fetchVideoSourcesCached(
      'cache_iso',
      workId: 'w1',
      episodeId: 'e1',
    );
    expect(stub.fetchVideoCalls, 3);
    expect(resBob.first.url, 'https://cdn.example.com/fresh_3.mp4');
  });

  testWidgets('Issue 4: browse screen resets page cursors and reloads page 1 after account change',
      (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final record = _makePluginRecord(
      key: 'cursor_reset',
      type: 'comic',
      category: 'comic',
      layout: 'grid',
      account: true,
      feeds: [
        {'key': 'all', 'label': '全部', 'layout': 'grid', 'pagination': 'paged'},
      ],
    );
    final stub = _BugfixStubPluginController(
      record: record,
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
    );

    await tester.pumpWidget(
      _wrapApp(
        overrides: [
          hybridControllerProvider.overrideWith((_) => _StubHybridController()),
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        home: const PluginBrowseScreen(pluginKey: 'cursor_reset'),
      ),
    );
    await tester.pumpAndSettle();
    expect(stub.feedCalls.last, (page: 1, cursor: null));

    // Advance to page 2 so _pageCursors[2] == 'cur_1' is populated.
    final nextPageBtn = find.text('下一页');
    await tester.ensureVisible(nextPageBtn);
    await tester.pumpAndSettle();
    await tester.tap(nextPageBtn);
    await tester.pumpAndSettle();
    expect(stub.feedCalls.last, (page: 2, cursor: 'cur_1'));

    // Open account sheet, simulate account change, and close it.
    await tester.tap(find.byIcon(CupertinoIcons.person_crop_circle).first);
    await tester.pumpAndSettle();
    stub.setAccountStatusForTest(
      const PluginAccountStatus(loggedIn: true, username: 'new_user', checkedAtMs: 99),
    );
    await tester.tap(find.byIcon(CupertinoIcons.xmark_circle_fill).last);
    await tester.pumpAndSettle();

    // Must reset to page 1 with null cursor instead of reloading page 2 with stale cursor.
    expect(stub.feedCalls.last, (page: 1, cursor: null));
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('Issue 5: timeline cards use stable keys and ignore stale async like after item change',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: true);
    final pool = PluginRuntimePool();
    addTearDown(pool.disposeAll);
    final record = _makePluginRecord(
      key: 'tl_key_src',
      type: 'mixed',
      category: 'feed',
      layout: 'timeline',
      interaction: true,
    );
    final likeCompleter = Completer<PluginInteractionResult>();
    final stub = _BugfixStubPluginController(
      record: record,
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: PluginRepositoryManager(runtimePool: pool),
    )..onInvokeInteraction = (workId, type, value) => likeCompleter.future;

    final feedPlayer = PluginFeedPlayerController(
      proxyServer: proxy,
      enableNativePlayer: false,
    );
    addTearDown(() async {
      feedPlayer.dispose();
      await proxy.close();
    });

    Widget buildList(List<PluginWorkItem> items) => _wrapApp(
          overrides: [
            hybridControllerProvider.overrideWith((_) => _StubHybridController()),
            pluginControllerProvider.overrideWith((_) => stub),
          ],
          home: CupertinoPageScaffold(
            child: CustomScrollView(
              slivers: [
                PluginTimelineSliver(
                  plugin: record,
                  items: items,
                  playerController: feedPlayer,
                  onOpenDetail: (_) {},
                  onOpenSearchTarget: (_) {},
                ),
              ],
            ),
          ),
        );

    await tester.pumpWidget(buildList(const [
      PluginWorkItem(id: 'postA', title: 'A', content: 'A body', isLiked: false),
    ]));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('timeline_card_tl_key_src::postA')),
      findsOneWidget,
    );

    // Start in-flight like on postA.
    await tester.tap(find.byKey(const ValueKey('timeline_like_postA')));
    await tester.pump();

    // Replace list with postB while postA like is still pending.
    await tester.pumpWidget(buildList(const [
      PluginWorkItem(id: 'postB', title: 'B', content: 'B body', isLiked: false),
    ]));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('timeline_card_tl_key_src::postB')),
      findsOneWidget,
    );

    // Complete postA's like -> postB must remain unliked.
    likeCompleter.complete(const PluginInteractionResult(ok: true, liked: true));
    await tester.pumpAndSettle();
    expect(find.text('已赞'), findsNothing);
    expect(find.text('赞'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });
}
