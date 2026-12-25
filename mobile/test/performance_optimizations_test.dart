import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmlis/core/network/jm_image_decoder.dart';
import 'package:jmlis/core/network/jm_skia_image_provider.dart';
import 'package:jmlis/core/utils/worker_pool.dart';
import 'package:jmlis/data/models/comic_models.dart';
import 'package:jmlis/data/sources/direct_jm_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

int _squareWorker(int n) {
  if (n < 0) {
    throw ArgumentError('negative input: $n');
  }
  return n * n;
}

class _ControllableImageAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options, Future<void>? cancelFuture) handler;
  final List<String> requestedHosts = <String>[];

  _ControllableImageAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requestedHosts.add(options.uri.host);
    return handler(options, cancelFuture);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('BackgroundWorkerPool', () {
    test('executes concurrent tasks on pooled workers and recovers from task exceptions', () async {
      final pool = BackgroundWorkerPool(maxWorkers: 2);
      try {
        final results = await Future.wait(
          List.generate(8, (i) => pool.run<int, int>(_squareWorker, i + 1)),
        );
        expect(results, equals([1, 4, 9, 16, 25, 36, 49, 64]));
        expect(pool.activeWorkerCount, lessThanOrEqualTo(2));

        // Failing task must propagate error without killing or deadlocking the pool.
        await expectLater(
          pool.run<int, int>(_squareWorker, -5),
          throwsA(isA<StateError>()),
        );
        expect(await pool.run<int, int>(_squareWorker, 9), 81);
      } finally {
        pool.dispose();
      }

      await expectLater(
        pool.run<int, int>(_squareWorker, 2),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('JmSkiaImageProvider geometry & bounds', () {
    test('computeJmStripSlices partitions full height with zero gaps or overlaps', () {
      for (final pair in const [(73, 6), (103, 8), (2000, 10), (1999, 12)]) {
        final h = pair.$1;
        final num = pair.$2;
        final slices = computeJmStripSlices(h, num);
        expect(slices.length, num);

        final srcCovered = List<bool>.filled(h, false);
        final dstCovered = List<bool>.filled(h, false);
        for (final s in slices) {
          expect(s.sliceHeight, greaterThan(0));
          for (var y = s.ySrc; y < s.ySrc + s.sliceHeight; y++) {
            expect(srcCovered[y], isFalse, reason: 'duplicate src row $y for h=$h num=$num');
            srcCovered[y] = true;
          }
          for (var y = s.yDst; y < s.yDst + s.sliceHeight; y++) {
            expect(dstCovered[y], isFalse, reason: 'duplicate dst row $y for h=$h num=$num');
            dstCovered[y] = true;
          }
        }
        expect(srcCovered.every((v) => v), isTrue);
        expect(dstCovered.every((v) => v), isTrue);
      }
    });

    test('resolveUnscrambledTargetSize clamps ultra-tall strips to GPU safe height', () {
      final tall = resolveUnscrambledTargetSize(
        srcWidth: 1280,
        srcHeight: 16000,
        targetWidth: 1200,
        maxTextureExtent: 8192,
      );
      expect(tall.height, 8192);
      expect(tall.width, lessThanOrEqualTo(1200));
      expect((tall.width / tall.height - 1280 / 16000).abs(), lessThan(0.005));

      final normal = resolveUnscrambledTargetSize(
        srcWidth: 1600,
        srcHeight: 2400,
        targetWidth: 800,
        maxTextureExtent: 8192,
      );
      expect(normal.width, 800);
      expect(normal.height, 1200);
    });

    test('isEligibleForDirectStripBlit filters by size and scrambleNum', () {
      expect(
        isEligibleForDirectStripBlit(
          srcWidth: 1080,
          srcHeight: 1600,
          scrambleNum: 10,
          targetWidth: 1080,
        ),
        isTrue,
      );
      expect(
        isEligibleForDirectStripBlit(
          srcWidth: 1080,
          srcHeight: 1600,
          scrambleNum: 0,
          targetWidth: 1080,
        ),
        isFalse,
      );
      expect(
        isEligibleForDirectStripBlit(
          srcWidth: 1080,
          srcHeight: 5000,
          scrambleNum: 10,
          targetWidth: 1080,
        ),
        isFalse,
      );
      expect(
        isEligibleForDirectStripBlit(
          srcWidth: 2400,
          srcHeight: 3000,
          scrambleNum: 10,
          targetWidth: 1080,
        ),
        isFalse,
      );
    });
  });

  group('DirectJmSource foreground hedged CDN fetch', () {
    const validJpeg = <int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46];

    test('hedges to secondary CDN when primary stalls, cancels primary without demoting it', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_last_fast_api_domains': ['api.test'],
        'direct_jm_last_fast_image_domains': ['slow.cdn.test', 'fast.cdn.test'],
      });
      var primaryCancelled = false;
      final adapter = _ControllableImageAdapter((options, cancelFuture) async {
        if (options.uri.host == 'slow.cdn.test') {
          final c = Completer<ResponseBody>();
          cancelFuture?.then((_) {
            primaryCancelled = true;
            if (!c.isCompleted) {
              c.completeError(
                DioException.requestCancelled(requestOptions: options, reason: 'hedged'),
              );
            }
          });
          return c.future;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return ResponseBody.fromBytes(
          validJpeg,
          200,
          headers: {Headers.contentTypeHeader: ['image/jpeg']},
        );
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final source = DirectJmSource(
        dio: dio,
        enableBackgroundProbe: false,
        foregroundHedgeDelay: const Duration(milliseconds: 40),
      );
      await source.getDomainSnapshot();

      final res = await source.fetchChapterImageRaw(
        const ChapterImageItem(
          index: 1,
          url: 'https://slow.cdn.test/media/photos/100000/00001.jpg',
          scrambleId: 220980,
        ),
        foreground: true,
      );

      expect(res.bytes, equals(Uint8List.fromList(validJpeg)));
      expect(adapter.requestedHosts, equals(['slow.cdn.test', 'fast.cdn.test']));
      // Allow microtask for cancellation callback to observe cancellation.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(primaryCancelled, isTrue);
      // Cancelled primary must NOT be demoted as unhealthy.
      final status = await source.getDomainStatus();
      expect(status.demotedImage, isNot(contains('slow.cdn.test')));
    });

    test('fast primary completes without launching secondary CDN', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_last_fast_api_domains': ['api.test'],
        'direct_jm_last_fast_image_domains': ['fast1.cdn.test', 'fast2.cdn.test'],
      });
      final adapter = _ControllableImageAdapter((options, _) async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return ResponseBody.fromBytes(
          validJpeg,
          200,
          headers: {Headers.contentTypeHeader: ['image/jpeg']},
        );
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final source = DirectJmSource(
        dio: dio,
        enableBackgroundProbe: false,
        foregroundHedgeDelay: const Duration(milliseconds: 120),
      );
      await source.getDomainSnapshot();

      final res = await source.fetchChapterImageRaw(
        const ChapterImageItem(
          index: 1,
          url: 'https://fast1.cdn.test/media/photos/100000/00001.jpg',
          scrambleId: 220980,
        ),
        foreground: true,
      );

      expect(res.bytes, equals(Uint8List.fromList(validJpeg)));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(adapter.requestedHosts, equals(['fast1.cdn.test']));
    });

    test('parent CancelToken cancels hedged pair cleanly without demoting hosts', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_last_fast_api_domains': ['api.test'],
        'direct_jm_last_fast_image_domains': ['hang1.cdn.test', 'hang2.cdn.test'],
      });
      final adapter = _ControllableImageAdapter((options, cancelFuture) async {
        final c = Completer<ResponseBody>();
        cancelFuture?.then((_) {
          if (!c.isCompleted) {
            c.completeError(
              DioException.requestCancelled(requestOptions: options, reason: 'parent'),
            );
          }
        });
        return c.future;
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final source = DirectJmSource(
        dio: dio,
        enableBackgroundProbe: false,
        foregroundHedgeDelay: const Duration(milliseconds: 20),
      );
      await source.getDomainSnapshot();

      final token = CancelToken();
      final fut = source.fetchChapterImageRaw(
        const ChapterImageItem(
          index: 1,
          url: 'https://hang1.cdn.test/media/photos/100000/00001.jpg',
          scrambleId: 220980,
        ),
        cancelToken: token,
        foreground: true,
      );

      await Future<void>.delayed(const Duration(milliseconds: 45));
      token.cancel('left chapter');

      await expectLater(
        fut,
        throwsA(predicate<Object>((e) => e is DioException && CancelToken.isCancel(e))),
      );
      final status = await source.getDomainStatus();
      expect(status.demotedImage, isEmpty);
    });
  });

  group('JmDirectScrambledImage widget lifecycle', () {
    testWidgets('renders scrambled static PNG via direct strip blit and disposes cleanly', (tester) async {
      final pngImg = img.Image(width: 24, height: 60);
      for (var y = 0; y < 60; y++) {
        final c = y < 30 ? img.ColorRgb8(255, 0, 0) : img.ColorRgb8(0, 0, 255);
        for (var x = 0; x < 24; x++) {
          pngImg.setPixel(x, y, c);
        }
      }
      final bytes = Uint8List.fromList(img.encodePng(pngImg));
      final provider = JmDirectScrambledImageProvider(
        cacheKey: 'test_direct_static_1',
        bytes: bytes,
        scrambleNum: 6,
      );

      double? reportedAspect;
      Object? caughtErr;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 120,
            child: JmDirectScrambledImage(
              provider: provider,
              fit: BoxFit.fitWidth,
              onAspectRatio: (r) => reportedAspect = r,
              errorBuilder: (_, err, __) {
                caughtErr = err;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        final c = Completer<void>();
        final stream = provider.resolve(ImageConfiguration.empty);
        late final ImageStreamListener l;
        l = ImageStreamListener(
          (info, _) {
            info.dispose();
            if (!c.isCompleted) c.complete();
          },
          onError: (e, st) {
            if (!c.isCompleted) c.completeError(e, st);
          },
        );
        stream.addListener(l);
        try {
          await c.future.timeout(const Duration(seconds: 5));
        } finally {
          stream.removeListener(l);
        }
      });
      await tester.pump();

      expect(caughtErr, isNull);
      expect(provider.isAnimated, isFalse);
      expect(reportedAspect, isNotNull);
      expect((reportedAspect! - (24 / 60)).abs(), lessThan(0.01));
      expect(find.byType(CustomPaint), findsWidgets);

      // Unmount and verify clean disposal with zero pending exceptions.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await provider.evict();
    });

    testWidgets('createOptimalJmImageProvider, JmUnscrambledImageProvider, and Skia decodeStrips all succeed cleanly', (tester) async {
      const w = 24;
      const h = 62;
      const num = 6;
      final orig = img.Image(width: w, height: h);
      for (var y = 0; y < h; y++) {
        final c = y < h ~/ 2 ? img.ColorRgb8(255, 0, 0) : img.ColorRgb8(0, 0, 255);
        for (var x = 0; x < w; x++) {
          orig.setPixel(x, y, c);
        }
      }
      final scrambled = img.Image(width: w, height: h);
      final over = h % num;
      final baseMove = h ~/ num;
      for (var i = 0; i < num; i++) {
        final ySrc = baseMove * i + (i == 0 ? 0 : over);
        final yDst = h - (baseMove * (i + 1)) - over;
        final sliceH = i == 0 ? baseMove + over : baseMove;
        final crop = img.copyCrop(orig, x: 0, y: ySrc, width: w, height: sliceH);
        img.compositeImage(scrambled, crop, dstX: 0, dstY: yDst);
      }
      final scrambledPng = Uint8List.fromList(img.encodePng(scrambled));

      await tester.runAsync(() async {
        // 1) Normal size selects zero-copy direct-blit provider.
        final directProv = await createOptimalJmImageProvider(
          cacheKey: 'opt_direct_1',
          bytes: scrambledPng,
          scrambleNum: num,
          targetWidth: 100,
        );
        expect(directProv, isA<JmDirectScrambledImageProvider>());

        // 2) Target width much smaller than source selects offscreen downscaled provider.
        final downscaledProv = await createOptimalJmImageProvider(
          cacheKey: 'opt_downscale_1',
          bytes: scrambledPng,
          scrambleNum: num,
          targetWidth: 10,
        );
        expect(downscaledProv, isA<JmUnscrambledImageProvider>());

        // 3) Resolve both passthrough and unscrambled providers cleanly (zero double-dispose).
        for (final p in <ImageProvider>[
          downscaledProv,
          JmUnscrambledImageProvider(
            cacheKey: 'opt_passthrough_1',
            bytes: scrambledPng,
            scrambleNum: 0,
            targetWidth: 12,
          ),
        ]) {
          final c = Completer<ImageInfo>();
          final s = p.resolve(ImageConfiguration.empty);
          late final ImageStreamListener l;
          l = ImageStreamListener(
            (info, _) {
              if (!c.isCompleted) {
                c.complete(info);
              } else {
                info.dispose();
              }
            },
            onError: (e, st) {
              if (!c.isCompleted) c.completeError(e, st);
            },
          );
          s.addListener(l);
          try {
            final info = await c.future.timeout(const Duration(seconds: 5));
            expect(info.image.width, greaterThan(0));
            info.dispose();
          } finally {
            s.removeListener(l);
            await p.evict();
          }
        }

        // 4) Skia-accelerated offline decodeStrips restores top=red, bottom=blue cleanly.
        final restoredJpeg = await JmImageDecoder.decodeStrips(scrambledPng, num);
        final restored = img.decodeImage(restoredJpeg)!;
        expect(restored.width, w);
        expect(restored.height, h);
        final top = restored.getPixel(12, 4);
        final bottom = restored.getPixel(12, h - 4);
        expect(top.r > 200 && top.b < 60, isTrue);
        expect(bottom.b > 200 && bottom.r < 60, isTrue);
      });
    });
  });
}
