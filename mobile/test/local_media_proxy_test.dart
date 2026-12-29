import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/plugins/media/local_media_proxy_server.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';

void main() {
  group('LocalMediaProxyServer.rewriteHlsPlaylist', () {
    test('rewrites relative segments, absolute segments, nested m3u8, EXT-X-KEY, and EXT-X-MAP', () {
      const playlist = '''
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-KEY:METHOD=AES-128,URI="keys/key.bin"
#EXT-X-MAP:URI="init.mp4"
#EXTINF:6.0,
seg001.ts
#EXTINF:6.0,
https://cdn2.example.com/hls/seg002.ts?sig=abc
sub/playlist_720.m3u8
''';
      final rewritten = LocalMediaProxyServer.rewriteHlsPlaylist(
        playlist,
        Uri.parse('https://cdn.example.com/v/master.m3u8'),
        'http://127.0.0.1:12345',
        'tok123',
      );

      expect(rewritten, contains('http://127.0.0.1:12345/s/tok123/seg?u='));
      expect(rewritten, isNot(contains('URI="keys/key.bin"')));
      expect(rewritten, isNot(contains('URI="init.mp4"')));
      expect(rewritten, isNot(contains('https://cdn2.example.com/hls/seg002.ts?sig=abc')));

      final segMatches = RegExp(r'/s/tok123/seg\?u=([A-Za-z0-9_-]+=*)').allMatches(rewritten);
      final decoded = segMatches
          .map((m) => utf8.decode(base64Url.decode(base64Url.normalize(m.group(1)!))))
          .toList();
      expect(decoded, [
        'https://cdn.example.com/v/keys/key.bin',
        'https://cdn.example.com/v/init.mp4',
        'https://cdn.example.com/v/seg001.ts',
        'https://cdn2.example.com/hls/seg002.ts?sig=abc',
        'https://cdn.example.com/v/sub/playlist_720.m3u8',
      ]);
    });
  });

  group('LocalMediaProxyServer SSRF protection', () {
    test('rejects loopback and private IPs in production mode', () async {
      final proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: false);
      addTearDown(proxy.close);
      for (final bad in [
        'http://127.0.0.1:8800/secret',
        'https://localhost/video.mp4',
        'https://192.168.1.10/cam.m3u8',
      ]) {
        await expectLater(
          () => proxy.registerSession(pluginKey: 'demo', targetUrl: bad),
          throwsA(isA<PluginException>()),
          reason: 'Expected $bad to be rejected',
        );
      }
    });
  });

  group('LocalMediaProxyServer integration', () {
    late HttpServer upstream;
    late LocalMediaProxyServer proxy;
    final receivedHeaders = <String, Map<String, String>>{};
    final payloadBytes = utf8.encode('0123456789ABCDEF');

    setUp(() async {
      receivedHeaders.clear();
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(upstream.forEach((req) async {
        final h = <String, String>{};
        req.headers.forEach((k, v) {
          h[k.toLowerCase()] = v.join(', ');
        });
        receivedHeaders[req.uri.path] = h;

        if (req.uri.path == '/video.mp4') {
          final range = req.headers.value(HttpHeaders.rangeHeader);
          if (range != null && range.startsWith('bytes=2-5')) {
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 2-5/${payloadBytes.length}');
            req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
            req.response.add(payloadBytes.sublist(2, 6));
          } else {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
            req.response.add(payloadBytes);
          }
        } else if (req.uri.path == '/master.m3u8') {
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
          req.response.write('#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\nseg1.ts\n');
        } else if (req.uri.path == '/key.bin') {
          req.response.add([1, 2, 3, 4]);
        } else if (req.uri.path == '/seg1.ts') {
          req.response.add([9, 8, 7, 6]);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      }));
      proxy = LocalMediaProxyServer.forTesting(allowLocalUpstreamForTesting: true);
    });

    tearDown(() async {
      await proxy.close();
      await upstream.close(force: true);
    });

    test('forwards Referer & Range headers for MP4 and enforces token revocation', () async {
      final session = await proxy.registerSession(
        pluginKey: 'demo',
        targetUrl: 'http://127.0.0.1:${upstream.port}/video.mp4',
        headers: const {'Referer': 'https://hanime1.me/'},
      );

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      // Invalid token -> 403
      final badReq = await client.getUrl(Uri.parse('http://127.0.0.1:${session.proxyUri.port}/s/badtoken/stream'));
      final badResp = await badReq.close();
      await badResp.drain<void>();
      expect(badResp.statusCode, HttpStatus.forbidden);

      // Valid token with Range -> 206 + Referer forwarded
      final req = await client.getUrl(session.proxyUri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=2-5');
      final resp = await req.close();
      final bytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(resp.statusCode, HttpStatus.partialContent);
      expect(utf8.decode(bytes), '2345');
      expect(receivedHeaders['/video.mp4']?['referer'], 'https://hanime1.me/');
      expect(resp.headers.value(HttpHeaders.contentRangeHeader), 'bytes 2-5/16');

      // Revoke token -> subsequent request 403
      proxy.revokeSession(session.token);
      final afterReq = await client.getUrl(session.proxyUri);
      final afterResp = await afterReq.close();
      await afterResp.drain<void>();
      expect(afterResp.statusCode, HttpStatus.forbidden);
    });

    test('proxies HLS playlist and rewrites segment & key URIs end-to-end', () async {
      final session = await proxy.registerSession(
        pluginKey: 'demo',
        targetUrl: 'http://127.0.0.1:${upstream.port}/master.m3u8',
        headers: const {'Referer': 'https://hanime.tv/'},
      );

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final req = await client.getUrl(session.proxyUri);
      final resp = await req.close();
      final playlist = await utf8.decoder.bind(resp).join();
      expect(resp.statusCode, HttpStatus.ok);

      final segUris = RegExp(r'http://127\.0\.0\.1:\d+/s/[^/\s"]+/seg\?u=[A-Za-z0-9_-]+=*')
          .allMatches(playlist)
          .map((m) => Uri.parse(m.group(0)!))
          .toList();
      expect(segUris.length, 2);

      final keyResp = await (await client.getUrl(segUris[0])).close();
      final keyBytes = await keyResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(keyBytes, [1, 2, 3, 4]);
      expect(receivedHeaders['/key.bin']?['referer'], 'https://hanime.tv/');

      final tsResp = await (await client.getUrl(segUris[1])).close();
      final tsBytes = await tsResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(tsBytes, [9, 8, 7, 6]);
      expect(receivedHeaders['/seg1.ts']?['referer'], 'https://hanime.tv/');
    });

    test('strips Authorization and Cookie headers on cross-origin /seg?u= requests', () async {
      final thirdParty = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => thirdParty.close(force: true));
      Map<String, String> thirdPartyHeaders = {};
      unawaited(thirdParty.forEach((req) async {
        final h = <String, String>{};
        req.headers.forEach((k, v) {
          h[k.toLowerCase()] = v.join(', ');
        });
        thirdPartyHeaders = h;
        req.response.add([4, 3, 2, 1]);
        await req.response.close();
      }));

      final session = await proxy.registerSession(
        pluginKey: 'demo',
        targetUrl: 'http://127.0.0.1:${upstream.port}/master.m3u8',
        headers: const {
          'Authorization': 'Bearer secret-token',
          'Cookie': 'sid=secret-cookie',
          'Referer': 'https://hanime.tv/',
        },
      );

      final crossUrl = 'http://127.0.0.1:${thirdParty.port}/ext.ts';
      final encoded = base64UrlEncode(utf8.encode(crossUrl));
      final segUri = Uri.parse(
        'http://127.0.0.1:${session.proxyUri.port}/s/${session.token}/seg?u=$encoded',
      );
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final resp = await (await client.getUrl(segUri)).close();
      await resp.drain<void>();
      expect(resp.statusCode, HttpStatus.ok);
      expect(thirdPartyHeaders.containsKey('authorization'), isFalse);
      expect(thirdPartyHeaders.containsKey('cookie'), isFalse);
      expect(thirdPartyHeaders['referer'], 'https://hanime.tv/');
    });
  });
}
