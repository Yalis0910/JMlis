import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/security/plugin_url_guard.dart';

void main() {
  group('PluginUrlGuard.validatePluginKey', () {
    test('accepts valid lowercase keys', () {
      expect(PluginUrlGuard.validatePluginKey('wnacg'), 'wnacg');
      expect(PluginUrlGuard.validatePluginKey('book18'), 'book18');
      expect(PluginUrlGuard.validatePluginKey('my_site-01'), 'my_site-01');
    });

    test('rejects uppercase, traversal, short, and Windows reserved keys', () {
      for (final bad in [
        'Wnacg',
        'A',
        '../evil',
        'foo/bar',
        'jm',
        'local',
        'system',
        'con',
        'nul',
        'prn',
        'com1',
        'lpt1',
        '_bad',
        'bad key',
      ]) {
        expect(
          () => PluginUrlGuard.validatePluginKey(bad),
          throwsA(isA<PluginException>()),
          reason: 'Expected "$bad" to be rejected',
        );
      }
    });
  });

  group('PluginUrlGuard.validateUrl', () {
    test('allows public HTTPS URLs and domain whitelist matches', () {
      expect(
        () => PluginUrlGuard.validateUrl(
          Uri.parse('https://www.wnacg.com/albums.html'),
          allowedDomains: const ['wnacg.com'],
        ),
        returnsNormally,
      );
      expect(
        () => PluginUrlGuard.validateUrl(
          Uri.parse('https://wnacg.com/'),
          allowedDomains: const ['wnacg.com'],
        ),
        returnsNormally,
      );
    });

    test('blocks spoofed domain suffix', () {
      expect(
        () => PluginUrlGuard.validateUrl(
          Uri.parse('https://evilwnacg.com/'),
          allowedDomains: const ['wnacg.com'],
        ),
        throwsA(isA<PluginException>()),
      );
    });

    test('blocks insecure schemes, credentials, custom ports, localhost, and IP literals', () {
      for (final bad in [
        'http://www.example.com/',
        'file:///etc/passwd',
        'ftp://example.com/file',
        'https://user:pass@example.com/',
        'https://example.com:8800/',
        'https://localhost/',
        'https://foo.localhost/',
        'https://nas.local/',
        'https://api.internal/',
        'https://127.0.0.1/',
        'https://192.168.1.1/',
        'https://198.18.0.5/',
        'https://[::1]/',
        'https://2130706433/',
        'https://0x7f000001/',
        'https://intranet/',
      ]) {
        expect(
          () => PluginUrlGuard.validateUrl(Uri.parse(bad)),
          throwsA(isA<PluginException>()),
          reason: 'Expected "$bad" to be blocked',
        );
      }
    });
  });

  group('PluginUrlGuard.validateResolvedAddresses', () {
    test('allows public IPv4/IPv6', () {
      expect(
        () => PluginUrlGuard.validateResolvedAddresses(
          'example.com',
          [InternetAddress('93.184.216.34')],
          isExplicitProxyActive: false,
        ),
        returnsNormally,
      );
    });

    test('blocks loopback, RFC1918, link-local, ULA, and IPv4-mapped loopback', () {
      for (final ip in [
        '127.0.0.1',
        '10.0.0.1',
        '172.16.0.1',
        '192.168.1.1',
        '169.254.169.254',
        '100.64.0.1',
        '::1',
        'fc00::1',
        'fe80::1',
        '::ffff:127.0.0.1',
        '::ffff:192.168.0.5',
      ]) {
        expect(
          () => PluginUrlGuard.validateResolvedAddresses(
            'evil.example.com',
            [InternetAddress(ip)],
            isExplicitProxyActive: false,
          ),
          throwsA(isA<PluginException>()),
          reason: 'Expected resolved IP $ip to be blocked',
        );
      }
    });

    test('handles Clash/mihomo TUN Fake-IP 198.18.0.0/15 safely', () {
      // Allowed for valid domain when NO explicit app proxy is active.
      expect(
        () => PluginUrlGuard.validateResolvedAddresses(
          'www.wnacg.com',
          [InternetAddress('198.18.0.5')],
          isExplicitProxyActive: false,
        ),
        returnsNormally,
      );
      // Blocked when explicit proxy IS active.
      expect(
        () => PluginUrlGuard.validateResolvedAddresses(
          'www.wnacg.com',
          [InternetAddress('198.18.0.5')],
          isExplicitProxyActive: true,
        ),
        throwsA(isA<PluginException>()),
      );
      // Blocked for direct IP literal even without explicit proxy.
      expect(
        () => PluginUrlGuard.validateResolvedAddresses(
          '198.18.0.5',
          [InternetAddress('198.18.0.5')],
          isExplicitProxyActive: false,
        ),
        throwsA(isA<PluginException>()),
      );
    });

    test('blocks IPv6 NAT64 private, IPv4-compatible, fec0, 6to4, Teredo, discard, and doc ranges', () {
      for (final ip in [
        '64:ff9b::127.0.0.1',
        '64:ff9b:1::1',
        '::127.0.0.1',
        'fec0::1',
        '2002:7f00:0001::1',
        '2001:0::1',
        '100::1',
        '2001:db8::1',
      ]) {
        expect(
          () => PluginUrlGuard.validateResolvedAddresses(
            'evil.example.com',
            [InternetAddress(ip)],
            isExplicitProxyActive: false,
          ),
          throwsA(isA<PluginException>()),
          reason: 'Expected IPv6 address $ip to be blocked',
        );
      }

      expect(
        () => PluginUrlGuard.validateResolvedAddresses(
          'pub.example.com',
          [InternetAddress('64:ff9b::93.184.216.34')],
          isExplicitProxyActive: false,
        ),
        returnsNormally,
      );
    });
  });
}
