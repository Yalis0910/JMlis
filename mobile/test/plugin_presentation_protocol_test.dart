import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';

void main() {
  group('PluginPresentation & Rich Model Protocol', () {
    test('category smart defaults empower legacy plugins without explicit layout', () {
      final shortVideoLegacy = PluginManifest.fromJson({
        'apiVersion': 1,
        'key': 'tik_legacy',
        'name': 'TikLegacy',
        'version': '1.0.0',
        'minAppVersion': '3.0.0',
        'type': 'video',
        'category': 'shortvideo',
        'domains': ['example.com'],
        'capabilities': {'feed': true, 'videos': true},
      });
      final shortCfg = resolvePluginViewConfig(manifest: shortVideoLegacy);
      expect(shortCfg.defaultLayout, PluginBrowseLayout.shortVideo);
      expect(shortCfg.activeLayout, PluginBrowseLayout.shortVideo);
      expect(shortCfg.pagination, PluginPaginationMode.infinite);
      expect(
        shortCfg.supportedLayouts,
        [PluginBrowseLayout.shortVideo, PluginBrowseLayout.grid, PluginBrowseLayout.list],
      );

      final illustLegacy = PluginManifest.fromJson({
        'apiVersion': 1,
        'key': 'booru_legacy',
        'name': 'BooruLegacy',
        'version': '1.0.0',
        'minAppVersion': '3.0.0',
        'type': 'comic',
        'category': 'illustration',
        'domains': ['example.com'],
        'capabilities': {'feed': true, 'chapter': true},
      });
      final illustCfg = resolvePluginViewConfig(manifest: illustLegacy);
      expect(illustCfg.defaultLayout, PluginBrowseLayout.masonry);
      expect(illustCfg.pagination, PluginPaginationMode.infinite);
      expect(illustCfg.detailLayout, PluginDetailLayout.gallery);

      final feedLegacy = PluginManifest.fromJson({
        'apiVersion': 1,
        'key': 'cg_legacy',
        'name': 'FeedLegacy',
        'version': '1.0.0',
        'minAppVersion': '3.0.0',
        'type': 'mixed',
        'mediaTypes': ['comic', 'video'],
        'category': 'feed',
        'domains': ['example.com'],
        'capabilities': {'feed': true, 'chapter': true, 'videos': true},
      });
      final feedCfg = resolvePluginViewConfig(manifest: feedLegacy);
      expect(feedCfg.defaultLayout, PluginBrowseLayout.timeline);
      expect(feedCfg.detailLayout, PluginDetailLayout.post);
    });

    test('multi-feed plugin resolves distinct layouts per feed and honors user override', () {
      final acfan = PluginManifest.fromJson({
        'apiVersion': 1,
        'key': 'acfan',
        'name': 'ACFAN',
        'version': '1.3.0',
        'minAppVersion': '3.1.1',
        'type': 'mixed',
        'mediaTypes': ['comic', 'video'],
        'category': 'doujin',
        'domains': ['acfan.com'],
        'browseLayout': 'grid',
        'feeds': [
          {'key': 'comics', 'label': '漫画', 'mediaType': 'comic', 'layout': 'grid'},
          {
            'key': 'community',
            'label': '动态',
            'layout': 'timeline',
            'pagination': 'infinite',
            'detailLayout': 'post',
          },
        ],
        'capabilities': {'feed': true, 'chapter': true, 'videos': true},
      });

      final comicsCfg = resolvePluginViewConfig(
        manifest: acfan,
        feed: acfan.feeds[0],
      );
      expect(comicsCfg.activeLayout, PluginBrowseLayout.grid);
      expect(comicsCfg.pagination, PluginPaginationMode.paged);
      expect(comicsCfg.supportedLayouts, [PluginBrowseLayout.grid, PluginBrowseLayout.list]);

      final commCfg = resolvePluginViewConfig(
        manifest: acfan,
        feed: acfan.feeds[1],
      );
      expect(commCfg.activeLayout, PluginBrowseLayout.timeline);
      expect(commCfg.pagination, PluginPaginationMode.infinite);
      expect(commCfg.detailLayout, PluginDetailLayout.post);
      expect(commCfg.supportedLayouts, contains(PluginBrowseLayout.masonry));

      final overridden = resolvePluginViewConfig(
        manifest: acfan,
        feed: acfan.feeds[1],
        userOverride: PluginBrowseLayout.grid,
      );
      expect(overridden.activeLayout, PluginBrowseLayout.grid);
      expect(overridden.defaultLayout, PluginBrowseLayout.timeline);
    });

    test('item and detail detailLayout override handles mixed search results accurately', () {
      final acfan = PluginManifest.fromJson({
        'apiVersion': 1,
        'key': 'acfan',
        'name': 'ACFAN',
        'version': '1.3.0',
        'minAppVersion': '3.1.1',
        'type': 'mixed',
        'mediaTypes': ['comic', 'video'],
        'category': 'doujin',
        'domains': ['acfan.com'],
      });
      final comicItem = PluginWorkItem.fromJson({'id': 'comic:1', 'title': '漫画A'});
      final postItem = PluginWorkItem.fromJson({
        'id': 'post:2',
        'title': '动态B',
        'detailLayout': 'post',
      });
      expect(
        resolvePluginDetailLayout(manifest: acfan, preview: comicItem),
        PluginDetailLayout.standard,
      );
      expect(
        resolvePluginDetailLayout(manifest: acfan, preview: postItem),
        PluginDetailLayout.post,
      );
    });

    test('parses rich social WorkItem, WorkDetail, CommentPage.cursor, and InteractionResult.liked', () {
      final item = PluginWorkItem.fromJson({
        'id': 'video:123',
        'title': 'Alice',
        'content': 'Hello world #art',
        'publishedAt': '2026-12-30T08:00:00Z',
        'detailLayout': 'post',
        'community': 'cos',
        'communitySearch': {
          'keyword': '',
          'filters': {'coterie': 'abc123'},
        },
        'author': {
          'name': 'Alice',
          'handle': '@alice',
          'avatar': 'https://cdn.example.com/a.jpg',
          'search': {'keyword': '@alice'},
        },
        'media': [
          {
            'type': 'video',
            'preview': 'https://cdn.example.com/v.jpg',
            'aspect': 1.77,
            'duration': '0:42',
            'chapterId': 'v:0',
          },
          {
            'type': 'image',
            'url': 'https://cdn.example.com/1.jpg',
            'preview': 'https://cdn.example.com/1_s.jpg',
            'blurred': true,
          },
        ],
        'stats': {'views': 1200, 'likes': 99, 'comments': 18, 'reposts': 7},
        'isLiked': true,
        'isFavorited': false,
        'locked': true,
        'topComment': {
          'id': 'c1',
          'author': {'name': 'Bob'},
          'body': '神评测试',
          'likes': 42,
        },
      });

      expect(item.detailLayout, PluginDetailLayout.post);
      expect(item.author?.handle, '@alice');
      expect(item.author?.avatar, 'https://cdn.example.com/a.jpg');
      expect(item.community, 'cos');
      expect(item.communitySearch?.filters['coterie'], 'abc123');
      expect(item.media.length, 2);
      expect(item.media[0].isVideo, isTrue);
      expect(item.media[0].chapterId, 'v:0');
      expect(item.media[1].blurred, isTrue);
      expect(item.effectiveCommentCount, 18);
      expect(item.effectiveLikesLabel, '99');
      expect(item.isLiked, isTrue);
      expect(item.isFavorited, isFalse);
      expect(item.locked, isTrue);
      expect(item.topComment?.body, '神评测试');

      final commentPage = PluginCommentPage.fromJson({
        'items': [
          {
            'id': 'c1',
            'author': {'name': 'Bob'},
            'body': 'hi',
          },
        ],
        'hasNext': true,
        'cursor': 'next_tok_123',
        'total': 50,
      });
      expect(commentPage.cursor, 'next_tok_123');
      expect(commentPage.total, 50);

      final interaction = PluginInteractionResult.fromJson({
        'ok': true,
        'liked': true,
        'favorited': false,
      });
      expect(interaction.ok, isTrue);
      expect(interaction.liked, isTrue);
      expect(interaction.favorited, isFalse);
    });

    test('jmlis_runtime.js preserves extended layout/pagination/detailLayout fields', () {
      final runtimePath = File('assets/plugins/jmlis_runtime.js').absolute.path;
      final script = '''
const fs = require('fs');
const vm = require('vm');
const runtimeCode = fs.readFileSync(${jsonEncode(runtimePath)}, 'utf8');
const sandbox = { Jmlis: { __native: {} } };
sandbox.globalThis = sandbox;
const ctx = vm.createContext(sandbox);
vm.runInContext(runtimeCode, ctx);
vm.runInContext(\`
  Jmlis.register({
    apiVersion: 1,
    key: 'demo_social',
    name: 'Demo Social',
    version: '1.0.0',
    minAppVersion: '3.1.1',
    type: 'mixed',
    mediaTypes: ['comic', 'video'],
    domains: ['example.com'],
    layout: 'timeline',
    pagination: 'infinite',
    detailLayout: 'post',
    browseLayout: 'grid',
    feeds: [
      { key: 'rec', label: '推荐', layout: 'timeline', pagination: 'infinite' },
      { key: 'vid', label: '视频', mediaType: 'video', layout: 'shortVideo' },
      { key: 'pic', label: '图集', mediaType: 'comic', layout: 'masonry', detailLayout: 'gallery' },
    ],
    async chapter() { return { pages: [] }; },
    async videos() { return []; }
  });
\`, ctx);
process.stdout.write(vm.runInContext('Jmlis.__inspectManifest()', ctx));
''';
      final result = Process.runSync('node', ['-e', script]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final manifest = PluginManifest.fromJson(
        Map<String, dynamic>.from(jsonDecode(result.stdout.toString()) as Map),
      );
      expect(manifest.layout, PluginBrowseLayout.timeline);
      expect(manifest.pagination, PluginPaginationMode.infinite);
      expect(manifest.detailLayout, PluginDetailLayout.post);
      expect(manifest.browseLayout, 'grid');
      expect(manifest.feeds[0].layoutMode, PluginBrowseLayout.timeline);
      expect(manifest.feeds[1].layoutMode, PluginBrowseLayout.shortVideo);
      expect(manifest.feeds[2].layoutMode, PluginBrowseLayout.masonry);
      expect(manifest.feeds[2].detailLayout, PluginDetailLayout.gallery);
    });
  });
}
