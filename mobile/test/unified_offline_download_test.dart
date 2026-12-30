import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/storage/offline_storage_helper.dart';
import 'package:jmlis/data/models/comic_models.dart';
import 'package:jmlis/data/repositories/hybrid_controller.dart';
import 'package:jmlis/data/repositories/offline_plugin_delegate.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/providers/plugin_controller.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/plugin_host_bridge.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/plugins/security/plugin_secure_storage.dart';
import 'package:jmlis/presentation/library/library_screen.dart';
import 'package:jmlis/presentation/novel/offline_novel_reader_adapter.dart';
import 'package:jmlis/presentation/plugins/plugin_detail_screen.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _deleteTempDirSafely(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      return;
    } on FileSystemException {
      if (attempt == 4) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

class _StubHybridController extends HybridController {
  final List<OfflineAlbumGroup> initialOfflineAlbums;

  _StubHybridController({this.initialOfflineAlbums = const []}) {
    state = HybridState(
      settings: const HybridSettings(),
      activeMode: ActiveMode.directJm,
      offlineReady: true,
      offlineAlbums: initialOfflineAlbums,
    );
  }

  @override
  Future<void> refreshOfflineState({bool normalizeInterruptedTasks = false}) async {
    state = state.copyWith(offlineReady: true, offlineAlbums: initialOfflineAlbums);
  }
}

class _StubPluginController extends PluginController {
  final InstalledPluginRecord plugin;
  final Future<PluginWorkDetail> Function(String workId)? onFetchDetail;
  final Future<List<PluginVideoSource>> Function(String workId, String episodeId)?
      onFetchVideos;

  _StubPluginController._({
    required this.plugin,
    required super.runtimePool,
    this.onFetchDetail,
    this.onFetchVideos,
  }) : super.forTesting(
          repoManager: PluginRepositoryManager(runtimePool: runtimePool),
          initialState: PluginState(initialized: true, plugins: [plugin]),
        );

  factory _StubPluginController({
    required InstalledPluginRecord plugin,
    Future<PluginWorkDetail> Function(String workId)? onFetchDetail,
    Future<List<PluginVideoSource>> Function(String workId, String episodeId)?
        onFetchVideos,
  }) {
    return _StubPluginController._(
      plugin: plugin,
      runtimePool: PluginRuntimePool(),
      onFetchDetail: onFetchDetail,
      onFetchVideos: onFetchVideos,
    );
  }

  @override
  InstalledPluginRecord? pluginByKey(String key) => key == plugin.key ? plugin : null;

  @override
  Future<PluginWorkDetail> fetchDetail(
    String pluginKey,
    String workId, {
    CancelToken? cancelToken,
  }) {
    if (onFetchDetail != null) return onFetchDetail!(workId);
    return Future.value(PluginWorkDetail(id: workId, title: '测试作品'));
  }

  @override
  File? peekCachedCoverSync({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
  }) =>
      null;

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
  }) {
    if (onFetchVideos != null) return onFetchVideos!(workId, episodeId);
    return Future.value(const []);
  }
}

