import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/storage/media_disk_cache.dart';
import 'package:jmlis/plugins/media/plugin_image_provider.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/runtime/plugin_host_bridge.dart';
import 'package:jmlis/plugins/security/plugin_secure_storage.dart';

class _CancelOnceAdapter implements HttpClientAdapter {
  int attempts = 0;
  final void Function() onFirstRequest;

  _CancelOnceAdapter(this.onFirstRequest);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    attempts++;
    onFirstRequest();
    throw DioException.requestCancelled(
      requestOptions: options,
      reason: 'cancelled',
    );
  }

  @override
  void close({bool force = false}) {}
}

class _RedirectCheckingAdapter implements HttpClientAdapter {
  final List<({Uri uri, Map<String, dynamic> headers})> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add((uri: options.uri, headers: Map<String, dynamic>.from(options.headers)));
    if (options.uri.host == 'a.example.com') {
      return ResponseBody.fromString(
        '',
        302,
        headers: {
          'location': ['https://b.example.org/final'],
        },
      );
    }
    return ResponseBody.fromString('ok-body', 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('jmlis_bridge_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('HTML parser & paragraph extractor work accurately', () {
    final bridge = PluginHostBridge(
      pluginKey: 'demo',
      allowedDomains: const ['example.com'],
      storeDir: Directory('${tempDir.path}/demo'),
      secureStorage: InMemoryPluginSecureStorage(),
    );
    const sample = '''
      <html><body>
        <div id="content" class="reader">
          <p>第一段内容</p>
          <script>alert("noise")</script>
          第二段<br/>第三段
        </div>
      </body></html>
    ''';
    final ast = bridge.handleHtmlOp('parse', {'html': sample}) as Map;
    expect(ast['t'], '#root');
    final paras = bridge.handleHtmlOp('paragraphs', {
      'html': sample,
      'selector': '#content.reader',
    }) as List<String>;
    expect(paras, ['第一段内容', '第二段', '第三段']);
  });

