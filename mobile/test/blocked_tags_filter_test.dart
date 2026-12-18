import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/utils/opencc_converter.dart';
import 'package:jmlis/data/models/comic_models.dart';

void main() {
  setUpAll(() {
    final raw = File('assets/opencc/tw2sp.json').readAsStringSync();
    OpenCcManager.instance.loadFromJsonStringForTest(raw);
  });

  test('strips leading hash symbols and matches simplified/traditional both ways', () {
    const comics = [
      ComicSummary(albumId: '1', title: '普通作品', tags: ['純愛', '全彩'], coverUrl: ''),
      ComicSummary(albumId: '2', title: '重口作品', tags: ['重口'], coverUrl: ''),
      ComicSummary(albumId: '3', title: '日常漫畫', author: '張三', tags: ['短篇'], coverUrl: ''),
    ];

    final res1 = filterBlockedComics(comics, ['#纯爱', '＃重口']);
    expect(res1.map((c) => c.albumId).toList(), ['3']);

    final res2 = filterBlockedComics(comics, ['繁體字不命中', '短篇']);
    expect(res2.map((c) => c.albumId).toList(), ['1', '2']);
  });

  test('supports field scope prefixes and exact matching', () {
    const comics = [
      ComicSummary(albumId: '1', title: '关于重口的故事', author: '作者A', tags: ['日常'], coverUrl: ''),
      ComicSummary(albumId: '2', title: '日常故事', author: '重口老师', tags: ['纯爱'], coverUrl: ''),
      ComicSummary(albumId: '3', title: '普通故事', author: '作者B', tags: ['重口', '全彩'], coverUrl: ''),
      ComicSummary(albumId: '4', title: '日常2', author: '作者C', tags: ['重口味'], coverUrl: ''),
    ];

    expect(filterBlockedComics(comics, ['tag:重口']).map((c) => c.albumId).toList(), ['1', '2']);
    expect(filterBlockedComics(comics, ['tag:=重口']).map((c) => c.albumId).toList(), ['1', '2', '4']);
    expect(filterBlockedComics(comics, ['author:重口']).map((c) => c.albumId).toList(), ['1', '3', '4']);
    expect(filterBlockedComics(comics, ['title:重口']).map((c) => c.albumId).toList(), ['2', '3', '4']);
  });

  test('applies word boundary protection for short ASCII keywords', () {
    const comics = [
      ComicSummary(albumId: '1', title: 'Country Life', author: 'Detail', tags: ['日常'], coverUrl: ''),
      ComicSummary(albumId: '2', title: '【NTR】故事', author: 'Author', tags: ['全彩'], coverUrl: ''),
      ComicSummary(albumId: '3', title: 'AI生成图集', author: 'Bot', tags: ['全彩'], coverUrl: ''),
      ComicSummary(albumId: '4', title: '普通图集', author: 'A', tags: ['NTR'], coverUrl: ''),
    ];

    final filtered = filterBlockedComics(comics, ['NTR', 'AI']);
    expect(filtered.map((c) => c.albumId).toList(), ['1']);
  });

  test('formatScopedBlockRule normalizes hashes and prefixes', () {
    expect(formatScopedBlockRule('  #純愛 ', scope: BlockRuleScope.tag), 'tag:純愛');
    expect(formatScopedBlockRule('＃重口', scope: BlockRuleScope.all, exact: true), '=重口');
    expect(formatScopedBlockRule('author:#张三'), 'author:张三');
    expect(formatScopedBlockRule('author:张三', scope: BlockRuleScope.tag), 'author:张三');
    expect(formatScopedBlockRule('title:=剧透', scope: BlockRuleScope.author), 'title:=剧透');
  });
}
