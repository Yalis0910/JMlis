import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/storage/swr_snapshot_store.dart';
import 'package:jmlis/data/models/comic_models.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('jmlis_swr_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('isolates snapshots by mode and account uid', () async {
    final store = SwrSnapshotStore(baseDir: tempDir);
    final lanScope = SwrSnapshotStore.scopeKey('lanServer', '1001');
    final directScope = SwrSnapshotStore.scopeKey('directJm', '1001');
    final anonScope = SwrSnapshotStore.scopeKey('directJm', '');

    await store.writeJson(lanScope, SwrSnapshotStore.slotHome, {'marker': 'lan'});
    await store.writeJson(directScope, SwrSnapshotStore.slotHome, {'marker': 'direct'});
    await store.writeJson(anonScope, SwrSnapshotStore.slotHome, {'marker': 'anon'});

    expect((await store.readJson(lanScope, SwrSnapshotStore.slotHome))?['marker'], 'lan');
    expect((await store.readJson(directScope, SwrSnapshotStore.slotHome))?['marker'], 'direct');
    expect((await store.readJson(anonScope, SwrSnapshotStore.slotHome))?['marker'], 'anon');

    await store.clearScope(lanScope);
    expect(await store.readJson(lanScope, SwrSnapshotStore.slotHome), isNull);
    expect((await store.readJson(directScope, SwrSnapshotStore.slotHome))?['marker'], 'direct');

    await store.clearAll();
    expect(await store.readJson(directScope, SwrSnapshotStore.slotHome), isNull);
    expect(await store.readJson(anonScope, SwrSnapshotStore.slotHome), isNull);
  });

  test('strips LAN token on persist and re-attaches on restore', () async {
    final original = FavoritePageResult(
      albums: const [
        ComicSummary(
          albumId: '422866',
          title: 'Demo',
          author: 'Author',
          tags: ['全彩'],
          coverUrl: 'http://192.168.1.10:8800/api/v2/media/cover/422866?token=secret123',
        ),
      ],
      folders: const [FavoriteFolder(folderId: '7', name: 'Read Later')],
      total: 1,
      pageCount: 1,
    );

    final serialized = SwrSnapshotStore.favoritePageToJson(original);
    final persistedCover = ((serialized['albums'] as List).first as Map)['cover_url'] as String;
    expect(persistedCover, '/api/v2/media/cover/422866');
    expect(persistedCover, isNot(contains('secret123')));

    final restored = SwrSnapshotStore.favoritePageFromJson(
      serialized,
      resolveCoverUrl: (u) => 'http://192.168.1.20:8800$u?token=newtok',
      coverHeaders: const {'X-Panel-Token': 'newtok'},
    );
    expect(restored.albums.first.coverUrl, 'http://192.168.1.20:8800/api/v2/media/cover/422866?token=newtok');
    expect(restored.albums.first.coverHeaders['X-Panel-Token'], 'newtok');
    expect(restored.folders.first.folderId, '7');
  });

  test('tolerates corrupt snapshot files safely', () async {
    final store = SwrSnapshotStore(baseDir: tempDir);
    final badFile = File('${tempDir.path}${Platform.pathSeparator}directJm_anon__home.json');
    await badFile.writeAsString('{broken-json');
    expect(await store.readJson('directJm_anon', SwrSnapshotStore.slotHome), isNull);
  });
}
