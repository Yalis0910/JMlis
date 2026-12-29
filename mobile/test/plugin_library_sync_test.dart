import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/desktop/desktop_lan_server.dart';
import 'package:jmlis/data/models/comic_models.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/js_engine.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/plugins/security/plugin_secure_storage.dart';
import 'package:jmlis/plugins/storage/plugin_lan_sync.dart';
import 'package:jmlis/plugins/storage/plugin_library_store.dart';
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

class _StubLanDelegate implements DesktopLanSyncDelegate {
  @override
  Future<TrackedComicRecord> handleLanAckTracked(String albumId, {int? knownChapterCount, String? latestPhotoId}) =>
      throw UnimplementedError();
  @override
  Future<void> handleLanAddShelfItem(String shelfId, LocalShelfItemModel item) async {}
  @override
  Future<void> handleLanClearHistory() async {}
  @override
  Future<void> handleLanDeleteBookmark(String bookmarkId) async {}
  @override
  Future<void> handleLanDeleteHistoryItem(String albumId) async {}
  @override
  Future<void> handleLanDeleteShelf(String shelfId) async {}
  @override
  Future<List<ComicEpisode>?> handleLanGetLibraryAlbum(String albumId) async => null;
  @override
  Future<List<({int index, String fileName})>?> handleLanGetLibraryChapterPages(String albumId, String chapterId) async => null;
  @override
  Future<File?> handleLanGetLibraryCoverFile(String albumId) async => null;
  @override
  Future<File?> handleLanGetLibraryPageFile(String albumId, String chapterId, int pageIndex) async => null;
  @override
  Future<SyncPreferencesResult> handleLanGetPreferences() async => const SyncPreferencesResult();
  @override
  Future<List<({LocalShelfModel shelf, List<LocalShelfItemModel> items})>> handleLanGetShelvesSnapshot() async => const [];
  @override
  Future<List<String>> handleLanListAlbumShelves(String albumId) async => const [];
  @override
  Future<List<LocalLibraryItem>> handleLanListLibrary({bool rescan = false}) async => const [];
  @override
  Future<List<LocalShelfItemModel>> handleLanListShelfItems(String shelfId) async => const [];
  @override
  Future<List<LocalShelfModel>> handleLanListShelves() async => const [];
  @override
  Future<List<TrackedComicRecord>> handleLanListTracked() async => const [];
  @override
  Future<List<BookmarkRecord>> handleLanMergeBookmarks(List<BookmarkRecord> incoming) async => incoming;
  @override
  Future<List<HistoryRecord>> handleLanMergeHistory(List<HistoryRecord> incoming) async => incoming;
  @override
  Future<List<({LocalShelfModel shelf, List<LocalShelfItemModel> items})>> handleLanMergeShelves(
          {required List<LocalShelfModel> shelves, required List<LocalShelfItemModel> items}) async =>
      const [];
  @override
  Future<List<TrackedComicRecord>> handleLanMergeTracked(List<TrackedComicRecord> incoming) async => incoming;
  @override
  Future<void> handleLanRemoveShelfItem(String shelfId, String albumId) async {}
  @override
  Future<LocalShelfModel> handleLanSaveShelf(String name, {String? shelfId}) => throw UnimplementedError();
  @override
  Future<void> handleLanUntrackComic(String albumId) async {}
  @override
  Future<SyncPreferencesResult> handleLanUpdatePreferences({
    List<String>? blockedTags,
    int? blockedTagsUpdatedAt,
    List<String>? localFavoriteTags,
    int? localFavoriteTagsUpdatedAt,
    bool merge = false,
  }) async =>
      const SyncPreferencesResult();
  @override
  Future<TrackedComicRecord> handleLanUpsertTracked(TrackedComicRecord item) => throw UnimplementedError();
}

class _TestPluginSyncDelegate implements DesktopLanPluginSyncDelegate {
  final PluginRepositoryManager repoManager;
  final PluginLibraryStore libraryStore;

  _TestPluginSyncDelegate(this.repoManager, this.libraryStore);

