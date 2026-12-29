import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/data/models/comic_models.dart';
import 'package:jmlis/data/repositories/hybrid_controller.dart';
import 'package:jmlis/presentation/widgets/comic_widgets.dart';

void main() {
  test('HybridSettings.sanitizeGridColumns accepts 0, 2..6 and falls back to 0', () {
    expect(HybridSettings.sanitizeGridColumns(0), 0);
    expect(HybridSettings.sanitizeGridColumns(2), 2);
    expect(HybridSettings.sanitizeGridColumns(3), 3);
    expect(HybridSettings.sanitizeGridColumns(4), 4);
    expect(HybridSettings.sanitizeGridColumns(5), 5);
    expect(HybridSettings.sanitizeGridColumns(6), 6);
    expect(HybridSettings.sanitizeGridColumns(1), 0);
    expect(HybridSettings.sanitizeGridColumns(-3), 0);
    expect(HybridSettings.sanitizeGridColumns(9), 0);

    const base = HybridSettings();
    expect(base.gridColumns, 0);
    expect(base.copyWith(gridColumns: 3).gridColumns, 3);
    expect(base.copyWith(gridColumns: 5).gridColumns, 5);
    expect(base.copyWith(gridColumns: 99).gridColumns, 0);
  });

  test('resolveComicGridColumnsForWidth respects auto breakpoints and explicit overrides', () {
    expect(resolveComicGridColumnsForWidth(375, 0), 2);
    expect(resolveComicGridColumnsForWidth(720, 0), 3);
    expect(resolveComicGridColumnsForWidth(1080, 0), 4);
    expect(resolveComicGridColumnsForWidth(1400, 0), 5);
    expect(resolveComicGridColumnsForWidth(1720, 0), 6);
    expect(resolveComicGridColumnsForWidth(375, 3), 3);
    expect(resolveComicGridColumnsForWidth(375, 4), 4);
    expect(resolveComicGridColumnsForWidth(720, 2), 2);
    expect(resolveComicGridColumnsForWidth(720, 4), 4);
    expect(resolveComicGridColumnsForWidth(1200, 5), 5);
    expect(resolveComicGridColumnsForWidth(1200, 6), 6);
  });

  test('resolveComicGridMetrics scales spacing and aspect ratio with column count', () {
    final m2 = resolveComicGridMetrics(2);
    final m3 = resolveComicGridMetrics(3);
    final m4 = resolveComicGridMetrics(4);
    final m5 = resolveComicGridMetrics(5);
    final m6 = resolveComicGridMetrics(6);

    expect(m2.crossAxisCount, 2);
    expect(m3.crossAxisCount, 3);
    expect(m4.crossAxisCount, 4);
    expect(m5.crossAxisCount, 5);
    expect(m6.crossAxisCount, 6);
    expect(m4.crossAxisSpacing < m3.crossAxisSpacing, isTrue);
    expect(m3.crossAxisSpacing < m2.crossAxisSpacing, isTrue);
    expect(m4.childAspectRatio < m3.childAspectRatio, isTrue);
    expect(m3.childAspectRatio < m2.childAspectRatio, isTrue);
    expect(m6.childAspectRatio < m5.childAspectRatio, isTrue);
  });

  testWidgets('ModernComicCard renders without overflow on 360px screen at 2, 3, and 4 columns', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const sampleAlbum = ComicSummary(
      albumId: '123456',
      title: '这是一个用于测试多列排版不会溢出的超长作品标题示例第二行截断测试',
      author: '作者名称超长测试示例',
      category: '同人誌',
      tags: ['中文', '全彩'],
      coverUrl: '',
    );

    for (final cols in [2, 3, 4]) {
      final metrics = resolveComicGridMetrics(cols);
      await tester.pumpWidget(
        ProviderScope(
          child: CupertinoApp(
            home: CupertinoPageScaffold(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: GridView.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: metrics.crossAxisCount,
                    mainAxisSpacing: metrics.mainAxisSpacing,
                    crossAxisSpacing: metrics.crossAxisSpacing,
                    childAspectRatio: metrics.childAspectRatio,
                  ),
                  itemCount: cols,
                  itemBuilder: (_, idx) => ModernComicCard(
                    album: sampleAlbum,
                    rank: idx == 0 ? 1 : null,
                    badge: idx == 1 ? '已缓存' : null,
                    onTap: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'Unexpected layout exception at $cols columns');
      expect(find.text('已缓存'), findsOneWidget);
      expect(find.text('同人誌'), findsNWidgets(cols - 1));
      if (cols == 2) {
        expect(find.text('#1'), findsOneWidget);
      } else {
        expect(find.text('#1'), findsNothing);
      }
    }
  });

  testWidgets('ModernComicCard sibling cover heights match for 1-line vs 2-line titles', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final metrics = resolveComicGridMetrics(2);
    const items = [
      ComicSummary(
        albumId: '1',
        title: '短标题',
        author: '作者A',
        coverUrl: '',
      ),
      ComicSummary(
        albumId: '2',
        title: '这是一个非常非常长一定会换行显示为两行甚至截断的作品标题示例文本',
        author: '作者B',
        coverUrl: '',
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        child: CupertinoApp(
          home: CupertinoPageScaffold(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: GridView.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: metrics.crossAxisCount,
                  mainAxisSpacing: metrics.mainAxisSpacing,
                  crossAxisSpacing: metrics.crossAxisSpacing,
                  childAspectRatio: metrics.childAspectRatio,
                ),
                itemCount: items.length,
                itemBuilder: (_, idx) => ModernComicCard(
                  album: items[idx],
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    final h0 = tester.getSize(find.byType(ModernCoverImage).at(0)).height;
    final h1 = tester.getSize(find.byType(ModernCoverImage).at(1)).height;
    expect(h0, closeTo(h1, 0.01));
  });
}
