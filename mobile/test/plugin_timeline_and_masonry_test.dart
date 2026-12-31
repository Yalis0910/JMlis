import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/providers/plugin_controller.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/presentation/plugins/plugin_browse_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_masonry_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SocialStubController extends PluginController {
  int feedCalls = 0;
  int likeCalls = 0;
  bool failNextLike = false;
  final List<String?> commentCursors = [];
  final InstalledPluginRecord record;

  _SocialStubController({
    required this.record,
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
  Future<PluginWorkPage> fetchFeed(
    String pluginKey, {
    required String feedKey,
    int page = 1,
    String? cursor,
    Map<String, String> options = const {},
    CancelToken? cancelToken,
  }) async {
    feedCalls++;
    return PluginWorkPage(
      items: [
        PluginWorkItem(
          id: 'post:$page-1',
          title: '帖子标题 $page',
          content: '这是信息流正文内容 $page',
          mediaType: PluginMediaType.comic,
          detailLayout: PluginDetailLayout.post,
          author: const PluginAuthorProfile(name: '测试作者', handle: '@tester'),
          community: '测试圈子',
          communitySearch: const PluginSearchTarget(
            keyword: '',
            filters: {'coterie': 'c1'},
          ),
          cover: 'https://cdn.example.com/1.jpg',
          media: const [
            PluginMediaAttachment(
              type: 'image',
              url: 'https://cdn.example.com/1.jpg',
              preview: 'https://cdn.example.com/1.jpg',
              aspect: 1.5,
            ),
            PluginMediaAttachment(
              type: 'image',
              url: 'https://cdn.example.com/2.jpg',
              preview: 'https://cdn.example.com/2.jpg',
              aspect: 1.5,
            ),
          ],
          stats: const PluginWorkStats(likes: '12', comments: 5),
          isLiked: false,
          topComment: const PluginComment(
            id: 'tc1',
            authorName: '热评君',
            body: '这是一条外露热评',
          ),
        ),
      ],
      page: page,
      hasNext: page < 2,
      cursor: page < 2 ? 'cur_$page' : null,
    );
  }

  @override
  Future<PluginInteractionResult> invokeInteraction(
    String pluginKey, {
    required String workId,
    required String type,
    dynamic value,
    String? folder,
  }) async {
    likeCalls++;
    if (failNextLike) {
      throw const PluginException(PluginErrorCode.network, 'network error');
    }
    return PluginInteractionResult(ok: true, liked: value == true);
  }

  @override
  Future<PluginCommentPage> fetchComments(
    String pluginKey,
    String workId, {
    int page = 1,
    String? cursor,
    String? parentId,
    CancelToken? cancelToken,
  }) async {
    commentCursors.add(cursor);
    return PluginCommentPage(
      items: [
        PluginComment(
          id: 'c_$page',
          authorName: '评论者 $page',
          body: '评论正文 $page',
        ),
      ],
      hasNext: page == 1,
      cursor: page == 1 ? 'c_cursor_2' : null,
      total: 2,
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('PluginMasonrySliver shortest-column distribution balances tall and wide items', () {
    final items = [
      const PluginWorkItem(id: '1', title: 'Tall', coverAspect: 0.4), // clamped to 0.45
      const PluginWorkItem(id: '2', title: 'Wide', coverAspect: 2.0),
      const PluginWorkItem(id: '3', title: 'Square', coverAspect: 1.0),
      const PluginWorkItem(id: '4', title: 'Wide2', coverAspect: 2.0),
    ];
    final cols = PluginMasonrySliver.distributeToShortestColumns(items, 2);
    expect(cols.length, 2);
    expect(cols[0], [0]); // Tall item dominates column 0
    expect(cols[1], [1, 2, 3]); // Shorter items fill column 1 first
    expect(PluginMasonrySliver.clampAspect(0.1), 0.45);
    expect(PluginMasonrySliver.clampAspect(8.0), 2.2);
    expect(PluginMasonrySliver.clampAspect(null), 0.75);
  });

  testWidgets('Timeline renders 4 hotspots, optimistic like, comment sheet cursor, and zero-refetch layout switch',
      (tester) async {
    final record = InstalledPluginRecord(
      key: 'social_demo',
      version: '1.0.0',
      originRepoUrl: 'https://example.com/index.json',
      enabled: true,
      sha256: 'abc',
      installedAtMs: 0,
      updatedAtMs: 0,
      manifest: PluginManifest.fromJson({
        'apiVersion': 1,
        'key': 'social_demo',
        'name': '社交演示',
        'version': '1.0.0',
        'minAppVersion': '3.1.1',
        'type': 'mixed',
        'mediaTypes': ['comic', 'video'],
        'category': 'feed',
        'domains': ['example.com'],
        'layout': 'timeline',
        'pagination': 'infinite',
        'detailLayout': 'post',
        'browseLayout': 'grid',
        'defaultFeed': 'rec',
        'feeds': [
          {'key': 'rec', 'label': '推荐', 'layout': 'timeline', 'pagination': 'infinite'},
        ],
        'capabilities': {
          'feed': true,
          'chapter': true,
          'videos': true,
          'comments': true,
          'interaction': true,
        },
      }),
    );

    final pool = PluginRuntimePool();
    final repoMgr = PluginRepositoryManager(runtimePool: pool);
    final stub = _SocialStubController(
      record: record,
      runtimePool: pool,
      repoManager: repoMgr,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginControllerProvider.overrideWith((_) => stub),
        ],
        child: const CupertinoApp(
          localizationsDelegates: [
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: PluginBrowseScreen(pluginKey: 'social_demo'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(stub.feedCalls, 1);
    expect(find.text('测试作者'), findsOneWidget);
    expect(find.text('# 测试圈子'), findsOneWidget);
    // 2 pure images now render as an adaptive social collage grid.
    expect(find.byKey(const ValueKey('timeline_collage_grid')), findsOneWidget);
    expect(find.byKey(const ValueKey('timeline_collage_item_0')), findsOneWidget);
    expect(find.byKey(const ValueKey('timeline_collage_item_1')), findsOneWidget);
    expect(find.textContaining('这是一条外露热评'), findsOneWidget);

    // Tap like -> invokes interaction(type: 'like', value: true)
    final likeBtn = find.byKey(const ValueKey('timeline_like_post:1-1'));
    await tester.ensureVisible(likeBtn);
    await tester.pumpAndSettle();
    await tester.tap(likeBtn);
    await tester.pumpAndSettle();
    expect(stub.likeCalls, 1);

    // Tap comments button -> opens half-screen comment sheet & cursor pagination works
    final commentsBtn = find.byKey(const ValueKey('timeline_comments_post:1-1'));
    await tester.ensureVisible(commentsBtn);
    await tester.pumpAndSettle();
    await tester.tap(commentsBtn);
    await tester.pumpAndSettle();
    expect(find.text('评论正文 1'), findsOneWidget);
    await tester.tap(find.text('加载更多评论'));
    await tester.pumpAndSettle();
    expect(stub.commentCursors, [null, 'c_cursor_2']);
    expect(find.text('评论正文 2'), findsOneWidget);
    // Close comment sheet
    await tester.tap(find.byIcon(CupertinoIcons.xmark_circle_fill).last);
    await tester.pumpAndSettle();

    // Open layout picker -> switch to grid -> ZERO extra fetchFeed calls & persisted!
    final callsBeforeSwitch = stub.feedCalls;
    expect(callsBeforeSwitch, greaterThanOrEqualTo(1));
    await tester.tap(find.byKey(const ValueKey('plugin_top_layout_btn')));
    await tester.pumpAndSettle();
    expect(find.text('切换浏览布局'), findsOneWidget);
    await tester.tap(find.text('网格'));
    await tester.pumpAndSettle();

    expect(stub.feedCalls, callsBeforeSwitch); // Zero refetch on layout switch!
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('jmlis_plugin_layout_pref_v1_social_demo::rec'), 'grid');
  });
}