  @override
  Future<Map<String, dynamic>> handleLanMergePlugins(Map<String, dynamic> incoming) {
    return PluginLanSyncCoordinator.mergeIncomingPayload(
      incoming,
      repoManager: repoManager,
      libraryStore: libraryStore,
      autoInstallMissing: false,
    );
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jmlis_lib_sync_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('composite key isolates identical workIds across plugins', () async {
    final store = PluginLibraryStore();
    await store.toggleFavorite(
      sourceKey: 'wnacg',
      workId: '12345',
      mediaType: PluginMediaType.comic,
      title: 'Comic A',
      nowMs: 100,
    );
    await store.toggleFavorite(
      sourceKey: 'book18',
      workId: '12345',
      mediaType: PluginMediaType.novel,
      title: 'Novel B',
      nowMs: 200,
    );

    expect(store.isFavorite('wnacg', '12345'), isTrue);
    expect(store.isFavorite('book18', '12345'), isTrue);
    expect(store.activeFavorites.length, 2);

    // Unfavorite comic only; novel stays untouched.
    await store.toggleFavorite(
      sourceKey: 'wnacg',
      workId: '12345',
      mediaType: PluginMediaType.comic,
      title: 'Comic A',
      nowMs: 300,
    );
    expect(store.isFavorite('wnacg', '12345'), isFalse);
    expect(store.isFavorite('book18', '12345'), isTrue);
  });

  test('LWW merge resolves progress, tombstones, exact ties, and re-favorite resurrection', () async {
    final store = PluginLibraryStore();
    await store.recordProgress(
      const PluginProgressRecord(
        sourceKey: 'wnacg',
        workId: '100',
        mediaType: PluginMediaType.comic,
        title: 'Comic 100',
        pageIndex: 5,
        totalPages: 20,
        updatedAtMs: 1000,
      ),
    );

    // Older incoming must not overwrite newer local progress.
    await store.mergeProgress(const [
      PluginProgressRecord(
        sourceKey: 'wnacg',
        workId: '100',
        mediaType: PluginMediaType.comic,
        title: 'Comic 100',
        pageIndex: 2,
        totalPages: 20,
        updatedAtMs: 900,
      ),
    ]);
    expect(store.getProgress('wnacg', '100')?.pageIndex, 5);

    // Exact timestamp tie: tombstone wins.
    await store.mergeProgress(const [
      PluginProgressRecord(
        sourceKey: 'wnacg',
        workId: '100',
        mediaType: PluginMediaType.comic,
        title: 'Comic 100',
        updatedAtMs: 1000,
        deleted: true,
      ),
    ]);
    expect(store.getProgress('wnacg', '100'), isNull);

    // Newer active favorite resurrects after tombstone.
    await store.toggleFavorite(
      sourceKey: 'book18',
      workId: '7',
      mediaType: PluginMediaType.novel,
      title: 'Novel 7',
      nowMs: 100,
    );
    await store.toggleFavorite(
      sourceKey: 'book18',
      workId: '7',
      mediaType: PluginMediaType.novel,
      title: 'Novel 7',
      nowMs: 200,
    );
    expect(store.isFavorite('book18', '7'), isFalse);
    await store.mergeFavorites(const [
      PluginFavoriteRecord(
        sourceKey: 'book18',
        workId: '7',
        mediaType: PluginMediaType.novel,
        title: 'Novel 7',
        updatedAtMs: 300,
        deleted: false,
      ),
    ]);
    expect(store.isFavorite('book18', '7'), isTrue);
  });

  test('sanitizePayload recursively strips credentials and localDevDir', () {
    final dirty = <String, dynamic>{
      'format': 'jmlis-plugins-sync-v1',
      'cookie': 'sid=secret',
      'password': 'pw',
      'token': 'tok',
      'plugins': [
        {
          'key': 'wnacg',
          'enabled': true,
          'localDevDir': 'C:/dev/wnacg',
          'authorization': 'Bearer xyz',
        },
      ],
      'library': {
        'favorites': [],
        'secret': 'hidden',
      },
    };
    final clean = jsonEncode(PluginLanSyncCoordinator.sanitizePayload(dirty));
    expect(clean, contains('wnacg'));
    expect(clean, isNot(contains('sid=secret')));
    expect(clean, isNot(contains('"password"')));
    expect(clean, isNot(contains('"token"')));
    expect(clean, isNot(contains('localDevDir')));
    expect(clean, isNot(contains('authorization')));
    expect(clean, isNot(contains('"secret"')));
  });

  test('DesktopLanServer /api/v2/sync/plugins enforces auth and merges bidirectionally without secrets', () async {
    final pool = PluginRuntimePool(
      engineFactory: () => _NoopJsEngine(),
      secureStorage: InMemoryPluginSecureStorage(),
      runtimeSourceLoader: () async => '',
    );
    final repoMgr = PluginRepositoryManager(baseDir: tempDir, runtimePool: pool);
    final libStore = PluginLibraryStore();
    await libStore.recordProgress(
      const PluginProgressRecord(
        sourceKey: 'hanime1',
        workId: '408297',
        mediaType: PluginMediaType.video,
        title: 'Sample Video',
        chapterId: '408297',
        positionSeconds: 120,
        durationSeconds: 600,
        updatedAtMs: 1000,
      ),
    );

    final server = DesktopLanServer(
      delegate: _StubLanDelegate(),
      pluginSyncDelegate: _TestPluginSyncDelegate(repoMgr, libStore),
    );
    final status = await server.start(
      port: 0,
      pin: '1234',
      salt: 'testsalt',
      bindAddress: InternetAddress.loopbackIPv4,
    );
    addTearDown(server.stop);

    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    // Unauthorized -> 401
    final unauthReq = await client.postUrl(
      Uri.parse('http://127.0.0.1:${status.port}/api/v2/sync/plugins'),
    );
    unauthReq.headers.contentType = ContentType.json;
    unauthReq.write('{}');
    final unauthResp = await unauthReq.close();
    await unauthResp.drain<void>();
    expect(unauthResp.statusCode, HttpStatus.unauthorized);

    // Authorized merge -> merges phone progress & strips injected cookie/token
    final req = await client.postUrl(
      Uri.parse('http://127.0.0.1:${status.port}/api/v2/sync/plugins'),
    );
    req.headers.contentType = ContentType.json;
    req.headers.set('X-Panel-Token', status.activeToken);
    req.write(jsonEncode({
      'format': 'jmlis-plugins-sync-v1',
      'cookie': 'leaked=1',
      'password': 'leaked',
      'library': {
        'progress': [
          const PluginProgressRecord(
            sourceKey: 'hanime1',
            workId: '408297',
            mediaType: PluginMediaType.video,
            title: 'Sample Video',
            chapterId: '408297',
            positionSeconds: 240,
            durationSeconds: 600,
            updatedAtMs: 2000,
          ).toJson(),
        ],
      },
    }));
    final resp = await req.close();
    final bodyText = await utf8.decoder.bind(resp).join();
    expect(resp.statusCode, HttpStatus.ok);
    expect(bodyText, isNot(contains('leaked')));
    expect(libStore.getProgress('hanime1', '408297')?.positionSeconds, 240);
  });

  test('concurrent ensureLoaded preserves data, toggleFavorite is monotonic, and video bookmarks have unique IDs', () async {
    final store1 = PluginLibraryStore();
    await store1.toggleFavorite(
      sourceKey: 'wnacg',
      workId: '1',
      mediaType: PluginMediaType.comic,
      title: 'Work 1',
      nowMs: 9999999999999,
    );
    await store1.toggleFavorite(
      sourceKey: 'wnacg',
      workId: '1',
      mediaType: PluginMediaType.comic,
      title: 'Work 1',
    );
    expect(store1.isFavorite('wnacg', '1'), isFalse);
    final payload = store1.buildSyncPayload();
    final favEntry = (payload['favorites'] as List).first as Map;
    expect(favEntry['updatedAtMs'], greaterThan(9999999999999));

    final bm1 = PluginBookmarkRecord.make(
      sourceKey: 'hanime1',
      workId: '99',
      mediaType: PluginMediaType.video,
      title: 'Ep 1',
      chapterId: 'ep1',
      positionSeconds: 30,
    );
    final bm2 = PluginBookmarkRecord.make(
      sourceKey: 'hanime1',
      workId: '99',
      mediaType: PluginMediaType.video,
      title: 'Ep 1',
      chapterId: 'ep1',
      positionSeconds: 120,
    );
    expect(bm1.bookmarkId, isNot(bm2.bookmarkId));

    final store2 = PluginLibraryStore();
    await store2.toggleFavorite(
      sourceKey: 'book18',
      workId: '2',
      mediaType: PluginMediaType.novel,
      title: 'Novel 2',
    );
    final store3 = PluginLibraryStore();
    await Future.wait([store3.ensureLoaded(), store3.ensureLoaded()]);
    expect(store3.isFavorite('book18', '2'), isTrue);
  });
}
