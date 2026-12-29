import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/network/jm_crypto.dart';
import 'package:jmlis/core/storage/secure_credential_store.dart';
import 'package:jmlis/data/models/comic_models.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';
import 'package:jmlis/data/sources/direct_jm_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryCredentialStore implements SecureCredentialStore {
  String? sessionPassword;
  bool remember = true;
  String rememberedUsername = '';
  String rememberedPassword = '';

  @override
  Future<String?> readDirectSessionPassword() async => sessionPassword;

  @override
  Future<void> writeDirectSessionPassword(String password) async {
    sessionPassword = password;
  }

  @override
  Future<void> deleteDirectSessionPassword() async {
    sessionPassword = null;
  }

  @override
  Future<({bool remember, String username, String password})> readRememberedCredentials() async {
    if (!remember) return (remember: false, username: '', password: '');
    return (remember: true, username: rememberedUsername, password: rememberedPassword);
  }

  @override
  Future<void> saveRememberedCredentials({
    required String username,
    required String password,
  }) async {
    remember = true;
    rememberedUsername = username;
    rememberedPassword = password;
  }

  @override
  Future<void> setRememberCredentialsPreference(bool enabled) async {
    remember = enabled;
    if (!enabled) {
      await clearRememberedCredentials();
    }
  }

  @override
  Future<void> clearRememberedCredentials() async {
    rememberedUsername = '';
    rememberedPassword = '';
  }
}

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

    test('cold start /setting stays anonymous and preserves saved AVS, __cflb, and session domain', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_avs': 'valid_saved_avs',
        'direct_jm_cookies': jsonEncode({
          'AVS': 'valid_saved_avs',
          '__cflb': 'cflb_login_origin',
          'remember': 'keep_me',
        }),
        'direct_jm_session_domain': 'api2.test',
        'direct_jm_profile': jsonEncode({
          'is_logged_in': true,
          'uid': '10001',
          'username': 'tester',
        }),
      });
      String? settingCookie;
      String? favoriteHost;
      String? favoriteCookie;
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['api1.test', 'api2.test']}),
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
              'set-cookie': [
                'AVS=guest_override; path=/',
                '__cflb=guest_cflb; path=/',
                'ipcountry=TW; path=/',
              ],
            },
          );
        }
        if (options.uri.path == '/favorite') {
          favoriteHost = options.uri.host;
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
      expect(settingCookie, isNull);
      expect(favoriteHost, 'api2.test');
      expect(favoriteCookie, contains('AVS=valid_saved_avs'));
      expect(favoriteCookie, contains('__cflb=cflb_login_origin'));
      expect(favoriteCookie, contains('remember=keep_me'));
      expect(favoriteCookie, isNot(contains('guest_override')));
      expect(favoriteCookie, isNot(contains('guest_cflb')));
    });

    test('login persists session domain and probeDomains stays anonymous without displacing it', () async {
      final probeCookies = <String?>[];
      String? loginCookie;
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        final host = options.uri.host;
        final path = options.uri.path;
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['api1.test', 'api2.test']}),
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          return ResponseBody.fromString(enc, 200);
        }
        if (path == '/setting') {
          probeCookies.add(options.headers['Cookie']?.toString());
          final enc = _encryptPayload(jsonEncode({}), ts);
          return ResponseBody.fromString(
            jsonEncode({'code': 200, 'data': enc}),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
              'set-cookie': ['AVS=guest_init; path=/', '__cflb=guest_cflb; path=/'],
            },
          );
        }
        if (path == '/login') {
          loginCookie = options.headers['Cookie']?.toString();
          if (host == 'api1.test') {
            return _jsonBody('<html>Blocked</html>', statusCode: 403);
          }
          final enc = _encryptPayload(
            jsonEncode({'uid': '10001', 'username': 'tester', 's': 'login_avs_token'}),
            ts,
          );
          return ResponseBody.fromString(
            jsonEncode({'code': 200, 'data': enc}),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
              'set-cookie': ['AVS=login_avs_token; path=/', '__cflb=cflb_api2; path=/'],
            },
          );
        }
        if (path == '/favorite') {
          final enc = _encryptPayload(
            jsonEncode({'list': [], 'folder_list': [], 'total': 0, 'count': 20}),
            ts,
          );
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        return ResponseBody.fromBytes(Uint8List.fromList([1, 2, 3]), 200);
      });

      final source1 = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );
      await source1.login('tester', 'secret');
      expect(loginCookie ?? '', isNot(contains('AVS=')));
      expect(loginCookie ?? '', isNot(contains('__cflb=')));

      probeCookies.clear();
      await source1.probeDomains();
      expect(probeCookies, isNotEmpty);
      expect(probeCookies.every((c) => c == null), isTrue);

      // 模拟清理后台后全新冷启动
      String? coldFavHost;
      String? coldFavCookie;
      final dio2 = Dio();
      dio2.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.toString().contains('newsvr-2025.txt')) {
          final enc = _encryptPayload(
            jsonEncode({'Server': ['api1.test', 'api2.test']}),
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          return ResponseBody.fromString(enc, 200);
        }
        if (options.uri.path == '/setting') {
          final enc = _encryptPayload(jsonEncode({}), ts);
          return ResponseBody.fromString(
            jsonEncode({'code': 200, 'data': enc}),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
              'set-cookie': ['AVS=guest_cold; path=/', '__cflb=cflb_wrong; path=/'],
            },
          );
        }
        if (options.uri.path == '/favorite') {
          coldFavHost = options.uri.host;
          coldFavCookie = options.headers['Cookie']?.toString();
          final enc = _encryptPayload(
            jsonEncode({'list': [], 'folder_list': [], 'total': 0, 'count': 20}),
            ts,
          );
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        return _jsonBody(jsonEncode({'code': 200, 'data': ''}));
      });

      final source2 = DirectJmSource(
        dio: dio2,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );
      await source2.getFavorites();
      expect(coldFavHost, 'api2.test');
      expect(coldFavCookie, contains('AVS=login_avs_token'));
      expect(coldFavCookie, contains('__cflb=cflb_api2'));
      expect(coldFavCookie, isNot(contains('cflb_wrong')));
    });

    test('silent relogin via SecureCredentialStore recovers from 401 and coalesces concurrent requests', () async {
      final credStore = _MemoryCredentialStore();
      var loginCalls = 0;
      var activeAvs = 'initial_avs';

      Dio makeDio({required bool failInitialAvs}) {
        final d = Dio();
        d.httpClientAdapter = _FakeAdapter((options) async {
          final path = options.uri.path;
          if (options.uri.toString().contains('newsvr-2025.txt')) {
            final enc = _encryptPayload(
              jsonEncode({'Server': ['api1.test']}),
              '',
              secret: JmCrypto.apiDomainServerSecret,
            );
            return ResponseBody.fromString(enc, 200);
          }
          if (path == '/setting') {
            final enc = _encryptPayload(jsonEncode({}), ts);
            return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
          }
          if (path == '/login') {
            loginCalls += 1;
            activeAvs = 'renewed_avs_$loginCalls';
            final enc = _encryptPayload(
              jsonEncode({'uid': '10001', 'username': 'tester', 's': activeAvs}),
              ts,
            );
            return ResponseBody.fromString(
              jsonEncode({'code': 200, 'data': enc}),
              200,
              headers: {
                Headers.contentTypeHeader: [Headers.jsonContentType],
                'set-cookie': ['AVS=$activeAvs; path=/', '__cflb=cflb_$loginCalls; path=/'],
              },
            );
          }
          final cookie = options.headers['Cookie']?.toString() ?? '';
          if (failInitialAvs && cookie.contains('renewed_avs_1')) {
            return _jsonBody(jsonEncode({'code': 401, 'errorMsg': 'expired'}), statusCode: 401);
          }
          if (path == '/favorite') {
            final enc = _encryptPayload(
              jsonEncode({'list': [], 'folder_list': [], 'total': 0, 'count': 20}),
              ts,
            );
            return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
          }
          if (path == '/tags_favorite') {
            final enc = _encryptPayload(jsonEncode({'list': []}), ts);
            return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
          }
          return _jsonBody(jsonEncode({'code': 200, 'data': ''}));
        });
        return d;
      }

      // 1. 首次登录：密码写入安全存储，严禁明文写入 SharedPreferences
      final source1 = DirectJmSource(
        dio: makeDio(failInitialAvs: false),
        clock: () => fixedTime,
        enableBackgroundProbe: false,
        credentialStore: credStore,
      );
      await source1.login('tester@example.com', 's3cr3t!');
      expect(loginCalls, 1);
      expect(credStore.sessionPassword, 's3cr3t!');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('direct_jm_password'), isNull);
      expect(prefs.getString('direct_jm_username'), 'tester@example.com');

      // 2. 模拟冷启动后旧 AVS 已失效：并发调用收藏与收藏标签应合并为 1 次静默重登并双双恢复成功
      final source2 = DirectJmSource(
        dio: makeDio(failInitialAvs: true),
        clock: () => fixedTime,
        enableBackgroundProbe: false,
        credentialStore: credStore,
      );
      final results = await Future.wait<dynamic>([
        source2.getFavorites(),
        source2.getFavoriteTags(),
      ]);
      expect(results[0], isA<FavoritePageResult>());
      expect(results[1], isA<List<FavoriteTagItem>>());
      expect(loginCalls, 2);

      // 3. 退出登录后安全存储中的静默续登密码必须被清除，但不影响单独的记住表单凭据
      await credStore.saveRememberedCredentials(username: 'tester@example.com', password: 's3cr3t!');
      await source2.logout();
      expect(credStore.sessionPassword, isNull);
      final remembered = await credStore.readRememberedCredentials();
      expect(remembered.remember, isTrue);
      expect(remembered.username, 'tester@example.com');
      expect(remembered.password, 's3cr3t!');
    });

    test('persisted last fast API domain skips blocking cold-start discovery', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_last_fast_api_domains': ['fast.test'],
      });
      final hitPaths = <String>[];
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        hitPaths.add('${options.uri.host}${options.uri.path}');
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
      expect(hitPaths, ['fast.test/latest']);
    });

    test('caches scramble_id and skips chapter_view_template on subsequent chapters', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_last_fast_api_domains': ['api.test'],
      });
      var templateCalls = 0;
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.path == '/chapter_view_template') {
          templateCalls++;
          return ResponseBody.fromString('var scramble_id = 221000;', 200);
        }
        if (options.uri.path == '/chapter') {
          final enc = _encryptPayload(
            jsonEncode({'images': ['00001.webp', '00002.webp']}),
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

      final ch1 = await source.getChapterImages('5001');
      final ch2 = await source.getChapterImages('5002');
      expect(ch1.first.scrambleId, 221000);
      expect(ch2.first.scrambleId, 221000);
      expect(templateCalls, 1);
    });

    test('addCustomDomain and removeCustomDomain validate and persist hosts', () async {
      final source = DirectJmSource(
        dio: Dio()..httpClientAdapter = _FakeAdapter((_) async => _jsonBody('{}')),
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      await expectLater(
        source.addCustomDomain(kind: 'api', host: 'not a host'),
        throwsA(isA<ArgumentError>()),
      );

      await source.addCustomDomain(kind: 'api', host: 'https://www.cdnhth.net/foo');
      await source.addCustomDomain(kind: 'image', host: 'img.custom.example');
      final custom = await source.getCustomDomains();
      expect(custom.api, contains('www.cdnhth.net'));
      expect(custom.image, contains('img.custom.example'));

      final snap = await source.getDomainSnapshot();
      expect(snap.api.first, 'www.cdnhth.net');
      expect(snap.image.first, 'img.custom.example');

      await source.removeCustomDomain(kind: 'api', host: 'www.cdnhth.net');
      final after = await source.getCustomDomains();
      expect(after.api, isNot(contains('www.cdnhth.net')));
    });

    test('defaultImageDomains includes newer verified CDN hosts', () {
      expect(DirectJmSource.defaultImageDomains, contains('cdn-msp2.jmdanjonproxy.vip'));
      expect(DirectJmSource.defaultImageDomains, contains('cdn-msp3.jmdanjonproxy.vip'));
      expect(DirectJmSource.defaultImageDomains, contains('cdn-msp.jmdanjonproxy.xyz'));
      expect(DirectJmSource.defaultImageDomains, contains('cdn-msp3.jmapiproxy1.cc'));
    });

    test('probeDomains uses HEAD for image CDNs, rejects HTML, and falls back to Range GET on 405/403', () async {
      final methodsByHost = <String, List<String>>{};
      final pathsByHost = <String, List<String>>{};
      final rangeHeaders = <String, String?>{};
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        final host = options.uri.host;
        if (options.uri.path == '/setting') {
          return _jsonBody(jsonEncode({'code': 200, 'data': ''}));
        }
        methodsByHost.putIfAbsent(host, () => <String>[]).add(options.method);
        pathsByHost.putIfAbsent(host, () => <String>[]).add(options.uri.path);
        if (options.method == 'GET') {
          rangeHeaders[host] = options.headers['Range']?.toString();
        }
        if (host == 'head-ok.test') {
          return ResponseBody.fromBytes(
            Uint8List(0),
            200,
            headers: {
              Headers.contentTypeHeader: ['image/jpeg'],
            },
          );
        }
        if (host == 'head-html.test') {
          return ResponseBody.fromString(
            '<html>Blocked</html>',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          );
        }
        if (host == 'head-405.test') {
          if (options.method == 'HEAD') {
            return ResponseBody.fromBytes(Uint8List(0), 405);
          }
          return ResponseBody.fromBytes(
            Uint8List.fromList([0xFF, 0xD8, 0xFF]),
            206,
            headers: {
              Headers.contentTypeHeader: ['image/jpeg'],
            },
          );
        }
        if (host == 'head-403.test') {
          if (options.method == 'HEAD') {
            return ResponseBody.fromBytes(Uint8List(0), 403);
          }
          return ResponseBody.fromBytes(
            Uint8List.fromList([0xFF, 0xD8, 0xFF]),
            206,
            headers: {
              Headers.contentTypeHeader: ['image/jpeg'],
            },
          );
        }
        return ResponseBody.fromBytes(
          Uint8List(0),
          200,
          headers: {
            Headers.contentTypeHeader: ['image/jpeg'],
          },
        );
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );
      await source.addCustomDomain(kind: 'image', host: 'head-ok.test');
      await source.addCustomDomain(kind: 'image', host: 'head-html.test');
      await source.addCustomDomain(kind: 'image', host: 'head-405.test');
      await source.addCustomDomain(kind: 'image', host: 'head-403.test');

      final res = await source.probeDomains();
      final headOk = res.image.firstWhere((e) => e.domain == 'head-ok.test');
      final headHtml = res.image.firstWhere((e) => e.domain == 'head-html.test');
      final head405 = res.image.firstWhere((e) => e.domain == 'head-405.test');
      final head403 = res.image.firstWhere((e) => e.domain == 'head-403.test');

      expect(headOk.reachable, isTrue);
      expect(methodsByHost['head-ok.test'], ['HEAD']);
      expect(pathsByHost['head-ok.test'], ['/media/albums/blank.jpg']);

      expect(headHtml.reachable, isFalse);
      expect(headHtml.error, 'Blocked HTML');

      expect(head405.reachable, isTrue);
      expect(head405.statusCode, 206);
      expect(methodsByHost['head-405.test'], ['HEAD', 'GET']);
      expect(pathsByHost['head-405.test'], ['/media/albums/blank.jpg', '/media/albums/blank.jpg']);
      expect(rangeHeaders['head-405.test'], 'bytes=0-1023');

      expect(head403.reachable, isTrue);
      expect(head403.statusCode, 206);
      expect(methodsByHost['head-403.test'], ['HEAD', 'GET']);
      expect(rangeHeaders['head-403.test'], 'bytes=0-1023');
    });

    test('fetchChapterImageRaw rejects HTTP 200 HTML response, demotes host, and falls back', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_last_fast_api_domains': ['api.test'],
        'direct_jm_last_fast_image_domains': ['html-cdn.test', 'good-cdn.test'],
      });
      const validJpeg = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10];
      final triedHosts = <String>[];
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        triedHosts.add(options.uri.host);
        if (options.uri.host == 'html-cdn.test') {
          return ResponseBody.fromString(
            '<html>blocked</html>',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          );
        }
        return ResponseBody.fromBytes(
          validJpeg,
          200,
          headers: {
            Headers.contentTypeHeader: ['image/jpeg'],
          },
        );
      });

      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );
      await source.getDomainSnapshot();

      final res = await source.fetchChapterImageRaw(
        const ChapterImageItem(
          index: 1,
          url: 'https://html-cdn.test/media/photos/100/00001.jpg',
          scrambleId: 220980,
        ),
      );

      expect(triedHosts, ['html-cdn.test', 'good-cdn.test']);
      expect(res.bytes, equals(validJpeg));
      final status = await source.getDomainStatus();
      expect(status.demotedImage, contains('html-cdn.test'));
    });

    test('removeCustomDomain removes deleted host from last-fast persistence', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_custom_api_domains': ['custom-api.test'],
        'direct_jm_last_fast_api_domains': ['custom-api.test', 'official.test'],
        'direct_jm_custom_image_domains': ['custom-img.test'],
        'direct_jm_last_fast_image_domains': ['custom-img.test', 'official-img.test'],
      });
      final dio = Dio()..httpClientAdapter = _FakeAdapter((_) async => _jsonBody('{}'));
      final source = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );

      await source.removeCustomDomain(kind: 'api', host: 'custom-api.test');
      await source.removeCustomDomain(kind: 'image', host: 'custom-img.test');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('direct_jm_last_fast_api_domains'), isNot(contains('custom-api.test')));
      expect(prefs.getStringList('direct_jm_last_fast_image_domains'), isNot(contains('custom-img.test')));

      final reloaded = DirectJmSource(
        dio: dio,
        clock: () => fixedTime,
        enableBackgroundProbe: false,
      );
      final snap = await reloaded.getDomainSnapshot();
      expect(snap.api, isNot(contains('custom-api.test')));
      expect(snap.image, isNot(contains('custom-img.test')));
      expect(snap.api, contains('official.test'));
      expect(snap.image, contains('official-img.test'));
    });

    test('login clears cached album detail so isFavorite refreshes immediately', () async {
      SharedPreferences.setMockInitialValues({
        'direct_jm_last_fast_api_domains': ['api.test'],
      });
      var loggedIn = false;
      var albumCalls = 0;
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.path == '/album') {
          albumCalls++;
          final enc = _encryptPayload(
            jsonEncode({
              'id': '422866',
              'name': 'Demo',
              'author': ['A'],
              'tags': ['全彩'],
              'is_favorite': loggedIn,
              'series': [],
            }),
            ts,
          );
          return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
        }
        if (options.uri.path == '/login') {
          loggedIn = true;
          final enc = _encryptPayload(
            jsonEncode({'uid': '1', 'username': 'tester', 's': 'avs-tok'}),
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

      final before = await source.getAlbumDetail('422866');
      expect(before.isFavorite, isFalse);
      expect(albumCalls, 1);

      await source.login('tester', 'pw');

      final after = await source.getAlbumDetail('422866');
      expect(after.isFavorite, isTrue);
      expect(albumCalls, 2);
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

  test('getNovelComments uses mode=novel and returns server total', () async {
    final fixedTime = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    final ts = '${fixedTime.millisecondsSinceEpoch ~/ 1000}';
    Map<String, dynamic>? capturedQuery;
    final dio = Dio();
    dio.httpClientAdapter = _FakeAdapter((options) async {
      if (options.uri.path == '/forum') {
        capturedQuery = Map<String, dynamic>.from(options.queryParameters);
        final enc = _encryptPayload(
          jsonEncode({
            'total': 46,
            'list': [
              {'CID': '1070', 'NID': '13', 'username': 'u1', 'content': 'good', 'addtime': '2026'},
              {'CID': '1058', 'NID': '13', 'username': 'u2', 'content': 'nice', 'addtime': '2026'},
            ],
          }),
          ts,
        );
        return _jsonBody(jsonEncode({'code': 200, 'data': enc}));
      }
      return ResponseBody.fromString('not found', 404);
    });

    final source = DirectJmSource(
      dio: dio,
      clock: () => fixedTime,
      enableBackgroundProbe: false,
    );

    final res = await source.getNovelComments('13', page: 1);
    expect(capturedQuery?['mode'], 'novel');
    expect(capturedQuery?['nid'], '13');
    expect(capturedQuery?['page'], 1);
    expect(res.total, 46);
    expect(res.page, 1);
    expect(res.comments, hasLength(2));
  });
}
