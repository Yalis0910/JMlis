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
import 'package:jmlis/presentation/plugins/plugin_feed_player_controller.dart';
import 'package:jmlis/presentation/plugins/plugin_lightbox_viewer.dart';
import 'package:jmlis/presentation/plugins/plugin_short_video_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubHybridController extends HybridController {
  _StubHybridController({CoverPrivacyMode privacy = CoverPrivacyMode.blur}) {
    state = HybridState(
      settings: HybridSettings(coverPrivacyMode: privacy),
      activeMode: ActiveMode.directJm,
    );
  }

  @override
  Future<void> refreshOfflineState({bool normalizeInterruptedTasks = false}) async {}
}

class _ShortVideoStubController extends PluginController {
  final InstalledPluginRecord record;
  final List<String> resolvedWorkIds = [];
  final Directory tempDir;

  _ShortVideoStubController({
    required this.record,
    required this.tempDir,
    required super.runtimePool,
    required super.repoManager,
  }) : super.forTesting(
          initialState: PluginState(
            initialized: true,
            plugins: [record],
          ),
        );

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
    resolvedWorkIds.add(workId);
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
}

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jmlis_short_video_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('PluginFeedPlayerController revokes previous proxy token on slot switch and stop', () async {
    final proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: true);
    final record = InstalledPluginRecord(
      key: 'short_demo',
      version: '1.0.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'abc',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest.fromJson({
        'apiVersion': 1,
        'key': 'short_demo',
        'name': 'ShortDemo',
        'version': '1.0.0',
        'minAppVersion': '3.0.0',
        'type': 'video',
        'category': 'shortvideo',
        'domains': ['example.com'],
        'capabilities': {'feed': true, 'videos': true},
      }),
    );
    final pool = PluginRuntimePool();
    final repoMgr = PluginRepositoryManager(runtimePool: pool);
    final stub = _ShortVideoStubController(
      record: record,
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: repoMgr,
    );
    final feedPlayer = PluginFeedPlayerController(
      proxyServer: proxy,
      enableNativePlayer: false,
    );

    await feedPlayer.activate(
      slotId: 'slot-1',
      controller: stub,
      plugin: record,
      workId: 'w1',
      episodeId: 'w1',
    );
    final token1 = feedPlayer.activeProxyToken;
    expect(token1, isNotNull);
    expect(feedPlayer.isSlotActive('slot-1'), isTrue);
    expect(feedPlayer.playing, isTrue);

    await feedPlayer.activate(
      slotId: 'slot-2',
      controller: stub,
      plugin: record,
      workId: 'w2',
      episodeId: 'w2',
    );
    final token2 = feedPlayer.activeProxyToken;
    expect(token2, isNotNull);
    expect(token2, isNot(token1));
    expect(feedPlayer.isSlotActive('slot-2'), isTrue);

    await feedPlayer.stop();
    expect(feedPlayer.activeProxyToken, isNull);
    expect(feedPlayer.activeSlotId, isNull);

    feedPlayer.dispose();
    await proxy.close();
  });

  testWidgets('PluginShortVideoFeedView enforces CoverPrivacyMode.blur guard until user taps reveal',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'hybrid_cover_privacy': CoverPrivacyMode.blur.index,
    });
    final proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: true);
    final record = InstalledPluginRecord(
      key: 'short_priv',
      version: '1.0.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'abc',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest.fromJson({
        'apiVersion': 1,
        'key': 'short_priv',
        'name': 'ShortPriv',
        'version': '1.0.0',
        'minAppVersion': '3.0.0',
        'type': 'video',
        'category': 'shortvideo',
        'domains': ['example.com'],
        'capabilities': {'feed': true, 'videos': true},
      }),
    );
    final pool = PluginRuntimePool();
    final repoMgr = PluginRepositoryManager(runtimePool: pool);
    final stub = _ShortVideoStubController(
      record: record,
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: repoMgr,
    );
    final feedPlayer = PluginFeedPlayerController(
      proxyServer: proxy,
      enableNativePlayer: false,
    );
    var gridToggled = false;
    var filterTapped = false;

    final hybridStub = _StubHybridController(privacy: CoverPrivacyMode.blur);
    final container = ProviderContainer(
      overrides: [
        hybridControllerProvider.overrideWith((_) => hybridStub),
        pluginControllerProvider.overrideWith((_) => stub),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: CupertinoApp(
          localizationsDelegates: const [
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: PluginShortVideoFeedView(
            plugin: record,
            items: const [
              PluginWorkItem(id: 'v1', title: '短视频 1', mediaType: PluginMediaType.video),
              PluginWorkItem(id: 'v2', title: '短视频 2', mediaType: PluginMediaType.video),
            ],
            hasFilters: true,
            onOpenFilter: () => filterTapped = true,
            onSwitchToGrid: () => gridToggled = true,
            externalPlayerController: feedPlayer,
            enableNativePlayer: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Privacy guard blocks auto-play initially
    expect(find.text('预览当前视频'), findsOneWidget);
    expect(feedPlayer.activeSlotId, isNull);

    // Tapping reveal activates playback for v1 (uses real loopback HttpServer inside runAsync)
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('short_video_privacy_reveal_0')));
      await Future<void>.delayed(const Duration(milliseconds: 120));
    });
    await tester.pump();
    expect(feedPlayer.playing, isTrue);
    expect(stub.resolvedWorkIds, contains('v1'));

    // Floating filter & grid buttons work cleanly
    await tester.tap(find.byKey(const ValueKey('short_video_filter_btn')));
    expect(filterTapped, isTrue);
    await tester.tap(find.byKey(const ValueKey('short_video_grid_toggle_btn')));
    expect(gridToggled, isTrue);

    await tester.runAsync(() async {
      feedPlayer.dispose();
      await proxy.close();
    });
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('PluginLightboxViewer displays index indicator and supports navigation and detail trigger',
      (tester) async {
    final record = InstalledPluginRecord(
      key: 'demo',
      version: '1.0.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'abc',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest.fromJson({
        'apiVersion': 1,
        'key': 'demo',
        'name': 'Demo',
        'version': '1.0.0',
        'minAppVersion': '3.0.0',
        'type': 'comic',
        'domains': ['example.com'],
      }),
    );
    final pool = PluginRuntimePool();
    final repoMgr = PluginRepositoryManager(runtimePool: pool);
    final stub = _ShortVideoStubController(
      record: record,
      tempDir: tempDir,
      runtimePool: pool,
      repoManager: repoMgr,
    );
    var detailOpened = false;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        child: CupertinoApp(
          localizationsDelegates: const [
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: PluginLightboxViewer(
            pluginKey: 'demo',
            items: [
              PluginLightboxItem(
                url: 'https://cdn.example.com/1.jpg',
                title: '图片一',
                onOpenDetail: () => detailOpened = true,
              ),
              const PluginLightboxItem(
                url: 'https://cdn.example.com/2.jpg',
                title: '图片二',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text('图片一'), findsOneWidget);

    await tester.tap(find.byIcon(CupertinoIcons.chevron_right));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.text('图片二'), findsOneWidget);

    await tester.tap(find.byIcon(CupertinoIcons.chevron_left));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('plugin_lightbox_detail_btn')));
    await tester.pumpAndSettle();
    expect(detailOpened, isTrue);
  });
}