InstalledPluginRecord _makePlugin({
  required String key,
  required PluginMediaType type,
  bool videos = false,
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
      name: 'Demo',
      version: '1.0.0',
      minAppVersion: '3.0.0',
      type: type,
      capabilities: PluginCapabilities(
        detail: true,
        videos: videos,
      ),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Unified offline models & ID helpers', () {
    test('defaults legacy JSON to comic and roundtrips novel/video metadata', () {
      final legacyAlbum = OfflineAlbumMeta.fromJson({
        'album_id': '12345',
        'title': '老漫画',
      });
      expect(legacyAlbum.mediaType, OfflineMediaType.comic);
      expect(legacyAlbum.pluginKey, '');

      final videoTask = OfflineDownloadTask.fromJson(
        const OfflineDownloadTask(
          taskId: 't1',
          albumId: 'plg_hanime1_100',
          photoId: 'plg_hanime1_hash',
          albumTitle: '测试视频',
          chapterTitle: '正片',
          mediaType: OfflineMediaType.video,
          pluginKey: 'hanime1',
          pluginWorkId: '100',
          pluginChapterId: '100',
          preferredQuality: '720',
          durationText: '09:52',
          completedBytes: 500,
          totalBytes: 1000,
        ).toJson(),
      );
      expect(videoTask.mediaType, OfflineMediaType.video);
      expect(videoTask.progress, closeTo(0.5, 0.001));
      expect(videoTask.progressPercent, 50);
      expect(videoTask.preferredQuality, '720');
      expect(videoTask.durationText, '09:52');

      final novelGroup = buildOfflineAlbumGroups(
        chapters: const [
          OfflineChapterMeta(
            albumId: 'plg_book18_abc',
            albumTitle: '离线小说',
            photoId: 'plg_book18_n_abc',
            chapterTitle: '共 12 章',
            pageCount: 12,
            cachedAt: 10,
            mediaType: OfflineMediaType.novel,
            contentFileName: 'manifest.json',
            fileSizeBytes: 4096,
          ),
        ],
        albumMetas: const {
          'plg_book18_abc': OfflineAlbumMeta(
            albumId: 'plg_book18_abc',
            title: '离线小说',
            mediaType: OfflineMediaType.novel,
            pluginKey: 'book18',
            pluginWorkId: 'chapters/foo',
          ),
        },
        tasks: const [],
        validFolderIds: const {},
      ).single;
      expect(novelGroup.mediaType, OfflineMediaType.novel);
      expect(novelGroup.badgeText, '小说 · 12章');
      expect(novelGroup.totalBytes, 4096);
      expect(novelGroup.isJmSource, isFalse);

      final videoGroup = buildOfflineAlbumGroups(
        chapters: const [
          OfflineChapterMeta(
            albumId: 'plg_hanime1_99',
            albumTitle: '离线视频',
            photoId: 'plg_hanime1_dir',
            chapterTitle: '全集',
            pageCount: 1,
            cachedAt: 20,
            mediaType: OfflineMediaType.video,
            contentFileName: 'video.mp4',
            fileSizeBytes: 1024 * 1024,
            qualityLabel: '1080P',
            durationText: '10:16',
          ),
        ],
        albumMetas: const {
          'plg_hanime1_99': OfflineAlbumMeta(
            albumId: 'plg_hanime1_99',
            title: '离线视频',
            mediaType: OfflineMediaType.video,
            pluginKey: 'hanime1',
            pluginWorkId: '99',
            durationText: '10:16',
          ),
        },
        tasks: const [],
        validFolderIds: const {},
      ).single;
      expect(videoGroup.mediaType, OfflineMediaType.video);
      expect(videoGroup.badgeText, '视频 · 1080P');
      expect(videoGroup.durationText, '10:16');
    });

    test('produces safe deterministic IDs for slash/colon workIds', () {
      final a1 = pluginOfflineAlbumId('book18', 'chapters/test:1');
      final a2 = pluginOfflineAlbumId('book18', 'chapters/test:1');
      expect(a1, a2);
      expect(a1.contains('/'), isFalse);
      expect(a1.contains(':'), isFalse);
      expect(a1.startsWith('plg_book18_'), isTrue);
      expect(jmOfflineNovelAlbumId('456'), 'jm_novel_456');
      expect(pluginOfflineAlbumId('foo', 'bar_1'), isNot(pluginOfflineAlbumId('foo_bar', '1')));
      expect(pluginOfflineAlbumId('site', 'Abc'), isNot(pluginOfflineAlbumId('site', 'abc')));
    });

    test('rejects truncated downloadFileStream responses instead of completing partial MP4', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        req.response.headers.set(HttpHeaders.contentLengthHeader, '100');
        final socket = await req.response.detachSocket(writeHeaders: true);
        socket.add([1, 2, 3, 4, 5]);
        await socket.flush();
        await socket.close();
      });
      final tmp = await Directory.systemTemp.createTemp('jmlis_trunc_');
      addTearDown(() => tmp.delete(recursive: true));
      final bridge = PluginHostBridge(
        pluginKey: 'demo',
        allowedDomains: const ['example.com'],
        storeDir: Directory('${tmp.path}/store'),
        secureStorage: InMemoryPluginSecureStorage(),
      );
      await expectLater(
        () => bridge.downloadFileStream(
          url: 'http://127.0.0.1:${server.port}/video.mp4',
          partFile: File('${tmp.path}/video.mp4.part'),
          allowLocalUpstreamForTesting: true,
        ),
        throwsA(isA<PluginException>().having((e) => e.code, 'code', PluginErrorCode.network)),
      );
    });

    test('OfflineNovelReaderAdapter persists scrollRatio and handleLanListLibrary excludes novel/video', () async {
      final recorder = _HistoryRecordingHybridController();
      final adapter = OfflineNovelReaderAdapter(
        controller: recorder,
        albumId: 'plg_book18_1',
        novelDirId: 'plg_book18_n_1',
        title: 'Test Novel',
        coverUrl: '',
        author: 'Author',
      );
      adapter.onReadingProgress(
        chapterId: 'ch1',
        chapterIndex: 0,
        totalChapters: 3,
        scrollRatio: 0.42,
      );
      await Future<void>.delayed(Duration.zero);
      expect(recorder.lastHistory?.scrollRatio, closeTo(0.42, 0.001));

      final lanList = await recorder.handleLanListLibrary();
      expect(lanList, isEmpty);
    });
  });

  group('OfflineNovelStore & unified storage migration', () {
    test('writes/reads chapters, exports TXT, and migrates comic+novel+video dirs', () async {
      final tempRoot = await Directory.systemTemp.createTemp('jmlis_unified_off_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });

      final srcRoot = Directory('${tempRoot.path}${Platform.pathSeparator}src');
      final dstRoot = Directory('${tempRoot.path}${Platform.pathSeparator}dst');
      await srcRoot.create(recursive: true);

      // Comic dir
      final comicDir = Directory('${srcRoot.path}${Platform.pathSeparator}c1');
      await comicDir.create(recursive: true);
      await File('${comicDir.path}${Platform.pathSeparator}1.jpg').writeAsBytes([0xFF, 0xD8, 0xFF, 0x00]);

      // Novel dir
      final novelDir = Directory('${srcRoot.path}${Platform.pathSeparator}plg_book18_n_1');
      final ch1 = await OfflineNovelStore.writeChapterAtomic(
        novelDir,
        index: 1,
        chapterId: '101',
        title: '第一章 相遇',
        paragraphs: ['第一段正文', '第二段正文'],
      );
      await OfflineNovelStore.writeManifestAtomic(
        novelDir,
        OfflineNovelManifest(
          albumId: 'plg_book18_1',
          title: '测试长篇小说',
          author: '匿名作者',
          updatedAt: 100,
          chapters: [ch1],
        ),
      );
      final readBack = await OfflineNovelStore.readChapter(novelDir, ch1.fileName, novelId: '1');
      expect(readBack.title, '第一章 相遇');
      expect(readBack.paragraphs, ['第一段正文', '第二段正文']);

      final txtPath = '${tempRoot.path}${Platform.pathSeparator}export.txt';
      OfflineNovelStore.exportToTxtSync(novelDir.path, txtPath);
      final exportedTxt = await File(txtPath).readAsString();
      expect(exportedTxt, contains('测试长篇小说'));
      expect(exportedTxt, contains('第一章 相遇'));
      expect(exportedTxt, contains('第一段正文'));

      // Video dir
      final videoDir = Directory('${srcRoot.path}${Platform.pathSeparator}plg_hanime1_v_1');
      await videoDir.create(recursive: true);
      await File('${videoDir.path}${Platform.pathSeparator}video.mp4').writeAsBytes(List<int>.filled(64, 7));

      // Write metadata index
      await File('${srcRoot.path}${Platform.pathSeparator}index.json').writeAsString(
        jsonEncode({
          'c1': const OfflineChapterMeta(
            albumId: 'c1',
            albumTitle: '漫画',
            photoId: 'c1',
            chapterTitle: '第1话',
            pageCount: 1,
            cachedAt: 1,
          ).toJson(),
          'plg_book18_n_1': const OfflineChapterMeta(
            albumId: 'plg_book18_1',
            albumTitle: '测试长篇小说',
            photoId: 'plg_book18_n_1',
            chapterTitle: '共 1 章',
            pageCount: 1,
            cachedAt: 2,
            mediaType: OfflineMediaType.novel,
            contentFileName: 'manifest.json',
          ).toJson(),
          'plg_hanime1_v_1': const OfflineChapterMeta(
            albumId: 'plg_hanime1_1',
            albumTitle: '视频',
            photoId: 'plg_hanime1_v_1',
            chapterTitle: '正片',
            pageCount: 1,
            cachedAt: 3,
            mediaType: OfflineMediaType.video,
            contentFileName: 'video.mp4',
            fileSizeBytes: 64,
          ).toJson(),
        }),
      );

      expect(await hasOfflineStorageContent(srcRoot), isTrue);
      final totalBytes = await computeOfflineStorageBytes(srcRoot);
      expect(totalBytes, greaterThan(64));

      final migrated = migrateOfflineStorageSync(
        OfflineMigrationArgs(sourceRoot: srcRoot.path, targetRoot: dstRoot.path),
      );
      expect(migrated.movedFiles, greaterThanOrEqualTo(5));
      expect(await File('${dstRoot.path}${Platform.pathSeparator}c1${Platform.pathSeparator}1.jpg').exists(), isTrue);
      expect(await File('${dstRoot.path}${Platform.pathSeparator}plg_book18_n_1${Platform.pathSeparator}manifest.json').exists(), isTrue);
      expect(await File('${dstRoot.path}${Platform.pathSeparator}plg_hanime1_v_1${Platform.pathSeparator}video.mp4').exists(), isTrue);
    });
  });

  group('PluginHostBridge.downloadFileStream', () {
    test('supports 200 full download, 206 Range resume, 416 reset, HTML rejection, and cancel', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final payload = List<int>.generate(2048, (i) => i % 251);
      final seenRanges = <String>[];

      server.listen((req) async {
        final path = req.uri.path;
        if (path == '/html') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.html;
          req.response.write('<html>Just a moment</html>');
          await req.response.close();
          return;
        }
        if (path == '/range416') {
          final range = req.headers.value(HttpHeaders.rangeHeader);
          if (range != null) {
            req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            await req.response.close();
            return;
          }
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType('video', 'mp4');
          req.response.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
          return;
        }
        if (path == '/slow') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType('video', 'mp4');
          req.response.contentLength = 100000;
          for (var i = 0; i < 50; i++) {
            try {
              req.response.add(List<int>.filled(2000, 1));
              await req.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 50));
            } catch (_) {
              break;
            }
          }
          await req.response.close().catchError((_) {});
          return;
        }
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range != null) {
          seenRanges.add(range);
          final start = int.parse(range.replaceFirst('bytes=', '').split('-').first);
          final slice = payload.sublist(start);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.contentType = ContentType('video', 'mp4');
          req.response.headers.set('content-range', 'bytes $start-${payload.length - 1}/${payload.length}');
          req.response.contentLength = slice.length;
          req.response.add(slice);
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType('video', 'mp4');
        req.response.contentLength = payload.length;
        req.response.add(payload);
        await req.response.close();
      });

      final tempDir = await Directory.systemTemp.createTemp('jmlis_stream_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final bridge = PluginHostBridge(
        pluginKey: 'stream_test',
        allowedDomains: const ['example.com'],
        storeDir: tempDir,
        secureStorage: InMemoryPluginSecureStorage(),
      );
      final base = 'http://127.0.0.1:${server.port}';

      // 200 full download
      final f1 = File('${tempDir.path}${Platform.pathSeparator}full.mp4.part');
      final r1 = await bridge.downloadFileStream(
        url: '$base/video.mp4',
        partFile: f1,
        allowLocalUpstreamForTesting: true,
      );
      expect(r1.totalBytes, payload.length);
      expect(await f1.readAsBytes(), payload);

      // 206 partial resume
      final f2 = File('${tempDir.path}${Platform.pathSeparator}resume.mp4.part');
      await f2.writeAsBytes(payload.sublist(0, 512));
      final r2 = await bridge.downloadFileStream(
        url: '$base/video.mp4',
        partFile: f2,
        allowLocalUpstreamForTesting: true,
      );
      expect(seenRanges, ['bytes=512-']);
      expect(r2.totalBytes, payload.length);
      expect(await f2.readAsBytes(), payload);

      // 416 resets and succeeds
      final f3 = File('${tempDir.path}${Platform.pathSeparator}reset.mp4.part');
      await f3.writeAsBytes(List<int>.filled(9999, 1));
      final r3 = await bridge.downloadFileStream(
        url: '$base/range416',
        partFile: f3,
        allowLocalUpstreamForTesting: true,
      );
      expect(r3.totalBytes, payload.length);
      expect(await f3.readAsBytes(), payload);

      // HTML rejected
      final f4 = File('${tempDir.path}${Platform.pathSeparator}html.mp4.part');
      await expectLater(
        bridge.downloadFileStream(
          url: '$base/html',
          partFile: f4,
          allowLocalUpstreamForTesting: true,
        ),
        throwsA(isA<PluginException>()),
      );

      // CancelToken aborts promptly
      final f5 = File('${tempDir.path}${Platform.pathSeparator}cancel.mp4.part');
      final cancel = CancelToken();
      Future<void>.delayed(const Duration(milliseconds: 120), () => cancel.cancel('stop'));
      await expectLater(
        bridge.downloadFileStream(
          url: '$base/slow',
          partFile: f5,
          cancelToken: cancel,
          allowLocalUpstreamForTesting: true,
        ),
        throwsA(isA<PluginException>()),
      );
    });
  });

  group('Unified shelf & detail download UI', () {
    testWidgets('PluginDetailScreen shows download status and rejects HLS-only video', (tester) async {
      final storageId = pluginOfflineAlbumId('vid_demo', 'v1');
      final pluginCtrl = _StubPluginController(
        plugin: _makePlugin(key: 'vid_demo', type: PluginMediaType.video, videos: true),
        onFetchDetail: (id) async => PluginWorkDetail(id: id, title: 'HLS视频'),
        onFetchVideos: (_, __) async => const [
          PluginVideoSource(
            quality: '1080',
            label: '1080P',
            url: 'https://cdn.example.com/playlist.m3u8',
            format: 'hls',
          ),
        ],
      );
      final hybridCtrl = _StubHybridController();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hybridControllerProvider.overrideWith((_) => hybridCtrl),
            pluginControllerProvider.overrideWith((_) => pluginCtrl),
          ],
          child: CupertinoApp(
            localizationsDelegates: const [
              GlobalCupertinoLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              DefaultCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [
              Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
            ],
            theme: CupertinoThemeData(textTheme: LiquidTokens.buildTextTheme(dark: false)),
            home: const PluginDetailScreen(pluginKey: 'vid_demo', workId: 'v1'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('下载'), findsOneWidget);
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
      expect(find.text('暂不支持离线下载'), findsOneWidget);
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();

      // Simulate active download progress reflection
      hybridCtrl.state = hybridCtrl.state.copyWith(
        offlineAlbums: [
          OfflineAlbumGroup(
            albumId: storageId,
            title: 'HLS视频',
            mediaType: OfflineMediaType.video,
            pluginKey: 'vid_demo',
            pluginWorkId: 'v1',
            tasks: [
              OfflineDownloadTask(
                taskId: 't1',
                albumId: storageId,
                photoId: 'd1',
                albumTitle: 'HLS视频',
                chapterTitle: '正片',
                mediaType: OfflineMediaType.video,
                status: OfflineTaskStatus.running,
                completedBytes: 62,
                totalBytes: 100,
              ),
            ],
          ),
        ],
      );
      await tester.pumpAndSettle();
      expect(find.text('下载 62%'), findsOneWidget);
    });

    testWidgets('LibraryScreen shows unified 已下载 with comic/novel/video filters and landscape video grid', (tester) async {
      final groups = const [
        OfflineAlbumGroup(
          albumId: '100',
          title: '离线漫画A',
          mediaType: OfflineMediaType.comic,
          chapters: [
            OfflineChapterMeta(
              albumId: '100',
              albumTitle: '离线漫画A',
              photoId: 'p1',
              chapterTitle: '第1话',
              pageCount: 20,
              cachedAt: 3,
            ),
          ],
          updatedAt: 3,
        ),
        OfflineAlbumGroup(
          albumId: 'plg_book18_200',
          title: '离线小说B',
          mediaType: OfflineMediaType.novel,
          pluginKey: 'book18',
          pluginWorkId: '200',
          chapters: [
            OfflineChapterMeta(
              albumId: 'plg_book18_200',
              albumTitle: '离线小说B',
              photoId: 'plg_book18_n_200',
              chapterTitle: '共 10 章',
              pageCount: 10,
              cachedAt: 2,
              mediaType: OfflineMediaType.novel,
              contentFileName: 'manifest.json',
            ),
          ],
          updatedAt: 2,
        ),
        OfflineAlbumGroup(
          albumId: 'plg_hanime1_300',
          title: '离线视频C',
          mediaType: OfflineMediaType.video,
          pluginKey: 'hanime1',
          pluginWorkId: '300',
          qualityLabel: '1080P',
          durationText: '10:16',
          chapters: [
            OfflineChapterMeta(
              albumId: 'plg_hanime1_300',
              albumTitle: '离线视频C',
              photoId: 'plg_hanime1_v_300',
              chapterTitle: '正片',
              pageCount: 1,
              cachedAt: 1,
              mediaType: OfflineMediaType.video,
              contentFileName: 'video.mp4',
              fileSizeBytes: 5 * 1024 * 1024,
              qualityLabel: '1080P',
              durationText: '10:16',
            ),
          ],
          updatedAt: 1,
        ),
      ];

      final hybridCtrl = _StubHybridController(initialOfflineAlbums: groups);
      final pluginCtrl = _StubPluginController(
        plugin: _makePlugin(key: 'hanime1', type: PluginMediaType.video, videos: true),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hybridControllerProvider.overrideWith((_) => hybridCtrl),
            pluginControllerProvider.overrideWith((_) => pluginCtrl),
          ],
          child: CupertinoApp(
            localizationsDelegates: const [
              GlobalCupertinoLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              DefaultCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [
              Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
            ],
            theme: CupertinoThemeData(textTheme: LiquidTokens.buildTextTheme(dark: false)),
            home: const LibraryScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to 本地书单 -> 已下载 (3)
      await tester.tap(find.text('本地书单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('已下载 (3)'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('离线漫画A'), findsOneWidget);
      expect(find.text('离线小说B'), findsOneWidget);
      expect(find.text('离线视频C'), findsOneWidget);
      expect(find.text('10:16'), findsOneWidget);

      // Filter by 视频 -> switches to landscape grid
      await tester.tap(find.text('视频'));
      await tester.pumpAndSettle();
      expect(find.text('离线漫画A'), findsNothing);
      expect(find.text('离线小说B'), findsNothing);
      expect(find.text('离线视频C'), findsOneWidget);
      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      final delegate = grid.gridDelegate as SliverGridDelegateWithMaxCrossAxisExtent;
      expect(delegate.childAspectRatio, closeTo(1.08, 0.01));

      // Filter by 小说
      await tester.tap(find.text('小说'));
      await tester.pumpAndSettle();
      expect(find.text('离线小说B'), findsOneWidget);
      expect(find.text('离线视频C'), findsNothing);
    });
  });

  group('HybridController unified offline queue', () {
    test('downloads comic, novel, and video through one queue, moves folder, and deletes cleanly', () async {
      final tempDir = await Directory.systemTemp.createTemp('jmlis_queue_');
      addTearDown(() => _deleteTempDirSafely(tempDir));
      SharedPreferences.setMockInitialValues({
        'hybrid_offline_download_dir': tempDir.path,
        'hybrid_pref': ConnectionPreference.directOnly.index,
      });

      final ctrl = HybridController();
      addTearDown(ctrl.dispose);
      ctrl.attachPluginDownloadDelegate(_MockOfflinePluginDelegate());

      // Wait briefly for initial _init() to read SharedPreferences.
      for (var i = 0; i < 40; i++) {
        if (ctrl.state.settings.offlineDownloadDir == tempDir.path) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      final folder = await ctrl.createOfflineFolder('统一收藏夹');
      await ctrl.enqueuePluginComicOffline(
        pluginKey: 'wnacg',
        workId: '11',
        title: '队列漫画',
        author: 'A',
        coverUrl: '',
        chapters: const [(id: 'c1', title: '第1话', index: 1)],
      );
      await ctrl.enqueuePluginNovelOffline(
        pluginKey: 'book18',
        workId: '22',
        title: '队列小说',
        author: 'B',
        coverUrl: '',
        chapters: const [
          OfflineNovelChapterSpec(chapterId: 'n1', title: '第一章'),
          OfflineNovelChapterSpec(chapterId: 'n2', title: '第二章'),
        ],
      );
      await ctrl.enqueuePluginVideoOffline(
        pluginKey: 'hanime1',
        workId: '33',
        title: '队列视频',
        author: 'C',
        coverUrl: '',
        episodeId: '33',
        episodeTitle: '正片',
        preferredQuality: '720',
      );

      for (var i = 0; i < 80; i++) {
        final groups = ctrl.state.offlineAlbums;
        if (groups.length == 3 &&
            groups.every((g) => g.chapters.isNotEmpty && !g.hasActiveDownload) &&
            !ctrl.hasActiveOfflineDownloads) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }

      final groups = ctrl.state.offlineAlbums;
      expect(groups.length, 3);
      expect(groups.map((g) => g.mediaType).toSet(), {
        OfflineMediaType.comic,
        OfflineMediaType.novel,
        OfflineMediaType.video,
      });

      final videoGroup = groups.firstWhere((g) => g.mediaType == OfflineMediaType.video);
      await ctrl.moveOfflineAlbumToFolder(videoGroup.albumId, folder.folderId);
      final moved = ctrl.state.offlineAlbums.firstWhere((g) => g.albumId == videoGroup.albumId);
      expect(moved.folderId, folder.folderId);

      await ctrl.deleteOfflineAlbum(videoGroup.albumId);
      expect(ctrl.state.offlineAlbums.length, 2);
      expect(ctrl.state.offlineAlbums.any((g) => g.albumId == videoGroup.albumId), isFalse);
    });

    test('comic download materializes page 1 as cover when remote cover fetch returns empty', () async {
      final tempDir = await Directory.systemTemp.createTemp('jmlis_comic_cover_');
      addTearDown(() => _deleteTempDirSafely(tempDir));
      SharedPreferences.setMockInitialValues({
        'hybrid_offline_download_dir': tempDir.path,
        'hybrid_pref': ConnectionPreference.directOnly.index,
      });

      final ctrl = HybridController();
      addTearDown(ctrl.dispose);
      ctrl.attachPluginDownloadDelegate(_MockOfflinePluginDelegate());

      for (var i = 0; i < 40; i++) {
        if (ctrl.state.settings.offlineDownloadDir == tempDir.path) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      await ctrl.enqueuePluginComicOffline(
        pluginKey: 'wnacg',
        workId: '101',
        title: '无远程封面漫画',
        author: 'A',
        coverUrl: 'https://img.example.com/broken.jpg',
        chapters: const [(id: '101', title: '单话', index: 1)],
      );

      for (var i = 0; i < 80; i++) {
        final groups = ctrl.state.offlineAlbums;
        if (groups.isNotEmpty &&
            groups.first.chapters.isNotEmpty &&
            !groups.first.hasActiveDownload &&
            groups.first.localCoverPath.isNotEmpty &&
            !ctrl.hasActiveOfflineDownloads) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }

      final group = ctrl.state.offlineAlbums.single;
      final expectedAlbumId = pluginOfflineAlbumId('wnacg', '101');
      expect(group.albumId, expectedAlbumId);
      expect(group.localCoverPath, isNotEmpty);
      expect(group.localCoverPath.contains('covers${Platform.pathSeparator}$expectedAlbumId'), isTrue);
      expect(await File(group.localCoverPath).exists(), isTrue);

      final albumsJson = jsonDecode(
        await File('${tempDir.path}${Platform.pathSeparator}albums.json').readAsString(),
      ) as Map<String, dynamic>;
      expect((albumsJson[expectedAlbumId] as Map)['local_cover_path'], group.localCoverPath);
    });

    test('refreshOfflineState recovers local cover from page 1 for pre-existing comic', () async {
      final tempDir = await Directory.systemTemp.createTemp('jmlis_recover_cover_');
      addTearDown(() => _deleteTempDirSafely(tempDir));
      final albumId = pluginOfflineAlbumId('wnacg', '202');
      final chapterDirId = pluginOfflineChapterDirId('wnacg', '202', '202');
      final chapterDir = Directory('${tempDir.path}${Platform.pathSeparator}$chapterDirId');
      await chapterDir.create(recursive: true);
      await File('${chapterDir.path}${Platform.pathSeparator}1.jpg')
          .writeAsBytes([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);

      await File('${tempDir.path}${Platform.pathSeparator}albums.json').writeAsString(
        jsonEncode({
          albumId: {
            'album_id': albumId,
            'title': '已下载无封面',
            'author': '',
            'cover_url': 'https://img.example.com/404.jpg',
            'local_cover_path': '',
            'folder_id': '',
            'from_jmlis': false,
            'updated_at': 100,
            'plugin_key': 'wnacg',
            'plugin_work_id': '202',
          },
        }),
      );
      await File('${tempDir.path}${Platform.pathSeparator}index.json').writeAsString(
        jsonEncode({
          chapterDirId: {
            'album_id': albumId,
            'album_title': '已下载无封面',
            'photo_id': chapterDirId,
            'chapter_title': '单话',
            'chapter_index': 1,
            'author': '',
            'cover_url': 'https://img.example.com/404.jpg',
            'local_cover_path': '',
            'folder_id': '',
            'page_count': 1,
            'cached_at': 100,
          },
        }),
      );

      SharedPreferences.setMockInitialValues({
        'hybrid_offline_download_dir': tempDir.path,
        'hybrid_pref': ConnectionPreference.directOnly.index,
      });
      final ctrl = HybridController();
      addTearDown(ctrl.dispose);

      for (var i = 0; i < 40; i++) {
        if (ctrl.state.settings.offlineDownloadDir == tempDir.path && ctrl.state.offlineReady) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      await ctrl.refreshOfflineState();
      final group = ctrl.state.offlineAlbums.singleWhere((g) => g.albumId == albumId);
      expect(group.localCoverPath, isNotEmpty);
      expect(await File(group.localCoverPath).exists(), isTrue);

      final albumsJson = jsonDecode(
        await File('${tempDir.path}${Platform.pathSeparator}albums.json').readAsString(),
      ) as Map<String, dynamic>;
      expect((albumsJson[albumId] as Map)['local_cover_path'], group.localCoverPath);
    });

    test('video and novel downloads forward fallbackUrls and retry cover on completion', () async {
      final tempDir = await Directory.systemTemp.createTemp('jmlis_cover_retry_');
      addTearDown(() => _deleteTempDirSafely(tempDir));
      SharedPreferences.setMockInitialValues({
        'hybrid_offline_download_dir': tempDir.path,
        'hybrid_pref': ConnectionPreference.directOnly.index,
      });

      final delegate = _RetryingCoverDelegate();
      final ctrl = HybridController();
      addTearDown(ctrl.dispose);
      ctrl.attachPluginDownloadDelegate(delegate);

      for (var i = 0; i < 40; i++) {
        if (ctrl.state.settings.offlineDownloadDir == tempDir.path) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      await ctrl.enqueuePluginVideoOffline(
        pluginKey: 'hanime1',
        workId: '501',
        title: '视频重试封面',
        author: 'V',
        coverUrl: 'https://primary.example.com/v.jpg',
        coverFallbackUrls: const ['https://fallback.example.com/v.jpg'],
        episodeId: '501',
        episodeTitle: '正片',
        preferredQuality: '720',
      );
      await ctrl.enqueuePluginNovelOffline(
        pluginKey: 'book18',
        workId: '502',
        title: '小说重试封面',
        author: 'N',
        coverUrl: 'https://primary.example.com/n.jpg',
        coverFallbackUrls: const ['https://fallback.example.com/n.jpg'],
        chapters: const [OfflineNovelChapterSpec(chapterId: 'c1', title: '第1章')],
      );

      for (var i = 0; i < 100; i++) {
        final groups = ctrl.state.offlineAlbums;
        if (groups.length == 2 &&
            groups.every((g) => g.chapters.isNotEmpty && !g.hasActiveDownload && g.localCoverPath.isNotEmpty) &&
            !ctrl.hasActiveOfflineDownloads) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }

      final vAlbumId = pluginOfflineAlbumId('hanime1', '501');
      final nAlbumId = pluginOfflineAlbumId('book18', '502');
      expect(delegate.recordedFallbacks[vAlbumId], ['https://fallback.example.com/v.jpg']);
      expect(delegate.recordedFallbacks[nAlbumId], ['https://fallback.example.com/n.jpg']);
      expect(delegate.attemptsByAlbum[vAlbumId], greaterThanOrEqualTo(2));
      expect(delegate.attemptsByAlbum[nAlbumId], greaterThanOrEqualTo(2));
      for (final g in ctrl.state.offlineAlbums) {
        expect(g.localCoverPath, isNotEmpty);
        expect(await File(g.localCoverPath).exists(), isTrue);
      }
    });

    test('attachPluginDownloadDelegate backfills cover for pre-existing video/novel albums', () async {
      final tempDir = await Directory.systemTemp.createTemp('jmlis_backfill_');
      addTearDown(() => _deleteTempDirSafely(tempDir));
      final vAlbumId = pluginOfflineAlbumId('hanime1', '707');
      final vDirId = pluginOfflineChapterDirId('hanime1', '707', '707');
      final vDir = Directory('${tempDir.path}${Platform.pathSeparator}$vDirId');
      await vDir.create(recursive: true);
      await File('${vDir.path}${Platform.pathSeparator}video.mp4').writeAsBytes(List<int>.filled(64, 7));

      await File('${tempDir.path}${Platform.pathSeparator}albums.json').writeAsString(
        jsonEncode({
          vAlbumId: {
            'album_id': vAlbumId,
            'title': '无封面旧视频',
            'author': '',
            'cover_url': 'https://cdn.example.com/old-video.jpg',
            'local_cover_path': '',
            'folder_id': '',
            'from_jmlis': false,
            'updated_at': 100,
            'media_type': 'video',
            'plugin_key': 'hanime1',
            'plugin_work_id': '707',
          },
        }),
      );
      await File('${tempDir.path}${Platform.pathSeparator}index.json').writeAsString(
        jsonEncode({
          vDirId: {
            'album_id': vAlbumId,
            'album_title': '无封面旧视频',
            'photo_id': vDirId,
            'chapter_title': '正片',
            'chapter_index': 1,
            'author': '',
            'cover_url': 'https://cdn.example.com/old-video.jpg',
            'local_cover_path': '',
            'folder_id': '',
            'page_count': 1,
            'cached_at': 100,
            'media_type': 'video',
            'content_file_name': 'video.mp4',
            'file_size_bytes': 64,
          },
        }),
      );

      SharedPreferences.setMockInitialValues({
        'hybrid_offline_download_dir': tempDir.path,
        'hybrid_pref': ConnectionPreference.directOnly.index,
      });
      final ctrl = HybridController();
      addTearDown(ctrl.dispose);

      for (var i = 0; i < 40; i++) {
        if (ctrl.state.settings.offlineDownloadDir == tempDir.path && ctrl.state.offlineReady) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      await ctrl.refreshOfflineState();
      expect(ctrl.state.offlineAlbums.single.localCoverPath, isEmpty);

      final delegate = _AlwaysSuccessCoverDelegate();
      ctrl.attachPluginDownloadDelegate(delegate);

      for (var i = 0; i < 60; i++) {
        if (ctrl.state.offlineAlbums.single.localCoverPath.isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      final recovered = ctrl.state.offlineAlbums.single;
      expect(recovered.localCoverPath, isNotEmpty);
      expect(await File(recovered.localCoverPath).exists(), isTrue);
      expect(delegate.attemptsByAlbum[vAlbumId], 1);
    });

    testWidgets('PluginDetailScreen forwards preview cover as coverFallbackUrls on download tap',
        (tester) async {
      final recorder = _DownloadRecordingHybridController();
      final pluginCtrl = _StubPluginController(
        plugin: _makePlugin(key: 'wnacg', type: PluginMediaType.comic),
        onFetchDetail: (id) async => PluginWorkDetail(
          id: id,
          title: '测试漫画详情',
          cover: 'https://detail.example.com/cover.jpg',
          singleChapterId: id,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hybridControllerProvider.overrideWith((_) => recorder),
            pluginControllerProvider.overrideWith((_) => pluginCtrl),
          ],
          child: CupertinoApp(
            localizationsDelegates: const [
              GlobalCupertinoLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              DefaultCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [
              Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
            ],
            theme: CupertinoThemeData(textTheme: LiquidTokens.buildTextTheme(dark: false)),
            home: const PluginDetailScreen(
              pluginKey: 'wnacg',
              workId: '888',
              preview: PluginWorkItem(
                id: '888',
                title: '测试漫画预览',
                cover: 'https://preview.example.com/cover.jpg',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();

      expect(recorder.lastCoverUrl, 'https://detail.example.com/cover.jpg');
      expect(recorder.lastCoverFallbackUrls, ['https://preview.example.com/cover.jpg']);
      // Flush the 1.2s LAN health probe timer started by HybridController._init().
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
    });

    test('dispose during in-flight init probe and offline enqueue produces no async errors', () async {
      final tempDir = await Directory.systemTemp.createTemp('jmlis_dispose_race_');
      addTearDown(() => _deleteTempDirSafely(tempDir));
      SharedPreferences.setMockInitialValues({
        'hybrid_offline_download_dir': tempDir.path,
      });

      final ctrl = HybridController();
      ctrl.attachPluginDownloadDelegate(_MockOfflinePluginDelegate());
      for (var i = 0; i < 40; i++) {
        if (ctrl.state.settings.offlineDownloadDir == tempDir.path) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await ctrl.enqueuePluginComicOffline(
        pluginKey: 'wnacg',
        workId: '909',
        title: '中断测试漫画',
        author: 'A',
        coverUrl: 'https://img.example.com/broken.jpg',
        chapters: const [(id: '909', title: '单话', index: 1)],
      );
      ctrl.dispose();
      // Allow background probe / IO callbacks to settle without unhandled exceptions.
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
  });
}

class _MockOfflinePluginDelegate implements OfflinePluginDownloadDelegate {
  @override
  Future<int> downloadPluginComicChapter({
    required OfflineDownloadTask task,
    required Directory chapterDir,
    required CancelToken cancelToken,
    required void Function(int done, int total) onProgress,
  }) async {
    await chapterDir.create(recursive: true);
    await File('${chapterDir.path}${Platform.pathSeparator}1.jpg').writeAsBytes([0xFF, 0xD8, 0xFF, 0x00]);
    onProgress(1, 1);
    return 1;
  }

  @override
  Future<({int downloadedChapters, int totalBytes})> downloadPluginNovelWork({
    required OfflineDownloadTask task,
    required Directory novelDir,
    required CancelToken cancelToken,
    required void Function(int done, int total) onProgress,
  }) async {
    await novelDir.create(recursive: true);
    final entries = <OfflineNovelChapterEntry>[];
    for (var i = 0; i < task.novelChapters.length; i++) {
      final spec = task.novelChapters[i];
      entries.add(await OfflineNovelStore.writeChapterAtomic(
        novelDir,
        index: i + 1,
        chapterId: spec.chapterId,
        title: spec.title,
        paragraphs: ['段落内容 ${i + 1}'],
      ));
      onProgress(i + 1, task.novelChapters.length);
    }
    await OfflineNovelStore.writeManifestAtomic(
      novelDir,
      OfflineNovelManifest(
        albumId: task.albumId,
        title: task.albumTitle,
        author: task.author,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        chapters: entries,
      ),
    );
    return (
      downloadedChapters: entries.length,
      totalBytes: await OfflineNovelStore.computeDirectoryBytes(novelDir),
    );
  }

  @override
  Future<({String fileName, int fileSizeBytes, String qualityLabel})>
      downloadPluginVideoEpisode({
    required OfflineDownloadTask task,
    required Directory videoDir,
    required CancelToken cancelToken,
    required void Function(int doneBytes, int totalBytes) onProgress,
  }) async {
    await videoDir.create(recursive: true);
    final f = File('${videoDir.path}${Platform.pathSeparator}video.mp4');
    await f.writeAsBytes(List<int>.filled(128, 3));
    onProgress(128, 128);
    return (
      fileName: 'video.mp4',
      fileSizeBytes: 128,
      qualityLabel: '${task.preferredQuality}P',
    );
  }

  @override
  Future<String> cachePluginCoverToOffline({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
    required Directory offlineRoot,
    required String storageAlbumId,
  }) async =>
      '';
}

class _RetryingCoverDelegate extends _MockOfflinePluginDelegate {
  final Map<String, int> attemptsByAlbum = {};
  final Map<String, List<String>> recordedFallbacks = {};

  @override
  Future<String> cachePluginCoverToOffline({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
    required Directory offlineRoot,
    required String storageAlbumId,
  }) async {
    final attempt = (attemptsByAlbum[storageAlbumId] ?? 0) + 1;
    attemptsByAlbum[storageAlbumId] = attempt;
    recordedFallbacks[storageAlbumId] = List<String>.from(fallbackUrls);
    // Simulate first (enqueue-time) fetch failing, second (completion-time) succeeding.
    if (attempt < 2) return '';
    final target = File(
      '${offlineRoot.path}${Platform.pathSeparator}covers${Platform.pathSeparator}$storageAlbumId.jpg',
    );
    await target.parent.create(recursive: true);
    await target.writeAsBytes([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
    return target.path;
  }
}

class _AlwaysSuccessCoverDelegate extends _MockOfflinePluginDelegate {
  final Map<String, int> attemptsByAlbum = {};

  @override
  Future<String> cachePluginCoverToOffline({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
    required Directory offlineRoot,
    required String storageAlbumId,
  }) async {
    attemptsByAlbum[storageAlbumId] = (attemptsByAlbum[storageAlbumId] ?? 0) + 1;
    final target = File(
      '${offlineRoot.path}${Platform.pathSeparator}covers${Platform.pathSeparator}$storageAlbumId.jpg',
    );
    await target.parent.create(recursive: true);
    await target.writeAsBytes([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
    return target.path;
  }
}

class _DownloadRecordingHybridController extends _StubHybridController {
  String lastCoverUrl = '';
  List<String> lastCoverFallbackUrls = const [];

  @override
  Future<int> enqueuePluginComicOffline({
    required String pluginKey,
    required String workId,
    required String title,
    required String author,
    required String coverUrl,
    List<String> coverFallbackUrls = const [],
    double? coverAspect,
    required List<({String id, String title, int index})> chapters,
    String? folderId,
  }) async {
    lastCoverUrl = coverUrl;
    lastCoverFallbackUrls = List<String>.from(coverFallbackUrls);
    return 1;
  }
}

class _HistoryRecordingHybridController extends HybridController {
  HistoryRecord? lastHistory;

  _HistoryRecordingHybridController() {
    state = const HybridState(
      settings: HybridSettings(),
      activeMode: ActiveMode.directJm,
      offlineReady: true,
      offlineAlbums: [
        OfflineAlbumGroup(
          albumId: 'plg_book18_1',
          title: 'Novel',
          mediaType: OfflineMediaType.novel,
          chapters: [
            OfflineChapterMeta(
              albumId: 'plg_book18_1',
              albumTitle: 'Novel',
              photoId: 'n1',
              chapterTitle: 'C1',
              pageCount: 1,
              cachedAt: 1,
              mediaType: OfflineMediaType.novel,
            ),
          ],
        ),
        OfflineAlbumGroup(
          albumId: 'plg_hanime1_1',
          title: 'Video',
          mediaType: OfflineMediaType.video,
          chapters: [
            OfflineChapterMeta(
              albumId: 'plg_hanime1_1',
              albumTitle: 'Video',
              photoId: 'v1',
              chapterTitle: 'Ep1',
              pageCount: 1,
              cachedAt: 1,
              mediaType: OfflineMediaType.video,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Future<void> refreshOfflineState({bool normalizeInterruptedTasks = false}) async {}

  @override
  Future<void> recordReading(HistoryRecord record) async {
    lastHistory = record;
  }
}
