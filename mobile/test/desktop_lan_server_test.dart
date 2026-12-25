import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/desktop/desktop_lan_server.dart';
import 'package:jmlis/core/network/pairing_uri.dart';
import 'package:jmlis/data/models/comic_models.dart';
import 'package:jmlis/data/sources/lan_server_source.dart';

class _FakeDesktopLanDelegate implements DesktopLanSyncDelegate {
  final Map<String, HistoryRecord> historyById = {};
  final Map<String, BookmarkRecord> bookmarksById = {};
  final Map<String, TrackedComicRecord> trackedById = {};
  final Map<String, LocalShelfModel> shelvesById = {};
  final Map<String, Map<String, LocalShelfItemModel>> shelfItemsByShelf = {};
  List<String> blockedTags = const [];
  int blockedTagsUpdatedAt = 0;
  List<String> localFavoriteTags = const [];
  int localFavoriteTagsUpdatedAt = 0;

  File? coverFile;
  final Map<String, File> pageFiles = {};

  @override
  Future<List<HistoryRecord>> handleLanMergeHistory(List<HistoryRecord> incoming) async {
    for (final h in incoming) {
      final cur = historyById[h.albumId];
      if (cur == null || h.updatedAt >= cur.updatedAt) {
        historyById[h.albumId] = h;
      }
    }
    return historyById.values.where((h) => !h.deleted).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  @override
  Future<void> handleLanDeleteHistoryItem(String albumId) async {
    historyById.remove(albumId);
  }

  @override
  Future<void> handleLanClearHistory() async {
    historyById.clear();
  }

  @override
  Future<List<BookmarkRecord>> handleLanMergeBookmarks(List<BookmarkRecord> incoming) async {
    for (final b in incoming) {
      final cur = bookmarksById[b.bookmarkId];
      if (cur == null || b.updatedAt >= cur.updatedAt) {
        bookmarksById[b.bookmarkId] = b;
      }
    }
    return bookmarksById.values.where((b) => !b.deleted).toList();
  }

  @override
  Future<void> handleLanDeleteBookmark(String bookmarkId) async {
    bookmarksById.remove(bookmarkId);
  }

  @override
  Future<List<TrackedComicRecord>> handleLanListTracked() async =>
      trackedById.values.where((t) => !t.deleted).toList();

  @override
  Future<List<TrackedComicRecord>> handleLanMergeTracked(List<TrackedComicRecord> incoming) async {
    for (final t in incoming) {
      final cur = trackedById[t.albumId];
      if (cur == null || t.updatedAt >= cur.updatedAt) {
        trackedById[t.albumId] = t;
      }
    }
    return trackedById.values.where((t) => !t.deleted).toList();
  }

  @override
  Future<TrackedComicRecord> handleLanUpsertTracked(TrackedComicRecord item) async {
    trackedById[item.albumId] = item;
    return item;
  }

  @override
  Future<void> handleLanUntrackComic(String albumId) async {
    trackedById.remove(albumId);
  }

  @override
  Future<TrackedComicRecord> handleLanAckTracked(
    String albumId, {
    int? knownChapterCount,
    String? latestPhotoId,
  }) async {
    final cur = trackedById[albumId]!;
    final next = cur.copyWith(
      hasUpdate: false,
      knownChapterCount: knownChapterCount ?? cur.knownChapterCount,
      latestPhotoId: latestPhotoId ?? cur.latestPhotoId,
    );
    trackedById[albumId] = next;
    return next;
  }

  @override
  Future<SyncPreferencesResult> handleLanGetPreferences() async => SyncPreferencesResult(
        blockedTags: blockedTags,
        blockedTagsUpdatedAt: blockedTagsUpdatedAt,
        localFavoriteTags: localFavoriteTags,
        localFavoriteTagsUpdatedAt: localFavoriteTagsUpdatedAt,
      );

  @override
  Future<SyncPreferencesResult> handleLanUpdatePreferences({
    List<String>? blockedTags,
    int? blockedTagsUpdatedAt,
    List<String>? localFavoriteTags,
    int? localFavoriteTagsUpdatedAt,
    bool merge = false,
  }) async {
    if (blockedTags != null) {
      if (merge) {
        this.blockedTags = {...this.blockedTags, ...blockedTags}.toList();
      } else {
        this.blockedTags = blockedTags;
      }
      this.blockedTagsUpdatedAt = blockedTagsUpdatedAt ?? 1000;
    }
    if (localFavoriteTags != null) {
      if (merge) {
        this.localFavoriteTags = {...this.localFavoriteTags, ...localFavoriteTags}.toList();
      } else {
        this.localFavoriteTags = localFavoriteTags;
      }
      this.localFavoriteTagsUpdatedAt = localFavoriteTagsUpdatedAt ?? 1000;
    }
    return handleLanGetPreferences();
  }

  @override
  Future<List<LocalShelfModel>> handleLanListShelves() async =>
      shelvesById.values.where((s) => !s.deleted).toList();

  @override
  Future<LocalShelfModel> handleLanSaveShelf(String name, {String? shelfId}) async {
    final id = shelfId ?? 's_${shelvesById.length + 1}';
    final s = LocalShelfModel(shelfId: id, name: name, updatedAt: 100);
    shelvesById[id] = s;
    return s;
  }

  @override
  Future<void> handleLanDeleteShelf(String shelfId) async {
    shelvesById.remove(shelfId);
    shelfItemsByShelf.remove(shelfId);
  }

  @override
  Future<List<String>> handleLanListAlbumShelves(String albumId) async => [
        for (final entry in shelfItemsByShelf.entries)
          if (entry.value.containsKey(albumId)) entry.key,
      ];

  @override
  Future<List<LocalShelfItemModel>> handleLanListShelfItems(String shelfId) async =>
      shelfItemsByShelf[shelfId]?.values.toList() ?? const [];

  @override
  Future<void> handleLanAddShelfItem(String shelfId, LocalShelfItemModel item) async {
    shelfItemsByShelf.putIfAbsent(shelfId, () => {})[item.albumId] = item;
  }

  @override
  Future<void> handleLanRemoveShelfItem(String shelfId, String albumId) async {
    shelfItemsByShelf[shelfId]?.remove(albumId);
  }

  @override
  Future<List<({LocalShelfModel shelf, List<LocalShelfItemModel> items})>> handleLanMergeShelves({
    required List<LocalShelfModel> shelves,
    required List<LocalShelfItemModel> items,
  }) async {
    for (final s in shelves) {
      if (s.deleted) {
        shelvesById[s.shelfId] = s;
        shelfItemsByShelf.remove(s.shelfId);
      } else {
        final cur = shelvesById[s.shelfId];
        if (cur == null || s.updatedAt >= cur.updatedAt) {
          shelvesById[s.shelfId] = s;
        }
      }
    }
    for (final it in items) {
      final bucket = shelfItemsByShelf.putIfAbsent(it.shelfId, () => {});
      if (it.deleted) {
        bucket.remove(it.albumId);
      } else {
        final cur = bucket[it.albumId];
        if (cur == null || it.updatedAt >= cur.updatedAt) {
          bucket[it.albumId] = it;
        }
      }
    }
    return handleLanGetShelvesSnapshot();
  }

  @override
  Future<List<({LocalShelfModel shelf, List<LocalShelfItemModel> items})>> handleLanGetShelvesSnapshot() async => [
        for (final s in shelvesById.values.where((s) => !s.deleted))
          (shelf: s, items: shelfItemsByShelf[s.shelfId]?.values.toList() ?? const []),
      ];

  @override
  Future<List<LocalLibraryItem>> handleLanListLibrary({bool rescan = false}) async => const [
        LocalLibraryItem(
          albumId: '12345',
          title: 'Demo Offline Album',
          author: 'Author A',
          format: 'folder',
          chapterCount: 1,
          pageCount: 2,
          sizeBytes: 128,
          coverUrl: '/api/v2/library/12345/cover',
          fromJmlis: true,
        ),
      ];

  @override
  Future<List<ComicEpisode>?> handleLanGetLibraryAlbum(String albumId) async {
    if (albumId != '12345') return null;
    return const [ComicEpisode(photoId: 'ch_1', index: 1, name: 'Chapter 1')];
  }

  @override
  Future<List<({int index, String fileName})>?> handleLanGetLibraryChapterPages(
    String albumId,
    String chapterId,
  ) async {
    if (albumId != '12345' || chapterId != 'ch_1') return null;
    return const [
      (index: 0, fileName: '0.png'),
      (index: 1, fileName: '1.jpg'),
    ];
  }

  @override
  Future<File?> handleLanGetLibraryCoverFile(String albumId) async =>
      albumId == '12345' ? coverFile : null;

  @override
  Future<File?> handleLanGetLibraryPageFile(
    String albumId,
    String chapterId,
    int pageIndex,
  ) async =>
      pageFiles['$albumId|$chapterId|$pageIndex'];
}

void main() {
  group('selectLanIpv4Urls & buildDesktopPairingUri', () {
    test('prioritizes physical 192.168 interface over virtual adapters and filters reserved ranges', () {
      final urls = selectLanIpv4Urls(
        const [
          (name: 'Loopback', address: '127.0.0.1'),
          (name: 'LinkLocal', address: '169.254.10.5'),
          (name: 'Clash Meta TUN', address: '198.18.0.1'),
          (name: 'vEthernet (WSL)', address: '172.27.16.1'),
          (name: 'Docker NAT', address: '192.168.65.2'),
          (name: 'Ethernet', address: '10.0.0.8'),
          (name: 'Wi-Fi', address: '192.168.1.42'),
          (name: 'Wi-Fi Dup', address: '192.168.1.42'),
          (name: 'IPv6', address: 'fe80::1'),
        ],
        8800,
      );

      expect(urls.first, 'http://192.168.1.42:8800');
      expect(urls, isNot(contains('http://127.0.0.1:8800')));
      expect(urls, isNot(contains('http://169.254.10.5:8800')));
      expect(urls, isNot(contains('http://198.18.0.1:8800')));
      expect(urls.indexOf('http://10.0.0.8:8800'), lessThan(urls.indexOf('http://172.27.16.1:8800')));
      expect(urls.where((u) => u == 'http://192.168.1.42:8800').length, 1);
    });

    test('buildDesktopPairingUri round-trips cleanly through parsePairingPayload', () {
      final uri = buildDesktopPairingUri(
        lanUrls: const [
          'http://192.168.1.42:8800',
          'http://10.0.0.8:8800',
          'http://172.16.0.5:8800',
        ],
        port: 8800,
        token: 'abc123token',
      );
      final parsed = parsePairingPayload(uri);
      expect(parsed, isNotNull);
      expect(parsed!.serverUrl, 'http://192.168.1.42:8800');
      expect(parsed.panelToken, 'abc123token');
      expect(parsed.fallbackUrls, const ['http://10.0.0.8:8800', 'http://172.16.0.5:8800']);
    });
  });

  group('DesktopLanServer HTTP integration with LanServerSource', () {
    late Directory tempDir;
    late _FakeDesktopLanDelegate delegate;
    late DesktopLanServer server;
    late Dio rawDio;
    late String baseUrl;
    late String token;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('jmlis_lan_test_');
      delegate = _FakeDesktopLanDelegate();

      final cover = File('${tempDir.path}/cover.jpg')..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0x01]);
      final page0 = File('${tempDir.path}/0.png')..writeAsBytesSync([0x89, 0x50, 0x4E, 0x47]);
      final page1 = File('${tempDir.path}/1.jpg')..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0x02]);
      delegate.coverFile = cover;
      delegate.pageFiles['12345|ch_1|0'] = page0;
      delegate.pageFiles['12345|ch_1|1'] = page1;

      server = DesktopLanServer(delegate: delegate);
      final status = await server.start(
        port: 0,
        pin: '2468',
        salt: 'test_salt',
        bindAddress: InternetAddress.loopbackIPv4,
      );
      expect(status.running, isTrue);
      baseUrl = 'http://127.0.0.1:${status.port}';
      token = status.activeToken;
      rawDio = Dio(
        BaseOptions(
          baseUrl: baseUrl,
          validateStatus: (_) => true,
        ),
      );
    });

    tearDown(() async {
      rawDio.close(force: true);
      await server.stop();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('health returns desktop_sync metadata without requiring token', () async {
      final res = await rawDio.get('/api/v2/system/health');
      expect(res.statusCode, 200);
      final data = res.data['data'] as Map;
      expect(data['status'], 'ok');
      expect(data['server_kind'], 'desktop_sync');
      expect(data['pin_enabled'], isTrue);
      expect(data['capabilities'], containsAll(['sync', 'library']));
    });

    test('enforces PIN token auth and rate limits failed unlock attempts', () async {
      final unauth = await rawDio.get('/api/v2/system/settings');
      expect(unauth.statusCode, 401);

      final wrongToken = await rawDio.get(
        '/api/v2/system/settings',
        options: Options(headers: {'X-Panel-Token': 'bad_token'}),
      );
      expect(wrongToken.statusCode, 401);

      final goodAuth = await rawDio.get(
        '/api/v2/system/settings',
        options: Options(headers: {'X-Panel-Token': token}),
      );
      expect(goodAuth.statusCode, 200);
      expect(goodAuth.data['data']['server_kind'], 'desktop_sync');

      // Correct unlock succeeds first
      final okUnlock = await rawDio.post('/api/v2/system/unlock', data: {'pin': '2468'});
      expect(okUnlock.statusCode, 200);
      expect(okUnlock.data['data']['token'], token);

      // 5 wrong attempts lock out the IP
      for (var i = 0; i < 5; i++) {
        final badUnlock = await rawDio.post('/api/v2/system/unlock', data: {'pin': '0000'});
        expect(badUnlock.statusCode, 401);
      }
      final locked = await rawDio.post('/api/v2/system/unlock', data: {'pin': '2468'});
      expect(locked.statusCode, 429);
    });

    test('LanServerSource syncs history, bookmarks, tracked, preferences, and shelves with tombstones', () async {
      final client = LanServerSource(baseUrl: baseUrl, panelToken: token);

      final netInfo = await client.getNetworkInfo();
      expect(netInfo.urls, isNotEmpty);
      expect(netInfo.pinEnabled, isTrue);
      expect(netInfo.pairingUri, startsWith('jmlis://connect?'));

      // History
      final mergedHistory = await client.mergeHistory([
        const HistoryRecord(
          albumId: '100',
          photoId: '1001',
          title: 'Comic 100',
          pageIndex: 3,
          totalPages: 20,
          updatedAt: 500,
        ),
      ]);
      expect(mergedHistory.length, 1);
      expect(mergedHistory.first.albumId, '100');

      // Bookmarks
      final mergedBm = await client.mergeBookmarks([
        const BookmarkRecord(
          bookmarkId: 'online:100:1001:3',
          albumId: '100',
          photoId: '1001',
          title: 'Comic 100',
          pageIndex: 3,
          note: 'Good scene',
          createdAt: 400,
          updatedAt: 500,
        ),
      ]);
      expect(mergedBm.length, 1);
      expect(mergedBm.first.note, 'Good scene');

      // Tracked
      final mergedTracked = await client.mergeTracked([
        const TrackedComicRecord(
          albumId: '200',
          title: 'Tracked 200',
          knownChapterCount: 5,
          latestPhotoId: '2005',
          hasUpdate: true,
          updatedAt: 600,
        ),
      ]);
      expect(mergedTracked.length, 1);
      final acked = await client.ackTrackedUpdate('200', knownChapterCount: 6, latestPhotoId: '2006');
      expect(acked.hasUpdate, isFalse);
      expect(acked.knownChapterCount, 6);

      // Preferences
      final blockedRes = await client.updateBlockedTagsWithMeta(['tagA', 'tagB'], updatedAt: 700);
      expect(blockedRes.tags, const ['tagA', 'tagB']);
      final favRes = await client.updateLocalFavoriteTags(['全彩', '单行本'], updatedAt: 710);
      expect(favRes.tags, const ['全彩', '单行本']);
      final gotPrefs = await client.getSyncPreferences();
      expect(gotPrefs.blockedTags, const ['tagA', 'tagB']);
      expect(gotPrefs.localFavoriteTags, const ['全彩', '单行本']);

      // Shelves + tombstone delete
      final snap1 = await client.mergeShelves(
        shelves: const [
          LocalShelfModel(shelfId: 's1', name: 'Favorites', updatedAt: 800),
          LocalShelfModel(shelfId: 's2', name: 'Temp', updatedAt: 800),
        ],
        items: const [
          LocalShelfItemModel(shelfId: 's1', albumId: '100', title: 'Comic 100', updatedAt: 805),
          LocalShelfItemModel(shelfId: 's2', albumId: '200', title: 'Comic 200', updatedAt: 805),
        ],
      );
      expect(snap1.length, 2);

      final snap2 = await client.mergeShelves(
        shelves: const [
          LocalShelfModel(shelfId: 's2', name: 'Temp', updatedAt: 900, deleted: true),
        ],
        items: const [
          LocalShelfItemModel(shelfId: 's1', albumId: '100', title: '', updatedAt: 900, deleted: true),
        ],
      );
      expect(snap2.length, 1);
      expect(snap2.first.shelf.shelfId, 's1');
      expect(snap2.first.items, isEmpty);
    });

    test('serves shared offline library covers and pages with query token auth and blocks invalid IDs', () async {
      final client = LanServerSource(baseUrl: baseUrl, panelToken: token);

      final libs = await client.listLocalLibrary();
      expect(libs.length, 1);
      expect(libs.first.albumId, '12345');
      expect(libs.first.coverUrl, contains('token=$token'));

      final eps = await client.getLocalEpisodes('12345');
      expect(eps.length, 1);
      expect(eps.first.photoId, 'ch_1');

      final pages = await client.getLocalChapterImages('12345', 'ch_1');
      expect(pages.length, 2);
      expect(pages.first.url, contains('token=$token'));

      // Fetch cover and page bytes via query token
      final coverRes = await rawDio.get<List<int>>(
        '/api/v2/library/12345/cover?token=$token',
        options: Options(responseType: ResponseType.bytes),
      );
      expect(coverRes.statusCode, 200);
      expect(coverRes.data, [0xFF, 0xD8, 0xFF, 0x01]);

      final pageBytes = await client.fetchChapterImageBytes(pages.first);
      expect(pageBytes, [0x89, 0x50, 0x4E, 0x47]);

      // Unknown album / chapter return 404; traversal returns 400
      final missingAlbum = await rawDio.get(
        '/api/v2/library/99999',
        options: Options(headers: {'X-Panel-Token': token}),
      );
      expect(missingAlbum.statusCode, 404);

      final missingPage = await rawDio.get(
        '/api/v2/library/12345/chapters/ch_1/pages/99',
        options: Options(headers: {'X-Panel-Token': token}),
      );
      expect(missingPage.statusCode, 404);

      final traversal = await rawDio.get(
        '/api/v2/library/..%2Fsecret',
        options: Options(headers: {'X-Panel-Token': token}),
      );
      expect(traversal.statusCode, 400);
    });
  });
}
