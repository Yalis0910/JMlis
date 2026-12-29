import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/data/models/comic_models.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';
import 'package:jmlis/presentation/reader/reader_screen.dart';

class _PendingImageProvider extends ImageProvider<_PendingImageProvider> {
  const _PendingImageProvider();

  @override
  Future<_PendingImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_PendingImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(_PendingImageProvider key, ImageDecoderCallback decode) {
    return OneFrameImageStreamCompleter(Completer<ImageInfo>().future);
  }
}

void main() {
  test('ChapterImageItem preserves optional localPath for offline chapters', () {
    const item = ChapterImageItem(
      index: 12,
      url: 'offline://imp_abc_c1/12',
      scrambleId: 0,
      localPath: '/data/user/0/com.jmlis.app/app_flutter/offline/imp_abc_c1/12.webp',
    );
    expect(item.index, 12);
    expect(item.localPath, '/data/user/0/com.jmlis.app/app_flutter/offline/imp_abc_c1/12.webp');
  });

  group('resolveVerticalCurrentPage', () {
    test('returns first visible page at scroll top and avoids ratio-based jumps', () {
      final page = resolveVerticalCurrentPage(
        visibleExtents: const [
          VerticalPageExtent(index: 0, top: 0, bottom: 520),
          VerticalPageExtent(index: 1, top: 520, bottom: 1040),
        ],
        viewportHeight: 800,
        scrollOffset: 0,
        maxScrollExtent: 150000,
        itemCount: 300,
      );
      expect(page, 0);
    });

    test('tracks page under upper reading anchor monotonically despite variable heights', () {
      // Suppose items 0..99 were tall strips and items 100..102 are currently in viewport.
      // Ratio-based offset/maxExtent would have jumped wildly; viewport tracking picks item 101.
      final page = resolveVerticalCurrentPage(
        visibleExtents: const [
          VerticalPageExtent(index: 99, top: -600, bottom: -50),
          VerticalPageExtent(index: 100, top: -50, bottom: 210),
          VerticalPageExtent(index: 101, top: 210, bottom: 730),
          VerticalPageExtent(index: 102, top: 730, bottom: 1250),
        ],
        viewportHeight: 800,
        scrollOffset: 12000, // Deliberately far from 101/299 ratio
        maxScrollExtent: 120000,
        itemCount: 300,
      );
      expect(page, 101);
    });

    test('selects last visible comic page when scrolled to bottom even with footer below', () {
      final page = resolveVerticalCurrentPage(
        visibleExtents: const [
          VerticalPageExtent(index: 298, top: -300, bottom: 180),
          VerticalPageExtent(index: 299, top: 180, bottom: 650),
        ],
        viewportHeight: 800,
        scrollOffset: 150000,
        maxScrollExtent: 150000,
        itemCount: 300,
      );
      expect(page, 299);
    });
  });

  testWidgets('ReaderPageImage maintains non-zero placeholder height while loading and decoding', (tester) async {
    final completer = Completer<ImageProvider?>();

    await tester.pumpWidget(
      ProviderScope(
        child: CupertinoApp(
          home: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 360,
              child: ReaderPageImage(
                key: const ValueKey('test_page_1'),
                fit: BoxFit.fitWidth,
                fallbackAspectRatio: 0.72,
                loader: (_) => completer.future,
              ),
            ),
          ),
        ),
      ),
    );

    // 1. While loader Future is pending: 360 / 0.72 = 500.0
    final loadingSize = tester.getSize(find.byType(ReaderPageImage));
    expect(loadingSize.width, 360);
    expect(loadingSize.height, closeTo(500.0, 0.5));

    // 2. Once loader returns an ImageProvider that has not yet decoded frame 0:
    // Must still preserve 500.0 height instead of collapsing to 0px.
    completer.complete(const _PendingImageProvider());
    await tester.pump();
    final decodingSize = tester.getSize(find.byType(ReaderPageImage));
    expect(decodingSize.width, 360);
    expect(decodingSize.height, closeTo(500.0, 0.5));
  });

  testWidgets('ReaderPageImage retries via retryLoader and recovers from error state', (tester) async {
    var loadCalls = 0;
    var retryCalls = 0;
    final retryCompleter = Completer<ImageProvider?>();

    await tester.pumpWidget(
      ProviderScope(
        child: CupertinoApp(
          home: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 360,
              child: ReaderPageImage(
                key: const ValueKey('test_retry_page'),
                fit: BoxFit.fitWidth,
                fallbackAspectRatio: 0.72,
                loader: (_) {
                  loadCalls++;
                  return Future<ImageProvider?>.error(Exception('initial failure'));
                },
                retryLoader: (_) {
                  retryCalls++;
                  return retryCompleter.future;
                },
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    expect(loadCalls, 1);
    expect(retryCalls, 0);
    expect(find.text('加载失败，点击重试'), findsOneWidget);

    await tester.tap(find.text('加载失败，点击重试'));
    await tester.pump();
    expect(retryCalls, 1);
    expect(find.text('加载失败，点击重试'), findsNothing);
    expect(find.byType(CupertinoActivityIndicator), findsOneWidget);

    retryCompleter.complete(const _PendingImageProvider());
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('加载失败，点击重试'), findsNothing);
  });

  group('PriorityFetchGate', () {
    test('enforces maxConcurrent strictly without slot overshoot when waking waiters', () async {
      final gate = PriorityFetchGate(2);
      var active = 0;
      var peak = 0;
      final gates = List.generate(5, (_) => Completer<void>());
      final order = <int>[];

      final futures = <Future<void>>[];
      for (var i = 0; i < 5; i++) {
        final idx = i;
        futures.add(
          gate.run(
            key: 'k$idx',
            priority: idx == 4 ? 0 : 1,
            distance: idx,
            task: () async {
              active++;
              if (active > peak) peak = active;
              order.add(idx);
              await gates[idx].future;
              active--;
            },
          ),
        );
      }

      // Tasks 0 and 1 start immediately; 2, 3, 4 are queued (4 has higher priority 0).
      expect(order, [0, 1]);
      expect(peak, 2);

      // Finish task 0 -> wakes task 4, while task 5 arrives synchronously before microtask flush.
      gates[0].complete();
      final extraCompleter = Completer<void>();
      final extraFuture = gate.run(
        key: 'k_extra',
        priority: 0,
        task: () async {
          active++;
          if (active > peak) peak = active;
          order.add(99);
          await extraCompleter.future;
          active--;
        },
      );

      await Future<void>.delayed(Duration.zero);
      expect(order, [0, 1, 99]);
      expect(peak, 2);

      gates[1].complete();
      await Future<void>.delayed(Duration.zero);
      expect(order, [0, 1, 99, 4]);
      expect(peak, 2);

      for (var i = 2; i < 5; i++) {
        gates[i].complete();
      }
      extraCompleter.complete();
      await Future.wait([...futures, extraFuture]);
      expect(peak, 2);
      expect(active, 0);
    });
  });

  group('resolveReaderStageLayout', () {
    test('caps desktop maximized 1920x1036 vertical mode width to fit a page', () {
      final layout = resolveReaderStageLayout(
        stageWidth: 1920,
        stageHeight: 1036,
        isDesktop: true,
        mode: MobileReaderMode.vertical,
        portraitInsetPct: 0,
        landscapeInsetPct: 0,
      );
      expect(layout.contentWidth, closeTo(704.48, 0.5));
      expect(layout.horizontalInset, closeTo(607.76, 0.5));
      expect(layout.contentWidth + layout.horizontalInset * 2, closeTo(1920, 0.01));
    });

    test('caps desktop 1280x676 vertical mode width proportionally to height', () {
      final layout = resolveReaderStageLayout(
        stageWidth: 1280,
        stageHeight: 676,
        isDesktop: true,
        mode: MobileReaderMode.vertical,
        portraitInsetPct: 0,
        landscapeInsetPct: 0,
      );
      expect(layout.contentWidth, closeTo(459.68, 0.5));
      expect(layout.horizontalInset, closeTo((1280 - 459.68) / 2, 0.5));
    });

    test('increasing landscapeInsetPct monotonically narrows desktop vertical contentWidth', () {
      final l0 = resolveReaderStageLayout(
        stageWidth: 1920,
        stageHeight: 1036,
        isDesktop: true,
        mode: MobileReaderMode.vertical,
        portraitInsetPct: 0,
        landscapeInsetPct: 0,
      );
      final l10 = resolveReaderStageLayout(
        stageWidth: 1920,
        stageHeight: 1036,
        isDesktop: true,
        mode: MobileReaderMode.vertical,
        portraitInsetPct: 0,
        landscapeInsetPct: 10,
      );
      final l20 = resolveReaderStageLayout(
        stageWidth: 1920,
        stageHeight: 1036,
        isDesktop: true,
        mode: MobileReaderMode.vertical,
        portraitInsetPct: 0,
        landscapeInsetPct: 20,
      );
      expect(l10.contentWidth, lessThan(l0.contentWidth));
      expect(l20.contentWidth, lessThan(l10.contentWidth));
    });

    test('preserves full width on mobile portrait vertical mode', () {
      final layout = resolveReaderStageLayout(
        stageWidth: 390,
        stageHeight: 844,
        isDesktop: false,
        mode: MobileReaderMode.vertical,
        portraitInsetPct: 0,
        landscapeInsetPct: 0,
      );
      expect(layout.contentWidth, 390);
      expect(layout.horizontalInset, 0);
    });

    test('keeps full stage width for paged modes when inset is 0', () {
      for (final mode in [MobileReaderMode.singleLtr, MobileReaderMode.doublePage]) {
        final layout = resolveReaderStageLayout(
          stageWidth: 1920,
          stageHeight: 1036,
          isDesktop: true,
          mode: mode,
          portraitInsetPct: 0,
          landscapeInsetPct: 0,
        );
        expect(layout.contentWidth, 1920);
        expect(layout.horizontalInset, 0);
      }
    });
  });
}
