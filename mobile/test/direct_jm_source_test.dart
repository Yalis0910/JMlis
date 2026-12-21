import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/network/jm_crypto.dart';
import 'package:jmlis/data/models/comic_models.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';
import 'package:jmlis/data/sources/direct_jm_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _FakeAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

String _encryptPayload(String plain, String ts, {String? secret}) {
  final keyStr = JmCrypto.md5Hex('$ts${secret ?? JmCrypto.appDataSecret}');
  final key = enc.Key.fromUtf8(keyStr);
  final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.ecb));
  return encrypter.encrypt(plain).base64;
}

ResponseBody _jsonBody(String body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    body,
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('DomainHealthTracker', () {
    test('applies exponential backoff cooldown and clears on success', () {
      var now = DateTime(2026, 12, 19, 9, 0, 0);
      final tracker = DomainHealthTracker(clock: () => now);

      tracker.recordFailure('bad.example');
      expect(tracker.isDemoted('bad.example'), isTrue);
      now = now.add(const Duration(seconds: 59));
      expect(tracker.isDemoted('bad.example'), isTrue);
      now = now.add(const Duration(seconds: 2));
      expect(tracker.isDemoted('bad.example'), isFalse);

      // 2nd failure -> 180s
      tracker.recordFailure('bad.example');
      now = now.add(const Duration(seconds: 179));
      expect(tracker.isDemoted('bad.example'), isTrue);
      now = now.add(const Duration(seconds: 2));
      expect(tracker.isDemoted('bad.example'), isFalse);

      // 3rd failure -> 600s
      tracker.recordFailure('bad.example');
      now = now.add(const Duration(seconds: 599));
      expect(tracker.isDemoted('bad.example'), isTrue);
      now = now.add(const Duration(seconds: 2));
      expect(tracker.isDemoted('bad.example'), isFalse);

      // Success resets failCount back to 60s backoff on next failure
      tracker.recordSuccess('bad.example', latencyMs: 300);
      tracker.recordFailure('bad.example');
      now = now.add(const Duration(seconds: 61));
      expect(tracker.isDemoted('bad.example'), isFalse);
    });

    test('switches leader only when hysteresis threshold is met', () {
      final tracker = DomainHealthTracker();
      tracker.recordSuccess('a.test', latencyMs: 410, resetEwma: true);
      tracker.recordSuccess('b.test', latencyMs: 390, resetEwma: true);
      tracker.setPreferredLeader('a.test');

      // 390ms is only ~4.9% faster than 410ms -> keep a.test
      expect(tracker.order(['a.test', 'b.test']).first, 'a.test');

      // 250ms vs 410ms (~39% faster and delta 160ms >= 100ms) -> switch to b.test
      tracker.recordSuccess('b.test', latencyMs: 250, resetEwma: true);
      expect(tracker.order(['a.test', 'b.test']).first, 'b.test');
    });

    test('smooths latency with EWMA and flags consecutive slow responses', () {
      final tracker = DomainHealthTracker();
      tracker.recordSuccess('slow.test', latencyMs: 1000, resetEwma: true);
      expect(tracker.latencyOf('slow.test'), 1000);
      expect(tracker.shouldReprobeLeader('slow.test'), isFalse);

      // EWMA: 1000 * 0.7 + 1600 * 0.3 = 1180
      tracker.recordSuccess('slow.test', latencyMs: 1600);
      expect(tracker.latencyOf('slow.test'), 1180);
      expect(tracker.shouldReprobeLeader('slow.test'), isFalse);

      // 2nd consecutive slow response (>= 1500ms) triggers reprobe
      tracker.recordSuccess('slow.test', latencyMs: 1800);
      expect(tracker.shouldReprobeLeader('slow.test'), isTrue);

      // Fast response resets consecutive slow counter
      tracker.recordSuccess('slow.test', latencyMs: 300);
      expect(tracker.shouldReprobeLeader('slow.test'), isFalse);
    });

    test('demotes failing pinned host temporarily and restores after cooldown', () {
      var now = DateTime(2026, 12, 19, 9, 0, 0);
      final tracker = DomainHealthTracker(clock: () => now);
      final base = ['pinned.test', 'backup.test'];

      expect(tracker.order(base, pinned: const ['pinned.test']), ['pinned.test', 'backup.test']);

      tracker.recordFailure('pinned.test');
      expect(tracker.order(base, pinned: const ['pinned.test']), ['backup.test', 'pinned.test']);

      now = now.add(const Duration(seconds: 61));
      expect(tracker.order(base, pinned: const ['pinned.test']), ['pinned.test', 'backup.test']);
    });

    test('orders all-demoted hosts by earliest expiring cooldown', () {
      var now = DateTime(2026, 12, 19, 9, 0, 0);
      final tracker = DomainHealthTracker(clock: () => now);

      tracker.recordFailure('late.test');
      tracker.recordFailure('late.test'); // 180s
      now = now.add(const Duration(seconds: 1));
      tracker.recordFailure('soon.test'); // 60s

      final ordered = tracker.order(['late.test', 'soon.test']);
      expect(ordered, ['soon.test', 'late.test']);
    });
  });

  group('DirectJmSource failover & probing', () {
    final fixedTime = DateTime(2026, 12, 19, 9, 0, 0);
    final ts = '${fixedTime.millisecondsSinceEpoch ~/ 1000}';

    test('falls back on HTTP 403 inside _reqApi and demotes blocked API host', () async {
      final latestHitHosts = <String>[];
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        final host = options.uri.host;
        final path = options.uri.path;
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['blocked.test', 'healthy.test']}),
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          return ResponseBody.fromString(enc, 200);
        }
        if (path == '/setting') {
          final enc = _encryptPayload(jsonEncode({'img_host': 'img1.test'}), ts);
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        latestHitHosts.add(host);
        if (host == 'blocked.test') {
          return _jsonBody('<html>Blocked</html>', statusCode: 403);
        }
        final enc = _encryptPayload(jsonEncode([]), ts);
        return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      final items = await source.getLatest();
      expect(items, isEmpty);
      expect(latestHitHosts, ['blocked.test', 'healthy.test']);
      final snap = await source.getDomainSnapshot();
      expect(snap.api.first, 'healthy.test');
      final status = await source.getDomainStatus();
      expect(status.demotedApi, contains('blocked.test'));

      // 下一次请求直接跳过冷却中的 blocked.test
      await source.getLatest();
      expect(latestHitHosts, ['blocked.test', 'healthy.test', 'healthy.test']);
    });

    test('rethrows DioException 403 when every API node returns 403', () async {
      final latestHitHosts = <String>[];
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['a.test', 'b.test']}),
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          return ResponseBody.fromString(enc, 200);
        }
        if (options.uri.path == '/setting') {
          final enc = _encryptPayload(jsonEncode({}), ts);
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        latestHitHosts.add(options.uri.host);
        return _jsonBody('<html>Forbidden</html>', statusCode: 403);
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      await expectLater(
        source.getLatest(),
        throwsA(
          isA<DioException>().having((e) => e.response?.statusCode, 'statusCode', 403),
        ),
      );
      expect(latestHitHosts, ['a.test', 'b.test']);
    });

    test('rethrows HTTP 401 without demoting healthy API host', () async {
      final dio = Dio();
      var latestCalls = 0;
      dio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['first.test', 'second.test']}),
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          return ResponseBody.fromString(enc, 200);
        }
        if (options.uri.path == '/setting') {
          final enc = _encryptPayload(jsonEncode({}), ts);
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        latestCalls += 1;
        return _jsonBody(jsonEncode({'code': 401, 'errorMsg': 'unauthorized'}), statusCode: 401);
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      await expectLater(source.getLatest(), throwsA(isA<DioException>()));
      expect(latestCalls, 1);
      final status = await source.getDomainStatus();
      expect(status.demotedApi, isEmpty);
    });

    test('probeDomains rejects HTML 200 WAF page and promotes healthy fastest host', () async {
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        final host = options.uri.host;
        if (options.uri.path == '/setting') {
          if (host == DirectJmSource.defaultApiDomains.first) {
            return ResponseBody.fromString('<html>Challenge</html>', 200);
          }
          if (host == DirectJmSource.defaultApiDomains[1]) {
            return _jsonBody(jsonEncode({'code': 200, 'data': ''}));
          }
          return _jsonBody('error', statusCode: 503);
        }
        return ResponseBody.fromBytes(Uint8List.fromList([1, 2, 3]), 200);
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      final res = await source.probeDomains();
      final bad = res.api.firstWhere((e) => e.domain == DirectJmSource.defaultApiDomains.first);
      expect(bad.reachable, isFalse);
      expect(bad.error, 'Invalid JSON');

      final snap = await source.getDomainSnapshot();
      expect(snap.api.first, DirectJmSource.defaultApiDomains[1]);
    });

    test('setting refresh does not resurrect a demoted img_host', () async {
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['api1.test']}),
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          return ResponseBody.fromString(enc, 200);
        }
        if (options.uri.path == '/setting') {
          final enc = _encryptPayload(jsonEncode({'img_host': 'dead-img.test'}), ts);
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        if (options.uri.path == '/chapter') {
          final enc = _encryptPayload(jsonEncode({'images': <String>[]}), ts);
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        if (options.uri.path == '/latest') {
          final enc = _encryptPayload(jsonEncode([]), ts);
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        // 模拟 dead-img.test 不可达，其它图床正常
        if (options.uri.host == 'dead-img.test') {
          return ResponseBody.fromBytes(Uint8List(0), 503);
        }
        return ResponseBody.fromBytes(Uint8List.fromList([1, 2, 3]), 200);
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      // 首次拉取 setting 把 dead-img.test 放入列表
      await source.getLatest();
      // 探测标记 dead-img.test 不可达（冷却）
      final firstProbe = await source.probeDomains();
      expect(firstProbe.image.firstWhere((e) => e.domain == 'dead-img.test').reachable, isFalse);

      // 触发 getChapterImages 空 images 异常，强制下次 _ensureReady() 重新拉取 /setting
      await source.getChapterImages('123').catchError((_) => <ChapterImageItem>[]);
      await source.getLatest();

      final status = await source.getDomainStatus();
      final snap = await source.getDomainSnapshot();
      expect(status.demotedImage, contains('dead-img.test'));
      expect(snap.image.first, isNot('dead-img.test'));
    });

    test('novel detail and list covers include healthy CDN fallbacks and skip demoted hosts', () async {
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['api1.test']}),
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          return ResponseBody.fromString(enc, 200);
        }
        if (options.uri.path == '/setting') {
          final enc = _encryptPayload(jsonEncode({'img_host': 'dead-img.test'}), ts);
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        if (options.uri.path == '/novel') {
          final enc = _encryptPayload(
            jsonEncode({
              'id': 13,
              'name': 'Test Novel',
              'images': '/media/novels/13_tmb.jpg',
              'related_list': [
                {
                  'id': '98',
                  'name': 'Related Novel',
                  'image': '/media/novels/98_tmb.jpg',
                },
              ],
              'series': [],
              'tags': [],
              'comment_total': [],
            }),
            ts,
          );
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        if (options.uri.path == '/novels') {
          final enc = _encryptPayload(
            jsonEncode({
              'total': 1,
              'list': [
                {
                  'id': '94',
                  'name': 'List Novel',
                  'image': 'https://dead-img.test/media/novels/94_tmb.jpg',
                },
              ],
            }),
            ts,
          );
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        // dead-img.test fails, all other image hosts succeed
        if (options.uri.host == 'dead-img.test') {
          return ResponseBody.fromBytes(Uint8List(0), 503);
        }
        return ResponseBody.fromBytes(Uint8List.fromList([1, 2, 3]), 200);
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      // Initialize & mark dead-img.test demoted via probe
      await source.getNovelList();
      await source.probeDomains();

      final detail = await source.getNovelDetail('13');
      expect(detail.coverUrl, isNot(contains('dead-img.test')));
      expect(detail.coverUrl, endsWith('/media/novels/13_tmb.jpg'));
      expect(detail.coverFallbacks, hasLength(2));
      expect(detail.coverFallbacks.every((u) => !u.contains('dead-img.test')), isTrue);
      expect(detail.coverHeaders['X-Requested-With'], 'com.JMComic3.app');
      expect(detail.coverHeaders['Referer'], 'https://api1.test');

      expect(detail.related, hasLength(1));
      expect(detail.related.first.coverUrl, isNot(contains('dead-img.test')));
      expect(detail.related.first.coverUrl, endsWith('/media/novels/98_tmb.jpg'));
      expect(detail.related.first.coverFallbacks, hasLength(2));

      final listRes = await source.getNovelList();
      expect(listRes.novels, hasLength(1));
      final listNovel = listRes.novels.first;
      expect(listNovel.coverUrl, isNot(contains('dead-img.test')));
      expect(listNovel.coverUrl, endsWith('/media/novels/94_tmb.jpg'));
      expect(listNovel.coverFallbacks, hasLength(2));
    });

    test('novel full URL cover prefers healthy pinned host before unpinned upstream host', () async {
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['api1.test']}),
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          return ResponseBody.fromString(enc, 200);
        }
        if (options.uri.path == '/setting') {
          final enc = _encryptPayload(jsonEncode({'img_host': 'img1.test'}), ts);
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        if (options.uri.path == '/novels') {
          final enc = _encryptPayload(
            jsonEncode({
              'total': 1,
              'list': [
                {
                  'id': '95',
                  'name': 'Pinned Test Novel',
                  'image': 'https://upstream.test/media/novels/95_tmb.jpg',
                },
              ],
            }),
            ts,
          );
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        return ResponseBody.fromBytes(Uint8List.fromList([1, 2, 3]), 200);
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      await source.pinDomains(kind: 'image', domain: 'pinned-img.test');
      final listRes = await source.getNovelList();
      final novel = listRes.novels.first;
      expect(novel.coverUrl, 'https://pinned-img.test/media/novels/95_tmb.jpg');
      expect(novel.coverFallbacks, contains('https://upstream.test/media/novels/95_tmb.jpg'));
      expect(novel.coverFallbacks, hasLength(2));
    });

    test('getFavorites maps HTTP 401 to SessionExpiredException without demoting host', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_avs': 'expired_avs_token',
        'direct_jm_profile': jsonEncode({
          'is_logged_in': true,
          'uid': '10001',
          'username': 'tester',
        }),
      });
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['api1.test']}),
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          return ResponseBody.fromString(enc, 200);
        }
        if (options.uri.path == '/setting') {
          final enc = _encryptPayload(jsonEncode({}), ts);
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        if (options.uri.path == '/favorite') {
          return _jsonBody(jsonEncode({'code': 401, 'errorMsg': 'unauthorized'}), statusCode: 401);
        }
        return _jsonBody(jsonEncode({'code': 200, 'data': ''}));
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      await expectLater(source.getFavorites(), throwsA(isA<SessionExpiredException>()));
      final status = await source.getDomainStatus();
      expect(status.demotedApi, isEmpty);
    });

    test('cold start /setting preserves saved AVS and sends session cookies', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_avs': 'valid_saved_avs',
        'direct_jm_cookies': jsonEncode({
          'AVS': 'valid_saved_avs',
          'remember': 'keep_me',
        }),
        'direct_jm_profile': jsonEncode({
          'is_logged_in': true,
          'uid': '10001',
          'username': 'tester',
        }),
      });
      String? settingCookie;
      String? favoriteCookie;
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['api1.test']}),
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          return ResponseBody.fromString(enc, 200);
        }
        if (options.uri.path == '/setting') {
          settingCookie = options.headers['Cookie']?.toString();
          final enc = _encryptPayload(jsonEncode({}), ts);
          return ResponseBody.fromString(
            jsonEncode({'code': 200, 'data': enc}),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
              'set-cookie': ['AVS=guest_override; path=/', 'ipcountry=TW; path=/'],
            },
          );
        }
        if (options.uri.path == '/favorite') {
          favoriteCookie = options.headers['Cookie']?.toString();
          final enc = _encryptPayload(
            jsonEncode({'list': [], 'folder_list': [], 'total': 0, 'count': 20}),
            ts,
          );
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        return _jsonBody(jsonEncode({'code': 200, 'data': ''}));
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      await source.getFavorites();
      expect(settingCookie, contains('AVS=valid_saved_avs'));
      expect(settingCookie, contains('remember=keep_me'));
      expect(favoriteCookie, contains('AVS=valid_saved_avs'));
      expect(favoriteCookie, isNot(contains('guest_override')));
      expect(favoriteCookie, contains('remember=keep_me'));
      expect(favoriteCookie, contains('ipcountry=TW'));
    });
  });

  test('isSessionExpiredError ignores PIN lock 401 responses', () {
    final req = RequestOptions(path: '/api/v2/user/favorites');
    final session401 = DioException(
      requestOptions: req,
      response: Response(requestOptions: req, statusCode: 401),
      type: DioExceptionType.badResponse,
    );
    final pin401 = DioException(
      requestOptions: req,
      response: Response(
        requestOptions: req,
        statusCode: 401,
        headers: Headers.fromMap({
          'x-pin-required': ['1'],
        }),
      ),
      type: DioExceptionType.badResponse,
    );
    final server500 = DioException(
      requestOptions: req,
      response: Response(requestOptions: req, statusCode: 500),
      type: DioExceptionType.badResponse,
    );

    expect(isSessionExpiredError(const SessionExpiredException()), isTrue);
    expect(isSessionExpiredError(session401), isTrue);
    expect(isSessionExpiredError(pin401), isFalse);
    expect(isSessionExpiredError(server500), isFalse);
    expect(isSessionExpiredError(Exception('network timeout')), isFalse);
  });
}
