import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/network/pairing_uri.dart';

void main() {
  group('parsePairingPayload', () {
    test('parses jmlis://connect URI with url and token', () {
      final cfg = parsePairingPayload(
        'jmlis://connect?url=http%3A%2F%2F192.168.1.10%3A8800&token=abc123token&alt=http%3A%2F%2F192.168.1.11%3A8800%2Chttp%3A%2F%2F172.27.240.1%3A8800',
      );
      expect(cfg, isNotNull);
      expect(cfg!.serverUrl, 'http://192.168.1.10:8800');
      expect(cfg.panelToken, 'abc123token');
      expect(cfg.fallbackUrls, ['http://192.168.1.11:8800', 'http://172.27.240.1:8800']);
      expect(cfg.candidateUrls, [
        'http://192.168.1.10:8800',
        'http://192.168.1.11:8800',
        'http://172.27.240.1:8800',
      ]);
    });

    test('parses jmlis://connect URI without token and trims trailing slash', () {
      final cfg = parsePairingPayload(
        '  jmlis://connect?url=http%3A%2F%2F192.168.1.10%3A8800%2F  ',
      );
      expect(cfg, isNotNull);
      expect(cfg!.serverUrl, 'http://192.168.1.10:8800');
      expect(cfg.panelToken, '');
    });

    test('parses direct http/https URLs', () {
      final httpCfg = parsePairingPayload('http://192.168.31.8:8800/');
      expect(httpCfg, isNotNull);
      expect(httpCfg!.serverUrl, 'http://192.168.31.8:8800');
      expect(httpCfg.panelToken, '');

      final httpsCfg = parsePairingPayload('https://comic.example.com');
      expect(httpsCfg, isNotNull);
      expect(httpsCfg!.serverUrl, 'https://comic.example.com');
    });

    test('rejects invalid or unrelated payloads', () {
      expect(parsePairingPayload(''), isNull);
      expect(parsePairingPayload('   '), isNull);
      expect(parsePairingPayload('hello world'), isNull);
      expect(parsePairingPayload('192.168.1.10:8800'), isNull);
      expect(parsePairingPayload('jmlis://connect'), isNull);
      expect(parsePairingPayload('jmlis://connect?token=onlytoken'), isNull);
      expect(parsePairingPayload('jmlis://connect?url=not-a-url'), isNull);
      expect(parsePairingPayload('jmlis://unknown?url=http://192.168.1.10:8800'), isNull);
      expect(parsePairingPayload('ftp://192.168.1.10:21'), isNull);
      expect(parsePairingPayload('http://'), isNull);
    });
  });
}
