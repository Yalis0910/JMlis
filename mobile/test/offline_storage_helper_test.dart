import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/storage/offline_storage_helper.dart';

void main() {
  group('Path normalization and comparisons', () {
    test('normalizeOfflineStoragePath trims, collapses, and keeps drive root', () {
      expect(normalizeOfflineStoragePath('   ', separator: r'\'), '');
      expect(
        normalizeOfflineStoragePath(r'  D:/JMlis//Manga\\\  ', separator: r'\'),
        r'D:\JMlis\Manga',
      );
      expect(normalizeOfflineStoragePath(r'D:\', separator: r'\'), r'D:\');
      expect(normalizeOfflineStoragePath(r'D:/', separator: r'\'), r'D:\');
      expect(normalizeOfflineStoragePath('D:', separator: r'\'), r'D:\');
      expect(normalizeOfflineStoragePath('//server/share/dir/', separator: r'\'), r'\\server\share\dir');
      expect(normalizeOfflineStoragePath('  /tmp//manga/// ', separator: '/'), '/tmp/manga');
      expect(normalizeOfflineStoragePath('/', separator: '/'), '/');
    });

    test('isSameStoragePath and isNestedStoragePath handle Windows case & roots', () {
      expect(
        isSameStoragePath(r'D:\JMlis\offline\', r'd:/jmlis/offline', caseInsensitive: true),
        isTrue,
      );
      expect(
        isSameStoragePath(r'D:\JMlis\offline', r'D:\JMlis\Offline', caseInsensitive: false),
        isFalse,
      );
      expect(
        isNestedStoragePath(r'D:\', r'D:\JMlis', caseInsensitive: true),
        isTrue,
      );
      expect(
        isNestedStoragePath(r'D:\JM', r'D:\JM2', caseInsensitive: true),
        isFalse,
      );
      expect(
        isNestedStoragePath(r'D:\JM', r'D:\JM\sub', caseInsensitive: true),
        isTrue,
      );
      expect(
        isNestedStoragePath(r'D:\JM', r'd:\jm', caseInsensitive: true),
        isFalse,
      );
    });

    test('rewriteMigratedOfflinePath handles bare paths, file://, remote, and unrelated paths', () {
      expect(
        rewriteMigratedOfflinePath('', r'C:\Users\A\Documents\offline', r'D:\JMlis\offline'),
        '',
      );
      expect(
        rewriteMigratedOfflinePath(
          'https://cdn.example.com/123.jpg',
          r'C:\Users\A\Documents\offline',
          r'D:\JMlis\offline',
        ),
        'https://cdn.example.com/123.jpg',
      );
      expect(
        rewriteMigratedOfflinePath(
          'offline://12345/1',
          r'C:\Users\A\Documents\offline',
          r'D:\JMlis\offline',
        ),
        'offline://12345/1',
      );
      expect(
        rewriteMigratedOfflinePath(
          r'C:\Users\A\Documents\offline\covers\123.jpg',
          r'c:\users\a\documents\offline',
          r'D:\JMlis\offline',
          caseInsensitive: true,
        ),
        r'D:\JMlis\offline\covers\123.jpg',
      );
      expect(
        rewriteMigratedOfflinePath(
          r'file://C:\Users\A\Documents\offline/covers/123.jpg',
          r'C:\Users\A\Documents\offline',
          r'E:\Manga',
          caseInsensitive: true,
        ),
        r'file://E:\Manga\covers\123.jpg',
      );
      expect(
        rewriteMigratedOfflinePath(
          r'C:\Other\covers\123.jpg',
          r'C:\Users\A\Documents\offline',
          r'D:\JMlis\offline',
          caseInsensitive: true,
        ),
        r'C:\Other\covers\123.jpg',
      );
    });

    test('formatOfflineStorageBytes formats units cleanly', () {
      expect(formatOfflineStorageBytes(0), '0 B');
      expect(formatOfflineStorageBytes(512), '512 B');
      expect(formatOfflineStorageBytes(2048), '2.00 KB');
      expect(formatOfflineStorageBytes(15 * 1024 * 1024), '15.0 MB');
      expect(formatOfflineStorageBytes(200 * 1024 * 1024), '200 MB');
    });
  });

  group('Detection and migration', () {
    late Directory tempBase;

    setUp(() async {
      tempBase = await Directory.systemTemp.createTemp('jmlis_offline_helper_test_');
    });

    tearDown(() async {
      if (await tempBase.exists()) {
        await tempBase.delete(recursive: true);
      }
    });

    test('hasOfflineStorageContent ignores empty and unrelated files', () async {
      final dir = Directory('${tempBase.path}${Platform.pathSeparator}src');
      expect(await hasOfflineStorageContent(dir), isFalse);

      await dir.create(recursive: true);
      expect(await hasOfflineStorageContent(dir), isFalse);

      await File('${dir.path}${Platform.pathSeparator}notes.txt').writeAsString('hi');
      expect(await hasOfflineStorageContent(dir), isFalse);

      await File('${dir.path}${Platform.pathSeparator}albums.json').writeAsString('{}');
      expect(await hasOfflineStorageContent(dir), isTrue);
    });

    test('migrateOfflineStorageSync moves chapters/covers, rewrites paths, merges metadata, preserves unrelated files', () async {
      final sep = Platform.pathSeparator;
      final src = Directory('${tempBase.path}${sep}old_offline');
      final dst = Directory('${tempBase.path}${sep}new_offline');
      await src.create(recursive: true);
      await dst.create(recursive: true);

      // Unrelated user file & directory in source must stay untouched.
      final unrelatedFile = File('${src.path}${sep}unrelated.txt');
      await unrelatedFile.writeAsString('keep me');
      final unrelatedDir = Directory('${src.path}${sep}misc_docs');
      await unrelatedDir.create();
      await File('${unrelatedDir.path}${sep}readme.md').writeAsString('stay');

      // Source chapter + cover + metadata
      final srcChDir = Directory('${src.path}${sep}1001');
      await srcChDir.create();
      await File('${srcChDir.path}${sep}1.jpg').writeAsBytes([1, 2, 3, 4]);
      await File('${srcChDir.path}${sep}2.webp').writeAsBytes([5, 6, 7]);

      final srcCoversDir = Directory('${src.path}${sep}covers');
      await srcCoversDir.create();
      final srcCoverFile = File('${srcCoversDir.path}${sep}100.jpg');
      await srcCoverFile.writeAsBytes([9, 8, 7]);

      await File('${src.path}${sep}albums.json').writeAsString(jsonEncode({
        '100': {
          'album_id': '100',
          'title': 'Source Comic',
          'local_cover_path': srcCoverFile.path,
          'cover_url': 'file://${srcCoverFile.path}',
        },
        '200': {
          'album_id': '200',
          'title': 'Old Copy',
          'local_cover_path': '',
          'cover_url': 'https://cdn.example.com/200.jpg',
        },
      }));
      await File('${src.path}${sep}index.json').writeAsString(jsonEncode({
        '1001': {
          'album_id': '100',
          'photo_id': '1001',
          'local_cover_path': srcCoverFile.path,
          'cover_url': 'file://${srcCoverFile.path}',
          'page_count': 2,
        },
      }));
      await File('${src.path}${sep}folders.json').writeAsString(jsonEncode([
        {'folder_id': 'f1', 'name': 'Favorites'},
      ]));
      await File('${src.path}${sep}tasks.json').writeAsString(jsonEncode([
        {'task_id': '100:1001', 'photo_id': '1001', 'status': 'completed'},
      ]));

      // Existing target metadata should be preserved/merged.
      await File('${dst.path}${sep}albums.json').writeAsString(jsonEncode({
        '200': {
          'album_id': '200',
          'title': 'Target Wins',
          'local_cover_path': '',
          'cover_url': 'https://cdn.example.com/200.jpg',
        },
      }));
      await File('${dst.path}${sep}folders.json').writeAsString(jsonEncode([
        {'folder_id': 'f2', 'name': 'Existing Folder'},
      ]));
      await File('${dst.path}${sep}tasks.json').writeAsString(jsonEncode([
        {'task_id': '200:2001', 'photo_id': '2001', 'status': 'completed'},
      ]));

      final result = migrateOfflineStorageSync(
        OfflineMigrationArgs(sourceRoot: src.path, targetRoot: dst.path),
      );

      expect(result.movedFiles, greaterThanOrEqualTo(7));
      expect(result.cleanupWarnings, isEmpty);
      expect(await File('${dst.path}${sep}1001${sep}1.jpg').readAsBytes(), [1, 2, 3, 4]);
      expect(await File('${dst.path}${sep}1001${sep}2.webp').readAsBytes(), [5, 6, 7]);
      expect(await File('${dst.path}${sep}covers${sep}100.jpg').readAsBytes(), [9, 8, 7]);

      final expectedNewCover = '${normalizeOfflineStoragePath(dst.path)}${sep}covers${sep}100.jpg';
      final dstAlbums = jsonDecode(await File('${dst.path}${sep}albums.json').readAsString()) as Map;
      expect(dstAlbums['100']['local_cover_path'], expectedNewCover);
      expect(dstAlbums['100']['cover_url'], 'file://$expectedNewCover');
      expect(dstAlbums['200']['title'], 'Target Wins');

      final dstIndex = jsonDecode(await File('${dst.path}${sep}index.json').readAsString()) as Map;
      expect(dstIndex['1001']['local_cover_path'], expectedNewCover);
      expect(dstIndex['1001']['cover_url'], 'file://$expectedNewCover');

      final dstFolders = jsonDecode(await File('${dst.path}${sep}folders.json').readAsString()) as List;
      expect(dstFolders.map((e) => e['folder_id']).toSet(), {'f1', 'f2'});

      final dstTasks = jsonDecode(await File('${dst.path}${sep}tasks.json').readAsString()) as List;
      expect(dstTasks.map((e) => e['task_id']).toSet(), {'100:1001', '200:2001'});

      // Migrated items cleaned from source, unrelated files kept
      expect(await srcChDir.exists(), isFalse);
      expect(await srcCoversDir.exists(), isFalse);
      expect(await File('${src.path}${sep}albums.json').exists(), isFalse);
      expect(await unrelatedFile.exists(), isTrue);
      expect(await unrelatedDir.exists(), isTrue);
      expect(await computeOfflineStorageBytes(dst), greaterThan(0));
    });

    test('migrateOfflineStorageSync rejects identical or nested directories', () {
      final sep = Platform.pathSeparator;
      final parent = '${tempBase.path}${sep}parent';
      final child = '$parent${sep}child';

      expect(
        () => migrateOfflineStorageSync(OfflineMigrationArgs(sourceRoot: parent, targetRoot: parent)),
        throwsArgumentError,
      );
      expect(
        () => migrateOfflineStorageSync(OfflineMigrationArgs(sourceRoot: parent, targetRoot: child)),
        throwsArgumentError,
      );
      expect(
        () => migrateOfflineStorageSync(OfflineMigrationArgs(sourceRoot: child, targetRoot: parent)),
        throwsArgumentError,
      );
    });
  });
}
