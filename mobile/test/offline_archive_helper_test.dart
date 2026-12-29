import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/data/repositories/offline_archive_helper.dart';

void main() {
  test('compareNaturalStrings and sanitizeArchivePathSegments handle edge cases', () {
    final names = ['10.jpg', '2.jpg', '1.png', '11.webp'];
    names.sort(compareNaturalStrings);
    expect(names, ['1.png', '2.jpg', '10.jpg', '11.webp']);

    expect(sanitizeArchivePathSegments('../escape.jpg'), isNull);
    expect(sanitizeArchivePathSegments('ch1/../../secret.jpg'), isNull);
    expect(sanitizeArchivePathSegments('__MACOSX/._01.jpg'), isNull);
    expect(sanitizeArchivePathSegments('.DS_Store'), isNull);
    expect(sanitizeArchivePathSegments('ch 1/001.webp'), ['ch 1', '001.webp']);

    expect(detectOfflineImageExtension([0x47, 0x49, 0x46, 0x38, 0x39, 0x61]), '.gif');
    expect(detectOfflineImageExtension([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]), '.webp');
    expect(detectOfflineImageExtension([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), '.png');
    expect(detectOfflineImageExtension([0xFF, 0xD8, 0xFF, 0xE0]), '.jpg');
  });

  test('importZipOrCbzSync rejects .rar, .7z, and .pdf', () {
    for (final ext in ['rar', '7z', 'pdf']) {
      expect(
        () => importZipOrCbzSync(
          ImportArchiveArgs(
            archivePath: '/tmp/sample.$ext',
            originalFileName: 'sample.$ext',
            offlineRootPath: '/tmp/offline',
            nowMs: 1000,
          ),
        ),
        throwsA(isA<FormatException>()),
      );
    }
  });

  test('importZipOrCbzSync extracts multi-chapter CBZ losslessly and roundtrips via exportAlbumArchiveSync', () {
    final tempDir = Directory.systemTemp.createTempSync('jmlis_archive_test_');
    try {
      final srcDir = Directory('${tempDir.path}/src')..createSync();
      final offlineRoot = Directory('${tempDir.path}/offline')..createSync();

      // Build synthetic multi-chapter archive under a shared wrapper folder
      final p1 = File('${srcDir.path}/p1.png')..writeAsBytesSync([137, 80, 78, 71, 1, 2]);
      final p2 = File('${srcDir.path}/p2.webp')..writeAsBytesSync([82, 73, 70, 70, 3, 4]);
      final p3 = File('${srcDir.path}/p3.jpg')..writeAsBytesSync([255, 216, 255, 224, 5, 6]);
      final junk = File('${srcDir.path}/junk.bin')..writeAsBytesSync([9, 9, 9]);

      final srcCbz = File('${tempDir.path}/[JM123456] Test Comic.cbz');
      final encoder = ZipFileEncoder();
      encoder.create(srcCbz.path, level: 0);
      encoder.addFileSync(p1, 'WrapperTitle/第 10 话/1.png', 0);
      encoder.addFileSync(p2, 'WrapperTitle/第 2 话/10.webp', 0);
      encoder.addFileSync(p3, 'WrapperTitle/第 2 话/2.jpg', 0);
      encoder.addFileSync(junk, '__MACOSX/WrapperTitle/._1.png', 0);
      encoder.closeSync();

      final imported = importZipOrCbzSync(
        ImportArchiveArgs(
          archivePath: srcCbz.path,
          originalFileName: '[JM123456] Test Comic.cbz',
          offlineRootPath: offlineRoot.path,
          folderId: 'folder_a',
          nowMs: 10000,
        ),
      );

      expect(imported.albumId, '123456');
      expect(imported.chapterCount, 2);
      expect(imported.totalPages, 3);
      expect(imported.albumMetaJson['folder_id'], 'folder_a');

      // Chapter order should be natural: '第 2 话' then '第 10 话'
      final ch1 = imported.chaptersJson[0];
      final ch2 = imported.chaptersJson[1];
      expect(ch1['chapter_title'], '第 2 话');
      expect(ch2['chapter_title'], '第 10 话');

      final ch1Dir = Directory('${offlineRoot.path}/${ch1['photo_id']}');
      expect(File('${ch1Dir.path}/1.jpg').readAsBytesSync(), [255, 216, 255, 224, 5, 6]);
      expect(File('${ch1Dir.path}/2.webp').readAsBytesSync(), [82, 73, 70, 70, 3, 4]);

      // Export to CBZ with metadata embedded
      final exportOut = '${tempDir.path}/exported.cbz';
      exportAlbumArchiveSync(
        ExportArchiveArgs(
          albumId: imported.albumId,
          title: 'Custom Export Title',
          author: 'Author Name',
          format: 'cbz',
          outputFilePath: exportOut,
          exportedAtMs: 20000,
          chapters: [
            ExportChapterInput(
              photoId: ch1['photo_id'] as String,
              chapterTitle: ch1['chapter_title'] as String,
              chapterIndex: 1,
              chapterDirPath: '${offlineRoot.path}/${ch1['photo_id']}',
            ),
            ExportChapterInput(
              photoId: ch2['photo_id'] as String,
              chapterTitle: ch2['chapter_title'] as String,
              chapterIndex: 2,
              chapterDirPath: '${offlineRoot.path}/${ch2['photo_id']}',
            ),
          ],
        ),
      );

      expect(File(exportOut).existsSync(), isTrue);

      // Re-import exported CBZ into a clean album and verify metadata + pages roundtrip
      final offlineRoot2 = Directory('${tempDir.path}/offline2')..createSync();
      final reimported = importZipOrCbzSync(
        ImportArchiveArgs(
          archivePath: exportOut,
          originalFileName: 'exported.cbz',
          offlineRootPath: offlineRoot2.path,
          nowMs: 30000,
        ),
      );

      expect(reimported.albumId, '123456');
      expect(reimported.title, 'Custom Export Title');
      expect(reimported.albumMetaJson['author'], 'Author Name');
      expect(reimported.chapterCount, 2);
      expect(reimported.chaptersJson[0]['chapter_title'], '第 2 话');
      expect(reimported.chaptersJson[1]['chapter_title'], '第 10 话');
      expect(
        File('${offlineRoot2.path}/${reimported.chaptersJson[0]['photo_id']}/1.jpg').readAsBytesSync(),
        [255, 216, 255, 224, 5, 6],
      );

      // Verify .jmlis-meta.json is valid JSON inside exported archive
      final stream = InputFileStream(exportOut);
      try {
        final decoded = ZipDecoder().decodeStream(stream);
        final metaEntry = decoded.files.firstWhere((f) => f.name == '.jmlis-meta.json');
        final metaJson = jsonDecode(utf8.decode(metaEntry.readBytes()!)) as Map<String, dynamic>;
        expect(metaJson['title'], 'Custom Export Title');
      } finally {
        stream.closeSync();
      }
    } finally {
      tempDir.deleteSync(recursive: true);
    }
  });
}
