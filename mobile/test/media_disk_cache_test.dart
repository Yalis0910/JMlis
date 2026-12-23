import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/storage/media_disk_cache.dart';

class _CountingAdapter implements HttpClientAdapter {
  int calls = 0;
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _CountingAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    calls++;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('jmlis_media_cache_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('putBytes, peekFileSync, getFile, invalidate, and clearAll work end-to-end', () async {
    final cache = MediaDiskCache(baseDir: tempDir);
    await cache.ensureInitialized();

    expect(cache.peekFileSync(MediaDiskCache.bucketCovers, 'k1'), isNull);
    expect(await cache.getFile(MediaDiskCache.bucketCovers, 'k1'), isNull);

    final data = Uint8List.fromList([1, 2, 3, 4, 5]);
    final saved = await cache.putBytes(MediaDiskCache.bucketCovers, 'k1', data);
    expect(await saved.exists(), isTrue);

    final syncHit = cache.peekFileSync(MediaDiskCache.bucketCovers, 'k1');
    expect(syncHit, isNotNull);
    expect(await syncHit!.readAsBytes(), equals(data));

    final stats = await cache.getStats();
    expect(stats.coverFiles, 1);
    expect(stats.coverBytes, 5);
    expect(stats.pageFiles, 0);

    await cache.invalidate(MediaDiskCache.bucketCovers, 'k1');
    expect(cache.peekFileSync(MediaDiskCache.bucketCovers, 'k1'), isNull);
    expect(await cache.getFile(MediaDiskCache.bucketCovers, 'k1'), isNull);

    await cache.putBytes(MediaDiskCache.bucketPages, 'p1', Uint8List.fromList([9, 9]));
    await cache.clearAll();
    final after = await cache.getStats();
    expect(after.totalFiles, 0);
    expect(after.totalBytes, 0);
  });

  test('evicts least-recently-used entries when maxFiles or maxBytes exceeded', () async {
    final cache = MediaDiskCache(
      baseDir: tempDir,
      maxCoverFiles: 2,
      maxCoverBytes: 100,
    );
    await cache.putBytes(MediaDiskCache.bucketCovers, 'a', Uint8List(30));
    await cache.putBytes(MediaDiskCache.bucketCovers, 'b', Uint8List(30));
    // Touch 'a' so 'b' becomes LRU
    expect(await cache.getFile(MediaDiskCache.bucketCovers, 'a'), isNotNull);
    await cache.putBytes(MediaDiskCache.bucketCovers, 'c', Uint8List(30));

    expect(await cache.getFile(MediaDiskCache.bucketCovers, 'a'), isNotNull);
    expect(await cache.getFile(MediaDiskCache.bucketCovers, 'b'), isNull);
    expect(await cache.getFile(MediaDiskCache.bucketCovers, 'c'), isNotNull);

    // Byte cap eviction: adding 80 bytes evicts 'a' and 'c' (total would exceed 100)
    await cache.putBytes(MediaDiskCache.bucketCovers, 'big', Uint8List(80));
    expect(await cache.getFile(MediaDiskCache.bucketCovers, 'a'), isNull);
    expect(await cache.getFile(MediaDiskCache.bucketCovers, 'c'), isNull);
    expect(await cache.getFile(MediaDiskCache.bucketCovers, 'big'), isNotNull);
  });

  test('fetchAndCache singleflights duplicate requests and falls back across URLs', () async {
    const validJpeg = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10];
    final adapter = _CountingAdapter((options) async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (options.uri.host == 'bad.test') {
        return ResponseBody.fromString('error', 500);
      }
      return ResponseBody.fromBytes(
        validJpeg,
        200,
        headers: {
          Headers.contentTypeHeader: ['image/jpeg'],
        },
      );
    });
    final dio = Dio()..httpClientAdapter = adapter;
    final cache = MediaDiskCache(baseDir: tempDir, dio: dio);

    final results = await Future.wait([
      cache.fetchAndCache(
        bucketName: MediaDiskCache.bucketCovers,
        key: 'cover|/media/albums/1_3x4.jpg',
        urls: [
          'https://bad.test/media/albums/1_3x4.jpg',
          'https://good.test/media/albums/1_3x4.jpg',
        ],
      ),
      cache.fetchAndCache(
        bucketName: MediaDiskCache.bucketCovers,
        key: 'cover|/media/albums/1_3x4.jpg',
        urls: [
          'https://bad.test/media/albums/1_3x4.jpg',
          'https://good.test/media/albums/1_3x4.jpg',
        ],
      ),
    ]);

    expect(results[0], isNotNull);
    expect(results[1], isNotNull);
    expect(await results[0]!.readAsBytes(), equals(validJpeg));
    // Singleflight: only 1 failed attempt + 1 succeeded attempt across both callers
    expect(adapter.calls, 2);
  });

  test('fetchAndCache rejects HTTP 200 HTML responses and falls back to valid image URL', () async {
    const validJpeg = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10];
    final adapter = _CountingAdapter((options) async {
      if (options.uri.host == 'html-ct.test') {
        return ResponseBody.fromString(
          '<html>blocked</html>',
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      }
      if (options.uri.host == 'html-raw.test') {
        return ResponseBody.fromString('<html>blocked</html>', 200);
      }
      return ResponseBody.fromBytes(
        validJpeg,
        200,
        headers: {
          Headers.contentTypeHeader: ['image/jpeg'],
        },
      );
    });
    final dio = Dio()..httpClientAdapter = adapter;
    final cache = MediaDiskCache(baseDir: tempDir, dio: dio);

    final file = await cache.fetchAndCache(
      bucketName: MediaDiskCache.bucketCovers,
      key: 'cover|/media/albums/html_3x4.jpg',
      urls: [
        'https://html-ct.test/media/albums/html_3x4.jpg',
        'https://html-raw.test/media/albums/html_3x4.jpg',
        'https://valid.test/media/albums/html_3x4.jpg',
      ],
    );
    expect(file, isNotNull);
    expect(await file!.readAsBytes(), equals(validJpeg));
    expect(adapter.calls, 3);
  });

  test('cancelling one singleflight caller does not abort other callers', () async {
    const validJpeg = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10];
    final adapter = _CountingAdapter((options) async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
      return ResponseBody.fromBytes(
        validJpeg,
        200,
        headers: {
          Headers.contentTypeHeader: ['image/jpeg'],
        },
      );
    });
    final dio = Dio()..httpClientAdapter = adapter;
    final cache = MediaDiskCache(baseDir: tempDir, dio: dio);

    final tokenA = CancelToken();
    final fA = cache.fetchAndCache(
      bucketName: MediaDiskCache.bucketCovers,
      key: 'cover|/media/albums/shared_3x4.jpg',
      urls: ['https://good.test/media/albums/shared_3x4.jpg'],
      cancelToken: tokenA,
    );
    final fB = cache.fetchAndCache(
      bucketName: MediaDiskCache.bucketCovers,
      key: 'cover|/media/albums/shared_3x4.jpg',
      urls: ['https://good.test/media/albums/shared_3x4.jpg'],
    );

    tokenA.cancel('caller A left screen');
    final resA = await fA;
    final resB = await fB;

    expect(resA, isNull);
    expect(resB, isNotNull);
    expect(await resB!.readAsBytes(), equals(validJpeg));
    expect(adapter.calls, 1);
  });

  test('clearAll invalidates generation so in-flight fetch does not write stale file', () async {
    const validJpeg = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10];
    final adapter = _CountingAdapter((options) async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
      return ResponseBody.fromBytes(
        validJpeg,
        200,
        headers: {
          Headers.contentTypeHeader: ['image/jpeg'],
        },
      );
    });
    final dio = Dio()..httpClientAdapter = adapter;
    final cache = MediaDiskCache(baseDir: tempDir, dio: dio);

    final fetchFuture = cache.fetchAndCache(
      bucketName: MediaDiskCache.bucketCovers,
      key: 'cover|/media/albums/stale_3x4.jpg',
      urls: ['https://good.test/media/albums/stale_3x4.jpg'],
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await cache.clearAll();
    final res = await fetchFuture;

    expect(res, isNull);
    expect(await cache.getFile(MediaDiskCache.bucketCovers, 'cover|/media/albums/stale_3x4.jpg'), isNull);
    expect((await cache.getStats()).totalFiles, 0);
  });
}
