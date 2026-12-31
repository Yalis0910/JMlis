import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/data/repositories/hybrid_controller.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/providers/plugin_controller.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/presentation/plugins/plugin_browse_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_detail_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_lightbox_viewer.dart';
import 'package:jmlis/presentation/plugins/plugin_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestHybridController extends HybridController {
  @override
  Future<void> refreshOfflineState({bool normalizeInterruptedTasks = false}) async {}
}

class _ArticleStubController extends PluginController {
  final InstalledPluginRecord record;
  final PluginWorkDetail detailToReturn;
  final List<PluginWorkItem> feedItems;

  _ArticleStubController({
    required this.record,
    required this.detailToReturn,
    this.feedItems = const [],
    required super.runtimePool,
    required super.repoManager,
  }) : super.forTesting(
          initialState: PluginState(
            initialized: true,
            plugins: [record],
          ),
        );

  @override
  InstalledPluginRecord? pluginByKey(String key) =>
      key == record.key ? record : null;

  @override
  Future<PluginWorkDetail> fetchDetail(
    String pluginKey,
    String workId, {
    CancelToken? cancelToken,
  }) async =>
      detailToReturn;

  @override
  Future<PluginWorkPage> fetchFeed(
    String pluginKey, {
    required String feedKey,
    int page = 1,
    String? cursor,
    Map<String, String> options = const {},
    CancelToken? cancelToken,
  }) async =>
      PluginWorkPage(items: feedItems, page: page, hasNext: false);

  @override
  Future<PluginCommentPage> fetchComments(
    String pluginKey,
    String workId, {
    int page = 1,
    String? cursor,
    String? parentId,
    CancelToken? cancelToken,
  }) async =>
      const PluginCommentPage(items: [], hasNext: false);

  @override
  Future<File?> fetchCoverFile({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
    bool useImageHeaders = true,
    CancelToken? cancelToken,
  }) async =>
      null;

  @override
  File? peekCachedCoverSync({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
  }) =>
      null;
}

Widget _wrapApp(Widget child, List<Override> overrides) {
  return ProviderScope(
    overrides: overrides,
    child: CupertinoApp(
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('zh', 'CN')],
      home: child,
    ),
  );
}