  test('JS runtime Jmlis.html.paragraphs splits <pre> newlines into paragraphs', () {
    final bridge = PluginHostBridge(
      pluginKey: 'cool18',
      allowedDomains: const ['www.cool18.com'],
      storeDir: Directory('${tempDir.path}/cool18'),
      secureStorage: InMemoryPluginSecureStorage(),
    );
    const sample =
        '<html><body><div id="content-section"><pre>第一段\n\n第二段\r\n第三段</pre></div></body></html>';
    final ast = bridge.handleHtmlOp('parse', {'html': sample});
    final runtimePath = File('assets/plugins/jmlis_runtime.js').absolute.path;
    final script = '''
const fs = require('fs');
const vm = require('vm');
const runtimeCode = fs.readFileSync(${jsonEncode(runtimePath)}, 'utf8');
const ast = ${jsonEncode(ast)};
const sandbox = {
  Jmlis: {
    __native: {
      html(op) { if (op === 'parse') return ast; throw new Error(op); },
      request() { throw new Error('blocked'); },
      crypto() { throw new Error('blocked'); },
      cookies() { throw new Error('blocked'); },
      store() { throw new Error('blocked'); },
      log() {},
    },
  },
};
sandbox.globalThis = sandbox;
const ctx = vm.createContext(sandbox);
vm.runInContext(runtimeCode, ctx);
ctx.Jmlis.html.parse('').then((doc) => {
  const out = ctx.Jmlis.html.paragraphs(doc, '#content-section');
  process.stdout.write(JSON.stringify(out));
}).catch((err) => {
  console.error(err);
  process.exit(1);
});
''';
    final result = Process.runSync(
      'node',
      ['-e', script],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (result.exitCode != 0) {
      fail('node runtime test failed: ${result.stderr}');
    }
    final paras = (jsonDecode(result.stdout as String) as List).cast<String>();
    expect(paras, ['第一段', '第二段', '第三段']);
  });

  test('Crypto primitives round-trip correctly', () {
    final bridge = PluginHostBridge(
      pluginKey: 'demo',
      allowedDomains: const ['example.com'],
      storeDir: Directory('${tempDir.path}/demo'),
      secureStorage: InMemoryPluginSecureStorage(),
    );
    expect(
      bridge.handleCryptoOp('md5', {'input': 'hello'}),
      '5d41402abc4b2a76b9719d911017c592',
    );
    final b64 = bridge.handleCryptoOp('base64Encode', {'input': 'JMlis'}) as String;
    expect(bridge.handleCryptoOp('base64Decode', {'input': b64}), 'JMlis');

    final keyB64 = base64Encode(utf8.encode('1234567890123456'));
    final ivB64 = base64Encode(utf8.encode('abcdef1234567890'));
    final dataB64 = base64Encode(utf8.encode('secret payload'));
    final encB64 = bridge.handleCryptoOp('aesCbcEncrypt', {
      'dataBase64': dataB64,
      'keyBase64': keyB64,
      'ivBase64': ivB64,
    }) as String;
    final decB64 = bridge.handleCryptoOp('aesCbcDecrypt', {
      'dataBase64': encB64,
      'keyBase64': keyB64,
      'ivBase64': ivB64,
    }) as String;
    expect(utf8.decode(base64Decode(decB64)), 'secret payload');

    // PluginImageService XOR decrypt
    final xorKey = Uint8List.fromList([0x5A, 0xA5]);
    final original = Uint8List.fromList([1, 2, 3, 4, 5]);
    final scrambled = Uint8List.fromList([
      for (var i = 0; i < original.length; i++) original[i] ^ xorKey[i % xorKey.length],
    ]);
    final restored = PluginImageService.decryptBytesIfNeeded(
      scrambled,
      PluginImageDecrypt(type: 'xor', keyBase64: base64Encode(xorKey)),
    );
    expect(restored, original);
  });

  test('KV store enforces 2 MiB hard quota', () async {
    final bridge = PluginHostBridge(
      pluginKey: 'demo',
      allowedDomains: const ['example.com'],
      storeDir: Directory('${tempDir.path}/demo'),
      secureStorage: InMemoryPluginSecureStorage(),
    );
    await bridge.handleStoreOp('set', {'key': 'origin', 'value': 'https://example.com'});
    expect(await bridge.handleStoreOp('get', {'key': 'origin'}), 'https://example.com');

    final huge = 'x' * (2 * 1024 * 1024 + 1024);
    await expectLater(
      bridge.handleStoreOp('set', {'key': 'blob', 'value': huge}),
      throwsA(isA<PluginException>()),
    );
  });

  test('Cookies are isolated per plugin and wiped on logout', () async {
    final storage = InMemoryPluginSecureStorage();
    final bridgeA = PluginHostBridge(
      pluginKey: 'site_a',
      allowedDomains: const ['a.example.com'],
      storeDir: Directory('${tempDir.path}/a'),
      secureStorage: storage,
    );
    final bridgeB = PluginHostBridge(
      pluginKey: 'site_b',
      allowedDomains: const ['b.example.com'],
      storeDir: Directory('${tempDir.path}/b'),
      secureStorage: storage,
    );

    final imported = await bridgeA.importCookieHeader('sid=aaa; uid=123');
    expect(imported, 2);
    expect(await bridgeA.listCookieNames(), ['sid', 'uid']);
    expect(await bridgeB.listCookieNames(), isEmpty);

    await bridgeA.clearAllAuthData();
    expect(await bridgeA.listCookieNames(), isEmpty);
    expect(storage.hasAnyData('site_a'), isFalse);
  });

  test('Synced cookies stay on their real host bucket and reach only matching hosts', () async {
    final storage = InMemoryPluginSecureStorage();
    final bridge = PluginHostBridge(
      pluginKey: 'site_a',
      allowedDomains: const ['wnacg.com', 'wn001.cfd'],
      storeDir: Directory('${tempDir.path}/a'),
      secureStorage: storage,
    );

    final imported = await bridge.importCookiesByDomain({
      'www.wnacg.com': {'sl-session': 'login-session'},
      'wnacg.com': {'_ym_uid': '123'},
    });
    expect(imported, 2);
    expect(await bridge.listCookieNames(), ['_ym_uid', 'sl-session']);

    final adapter = _RedirectCheckingAdapter();
    final dio = Dio();
    dio.httpClientAdapter = adapter;
    final probe = PluginHostBridge(
      pluginKey: 'site_a',
      allowedDomains: const ['wnacg.com', 'wn001.cfd'],
      storeDir: Directory('${tempDir.path}/a'),
      secureStorage: storage,
      dio: dio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
    );
    await probe.performRequest(
      url: 'https://www.wnacg.com/users-users_fav.html',
      headers: const {},
    );
    await probe.performRequest(
      url: 'https://www.wn001.cfd/users-users_fav.html',
      headers: const {},
    );
    final hostCookies = adapter.requests
        .map((r) => (r.uri.host, (r.headers['Cookie'] ?? r.headers['cookie'] ?? '').toString()))
        .toList();
    final wnacgCookie = hostCookies.firstWhere((e) => e.$1 == 'www.wnacg.com').$2;
    final mirrorCookie = hostCookies.firstWhere((e) => e.$1 == 'www.wn001.cfd').$2;
    expect(wnacgCookie, contains('sl-session=login-session'));
    expect(wnacgCookie, contains('_ym_uid=123'));
    expect(mirrorCookie, isEmpty);
  });

  test('Exact host cookie overrides same-named parent domain cookie regardless of insertion order', () async {
    final storage = InMemoryPluginSecureStorage();
    final bridge = PluginHostBridge(
      pluginKey: 'site_a',
      allowedDomains: const ['wnacg.com'],
      storeDir: Directory('${tempDir.path}/a_prec'),
      secureStorage: storage,
    );

    // Insert exact host BEFORE parent domain to reproduce query-order bug.
    await bridge.importCookiesByDomain({
      'www.wnacg.com': {'sl-session': 'host-login'},
      'wnacg.com': {'sl-session': 'parent-guest', '_ym_uid': '123'},
    });

    final adapter = _RedirectCheckingAdapter();
    final dio = Dio();
    dio.httpClientAdapter = adapter;
    final probe = PluginHostBridge(
      pluginKey: 'site_a',
      allowedDomains: const ['wnacg.com'],
      storeDir: Directory('${tempDir.path}/a_prec'),
      secureStorage: storage,
      dio: dio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
    );

    await probe.performRequest(
      url: 'https://www.wnacg.com/users-users_fav.html',
      headers: const {},
    );
    final sentCookie = (adapter.requests.single.headers['Cookie'] ??
            adapter.requests.single.headers['cookie'] ??
            '')
        .toString();
    expect(sentCookie, contains('sl-session=host-login'));
    expect(sentCookie, contains('_ym_uid=123'));
    expect(sentCookie, isNot(contains('sl-session=parent-guest')));
  });

  test('importCookiesByDomain with replaceDomains clears stale cookies while preserving unrelated buckets', () async {
    final storage = InMemoryPluginSecureStorage();
    final bridge = PluginHostBridge(
      pluginKey: 'site_a',
      allowedDomains: const ['wnacg.com', 'wn001.cfd'],
      storeDir: Directory('${tempDir.path}/a_replace'),
      secureStorage: storage,
    );

    await bridge.importCookiesByDomain({
      'wnacg.com': {'old_legacy': '1', '_ym_uid': 'old'},
      'www.wnacg.com': {'PHPSESSID': 'old_login'},
      'www.wn001.cfd': {'mirror_ck': 'keep'},
    });

    await bridge.importCookiesByDomain(
      {'www.wnacg.com': {'PHPSESSID': 'new_login'}},
      replaceDomains: const ['www.wnacg.com', 'wnacg.com'],
    );
    expect(await bridge.listCookieNames(), ['PHPSESSID', 'mirror_ck']);

    final adapter = _RedirectCheckingAdapter();
    final dio = Dio();
    dio.httpClientAdapter = adapter;
    final probe = PluginHostBridge(
      pluginKey: 'site_a',
      allowedDomains: const ['wnacg.com', 'wn001.cfd'],
      storeDir: Directory('${tempDir.path}/a_replace'),
      secureStorage: storage,
      dio: dio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
    );
    await probe.performRequest(
      url: 'https://www.wnacg.com/users-users_fav.html',
      headers: const {},
    );
    await probe.performRequest(
      url: 'https://www.wn001.cfd/users-users_fav.html',
      headers: const {},
    );
    final wnacgCookie = (adapter.requests[0].headers['Cookie'] ??
            adapter.requests[0].headers['cookie'] ??
            '')
        .toString();
    final mirrorCookie = (adapter.requests[1].headers['Cookie'] ??
            adapter.requests[1].headers['cookie'] ??
            '')
        .toString();
    expect(wnacgCookie, 'PHPSESSID=new_login');
    expect(mirrorCookie, 'mirror_ck=keep');

    // Simulate in-WebView logout returning no cookies for www.wnacg.com.
    await bridge.importCookiesByDomain(
      const {},
      replaceDomains: const ['www.wnacg.com'],
    );
    expect(await bridge.listCookieNames(), ['mirror_ck']);
  });

  test('Cross-origin redirect strips Authorization and Cookie headers', () async {
    final adapter = _RedirectCheckingAdapter();
    final dio = Dio();
    dio.httpClientAdapter = adapter;
    final bridge = PluginHostBridge(
      pluginKey: 'site_a',
      allowedDomains: const ['a.example.com', 'b.example.org'],
      storeDir: Directory('${tempDir.path}/a'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: dio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
    );

    final res = await bridge.performRequest(
      url: 'https://a.example.com/start',
      headers: const {'Authorization': 'Bearer secret', 'Cookie': 'sid=1'},
    );
    expect(res['status'], 200);
    expect(adapter.requests.length, 2);
    final secondHeaders = adapter.requests[1].headers.map((k, v) => MapEntry(k.toLowerCase(), v));
    expect(secondHeaders.containsKey('authorization'), isFalse);
    expect(secondHeaders.containsKey('cookie'), isFalse);
  });

  test('Log buffer redacts sensitive keys and values', () {
    final bridge = PluginHostBridge(
      pluginKey: 'demo',
      allowedDomains: const ['example.com'],
      storeDir: Directory('${tempDir.path}/demo'),
      secureStorage: InMemoryPluginSecureStorage(),
    );
    bridge.appendLog('info', {'user': 'alice', 'cookie': 'sid=secret', 'token': 'abc'});
    expect(bridge.logs.single.message, contains('alice'));
    expect(bridge.logs.single.message, contains('[REDACTED]'));
    expect(bridge.logs.single.message, isNot(contains('sid=secret')));
  });

  test('MediaDiskCache isolates and clears per-plugin buckets', () async {
    final cache = MediaDiskCache(baseDir: Directory('${tempDir.path}/cache'));
    final bucket = MediaDiskCache.pluginBucketName('wnacg');
    await cache.putBytes(bucket, 'k1', Uint8List.fromList([1, 2, 3, 4]));
    expect(await cache.getPluginBucketBytes('wnacg'), 4);
    await cache.clearPluginBucket('wnacg');
    expect(await cache.getPluginBucketBytes('wnacg'), 0);
  });

  test('PluginFilterDef and PluginWorkItem preserve dynamic flag, subtitle, and tags', () {
    final filter = PluginFilterDef.fromJson({
      'key': 'category',
      'label': '分类',
      'default': '',
      'dynamic': true,
      'options': [
        {'value': '', 'label': '全部'},
      ],
    });
    expect(filter.isDynamic, isTrue);
    expect(filter.toJson()['dynamic'], isTrue);

    final staticFilter = PluginFilterDef.fromJson({
      'key': 'sort',
      'label': '排序',
      'options': [
        {'value': 'hot', 'label': '热门'},
      ],
    });
    expect(staticFilter.isDynamic, isFalse);
    expect(staticFilter.toJson().containsKey('dynamic'), isFalse);

    final itemStringTags = PluginWorkItem.fromJson({
      'id': '101',
      'title': '示例小说',
      'subtitle': '一段简介摘要',
      'tags': ['校园', '  纯爱  ', ''],
      'badge': '完结',
    });
    expect(itemStringTags.subtitle, '一段简介摘要');
    expect(itemStringTags.tags, ['校园', '纯爱']);
    expect(itemStringTags.badge, '完结');

    final itemMapTags = PluginWorkItem.fromJson({
      'id': '102',
      'title': '示例漫画',
      'tags': [
        {'name': '全彩'},
        {'name': '  '},
        {'name': '汉化'},
      ],
    });
    expect(itemMapTags.tags, ['全彩', '汉化']);
  });

  test('Secure __auth_* store keys are encrypted in secureStorage, excluded from kv.json, and wiped on logout',
      () async {
    final secure = InMemoryPluginSecureStorage();
    final storeDir = Directory('${tempDir.path}/secure_demo');
    final bridge = PluginHostBridge(
      pluginKey: 'secure_demo',
      allowedDomains: const ['example.com'],
      storeDir: storeDir,
      secureStorage: secure,
    );

    await bridge.handleStoreOp('set', {'key': 'normal_key', 'value': 'plain'});
    await bridge.handleStoreOp('set', {
      'key': '__auth_access_token',
      'value': 'jwt_secret_value',
    });

    expect(
      await bridge.handleStoreOp('get', {'key': '__auth_access_token'}),
      'jwt_secret_value',
    );
    expect(
      await bridge.handleStoreOp('get', {'key': 'normal_key'}),
      'plain',
    );

    final kvFile = File('${storeDir.path}${Platform.pathSeparator}kv.json');
    expect(await kvFile.exists(), isTrue);
    final kvRaw = await kvFile.readAsString();
    expect(kvRaw.contains('normal_key'), isTrue);
    expect(kvRaw.contains('__auth_access_token'), isFalse);
    expect(kvRaw.contains('jwt_secret_value'), isFalse);

    await bridge.clearAllAuthData();
    expect(
      await bridge.handleStoreOp('get', {'key': '__auth_access_token'}),
      isNull,
    );
    expect(
      await bridge.handleStoreOp('get', {'key': 'normal_key'}),
      'plain',
    );

    await bridge.saveSecureStoreValue('__auth_refresh_token', 'rt_123');
    expect(
      await bridge.handleStoreOp('get', {'key': '__auth_refresh_token'}),
      'rt_123',
    );
    await bridge.handleStoreOp('remove', {'key': '__auth_refresh_token'});
    expect(
      await bridge.handleStoreOp('get', {'key': '__auth_refresh_token'}),
      isNull,
    );

    expect(
      () => bridge.saveSecureStoreValue('not_auth_key', 'oops'),
      throwsA(isA<PluginException>()),
    );
    expect(
      () => bridge.saveSecureStoreValue('__auth_bad:key', 'oops'),
      throwsA(isA<PluginException>()),
    );
    expect(
      () => bridge.saveSecureStoreValue('__auth_a*b', 'oops'),
      throwsA(isA<PluginException>()),
    );
  });

  test('cancelled GET request is not retried and logs redact Bearer/Cookie cleanly', () async {
    final dio = Dio();
    late PluginHostBridge bridge;
    final adapter = _CancelOnceAdapter(() {
      bridge.cancelInvocation('inv_cancel_1');
    });
    dio.httpClientAdapter = adapter;
    bridge = PluginHostBridge(
      pluginKey: 'demo',
      allowedDomains: const ['example.com'],
      storeDir: Directory('${tempDir.path}/cancel_demo'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: dio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
    );

    await expectLater(
      () => bridge.performRequest(
        url: 'https://example.com/slow',
        method: 'GET',
        invocationId: 'inv_cancel_1',
      ),
      throwsA(isA<PluginException>()),
    );
    expect(adapter.attempts, 1);

    bridge.appendLog(
      'info',
      'Authorization: Bearer eyJsecret.jwt.token\nCookie: a=1; session=supersecret',
    );
    final msg = bridge.logs.single.message;
    expect(msg, isNot(contains('eyJsecret')));
    expect(msg, isNot(contains('supersecret')));
    expect(msg, isNot(contains(r'$1')));
    expect(msg, contains('[REDACTED]'));
  });

  test('PluginImageService wraps malformed decrypt errors as PluginException', () {
    expect(
      () => PluginImageService.decryptBytesIfNeeded(
        Uint8List.fromList([1, 2, 3]),
        const PluginImageDecrypt(type: 'aes-cbc', keyBase64: '!!!', ivBase64: '!!!'),
      ),
      throwsA(isA<PluginException>().having((e) => e.code, 'code', PluginErrorCode.parse)),
    );
  });

  test('PluginImageDecrypt supports prefix XOR via maxBytes (and offset + maxBytes)', () {
    final acfanKey = utf8.encode('2020-zq3-888');
    final acfanKeyB64 = base64Encode(acfanKey);
    expect(acfanKeyB64, 'MjAyMC16cTMtODg4');

    // JSON round-trip and negative clamping
    final parsed = PluginImageDecrypt.fromJson({
      'type': 'xor',
      'keyBase64': acfanKeyB64,
      'maxBytes': 100,
    })!;
    expect(parsed.maxBytes, 100);
    expect(parsed.offset, 0);
    expect(parsed.toJson(), {
      'type': 'xor',
      'keyBase64': acfanKeyB64,
      'maxBytes': 100,
    });

    final clamped = PluginImageDecrypt.fromJson({
      'type': 'xor',
      'keyBase64': acfanKeyB64,
      'offset': -5,
      'maxBytes': -10,
    })!;
    expect(clamped.offset, 0);
    expect(clamped.maxBytes, 0);
    expect(clamped.toJson(), {'type': 'xor', 'keyBase64': acfanKeyB64});

    // Payload longer than 100 bytes: only [0, 100) XORed, [100, end) untouched
    final plain = Uint8List.fromList(List<int>.generate(250, (i) => i & 0xFF));
    final encrypted = Uint8List.fromList(plain);
    for (var i = 0; i < 100; i++) {
      encrypted[i] ^= acfanKey[i % acfanKey.length];
    }
    final snapshot = Uint8List.fromList(encrypted);
    final restored = PluginImageService.decryptBytesIfNeeded(encrypted, parsed);
    expect(restored, plain);
    expect(encrypted, snapshot, reason: 'input buffer must not be mutated');

    // Payload shorter than maxBytes: entire buffer XORed cleanly
    final shortPlain = Uint8List.fromList(List<int>.generate(40, (i) => (i * 3) & 0xFF));
    final shortEncrypted = Uint8List.fromList([
      for (var i = 0; i < shortPlain.length; i++)
        shortPlain[i] ^ acfanKey[i % acfanKey.length],
    ]);
    expect(PluginImageService.decryptBytesIfNeeded(shortEncrypted, parsed), shortPlain);

    // Combined offset + maxBytes: [0, 10) untouched, [10, 110) XORed, [110, end) untouched
    final offsetEncrypted = Uint8List.fromList(plain);
    for (var i = 0; i < 100; i++) {
      offsetEncrypted[10 + i] ^= acfanKey[i % acfanKey.length];
    }
    final offsetRestored = PluginImageService.decryptBytesIfNeeded(
      offsetEncrypted,
      PluginImageDecrypt(type: 'xor', keyBase64: acfanKeyB64, offset: 10, maxBytes: 100),
    );
    expect(offsetRestored, plain);

    // offset >= length returns raw bytes cleanly
    expect(
      PluginImageService.decryptBytesIfNeeded(
        shortEncrypted,
        PluginImageDecrypt(type: 'xor', keyBase64: acfanKeyB64, offset: 999, maxBytes: 100),
      ),
      shortEncrypted,
    );
  });

  test('MiniURL preserves signed query strings and double slashes, ensureOk preserves statusCode, CSS handles multiline class and |=', () {
    final runtimePath = File('assets/plugins/jmlis_runtime.js').absolute.path;
    final script = '''
const fs = require('fs');
const vm = require('vm');
const runtimeCode = fs.readFileSync(${jsonEncode(runtimePath)}, 'utf8');
const sandbox = {
  Jmlis: {
    __native: {
      request() { throw new Error('blocked'); },
      html() { throw new Error('blocked'); },
      crypto() { throw new Error('blocked'); },
      cookies() { throw new Error('blocked'); },
      store() { throw new Error('blocked'); },
      log() {},
    },
  },
};
sandbox.globalThis = sandbox;
const ctx = vm.createContext(sandbox);
vm.runInContext(runtimeCode, ctx);
const raw = 'https://cdn.example.com/a//b.mp4?secure=AbCd+EfGh/IjKl==&flag';
const u = new ctx.URL(raw);
if (u.toString() !== raw) throw new Error('MiniURL mutated signed URL: ' + u.toString());
const uProtoMulti = new ctx.URL('////t1.qy0.ru/data/t/123.jpg', 'https://www.wnacg.com');
if (uProtoMulti.href !== 'https://t1.qy0.ru/data/t/123.jpg') {
  throw new Error('MiniURL failed to collapse protocol-relative slashes: ' + uProtoMulti.href);
}
const uAbsMulti = new ctx.URL('https:////t1.qy0.ru/data/t/456.jpg');
if (uAbsMulti.href !== 'https://t1.qy0.ru/data/t/456.jpg') {
  throw new Error('MiniURL failed to collapse extra scheme slashes: ' + uAbsMulti.href);
}
const err = ctx.Jmlis.error('HTTP', 'HTTP 403', { statusCode: 403 });
if (err.statusCode !== 403) throw new Error('Missing statusCode on error');
ctx.Jmlis.__native.html = (op) => {
  if (op === 'parse') {
    return {
      t: '#root',
      c: [
        { t: 'div', a: { class: 'foo\\n\\tbar', lang: 'en-US' }, c: ['ok'] },
        { t: 'div', a: { class: 'baz', lang: 'fr' }, c: ['no'] },
      ],
    };
  }
  return null;
};
ctx.Jmlis.html.parse('').then((doc) => {
  const m1 = doc.select('div.bar[lang|="en"]');
  if (m1.length !== 1 || m1[0].text() !== 'ok') {
    throw new Error('CSS multiline class / |= mismatch: ' + m1.length);
  }
  process.stdout.write('OK');
}).catch((e) => {
  console.error(e);
  process.exit(1);
});
''';
    final result = Process.runSync(
      'node',
      ['-e', script],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(result.stdout, 'OK');
  });

  test('wnacg auth routing prioritizes LOGIN_ORIGIN, skips cookieless hosts, uses retries:1, and preserves LOGIN_REQUIRED', () {
    final runtimePath = File('assets/plugins/jmlis_runtime.js').absolute.path;
    final pluginPath = File('../tools/jmlis-plugin-kit/plugins/wnacg/main.js').absolute.path;
    final script = '''
const fs = require('fs');
const vm = require('vm');
const runtimeCode = fs.readFileSync(${jsonEncode(runtimePath)}, 'utf8');
const pluginCode = fs.readFileSync(${jsonEncode(pluginPath)}, 'utf8');

function makeHarness({ store = {}, cookies = {}, handler }) {
  const requests = [];
  const storeMap = new Map(Object.entries(store));
  const sandbox = {
    Jmlis: {
      __native: {
        async request(opts) {
          requests.push(opts);
          return handler(opts);
        },
        async html(op, args) {
          if (op === 'parse') {
            const html = String(args.html || '');
            const m = /class="user_name">([^<]+)<\\/span>/.exec(html);
            const h2 = /<h2>([^<]+)<\\/h2>/.exec(html);
            const lbl = /<label>([^<]+)<\\/label>/.exec(html);
            const root = { t: '#root', c: [] };
            if (m) root.c.push({ t: 'span', a: { class: 'user_name' }, c: [m[1]] });
            if (h2) root.c.push({ t: 'div', a: { class: 'userwrap' }, c: [{ t: 'h2', a: {}, c: [h2[1]] }] });
            if (lbl) root.c.push({ t: 'div', a: { class: 'uwconn' }, c: [{ t: 'label', a: {}, c: [lbl[1]] }] });
            return root;
          }
          return { t: '#root', c: [] };
        },
        async crypto() { throw new Error('unexpected crypto'); },
        async cookies(op, args) {
          if (op === 'get') return cookies[args.url] || '';
          return '';
        },
        async store(op, args) {
          if (op === 'get') return storeMap.get(args.key);
          if (op === 'set') { storeMap.set(args.key, args.value); return true; }
          if (op === 'remove') { storeMap.delete(args.key); return true; }
          return true;
        },
        log() {},
      },
    },
  };
  sandbox.globalThis = sandbox;
  const ctx = vm.createContext(sandbox);
  vm.runInContext(runtimeCode, ctx);
  vm.runInContext(pluginCode, ctx);
  async function invoke(method, args = []) {
    const raw = await vm.runInContext(
      'Jmlis.__invoke("t", ' + JSON.stringify(method) + ', ' + JSON.stringify(JSON.stringify(args)) + ', "{}")',
      ctx
    );
    return JSON.parse(raw);
  }
  return { invoke, requests, storeMap };
}

(async () => {
  // 1) Guest checkAccount makes 0 HTTP requests and returns loggedIn: false.
  {
    const h = makeHarness({ handler: () => { throw new Error('should not request'); } });
    await h.invoke('init');
    const res = await h.invoke('checkAccount');
    if (!res.ok || res.data.loggedIn !== false || h.requests.length !== 0) {
      throw new Error('guest checkAccount failed: ' + JSON.stringify({ res, reqs: h.requests.length }));
    }
  }

  // 2) Logged-in checkAccount prefers www.wnacg.com over saved wn001.cfd and passes retries: 1.
  {
    const h = makeHarness({
      store: { origin: 'https://www.wn001.cfd' },
      cookies: {
        'https://www.wn001.cfd/': 'guest=1',
        'https://www.wnacg.com/': 'login=ok',
      },
      handler: (opts) => {
        if (opts.url.startsWith('https://www.wnacg.com/')) {
          return { status: 200, url: opts.url, headers: {}, body: '<span class="user_name">yaliscn</span>' };
        }
        throw new Error('should have hit www.wnacg.com first');
      },
    });
    await h.invoke('init');
    const res = await h.invoke('checkAccount');
    if (!res.ok || res.data.loggedIn !== true || res.data.username !== 'yaliscn') {
      throw new Error('logged-in checkAccount failed: ' + JSON.stringify(res));
    }
    if (h.requests.length !== 1 || h.requests[0].retries !== 1) {
      throw new Error('expected single retries:1 request, got: ' + JSON.stringify(h.requests));
    }
  }

  // 3) Guest favorites throws LOGIN_REQUIRED with 0 HTTP requests.
  {
    const h = makeHarness({ handler: () => { throw new Error('should not request'); } });
    await h.invoke('init');
    const res = await h.invoke('favorites', [{ page: 1 }]);
    if (res.ok || res.error.code !== 'LOGIN_REQUIRED' || h.requests.length !== 0) {
      throw new Error('guest favorites failed: ' + JSON.stringify({ res, reqs: h.requests.length }));
    }
  }

  // 4) favorites preserves LOGIN_REQUIRED even if a later mirror throws NETWORK.
  {
    const h = makeHarness({
      store: { origin: 'https://www.wn001.cfd' },
      cookies: {
        'https://www.wnacg.com/': 'expired=1',
        'https://www.wn001.cfd/': 'stale=1',
      },
      handler: (opts) => {
        if (opts.url.startsWith('https://www.wnacg.com/')) {
          return { status: 200, url: opts.url, headers: {}, body: '您沒有權限，需要登錄' };
        }
        const err = new Error('network down');
        err.code = 'NETWORK';
        throw err;
      },
    });
    await h.invoke('init');
    const res = await h.invoke('favorites', [{ page: 1 }]);
    if (res.ok || res.error.code !== 'LOGIN_REQUIRED') {
      throw new Error('favorites swallowed LOGIN_REQUIRED: ' + JSON.stringify(res));
    }
  }

  // 5) interaction POST favorite hits www.wnacg.com first even when active origin is a mirror.
  {
    const h = makeHarness({
      store: { origin: 'https://www.wn001.cfd' },
      cookies: {
        'https://www.wn001.cfd/': 'guest=1',
        'https://www.wnacg.com/': 'login=ok',
      },
      handler: (opts) => {
        if (opts.url.startsWith('https://www.wnacg.com/') && opts.method === 'POST') {
          return { status: 200, url: opts.url, headers: {}, body: JSON.stringify({ ret: true }) };
        }
        const err = new Error('mirror unreachable');
        err.code = 'NETWORK';
        throw err;
      },
    });
    await h.invoke('init');
    const res = await h.invoke('interaction', ['12345', { type: 'favorite', value: true, folder: '1' }]);
    if (!res.ok || res.data.favorited !== true || h.requests.length !== 1 || !h.requests[0].url.startsWith('https://www.wnacg.com/')) {
      throw new Error('interaction POST failed: ' + JSON.stringify({ res, reqs: h.requests }));
    }
  }

  // 6) interaction add-favorite guest HTML returns LOGIN_REQUIRED (not PARSE).
  {
    const h = makeHarness({
      cookies: { 'https://www.wnacg.com/': 'expired=1' },
      handler: () => ({ status: 200, url: 'https://www.wnacg.com/users-save_fav-id-12345.html', headers: {}, body: '您沒有權限，需要登錄！' }),
    });
    await h.invoke('init');
    const res = await h.invoke('interaction', ['12345', { type: 'favorite', value: true, folder: '1' }]);
    if (res.ok || res.error.code !== 'LOGIN_REQUIRED') {
      throw new Error('interaction guest HTML should be LOGIN_REQUIRED: ' + JSON.stringify(res));
    }
  }

  // 7) LOGIN_ORIGIN NETWORK error takes precedence over a mirror returning guest HTML.
  {
    const h = makeHarness({
      store: { origin: 'https://www.wn001.cfd' },
      cookies: {
        'https://www.wnacg.com/': 'login=ok',
        'https://www.wn001.cfd/': 'guest=1',
      },
      handler: (opts) => {
        if (opts.url.startsWith('https://www.wnacg.com/')) {
          const err = new Error('timeout');
          err.code = 'NETWORK';
          throw err;
        }
        return { status: 200, url: opts.url, headers: {}, body: '您沒有權限，需要登錄！' };
      },
    });
    await h.invoke('init');
    const res = await h.invoke('favorites', [{ page: 1 }]);
    if (res.ok || res.error.code !== 'NETWORK') {
      throw new Error('expected NETWORK precedence over mirror guest page: ' + JSON.stringify(res));
    }
  }

  // 8) detail() skips slide probe for guests (isFavorited === null).
  {
    const h = makeHarness({
      cookies: {},
      handler: (opts) => {
        if (opts.url.includes('photos-slide-aid-')) {
          throw new Error('guest detail should not probe slide');
        }
        return {
          status: 200,
          url: opts.url,
          headers: {},
          body: '<div class="userwrap"><h2>Title</h2></div><div class="uwconn"><label>wnacg12345</label></div>',
        };
      },
    });
    await h.invoke('init');
    const res = await h.invoke('detail', ['12345']);
    if (!res.ok || res.data.isFavorited !== null) {
      throw new Error('expected guest detail isFavorited === null: ' + JSON.stringify(res));
    }
  }

  // 9) jmlis_runtime.js rejects prototype property names as plugin type.
  for (const badType of ['toString', 'constructor']) {
    const sandbox = { Jmlis: { __native: { log() {} } } };
    sandbox.globalThis = sandbox;
    const ctx = vm.createContext(sandbox);
    vm.runInContext(runtimeCode, ctx);
    let failed = false;
    try {
      vm.runInContext(
        'Jmlis.register({ apiVersion: 1, key: "proto_test", name: "Bad", version: "1.0.0", minAppVersion: "3.0.0", type: ' + JSON.stringify(badType) + ' })',
        ctx
      );
    } catch (_) {
      failed = true;
    }
    if (!failed) throw new Error('expected register() to reject type=' + badType);
  }

  process.stdout.write('OK');
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
''';
    final result = Process.runSync(
      'node',
      ['-e', script],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(result.stdout, 'OK');
  });

  test('PluginImageService.normalizeImageUrl collapses leading slashes and handles relative/space URLs', () {
    expect(
      PluginImageService.normalizeImageUrl('////t1.qy0.ru/data/t/123.jpg'),
      'https://t1.qy0.ru/data/t/123.jpg',
    );
    expect(
      PluginImageService.normalizeImageUrl('//t1.qy0.ru/data/t/123.jpg'),
      'https://t1.qy0.ru/data/t/123.jpg',
    );
    expect(
      PluginImageService.normalizeImageUrl('https:////t1.qy0.ru/data/t/456.jpg'),
      'https://t1.qy0.ru/data/t/456.jpg',
    );
    expect(
      PluginImageService.normalizeImageUrl(
        '/covers/a b.jpg',
        fallbackOrigin: 'https://www.wnacg.com',
      ),
      'https://www.wnacg.com/covers/a%20b.jpg',
    );
    expect(
      PluginImageService.normalizeImageUrl(
        'http://cdn.example.com/a.jpg',
        upgradeHttpToHttps: true,
      ),
      'https://cdn.example.com/a.jpg',
    );
    // Double slashes inside pathname must be preserved.
    expect(
      PluginImageService.normalizeImageUrl('https://cdn.example.com/a//b.jpg?sig=1+2'),
      'https://cdn.example.com/a//b.jpg?sig=1+2',
    );
    // Brackets and bare % in root-relative paths must not throw FormatException.
    expect(
      PluginImageService.normalizeImageUrl(
        '/uploads/[Author] 100%.jpg',
        fallbackOrigin: 'https://www.wnacg.com',
      ),
      'https://www.wnacg.com/uploads/%5BAuthor%5D%20100%25.jpg',
    );
    // Host-less protocol-relative query/fragment URLs must be rejected.
    expect(PluginImageService.normalizeImageUrl('///?a=1'), '');
    expect(PluginImageService.normalizeImageUrl('//#frag'), '');
  });

  test('PluginHostBridge.fetchBinaryBytes sends browser User-Agent & Accept without leaking Authorization', () async {
    Map<String, dynamic>? capturedHeaders;
    final dio = Dio();
    dio.httpClientAdapter = _BinaryHeaderCaptureAdapter((headers) {
      capturedHeaders = headers;
    });
    final bridge = PluginHostBridge(
      pluginKey: 'img_hdr',
      allowedDomains: const ['example.com'],
      defaultNetworkHeaders: const {
        'User-Agent': 'CustomBrowserUA/1.0',
        'Authorization': 'Bearer secret-token',
        'Accept-Language': 'zh-CN,zh;q=0.9',
      },
      storeDir: Directory('${tempDir.path}/img_hdr'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: dio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
    );

    final bytes = await bridge.fetchBinaryBytes(
      url: 'https://cdn.other-host.org/pic.jpg',
    );
    expect(bytes.length, greaterThan(4));
    expect(capturedHeaders, isNotNull);
    expect(capturedHeaders!['User-Agent'], 'CustomBrowserUA/1.0');
    expect(capturedHeaders!['Accept-Language'], 'zh-CN,zh;q=0.9');
    expect(capturedHeaders!['Accept'], contains('image/webp'));
    expect(
      capturedHeaders!.keys.any((k) => k.toLowerCase() == 'authorization'),
      isFalse,
    );
  });

  test('PluginImageService.fetchCoverFile falls back to secondary URL when primary fails', () async {
    final pngBytes = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    ]);
    final dio = Dio();
    dio.httpClientAdapter = _PrimaryFailFallbackOkAdapter(pngBytes);
    final bridge = PluginHostBridge(
      pluginKey: 'img_fb',
      allowedDomains: const ['example.com'],
      storeDir: Directory('${tempDir.path}/img_fb'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: dio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
    );
    final cache = MediaDiskCache(baseDir: Directory('${tempDir.path}/cache_fb'));
    final service = PluginImageService(diskCache: cache);

    final file = await service.fetchCoverFile(
      pluginKey: 'img_fb',
      bridge: bridge,
      url: 'https://cdn.example.com/broken.jpg',
      fallbackUrls: const ['////cdn.example.com/ok.png'],
    );
    expect(file, isNotNull);
    expect(await file!.exists(), isTrue);
    expect(await file.readAsBytes(), pngBytes);
  });

  test('PluginVideoSource.fromJson handles List, host-keyed Map, and malformed fallbackHosts', () {
    final fromList = PluginVideoSource.fromJson({
      'quality': '720',
      'url': 'https://cdn1.example.com/v.m3u8',
      'format': 'hls',
      'fallbackHosts': ['cdn2.example.com', '  ', 'cdn3.example.com'],
    });
    expect(fromList.fallbackHosts, ['cdn2.example.com', 'cdn3.example.com']);

    final fromMapMatch = PluginVideoSource.fromJson({
      'quality': '720',
      'url': 'https://MTS.HHJD.MOBI/video/1.m3u8',
      'format': 'hls',
      'fallbackHosts': {
        'mts.hhjd.mobi': ['ts.zhixunkeji.xyz', 'tx.doudou520.online', ''],
        'other.example.com': ['ignored.example.com'],
      },
    });
    expect(fromMapMatch.fallbackHosts, ['ts.zhixunkeji.xyz', 'tx.doudou520.online']);

    final fromMapNoMatch = PluginVideoSource.fromJson({
      'quality': '720',
      'url': 'https://unmatched.example.com/video/1.m3u8',
      'format': 'hls',
      'fallbackHosts': {
        'mts.hhjd.mobi': ['ts.zhixunkeji.xyz'],
      },
    });
    expect(fromMapNoMatch.fallbackHosts, isEmpty);

    final fromMalformed = PluginVideoSource.fromJson({
      'quality': '720',
      'url': 'https://cdn1.example.com/v.mp4',
      'format': 'mp4',
      'fallbackHosts': 'not-a-list',
    });
    expect(fromMalformed.fallbackHosts, isEmpty);
  });

  test('PluginAccountConfig.fromJson handles string fields, object fields, and malformed values', () {
    final strCfg = PluginAccountConfig.fromJson({
      'type': 'password',
      'fields': ['email', 'password'],
      'requiredCookies': ['sid', ''],
    });
    expect(strCfg, isNotNull);
    expect(strCfg!.fields, ['email', 'password']);
    expect(strCfg.requiredCookies, ['sid']);

    final objCfg = PluginAccountConfig.fromJson({
      'type': 'password',
      'fields': [
        {'key': 'email', 'label': '邮箱'},
        {'key': 'password', 'label': '密码', 'secret': true},
        {'label': 'missing key'},
      ],
    });
    expect(objCfg, isNotNull);
    expect(objCfg!.fields, ['email', 'password']);

    final malformedCfg = PluginAccountConfig.fromJson({
      'type': 'password',
      'fields': 'bad',
      'requiredCookies': 123,
    });
    expect(malformedCfg, isNotNull);
    expect(malformedCfg!.fields, ['username', 'password']);
    expect(malformedCfg.requiredCookies, isEmpty);
  });

  test('PluginHostBridge injects default browser User-Agent while respecting overrides', () async {
    String? seenUa;
    final dio = Dio();
    dio.httpClientAdapter = _BinaryHeaderCaptureAdapter((headers) {
      final entry = headers.entries.where((e) => e.key.toLowerCase() == 'user-agent');
      seenUa = entry.isNotEmpty ? entry.first.value?.toString() : null;
    });
    final storage = InMemoryPluginSecureStorage();
    final bridge = PluginHostBridge(
      pluginKey: 'ua_demo',
      allowedDomains: const ['example.com'],
      storeDir: Directory('${tempDir.path}/ua_demo'),
      secureStorage: storage,
      dio: dio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
    );

    await bridge.performRequest(url: 'https://example.com/page');
    expect(seenUa, isNotNull);
    expect(seenUa, contains('Mozilla/5.0'));

    await bridge.setUserAgentOverride('SyncedUA/1.0');
    await bridge.performRequest(url: 'https://example.com/page');
    expect(seenUa, 'SyncedUA/1.0');

    await bridge.performRequest(
      url: 'https://example.com/page',
      headers: const {'user-agent': 'ExplicitUA/2.0'},
    );
    expect(seenUa, 'ExplicitUA/2.0');

    final withDefault = PluginHostBridge(
      pluginKey: 'ua_default',
      allowedDomains: const ['example.com'],
      defaultNetworkHeaders: const {'User-Agent': 'ManifestUA/3.0'},
      storeDir: Directory('${tempDir.path}/ua_default'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: dio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
    );
    await withDefault.performRequest(url: 'https://example.com/page');
    expect(seenUa, 'ManifestUA/3.0');
  });

  test('PluginHostBridge.canUseHeadlessBrowserFallback enforces safety matrix', () {
    final allowedUri = Uri.parse('https://www.ixxx.com/rating');
    final unlistedUri = Uri.parse('https://other.example.com/');

    expect(
      PluginHostBridge.canUseHeadlessBrowserFallback(
        method: 'GET',
        body: null,
        followRedirects: true,
        allowUnlistedDomains: false,
        isExplicitProxyActive: false,
        explicitHeaders: const {},
        uri: allowedUri,
        allowedDomains: const ['ixxx.com'],
      ),
      isTrue,
    );
    expect(
      PluginHostBridge.canUseHeadlessBrowserFallback(
        method: 'POST',
        body: null,
        followRedirects: true,
        allowUnlistedDomains: false,
        isExplicitProxyActive: false,
        explicitHeaders: const {},
        uri: allowedUri,
        allowedDomains: const ['ixxx.com'],
      ),
      isFalse,
    );
    expect(
      PluginHostBridge.canUseHeadlessBrowserFallback(
        method: 'HEAD',
        body: null,
        followRedirects: true,
        allowUnlistedDomains: false,
        isExplicitProxyActive: false,
        explicitHeaders: const {},
        uri: allowedUri,
        allowedDomains: const ['ixxx.com'],
      ),
      isFalse,
    );
    expect(
      PluginHostBridge.canUseHeadlessBrowserFallback(
        method: 'GET',
        body: 'payload',
        followRedirects: true,
        allowUnlistedDomains: false,
        isExplicitProxyActive: false,
        explicitHeaders: const {},
        uri: allowedUri,
        allowedDomains: const ['ixxx.com'],
      ),
      isFalse,
    );
    expect(
      PluginHostBridge.canUseHeadlessBrowserFallback(
        method: 'GET',
        body: null,
        followRedirects: false,
        allowUnlistedDomains: false,
        isExplicitProxyActive: false,
        explicitHeaders: const {},
        uri: allowedUri,
        allowedDomains: const ['ixxx.com'],
      ),
      isFalse,
    );
    expect(
      PluginHostBridge.canUseHeadlessBrowserFallback(
        method: 'GET',
        body: null,
        followRedirects: true,
        allowUnlistedDomains: true,
        isExplicitProxyActive: false,
        explicitHeaders: const {},
        uri: allowedUri,
        allowedDomains: const ['ixxx.com'],
      ),
      isFalse,
    );
    expect(
      PluginHostBridge.canUseHeadlessBrowserFallback(
        method: 'GET',
        body: null,
        followRedirects: true,
        allowUnlistedDomains: false,
        isExplicitProxyActive: true,
        explicitHeaders: const {},
        uri: allowedUri,
        allowedDomains: const ['ixxx.com'],
      ),
      isFalse,
    );
    expect(
      PluginHostBridge.canUseHeadlessBrowserFallback(
        method: 'GET',
        body: null,
        followRedirects: true,
        allowUnlistedDomains: false,
        isExplicitProxyActive: false,
        explicitHeaders: const {'Authorization': 'Bearer x'},
        uri: allowedUri,
        allowedDomains: const ['ixxx.com'],
      ),
      isFalse,
    );
    expect(
      PluginHostBridge.canUseHeadlessBrowserFallback(
        method: 'GET',
        body: null,
        followRedirects: true,
        allowUnlistedDomains: false,
        isExplicitProxyActive: false,
        explicitHeaders: const {'cookie': 'sid=1'},
        uri: allowedUri,
        allowedDomains: const ['ixxx.com'],
      ),
      isFalse,
    );
    expect(
      PluginHostBridge.canUseHeadlessBrowserFallback(
        method: 'GET',
        body: null,
        followRedirects: true,
        allowUnlistedDomains: false,
        isExplicitProxyActive: false,
        explicitHeaders: const {},
        uri: unlistedUri,
        allowedDomains: const ['ixxx.com'],
      ),
      isFalse,
    );
  });

  test('PluginHostBridge Cloudflare headless fallback handles success, failures, and guards', () async {
    const cfHtml =
        '<html><title>Just a moment...</title><script src="https://challenges.cloudflare.com/x.js"></script></html>';
    final cfDio = Dio();
    cfDio.httpClientAdapter = _StaticResponseAdapter(403, cfHtml);

    // 1. 403 CF -> headless returns 200 HTML -> success
    final okBridge = PluginHostBridge(
      pluginKey: 'cf_ok',
      allowedDomains: const ['ixxx.com'],
      storeDir: Directory('${tempDir.path}/cf_ok'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: cfDio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
      browserHtmlFetcher: ({
        required bridge,
        required url,
        required allowedDomains,
        required timeout,
        cancelToken,
      }) async =>
          {
            'status': 200,
            'headers': {'content-type': 'text/html; charset=utf-8'},
            'body': '<html><body>Real page</body></html>',
            'url': url.toString(),
          },
    );
    final okRes = await okBridge.performRequest(url: 'https://www.ixxx.com/rating');
    expect(okRes['status'], 200);
    expect(okRes['body'], contains('Real page'));

    // 2. 403 CF -> headless returns null -> throws cloudflare with extra.url
    final nullBridge = PluginHostBridge(
      pluginKey: 'cf_null',
      allowedDomains: const ['ixxx.com'],
      storeDir: Directory('${tempDir.path}/cf_null'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: cfDio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
      browserHtmlFetcher: ({
        required bridge,
        required url,
        required allowedDomains,
        required timeout,
        cancelToken,
      }) async =>
          null,
    );
    await expectLater(
      () => nullBridge.performRequest(url: 'https://www.ixxx.com/rating'),
      throwsA(
        isA<PluginException>()
            .having((e) => e.code, 'code', PluginErrorCode.cloudflare)
            .having((e) => (e.extra as Map)['url'], 'extra.url', 'https://www.ixxx.com/rating'),
      ),
    );

    // 3. 403 CF -> headless returns another CF challenge -> throws cloudflare
    final stillCfBridge = PluginHostBridge(
      pluginKey: 'cf_still',
      allowedDomains: const ['ixxx.com'],
      storeDir: Directory('${tempDir.path}/cf_still'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: cfDio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
      browserHtmlFetcher: ({
        required bridge,
        required url,
        required allowedDomains,
        required timeout,
        cancelToken,
      }) async =>
          {
            'status': 403,
            'headers': {'content-type': 'text/html'},
            'body': cfHtml,
            'url': url.toString(),
          },
    );
    await expectLater(
      () => stillCfBridge.performRequest(url: 'https://www.ixxx.com/rating'),
      throwsA(isA<PluginException>().having((e) => e.code, 'code', PluginErrorCode.cloudflare)),
    );

    // 4. Disallowed URL or oversized body -> throws blocked
    final badUrlBridge = PluginHostBridge(
      pluginKey: 'cf_bad_url',
      allowedDomains: const ['ixxx.com'],
      storeDir: Directory('${tempDir.path}/cf_bad_url'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: cfDio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
      browserHtmlFetcher: ({
        required bridge,
        required url,
        required allowedDomains,
        required timeout,
        cancelToken,
      }) async =>
          {
            'status': 200,
            'headers': {'content-type': 'text/html'},
            'body': '<html>ok</html>',
            'url': 'https://evil.example.org/phish',
          },
    );
    await expectLater(
      () => badUrlBridge.performRequest(url: 'https://www.ixxx.com/rating'),
      throwsA(isA<PluginException>().having((e) => e.code, 'code', PluginErrorCode.blocked)),
    );

    final oversizedBridge = PluginHostBridge(
      pluginKey: 'cf_big',
      allowedDomains: const ['ixxx.com'],
      storeDir: Directory('${tempDir.path}/cf_big'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: cfDio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
      browserHtmlFetcher: ({
        required bridge,
        required url,
        required allowedDomains,
        required timeout,
        cancelToken,
      }) async =>
          {
            'status': 200,
            'headers': {'content-type': 'text/html'},
            'body': 'x' * (PluginHostBridge.maxTextResponseBytes + 1),
            'url': url.toString(),
          },
    );
    await expectLater(
      () => oversizedBridge.performRequest(url: 'https://www.ixxx.com/rating'),
      throwsA(isA<PluginException>().having((e) => e.code, 'code', PluginErrorCode.blocked)),
    );

    // 5. Explicit proxy active -> skips browserHtmlFetcher
    var fetcherCalls = 0;
    final proxyBridge = PluginHostBridge(
      pluginKey: 'cf_proxy',
      allowedDomains: const ['ixxx.com'],
      storeDir: Directory('${tempDir.path}/cf_proxy'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: cfDio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => true,
      browserHtmlFetcher: ({
        required bridge,
        required url,
        required allowedDomains,
        required timeout,
        cancelToken,
      }) async {
        fetcherCalls++;
        return null;
      },
    );
    await expectLater(
      () => proxyBridge.performRequest(url: 'https://www.ixxx.com/rating'),
      throwsA(isA<PluginException>().having((e) => e.code, 'code', PluginErrorCode.cloudflare)),
    );
    expect(fetcherCalls, 0);

    // 6. POST request -> skips browserHtmlFetcher
    final postBridge = PluginHostBridge(
      pluginKey: 'cf_post',
      allowedDomains: const ['ixxx.com'],
      storeDir: Directory('${tempDir.path}/cf_post'),
      secureStorage: InMemoryPluginSecureStorage(),
      dio: cfDio,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      isExplicitProxyActive: () => false,
      browserHtmlFetcher: ({
        required bridge,
        required url,
        required allowedDomains,
        required timeout,
        cancelToken,
      }) async {
        fetcherCalls++;
        return null;
      },
    );
    await expectLater(
      () => postBridge.performRequest(
        url: 'https://www.ixxx.com/search',
        method: 'POST',
        body: 'q=test',
      ),
      throwsA(isA<PluginException>().having((e) => e.code, 'code', PluginErrorCode.cloudflare)),
    );
    expect(fetcherCalls, 0);
  });
}

class _StaticResponseAdapter implements HttpClientAdapter {
  final int status;
  final String body;
  _StaticResponseAdapter(this.status, this.body);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(body, status);
  }

  @override
  void close({bool force = false}) {}
}

class _BinaryHeaderCaptureAdapter implements HttpClientAdapter {
  final void Function(Map<String, dynamic> headers) onHeaders;
  _BinaryHeaderCaptureAdapter(this.onHeaders);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    onHeaders(Map<String, dynamic>.from(options.headers));
    final png = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x0D,
    ]);
    return ResponseBody.fromBytes(png, 200);
  }

  @override
  void close({bool force = false}) {}
}

class _PrimaryFailFallbackOkAdapter implements HttpClientAdapter {
  final Uint8List okBytes;
  _PrimaryFailFallbackOkAdapter(this.okBytes);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.contains('broken')) {
      return ResponseBody.fromString('not found', 404);
    }
    return ResponseBody.fromBytes(okBytes, 200);
  }

  @override
  void close({bool force = false}) {}
}
