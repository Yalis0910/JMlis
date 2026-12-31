import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/runtime/browser_transport.dart';

void main() {
  group('PluginAccountConfig.loginDomains', () {
    test('normalizes, deduplicates, and round-trips loginDomains', () {
      final cfg = PluginAccountConfig.fromJson({
        'type': 'cookies',
        'loginUrl': 'https://x.com/i/flow/login',
        'cookieUrl': 'https://x.com/',
        'requiredCookies': ['auth_token', 'ct0'],
        'loginDomains': [
          '  .Accounts.Google.COM ',
          'accounts.google.com',
          '',
          'oauth.twitter.com',
          '.appleid.apple.com',
        ],
      });
      expect(cfg, isNotNull);
      expect(cfg!.loginDomains, [
        'accounts.google.com',
        'oauth.twitter.com',
        'appleid.apple.com',
      ]);
      expect(cfg.toJson()['loginDomains'], [
        'accounts.google.com',
        'oauth.twitter.com',
        'appleid.apple.com',
      ]);
    });
  });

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

  group('BrowserTransport.navigationDomainsForMode', () {
    test('expands with valid public loginDomains and trusted OAuth domains in login mode', () {
      final nav = BrowserTransport.navigationDomainsForMode(
        pluginDomains: const ['x.com'],
        loginDomains: const [
          'oauth.twitter.com',
          'localhost',
          '127.0.0.1',
          '192.168.1.1',
          'router.local',
        ],
        mode: BrowserSessionMode.login,
      );
      expect(nav, containsAll(['x.com', 'oauth.twitter.com', 'accounts.google.com', 'appleid.apple.com']));
      expect(nav, isNot(contains('localhost')));
      expect(nav, isNot(contains('127.0.0.1')));
      expect(nav, isNot(contains('192.168.1.1')));
      expect(nav, isNot(contains('router.local')));

      final cookieHosts = BrowserTransport.cookieQueryHosts(
        const ['x.com'],
        currentHost: 'accounts.google.com',
      );
      expect(cookieHosts, ['x.com', 'www.x.com']);
    });

    test('keeps only pluginDomains in challenge mode', () {
      final nav = BrowserTransport.navigationDomainsForMode(
        pluginDomains: const ['x.com'],
        loginDomains: const ['oauth.twitter.com', 'accounts.google.com'],
        mode: BrowserSessionMode.challenge,
      );
      expect(nav, ['x.com']);
    });
  });

  group('BrowserTransport.isNavigationAllowed', () {
    final loginNav = BrowserTransport.navigationDomainsForMode(
      pluginDomains: const ['x.com'],
      loginDomains: const ['oauth.twitter.com'],
      mode: BrowserSessionMode.login,
    );
    final challengeNav = BrowserTransport.navigationDomainsForMode(
      pluginDomains: const ['x.com'],
      mode: BrowserSessionMode.challenge,
    );

    test('allows Google and Apple OAuth in login mode but blocks main-frame OAuth in challenge mode', () {
      expect(
        BrowserTransport.isNavigationAllowed(
          uri: Uri.parse('https://accounts.google.com/o/oauth2/auth'),
          isMainFrame: true,
          allowedNavigationDomains: loginNav,
          mode: BrowserSessionMode.login,
        ),
        isTrue,
      );
      expect(
        BrowserTransport.isNavigationAllowed(
          uri: Uri.parse('https://appleid.apple.com/auth/authorize'),
          isMainFrame: true,
          allowedNavigationDomains: loginNav,
          mode: BrowserSessionMode.login,
        ),
        isTrue,
      );
      expect(
        BrowserTransport.isNavigationAllowed(
          uri: Uri.parse('https://accounts.google.com/o/oauth2/auth'),
          isMainFrame: true,
          allowedNavigationDomains: challengeNav,
          mode: BrowserSessionMode.challenge,
        ),
        isFalse,
      );
    });

    test('allows trusted verification subframes only when not main frame', () {
      for (final url in const [
        'https://challenges.cloudflare.com/cdn-cgi/challenge-platform',
        'https://client-api.arkoselabs.com/fc/gc/',
        'https://inquiry.withpersona.com/verify',
      ]) {
        expect(
          BrowserTransport.isNavigationAllowed(
            uri: Uri.parse(url),
            isMainFrame: false,
            allowedNavigationDomains: challengeNav,
            mode: BrowserSessionMode.challenge,
          ),
          isTrue,
          reason: '$url should be allowed in subframe',
        );
        expect(
          BrowserTransport.isNavigationAllowed(
            uri: Uri.parse(url),
            isMainFrame: true,
            allowedNavigationDomains: challengeNav,
            mode: BrowserSessionMode.challenge,
          ),
          isFalse,
          reason: '$url should be blocked in main frame',
        );
      }
    });

    test('blocks insecure schemes, IP literals, and untrusted third-party hosts', () {
      for (final url in const [
        'http://x.com/login',
        'javascript:alert(1)',
        'https://127.0.0.1/callback',
        'https://evil.example.com/phish',
      ]) {
        expect(
          BrowserTransport.isNavigationAllowed(
            uri: Uri.parse(url),
            isMainFrame: true,
            allowedNavigationDomains: loginNav,
            mode: BrowserSessionMode.login,
          ),
          isFalse,
          reason: '$url should be blocked',
        );
      }
    });
  });

  group('BrowserTransport.isPopupWindowAllowed', () {
    final loginNav = BrowserTransport.navigationDomainsForMode(
      pluginDomains: const ['x.com'],
      mode: BrowserSessionMode.login,
    );

    test('allows about:blank, null, and OAuth popups in login mode only', () {
      expect(
        BrowserTransport.isPopupWindowAllowed(
          uri: null,
          allowedNavigationDomains: loginNav,
          mode: BrowserSessionMode.login,
        ),
        isTrue,
      );
      expect(
        BrowserTransport.isPopupWindowAllowed(
          uri: Uri.parse('about:blank'),
          allowedNavigationDomains: loginNav,
          mode: BrowserSessionMode.login,
        ),
        isTrue,
      );
      expect(
        BrowserTransport.isPopupWindowAllowed(
          uri: Uri.parse('https://accounts.google.com/o/oauth2/v2/auth'),
          allowedNavigationDomains: loginNav,
          mode: BrowserSessionMode.login,
        ),
        isTrue,
      );
      expect(
        BrowserTransport.isPopupWindowAllowed(
          uri: Uri.parse('https://evil.example.com/popup'),
          allowedNavigationDomains: loginNav,
          mode: BrowserSessionMode.login,
        ),
        isFalse,
      );
      expect(
        BrowserTransport.isPopupWindowAllowed(
          uri: Uri.parse('https://accounts.google.com/o/oauth2/v2/auth'),
          allowedNavigationDomains: loginNav,
          mode: BrowserSessionMode.challenge,
        ),
        isFalse,
      );
    });
  });

  group('BrowserTransport media permissions', () {
    final loginNav = BrowserTransport.navigationDomainsForMode(
      pluginDomains: const ['x.com'],
      mode: BrowserSessionMode.login,
    );

    test('validates allowed HTTPS origins for media permissions', () {
      expect(
        BrowserTransport.isMediaPermissionOriginAllowed(
          origin: Uri.parse('https://x.com'),
          allowedNavigationDomains: loginNav,
        ),
        isTrue,
      );
      expect(
        BrowserTransport.isMediaPermissionOriginAllowed(
          origin: Uri.parse('https://inquiry.withpersona.com'),
          allowedNavigationDomains: loginNav,
        ),
        isTrue,
      );
      expect(
        BrowserTransport.isMediaPermissionOriginAllowed(
          origin: Uri.parse('http://x.com'),
          allowedNavigationDomains: loginNav,
        ),
        isFalse,
      );
      expect(
        BrowserTransport.isMediaPermissionOriginAllowed(
          origin: Uri.parse('https://evil.example.com'),
          allowedNavigationDomains: loginNav,
        ),
        isFalse,
      );
    });

    test('allows only camera and microphone resource types', () {
      expect(
        BrowserTransport.isSupportedMediaPermissionRequest([PermissionResourceType.CAMERA]),
        isTrue,
      );
      expect(
        BrowserTransport.isSupportedMediaPermissionRequest([
          PermissionResourceType.CAMERA,
          PermissionResourceType.MICROPHONE,
        ]),
        isTrue,
      );
      expect(
        BrowserTransport.isSupportedMediaPermissionRequest([PermissionResourceType.CAMERA_AND_MICROPHONE]),
        isTrue,
      );
      expect(
        BrowserTransport.isSupportedMediaPermissionRequest([PermissionResourceType.GEOLOCATION]),
        isFalse,
      );
      expect(
        BrowserTransport.isSupportedMediaPermissionRequest([
          PermissionResourceType.CAMERA,
          PermissionResourceType.CLIPBOARD_READ,
        ]),
        isFalse,
      );
      expect(
        BrowserTransport.isSupportedMediaPermissionRequest(const []),
        isFalse,
      );
    });
  });
}