InstalledPluginRecord _makeRecord({
  required String key,
  required String name,
  required String category,
  PluginMediaType type = PluginMediaType.mixed,
  PluginBrowseLayout? layout,
  PluginDetailLayout? detailLayout,
  bool hasVideos = true,
}) {
  final manifest = PluginManifest.fromJson({
    'apiVersion': 1,
    'key': key,
    'name': name,
    'version': '1.1.0',
    'type': type.name,
    'category': category,
    if (layout != null) 'layout': layout.wireName,
    if (detailLayout != null) 'detailLayout': detailLayout.wireName,
    'feeds': [
      {'key': 'recommend', 'label': '推荐'},
    ],
    'capabilities': {
      'feed': true,
      'detail': true,
      'chapter': type != PluginMediaType.video,
      'videos': hasVideos,
      'comments': true,
    },
  });
  return InstalledPluginRecord(
    key: key,
    version: '1.1.0',
    originRepoUrl: '',
    sha256: '',
    installedAtMs: 0,
    updatedAtMs: 0,
    enabled: true,
    manifest: manifest,
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'hybrid_cover_privacy': 0});
  });

  group('PluginContentBlock & layout resolution', () {
    test('fromJson filters empty text, invalid images, and out-of-range aspects', () {
      expect(PluginContentBlock.fromJson({'type': 'text', 'text': '   '}), isNull);
      expect(PluginContentBlock.fromJson({'type': 'image'}), isNull);
      expect(PluginContentBlock.fromJson({'type': 'audio', 'url': 'https://a.com/x.mp3'}), isNull);

      final text = PluginContentBlock.fromJson({'type': 'text', 'text': '段落', 'heading': true})!;
      expect(text.isText, isTrue);
      expect(text.heading, isTrue);

      final img = PluginContentBlock.fromJson({
        'type': 'image',
        'url': 'https://cdn.example.com/1.jpg',
        'aspect': 1.5,
      })!;
      expect(img.isImage, isTrue);
      expect(img.aspect, 1.5);
      expect(img.displayPreview, 'https://cdn.example.com/1.jpg');

      final badAspect = PluginContentBlock.fromJson({
        'type': 'video',
        'preview': 'https://cdn.example.com/p.jpg',
        'chapterId': 'video:123',
        'aspect': 99.0,
      })!;
      expect(badAspect.isVideo, isTrue);
      expect(badAspect.aspect, isNull);
      expect(badAspect.chapterId, 'video:123');
    });

    test('gallery category defaults to masonry and blocks trigger article detailLayout', () {
      final galleryRecord = _makeRecord(
        key: 'xiuren',
        name: '秀人网',
        category: 'gallery',
        type: PluginMediaType.comic,
        hasVideos: false,
      );
      final viewCfg = resolvePluginViewConfig(manifest: galleryRecord.manifest);
      expect(viewCfg.defaultLayout, PluginBrowseLayout.masonry);
      expect(viewCfg.detailLayout, PluginDetailLayout.gallery);

      final feedRecord = _makeRecord(
        key: 'feedmrds',
        name: '每日大赛',
        category: 'feed',
        type: PluginMediaType.mixed,
      );
      final withBlocks = PluginWorkDetail.fromJson({
        'id': '100',
        'title': '图文混排',
        'blocks': [
          {'type': 'text', 'text': '第一段'},
          {'type': 'image', 'url': 'https://cdn.example.com/1.jpg'},
        ],
      });
      expect(
        resolvePluginDetailLayout(manifest: feedRecord.manifest, detail: withBlocks),
        PluginDetailLayout.article,
      );
    });

    test('resolvePluginGridMetrics supports square album-art layout for ASMR', () {
      final metrics = resolvePluginGridMetrics(
        viewportWidth: 390,
        contentWidth: 390,
        gridColumns: 0,
        desktop: false,
        landscape: false,
        square: true,
      );
      expect(metrics.crossAxisCount, 2);
      expect(metrics.childAspectRatio, closeTo(0.78, 0.02));
    });
  });

  group('PluginDetailScreen rich article blocks', () {
    testWidgets(
        'renders interleaved text/image/video, avoids duplicate timestamp & header, collapses chapters, opens lightbox',
        (tester) async {
      final record = _makeRecord(
        key: 'feedmrds',
        name: '每日大赛',
        category: 'feed',
        type: PluginMediaType.mixed,
        layout: PluginBrowseLayout.timeline,
        detailLayout: PluginDetailLayout.article,
      );
      final published = DateTime.now()
          .subtract(const Duration(minutes: 42))
          .toUtc()
          .toIso8601String();
      final detail = PluginWorkDetail.fromJson({
        'id': '999',
        'title': '混排长文测试标题',
        'mediaType': 'comic',
        'detailLayout': 'article',
        'uploaded': published,
        'publishedAt': published,
        'pages': 2,
        'description': '第一段解说\n\n第二段解说',
        'blocks': [
          {'type': 'text', 'text': '第一段解说'},
          {'type': 'image', 'url': 'https://cdn.example.com/a.jpg', 'preview': 'https://cdn.example.com/a.jpg', 'aspect': 1.5},
          {'type': 'text', 'text': '第二段解说'},
          {'type': 'image', 'url': 'https://cdn.example.com/b.jpg', 'preview': 'https://cdn.example.com/b.jpg', 'aspect': 1.5},
          {'type': 'video', 'preview': 'https://cdn.example.com/v.jpg', 'chapterId': 'video:42'},
        ],
        'chapters': [
          {'id': 'images', 'title': '图集（2P）', 'mediaType': 'comic'},
          {'id': 'video:42', 'title': '视频', 'mediaType': 'video'},
        ],
      });
      final pool = PluginRuntimePool();
      final stub = _ArticleStubController(
        record: record,
        detailToReturn: detail,
        runtimePool: pool,
        repoManager: PluginRepositoryManager(runtimePool: pool),
      );

      await tester.pumpWidget(
        _wrapApp(
          const PluginDetailScreen(pluginKey: 'feedmrds', workId: '999'),
          [
            pluginControllerProvider.overrideWith((_) => stub),
            hybridControllerProvider.overrideWith((_) => _TestHybridController()),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // Interleaved text rendered without boxed "正文内容" header
      expect(find.text('第一段解说'), findsOneWidget);
      expect(find.text('第二段解说'), findsOneWidget);
      expect(find.text('正文内容'), findsNothing);

      // Relative time shown WITHOUT repeating raw ISO uploaded timestamp
      expect(find.textContaining('分钟前'), findsOneWidget);
      expect(find.textContaining(published.substring(0, 10)), findsNothing);

      // Chapters collapsed by default, expandable on tap
      expect(find.byKey(const ValueKey('article_chapters_toggle')), findsOneWidget);
      expect(find.text('图集（2P）'), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('article_chapters_toggle')));
      await tester.tap(find.byKey(const ValueKey('article_chapters_toggle')));
      await tester.pumpAndSettle();
      expect(find.text('图集（2P）'), findsOneWidget);

      // Tapping second image opens PluginLightboxViewer across both images
      await tester.ensureVisible(find.byKey(const ValueKey('article_image_block_1')));
      await tester.tap(find.byKey(const ValueKey('article_image_block_1')));
      await tester.pumpAndSettle();
      expect(find.byType(PluginLightboxViewer), findsOneWidget);
      expect(find.text('2 / 2'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('PluginBrowseScreen live badge', () {
    testWidgets('renders LIVE pill and viewer count on live category cards', (tester) async {
      final liveRecord = _makeRecord(
        key: 'stripchat_asia',
        name: 'Stripchat 亚洲直播',
        category: 'live',
        type: PluginMediaType.video,
        layout: PluginBrowseLayout.grid,
      );
      final pool = PluginRuntimePool();
      final stub = _ArticleStubController(
        record: liveRecord,
        detailToReturn: const PluginWorkDetail(id: 'r1', title: 'room1'),
        feedItems: const [
          PluginWorkItem(
            id: 'r1',
            title: '主播房间 1',
            cover: 'https://cdn.example.com/live.jpg',
            coverAspect: 16 / 9,
            mediaType: PluginMediaType.video,
            views: 12345,
            isLive: true,
          ),
        ],
        runtimePool: pool,
        repoManager: PluginRepositoryManager(runtimePool: pool),
      );

      await tester.pumpWidget(
        _wrapApp(
          const PluginBrowseScreen(pluginKey: 'stripchat_asia'),
          [
            pluginControllerProvider.overrideWith((_) => stub),
            hybridControllerProvider.overrideWith((_) => _TestHybridController()),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('live_badge_r1')), findsOneWidget);
      expect(find.text('LIVE'), findsOneWidget);
      expect(find.text('1.2万'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
