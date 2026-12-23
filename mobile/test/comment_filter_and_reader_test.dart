import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/utils/opencc_converter.dart';
import 'package:jmlis/data/models/comic_models.dart';
import 'package:jmlis/presentation/reader/reader_screen.dart';

void main() {
  setUpAll(() {
    final raw = File('assets/opencc/tw2sp.json').readAsStringSync();
    OpenCcManager.instance.loadFromJsonStringForTest(raw);
  });

  group('matchCommentBlockedKeyword', () {
    test('returns null when keywords are empty or no match', () {
      expect(matchCommentBlockedKeyword('好看', const []), isNull);
      expect(matchCommentBlockedKeyword('画风很赞', const ['剧透', '广告']), isNull);
    });

    test('matches case-insensitively and normalizes full-width characters', () {
      expect(
        matchCommentBlockedKeyword('这里有 ＳＰＯＩＬＥＲ 内容', const ['spoiler']),
        equals('spoiler'),
      );
      expect(
        matchCommentBlockedKeyword('加Ｖ看资源', const ['  加v  ']),
        equals('加v'),
      );
    });

    test('matches username as well as comment content', () {
      expect(
        matchCommentBlockedKeyword('顶一下', const ['广告号'], username: '专业广告号888'),
        equals('广告号'),
      );
    });

    test('ignores blank keywords safely', () {
      expect(
        matchCommentBlockedKeyword('普通评论', const ['', '   ', '　']),
        isNull,
      );
    });

    test('blocks obfuscated spam with punctuation, spaces, and zero-width chars', () {
      final rule = buildCommentContentBlockRule('加微信免费看全集');
      expect(
        matchCommentBlockedKeyword('加.微.信.\u200b免 费—看！全集', [rule]),
        equals(rule),
      );
      expect(
        matchCommentBlockedKeyword('免費看全集，點我主頁！', const ['免费看全集点我主页']),
        equals('免费看全集点我主页'),
      );
    });

    test('blocks near-duplicate spam clones with random IDs or swapped suffix', () {
      final rule = buildCommentContentBlockRule('免费资源进群看全集主页有链接 8392');
      expect(
        matchCommentBlockedKeyword('免费资源进群看全集主页有链接 1047', [rule]),
        equals(rule),
      );
      expect(
        matchCommentBlockedKeyword('免费资源进群看全集主页有链接 点这里', [rule]),
        equals(rule),
      );
    });

    test('does not falsely match unrelated comments', () {
      final rule = buildCommentContentBlockRule('免费资源进群看全集主页有链接 8392');
      expect(
        matchCommentBlockedKeyword('这部漫画的剧情和分镜设计非常出色值得反复观看', [rule]),
        isNull,
      );
      expect(
        matchCommentBlockedKeyword('这部漫画真好看啊哈哈哈哈哈哈哈', [rule]),
        isNull,
      );
    });

    test('handles exact short rules without over-blocking normal comments', () {
      final topRule = buildCommentContentBlockRule('顶');
      expect(topRule, equals('=顶'));
      expect(matchCommentBlockedKeyword('頂！！', [topRule]), equals('=顶'));
      expect(matchCommentBlockedKeyword('顶不住了太好看了', [topRule]), isNull);

      final numRule = buildCommentContentBlockRule('1');
      expect(numRule, equals('=1'));
      expect(matchCommentBlockedKeyword('１', [numRule]), equals('=1'));
      expect(matchCommentBlockedKeyword('第10页画得真棒', [numRule]), isNull);
    });

    test('handles user: rule strictly on exact username', () {
      final userRule = buildCommentUserBlockRule('广告号888');
      expect(userRule, equals('user:广告号888'));
      expect(
        matchCommentBlockedKeyword('顶一下', [userRule], username: '广告号888'),
        equals(userRule),
      );
      expect(
        matchCommentBlockedKeyword('不要信广告号888', [userRule], username: '路人'),
        isNull,
      );
      expect(
        matchCommentBlockedKeyword('顶一下', [userRule], username: '广告号8889'),
        isNull,
      );
    });
  });

  group('comment rule builders & label formatter', () {
    test('buildCommentContentBlockRule handles empty, prefixes, and rune-safe truncation', () {
      expect(buildCommentContentBlockRule('   '), equals(''));
      expect(buildCommentContentBlockRule('666'), equals('=666'));
      expect(buildCommentContentBlockRule('=加微信看资源'), equals('加微信看资源'));
      expect(buildCommentContentBlockRule('user:免费看全集'), equals('免费看全集'));
      expect(buildCommentContentBlockRule('user:ab'), equals('=user:ab'));

      final longEmoji = List.filled(130, '😀').join();
      final rule = buildCommentContentBlockRule(longEmoji);
      expect(rule.startsWith('='), isTrue);
      // Verify no unpaired UTF-16 surrogates after truncation
      final body = rule.substring(1);
      expect(body.runes.length, equals(120));
      expect(body, equals(String.fromCharCodes(body.runes)));
    });

    test('formatCommentBlockRuleLabel formats exact, user, and long rules', () {
      expect(formatCommentBlockRuleLabel('=顶'), equals('顶'));
      expect(formatCommentBlockRuleLabel('user:垃圾广告号'), equals('@垃圾广告号'));
      expect(formatCommentBlockRuleLabel('=user:你好'), equals('user:你好'));
      final longRule = List.filled(30, '广').join();
      final label = formatCommentBlockRuleLabel(longRule, maxChars: 10);
      expect(label, equals('${List.filled(10, '广').join()}…'));
    });
  });

  group('computeDoubleTapZoomMatrix', () {
    test('returns identity when scale <= 1 or viewport invalid', () {
      expect(
        computeDoubleTapZoomMatrix(
          focalPoint: const Offset(100, 100),
          viewportWidth: 400,
          viewportHeight: 800,
          scale: 1.0,
        ),
        equals(Matrix4.identity()),
      );
      expect(
        computeDoubleTapZoomMatrix(
          focalPoint: const Offset(100, 100),
          viewportWidth: 0,
          viewportHeight: 800,
          scale: 2.0,
        ),
        equals(Matrix4.identity()),
      );
    });

    test('zooms centered focal point properly without drift', () {
      final m = computeDoubleTapZoomMatrix(
        focalPoint: const Offset(200, 400),
        viewportWidth: 400,
        viewportHeight: 800,
        scale: 2.0,
      );
      expect(m.getMaxScaleOnAxis(), closeTo(2.0, 1e-6));
      final t = m.getTranslation();
      expect(t.x, closeTo(-200.0, 1e-6));
      expect(t.y, closeTo(-400.0, 1e-6));
    });

    test('clamps top-left and bottom-right corners to viewport bounds', () {
      final topLeft = computeDoubleTapZoomMatrix(
        focalPoint: const Offset(-50, -30),
        viewportWidth: 400,
        viewportHeight: 800,
        scale: 2.0,
      );
      expect(topLeft.getTranslation().x, closeTo(0.0, 1e-6));
      expect(topLeft.getTranslation().y, closeTo(0.0, 1e-6));

      final bottomRight = computeDoubleTapZoomMatrix(
        focalPoint: const Offset(500, 950),
        viewportWidth: 400,
        viewportHeight: 800,
        scale: 2.0,
      );
      expect(bottomRight.getTranslation().x, closeTo(-400.0, 1e-6));
      expect(bottomRight.getTranslation().y, closeTo(-800.0, 1e-6));
    });
  });
}
