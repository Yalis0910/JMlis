import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/plugins/runtime/browser_transport.dart';

void main() {
  group('BrowserTransport.cookieQueryHosts', () {
    test('queries current host first, then bare and www variants', () {
      final hosts = BrowserTransport.cookieQueryHosts(
        const ['wnacg.com', 'wn001.cfd', 'www.old.example', 'wnacg.com'],
        currentHost: 'www.wnacg.com',
      );
      expect(hosts, [
        'www.wnacg.com',
        'wnacg.com',
        'wn001.cfd',
        'www.wn001.cfd',
        'www.old.example',
      ]);
    });

    test('ignores hosts outside the declared domains', () {
      final hosts = BrowserTransport.cookieQueryHosts(
        const ['wnacg.com'],
        currentHost: 'evil-wnacg.com',
      );
      expect(hosts, ['wnacg.com', 'www.wnacg.com']);
    });
  });

  group('BrowserTransport.cookieBucketDomain', () {
    test('keeps cookie domain attribute and strips leading dot', () {
      expect(BrowserTransport.cookieBucketDomain('.wnacg.com', 'www.wnacg.com'), 'wnacg.com');
      expect(BrowserTransport.cookieBucketDomain('www.wnacg.com', 'www.wnacg.com'), 'www.wnacg.com');
    });

    test('falls back to queried host for host-only cookies', () {
      expect(BrowserTransport.cookieBucketDomain(null, 'www.wnacg.com'), 'www.wnacg.com');
      expect(BrowserTransport.cookieBucketDomain('', 'www.wnacg.com'), 'www.wnacg.com');
    });
  });

  group('BrowserTransport.resolveSyncedCookieBuckets', () {
    test('retains parent-domain cookies for subdomain-scoped plugins under queried host', () {
      final buckets = BrowserTransport.resolveSyncedCookieBuckets(
        rawCookies: const [
          (host: 'www.example.com', domain: '.example.com', name: 'cf_clearance', value: 'abc'),
        ],
        allowedDomains: const ['www.example.com'],
      );
      expect(buckets, {
        'www.example.com': {'cf_clearance': 'abc'},
      });
    });

    test('deduplicates identical null-domain cookies from parent host into bare domain bucket', () {
      final buckets = BrowserTransport.resolveSyncedCookieBuckets(
        rawCookies: const [
          (host: 'example.com', domain: null, name: 'sid', value: 'same'),
          (host: 'www.example.com', domain: null, name: 'sid', value: 'same'),
          (host: 'www.example.com', domain: null, name: 'host_only', value: 'xyz'),
        ],
        allowedDomains: const ['example.com'],
      );
      expect(buckets, {
        'example.com': {'sid': 'same'},
        'www.example.com': {'host_only': 'xyz'},
      });
    });
  });
}
