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

    test('retries once on transient upstream socket drop before response headers', () async {
      final flaky = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => flaky.close(force: true));
      var attempts = 0;
      unawaited(flaky.forEach((req) async {
        attempts++;
        if (attempts == 1) {
          final socket = await req.response.detachSocket(writeHeaders: false);
          socket.destroy();
          return;
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 2-5/${payloadBytes.length}');
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        req.response.add(payloadBytes.sublist(2, 6));
        await req.response.close();
      }));

      final session = await proxy.registerSession(
        pluginKey: 'demo',
        targetUrl: 'http://127.0.0.1:${flaky.port}/flaky.mp4',
      );

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(session.proxyUri);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=2-5');
      final resp = await req.close();
      final bytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(attempts, 2);
      expect(resp.statusCode, HttpStatus.partialContent);
      expect(utf8.decode(bytes), '2345');
    });

    test('serves inline hlsEnvelope manifest and AES-128 key without hitting upstream for manifest', () async {
      final aesKey = List<int>.generate(16, (i) => i + 1);
      final aesKeyB64 = base64Encode(aesKey);
      final resolvedKeyUri = 'http://127.0.0.1:${upstream.port}/resolved-key.bin';
      final envelope = PluginHlsEnvelope(
        manifest: '#EXTM3U\n'
            '#EXT-X-VERSION:3\n'
            '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
            '#EXT-X-SESSION-KEY:METHOD=AES-128,URI="resolved-key.bin"\n'
            '#EXT-X-KEY:METHOD=AES-128,URI="external-key.bin"\n'
            'seg1.ts\n',
        keys: {
          'key.bin': aesKeyB64,
          resolvedKeyUri: aesKeyB64,
        },
      );

      final session = await proxy.registerSession(
        pluginKey: 'demo',
        targetUrl: 'http://127.0.0.1:${upstream.port}/video-no-ext',
        headers: const {'Referer': 'https://hanime.tv/'},
        hlsEnvelope: envelope,
      );

      expect(session.proxyUri.path, endsWith('/stream.m3u8'));

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final manifestResp = await (await client.getUrl(session.proxyUri)).close();
      final manifestText = await utf8.decoder.bind(manifestResp).join();
      expect(manifestResp.statusCode, HttpStatus.ok);
      expect(manifestResp.headers.value(HttpHeaders.contentTypeHeader), 'application/vnd.apple.mpegurl; charset=utf-8');
      expect(manifestResp.headers.value(HttpHeaders.cacheControlHeader), 'no-store');
      expect(receivedHeaders.containsKey('/video-no-ext'), isFalse);

      final keyUris = RegExp(r'http://127\.0\.0\.1:\d+/s/[^/\s"]+/key\?k=[A-Za-z0-9_-]+=*')
          .allMatches(manifestText)
          .map((m) => Uri.parse(m.group(0)!))
          .toList();
      expect(keyUris.length, 2);

      final segUris = RegExp(r'http://127\.0\.0\.1:\d+/s/[^/\s"]+/seg\?u=[A-Za-z0-9_-]+=*')
          .allMatches(manifestText)
          .map((m) => Uri.parse(m.group(0)!))
          .toList();
      expect(segUris.length, 2);
      final decodedSegs = segUris
          .map((u) => utf8.decode(base64Url.decode(base64Url.normalize(u.queryParameters['u']!))))
          .toList();
      expect(decodedSegs, [
        'http://127.0.0.1:${upstream.port}/external-key.bin',
        'http://127.0.0.1:${upstream.port}/seg1.ts',
      ]);

      // Inline key (matched raw URI and matched resolved URI)
      for (final keyUri in keyUris) {
        final keyResp = await (await client.getUrl(keyUri)).close();
        final keyBytes = await keyResp.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(keyResp.statusCode, HttpStatus.ok);
        expect(keyResp.headers.value(HttpHeaders.contentTypeHeader), 'application/octet-stream');
        expect(keyResp.headers.value(HttpHeaders.cacheControlHeader), 'no-store');
        expect(keyBytes, aesKey);
      }

      // Unknown key URI -> 404
      final missingKeyParam = base64UrlEncode(utf8.encode('missing.bin'));
      final missingKeyUri = Uri.parse(
        'http://127.0.0.1:${session.proxyUri.port}/s/${session.token}/key?k=$missingKeyParam',
      );
      final missingResp = await (await client.getUrl(missingKeyUri)).close();
      await missingResp.drain<void>();
      expect(missingResp.statusCode, HttpStatus.notFound);

      // Revoked session -> 403 for both manifest and key
      proxy.revokeSession(session.token);
      final revokedManifestResp = await (await client.getUrl(session.proxyUri)).close();
      await revokedManifestResp.drain<void>();
      expect(revokedManifestResp.statusCode, HttpStatus.forbidden);

      final revokedKeyResp = await (await client.getUrl(keyUris.first)).close();
      await revokedKeyResp.drain<void>();
      expect(revokedKeyResp.statusCode, HttpStatus.forbidden);
    });

    test('rewrites inline keys in nested variant playlist fetched via /seg?u=', () async {
      final aesKey = List<int>.generate(16, (i) => 16 - i);
      final aesKeyB64 = base64Encode(aesKey);
      final nestedUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => nestedUpstream.close(force: true));
      final variantKeyUri = 'http://127.0.0.1:${nestedUpstream.port}/nested-key.bin';
      unawaited(nestedUpstream.forEach((req) async {
        if (req.uri.path == '/variant.m3u8') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(
            HttpHeaders.contentTypeHeader,
            'application/vnd.apple.mpegurl',
          );
          req.response.write(
            '#EXTM3U\n'
            '#EXT-X-VERSION:3\n'
            '#EXT-X-KEY:METHOD=AES-128,URI="nested-key.bin"\n'
            'chunk.ts\n',
          );
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      }));

      final envelope = PluginHlsEnvelope(
        manifest: '#EXTM3U\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=800000\n'
            'variant.m3u8\n',
        keys: {
          variantKeyUri: aesKeyB64,
        },
      );

      final session = await proxy.registerSession(
        pluginKey: 'demo',
        targetUrl: 'http://127.0.0.1:${nestedUpstream.port}/master.m3u8',
        hlsEnvelope: envelope,
      );

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final masterResp = await (await client.getUrl(session.proxyUri)).close();
      final masterText = await utf8.decoder.bind(masterResp).join();
      expect(masterResp.statusCode, HttpStatus.ok);

      final variantMatch = RegExp(r'http://127\.0\.0\.1:\d+/s/[^/\s"]+/seg\?u=[A-Za-z0-9_-]+=*')
          .firstMatch(masterText);
      expect(variantMatch, isNotNull);

      final variantResp = await (await client.getUrl(Uri.parse(variantMatch!.group(0)!))).close();
      final variantText = await utf8.decoder.bind(variantResp).join();
      expect(variantResp.statusCode, HttpStatus.ok);

      final keyMatch = RegExp(r'http://127\.0\.0\.1:\d+/s/[^/\s"]+/key\?k=[A-Za-z0-9_-]+=*')
          .firstMatch(variantText);
      expect(keyMatch, isNotNull);

      final keyResp = await (await client.getUrl(Uri.parse(keyMatch!.group(0)!))).close();
      final keyBytes = await keyResp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(keyResp.statusCode, HttpStatus.ok);
      expect(keyBytes, aesKey);
    });
  });

  group('Wave 1 plugin_models', () {
    test('PluginFilterDef.dependsOn roundtrips and omits empty list', () {
      final def = PluginFilterDef.fromJson({
        'key': 'city',
        'label': 'City',
        'dependsOn': [' country ', '', '   ', 'region'],
      });
      expect(def.dependsOn, ['country', 'region']);
      expect(def.toJson()['dependsOn'], ['country', 'region']);

      final emptyDef = PluginFilterDef.fromJson({
        'key': 'sort',
        'label': 'Sort',
      });
      expect(emptyDef.dependsOn, isEmpty);
      expect(emptyDef.toJson().containsKey('dependsOn'), isFalse);
    });

    test('PluginHlsEnvelope.fromJson validates manifest and keys', () {
      expect(PluginHlsEnvelope.fromJson('not-a-map'), isNull);
      expect(PluginHlsEnvelope.fromJson({'manifest': ''}), isNull);
      expect(PluginHlsEnvelope.fromJson({'manifest': 'not-m3u8'}), isNull);
      expect(
        PluginHlsEnvelope.fromJson({
          'manifest': '#EXTM3U\n${'a' * PluginHlsEnvelope.maxManifestBytes}',
        }),
        isNull,
      );

      final env = PluginHlsEnvelope.fromJson({
        'manifest': '  #EXTM3U\nseg.ts\n',
        'keys': {
          'k1': base64Encode([1, 2, 3, 4]),
          '': 'ignored',
          'emptyVal': '   ',
          'nonString': 123,
        },
      });
      expect(env, isNotNull);
      expect(env!.keys.length, 1);
      expect(env.keys.containsKey('k1'), isTrue);
      expect(() => env.keys['k2'] = 'x', throwsUnsupportedError);
      expect(env.toJson()['manifest'], '  #EXTM3U\nseg.ts\n');
      expect((env.toJson()['keys'] as Map).containsKey('k1'), isTrue);

      final tooManyKeys = <String, String>{
        for (var i = 0; i < PluginHlsEnvelope.maxKeys + 10; i++) 'k$i': 'AAAA',
      };
      final capped = PluginHlsEnvelope.fromJson({
        'manifest': '#EXTM3U\nseg.ts\n',
        'keys': tooManyKeys,
      });
      expect(capped, isNotNull);
      expect(capped!.keys.length, PluginHlsEnvelope.maxKeys);

      final oversizedKey = 'A' * (PluginHlsEnvelope.maxKeyValueBytes + 1);
      final withOversizedKey = PluginHlsEnvelope.fromJson({
        'manifest': '#EXTM3U\nseg.ts\n',
        'keys': {
          'valid': base64Encode([1, 2, 3, 4]),
          'tooBig': oversizedKey,
        },
      });
      expect(withOversizedKey, isNotNull);
      expect(withOversizedKey!.keys.keys, ['valid']);
    });

    test('PluginVideoSource parses hls envelope and computes isAudioOnly', () {
      final audioSource = PluginVideoSource.fromJson({
        'quality': 'high',
        'label': 'Audio',
        'url': 'https://cdn.example.com/track.m4a',
        'format': 'M4A',
      });
      expect(audioSource.isAudioOnly, isTrue);
      expect(audioSource.hls, isNull);

      for (final fmt in ['mp3', 'm4a', 'wav', 'flac', 'ogg', 'aac']) {
        final s = PluginVideoSource(
          quality: 'q',
          label: 'l',
          url: 'https://cdn.example.com/f.$fmt',
          format: fmt,
        );
        expect(s.isAudioOnly, isTrue, reason: 'Expected $fmt to be audio-only');
      }

      final hlsSource = PluginVideoSource.fromJson({
        'quality': '1080p',
        'label': '1080p',
        'url': 'https://cdn.example.com/stream.m3u8',
        'format': 'hls',
        'hls': {
          'manifest': '#EXTM3U\nseg.ts\n',
          'keys': {'k.bin': base64Encode(List<int>.filled(16, 7))},
        },
      });
      expect(hlsSource.isAudioOnly, isFalse);
      expect(hlsSource.hls, isNotNull);
      expect(hlsSource.hls!.keys.containsKey('k.bin'), isTrue);
    });
  });
}
