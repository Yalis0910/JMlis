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
}
