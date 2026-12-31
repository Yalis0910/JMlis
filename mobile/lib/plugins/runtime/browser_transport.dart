import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';

import '../../presentation/theme/liquid_glass_theme.dart';
import '../models/plugin_models.dart';
import '../security/plugin_url_guard.dart';
import 'plugin_host_bridge.dart';

enum BrowserSessionMode {
  challenge,
  confirm,
  login,
}

/// Visible interactive WebView/WebView2 transport for Cloudflare challenges,
/// age confirmations, and one-click cookie login.
///
/// Key guarantees:
/// - Persistent Windows WebView2 `WebViewEnvironment` bound to `CookieManager`
///   so `HttpOnly` `cf_clearance` and login cookies survive restarts.
/// - Zero JS bridge handlers registered inside the untrusted WebView.
/// - Strict origin allowlist (+ trusted verification subframes, and trusted
///   OAuth / plugin-declared `loginDomains` during interactive login only).
/// - Syncs both cookies (strictly scoped to `plugin.manifest.domains`) and the
///   matching real WebView User-Agent back to the plugin's isolated
///   `PluginHostBridge`.
class BrowserTransport {
  BrowserTransport._();

  static final BrowserTransport instance = BrowserTransport._();

  static const List<String> _trustedLoginOAuthDomains = [
    // Google OAuth / GSI
    'accounts.google.com',
    'accounts.youtube.com',
    'gds.google.com',
    'myaccount.google.com',
    'apis.google.com',
    'content.googleapis.com',
    'ssl.gstatic.com',
    'www.google.com',
    // Apple Sign In
    'appleid.apple.com',
    'account.apple.com',
    'idmsa.apple.com',
    'gsa.apple.com',
    'appleid.cdn-apple.com',
  ];

  static const List<String> _trustedVerificationSubframeDomains = [
    'challenges.cloudflare.com',
    'arkoselabs.com',
    'funcaptcha.com',
    'hcaptcha.com',
    'recaptcha.net',
    'www.google.com',
    'gstatic.com',
    'withpersona.com',
    'geetest.com',
  ];

  static const Set<String> _supportedMediaPermissionValues = {
    'CAMERA',
    'MICROPHONE',
    'CAMERA_AND_MICROPHONE',
  };

  static const String _inspectPageStateJs = r'''
(function(){
  try {
    var t = (document.title || '').toLowerCase();
    var challengeTitles = [
      'just a moment',
      'attention required',
      'checking your browser',
      'please wait',
      'one moment, please',
      'ddos-guard',
      '请稍候',
      '正在验证',
      '安全检查'
    ];
    var isChallenge = challengeTitles.some(function(s){ return t.indexOf(s) >= 0; });
    if (!isChallenge) {
      isChallenge = Boolean(document.querySelector(
        '#challenge-running, #cf-challenge-running, .cf-browser-verification, ' +
        '#challenge-stage, #challenge-form, #turnstile-wrapper, #cf-please-wait, ' +
        'input[name="cf-turnstile-response"], iframe[src*="challenges.cloudflare.com"], ' +
        'script[src*="/cdn-cgi/challenge-platform"]'
      ));
    }
    var gateEl = document.querySelector(
      '#splash-page[open], #age-verification[open], #age-verification:not(dialog), #av-wrapper, [data-age-gate]'
    );
    var hasGate = false;
    if (gateEl) {
      var style = window.getComputedStyle ? window.getComputedStyle(gateEl) : null;
      hasGate = !style || (style.display !== 'none' && style.visibility !== 'hidden');
    }
    return JSON.stringify({
      isChallenge: isChallenge,
      hasGate: hasGate,
      contentType: String(document.contentType || '')
    });
  } catch (_) {
    return '';
  }
})();
''';

  final Map<String, WebViewEnvironment> _webViewEnvs = {};
  final Map<String, Future<WebViewEnvironment?>> _envFutures = {};
  final Map<String, Future<void>> _headlessLocks = {};

  /// Maps a plugin error to the appropriate interactive browser mode.
  static BrowserSessionMode sessionModeForError(Object? error) {
    if (error is PluginException && error.code == PluginErrorCode.confirmRequired) {
      return BrowserSessionMode.confirm;
    }
    return BrowserSessionMode.challenge;
  }

  /// Resolves the initial HTTPS URL to open for a challenge/confirmation error,
  /// preferring a validated `error.extra['url']`, then `manifest.homepage`,
  /// then `https://${domains.first}`.
  static String? resolveChallengeUrl({
    required Object? error,
    required PluginManifest manifest,
  }) {
    final allowed = _normalizeDomains(manifest.domains);
    String? tryValid(String? raw) {
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) return null;
      final uri = Uri.tryParse(trimmed);
      if (uri == null) return null;
      try {
        PluginUrlGuard.validateUrl(
          uri,
          allowedDomains: allowed.isNotEmpty ? allowed : null,
        );
        return uri.toString();
      } catch (_) {
        return null;
      }
    }

    if (error is PluginException && error.extra is Map) {
      final fromExtra = tryValid((error.extra as Map)['url']?.toString());
      if (fromExtra != null) return fromExtra;
    }
    final fromHomepage = tryValid(manifest.homepage);
    if (fromHomepage != null) return fromHomepage;
    if (allowed.isNotEmpty) {
      return tryValid('https://${allowed.first}');
    }
    return null;
  }

  /// Decides whether the interactive browser should auto-sync and close.
  ///
  /// Key safety guarantees:
  /// - In `confirm` mode, never auto-closes unless explicit `requiredCookies`
  ///   are all present and neither a challenge nor confirmation gate is shown.
  /// - In `challenge` mode, never auto-closes on a plain direct page load where
  ///   no challenge was observed and `cf_clearance` did not change (prevents
  ///   instant close on age gates, silent CF passes, or unrecognized pages).
  @visibleForTesting
  static bool shouldAutoCompleteChallenge({
    required BrowserSessionMode mode,
    required bool isStillChallenge,
    required bool hasConfirmationGate,
    required bool sawChallengePage,
    required bool clearanceCookieChanged,
    required bool hasRequiredCookies,
    required bool allRequiredCookiesPresent,
  }) {
    if (mode == BrowserSessionMode.confirm) {
      if (isStillChallenge || hasConfirmationGate) return false;
      return hasRequiredCookies && allRequiredCookiesPresent;
    }
    if (mode == BrowserSessionMode.challenge) {
      if (isStillChallenge || hasConfirmationGate) return false;
      return sawChallengePage || clearanceCookieChanged;
    }
    return hasRequiredCookies && allRequiredCookiesPresent;
  }

  /// Parses the JSON/Map payload returned by `_inspectPageStateJs`.
  /// Callers must treat `ok == false` as inconclusive and avoid auto-closing.
  @visibleForTesting
  static ({bool ok, bool isChallenge, bool hasGate, String contentType})
      parsePageInspectionResult(dynamic raw) {
    Map<dynamic, dynamic>? map;
    if (raw is Map) {
      map = raw;
    } else if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        return (ok: false, isChallenge: false, hasGate: false, contentType: '');
      }
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) map = decoded;
      } catch (_) {
        return (ok: false, isChallenge: false, hasGate: false, contentType: '');
      }
    }
    if (map == null) {
      return (ok: false, isChallenge: false, hasGate: false, contentType: '');
    }
    return (
      ok: true,
      isChallenge: map['isChallenge'] == true,
      hasGate: map['hasGate'] == true,
      contentType: map['contentType']?.toString().trim().toLowerCase() ?? '',
    );
  }

  static List<String> _normalizeDomains(List<String> domains) {
    return domains
        .map((d) => d.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), ''))
        .where((d) => d.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }

  /// Resolves the navigation allowlist for the interactive WebView.
  ///
  /// In [BrowserSessionMode.login], expands beyond [pluginDomains] with valid
  /// public [loginDomains] and trusted OAuth provider domains (Google / Apple).
  /// Cookie extraction always remains strictly scoped to [pluginDomains].
  @visibleForTesting
  static List<String> navigationDomainsForMode({
    required List<String> pluginDomains,
    List<String> loginDomains = const [],
    required BrowserSessionMode mode,
  }) {
    final out = <String>[];
    final seen = <String>{};
    void add(String raw) {
      final host = raw.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
      if (host.isEmpty) return;
      if (seen.add(host)) out.add(host);
    }

    for (final d in _normalizeDomains(pluginDomains)) {
      add(d);
    }
    if (mode == BrowserSessionMode.login) {
      for (final d in _normalizeDomains(loginDomains)) {
        try {
          PluginUrlGuard.validateUrl(Uri(scheme: 'https', host: d));
          add(d);
        } catch (_) {}
      }
      for (final d in _trustedLoginOAuthDomains) {
        add(d);
      }
    }
    return List<String>.unmodifiable(out);
  }

  /// Checks whether a main-frame or subframe navigation is allowed in the
  /// interactive WebView.
  @visibleForTesting
  static bool isNavigationAllowed({
    required Uri? uri,
    required bool isMainFrame,
    required List<String> allowedNavigationDomains,
    required BrowserSessionMode mode,
    bool allowAboutBlank = false,
  }) {
    if (uri == null) return false;
    final raw = uri.toString().toLowerCase();
    if (raw == 'about:blank') {
      return allowAboutBlank || !isMainFrame;
    }
    try {
      PluginUrlGuard.validateUrl(uri);
    } catch (_) {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (PluginUrlGuard.matchesDomain(host, allowedNavigationDomains)) {
      return true;
    }
    if (!isMainFrame &&
        PluginUrlGuard.matchesDomain(host, _trustedVerificationSubframeDomains)) {
      return true;
    }
    return false;
  }

  /// Checks whether a `window.open` popup request is allowed.
  @visibleForTesting
  static bool isPopupWindowAllowed({
    required Uri? uri,
    required List<String> allowedNavigationDomains,
    required BrowserSessionMode mode,
  }) {
    if (mode != BrowserSessionMode.login) return false;
    if (uri == null) return true;
    final raw = uri.toString().trim().toLowerCase();
    if (raw.isEmpty || raw == 'about:blank') return true;
    return isNavigationAllowed(
      uri: uri,
      isMainFrame: true,
      allowedNavigationDomains: allowedNavigationDomains,
      mode: mode,
    );
  }

  /// Checks whether an origin may prompt the user for camera/microphone access.
  @visibleForTesting
  static bool isMediaPermissionOriginAllowed({
    required Uri? origin,
    required List<String> allowedNavigationDomains,
  }) {
    if (origin == null) return false;
    try {
      PluginUrlGuard.validateUrl(origin);
    } catch (_) {
      return false;
    }
    final host = origin.host.toLowerCase();
    return PluginUrlGuard.matchesDomain(host, allowedNavigationDomains) ||
        PluginUrlGuard.matchesDomain(host, _trustedVerificationSubframeDomains);
  }

  /// Returns true only if all requested permission resources are supported
  /// camera/microphone permissions. Uses `toValue()` to avoid platform-interface
  /// equality quirks.
  @visibleForTesting
  static bool isSupportedMediaPermissionRequest(
    List<PermissionResourceType> resources,
  ) {
    return resources.isNotEmpty &&
        resources.every(
          (r) => _supportedMediaPermissionValues.contains(r.toValue()),
        );
  }

  /// Hosts that may hold cookies for the declared plugin domains. Host-only
  /// cookies are scoped to the exact host that set them (commonly `www.<domain>`),
  /// so both the bare domain and the `www.` variant are queried.
  @visibleForTesting
  static List<String> cookieQueryHosts(
    List<String> domains, {
    String? currentHost,
  }) {
    final allowed = _normalizeDomains(domains);
    final out = <String>[];
    final seen = <String>{};
    void add(String raw) {
      final host = raw.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
      if (host.isEmpty) return;
      if (!PluginUrlGuard.matchesDomain(host, allowed)) return;
      if (seen.add(host)) out.add(host);
    }

    if (currentHost != null) add(currentHost);
    for (final d in allowed) {
      add(d);
      if (!d.startsWith('www.')) add('www.$d');
    }
    return out;
  }

  /// Resolves the isolated jar bucket for a cookie returned by the WebView
  /// cookie store. Domain cookies keep their attribute domain; host-only
  /// cookies (no domain attribute) stay on the exact queried host.
  @visibleForTesting
  static String cookieBucketDomain(String? cookieDomain, String queriedHost) {
    final normalized = (cookieDomain ?? '')
        .trim()
        .toLowerCase()
        .replaceFirst(RegExp(r'^\.+'), '');
    if (normalized.isNotEmpty) return normalized;
    return queriedHost.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
  }

  /// Maps raw cookies returned across [queriedHosts] into allowed isolated
  /// jar buckets while:
  /// 1. Retaining parent-domain cookies for subdomain-scoped plugins (falling
  ///    back to the already-validated queried host instead of dropping them).
  /// 2. Deduplicating identical null-domain cookies on older Android WebViews
  ///    where `GET_COOKIE_INFO` is unavailable so `.example.com` cookies are
  ///    not copied into `www.example.com` and permanently shadow later rotations.
  @visibleForTesting
  static Map<String, Map<String, String>> resolveSyncedCookieBuckets({
    required List<({String host, String? domain, String name, String value})> rawCookies,
    required List<String> allowedDomains,
  }) {
    final allowed = _normalizeDomains(allowedDomains);
    final byDomain = <String, Map<String, String>>{};
    final nullDomainByHost = <String, Map<String, String>>{};

    for (final c in rawCookies) {
      if (c.name.isEmpty || c.value.isEmpty) continue;
      final host = c.host.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
      if (host.isEmpty || !PluginUrlGuard.matchesDomain(host, allowed)) continue;

      final rawDomain = (c.domain ?? '')
          .trim()
          .toLowerCase()
          .replaceFirst(RegExp(r'^\.+'), '');
      if (rawDomain.isEmpty) {
        (nullDomainByHost[host] ??= {})[c.name] = c.value;
        continue;
      }

      var bucket = rawDomain;
      if (!PluginUrlGuard.matchesDomain(bucket, allowed)) {
        if (host == bucket || host.endsWith('.$bucket')) {
          bucket = host;
        } else {
          continue;
        }
      }
      (byDomain[bucket] ??= {})[c.name] = c.value;
    }

    final sortedHosts = nullDomainByHost.keys.toList()
      ..sort((a, b) => a.length.compareTo(b.length));
    for (final host in sortedHosts) {
      final entries = nullDomainByHost[host]!;
      entries.forEach((name, value) {
        var duplicatedFromParent = false;
        for (final candidateParent in sortedHosts) {
          if (candidateParent.length >= host.length) break;
          if (!host.endsWith('.$candidateParent')) continue;
          if (nullDomainByHost[candidateParent]?[name] == value) {
            duplicatedFromParent = true;
            break;
          }
        }
        if (!duplicatedFromParent) {
          (byDomain[host] ??= {})[name] = value;
        }
      });
    }

    return byDomain;
  }

  Future<WebViewEnvironment?> ensureWebViewEnvironment({String? pluginKey}) async {
    if (!Platform.isWindows) return null;
    final scope = (pluginKey != null && pluginKey.trim().isNotEmpty)
        ? PluginUrlGuard.validatePluginKey(pluginKey)
        : '__default__';
    final cached = _webViewEnvs[scope];
    if (cached != null) return cached;
    final pending = _envFutures[scope];
    if (pending != null) return pending;
    final future = () async {
      try {
        final support = await getApplicationSupportDirectory();
        final base = '${support.path}${Platform.pathSeparator}plugins${Platform.pathSeparator}webview_env';
        final envDir = Directory(
          scope == '__default__' ? base : '$base${Platform.pathSeparator}$scope',
        );
        await envDir.create(recursive: true);
        final env = await WebViewEnvironment.create(
          settings: WebViewEnvironmentSettings(
            userDataFolder: envDir.path,
          ),
        );
        _webViewEnvs[scope] = env;
        return env;
      } catch (_) {
        return null;
      }
    }();
    _envFutures[scope] = future;
    try {
      return await future;
    } finally {
      if (!_webViewEnvs.containsKey(scope) && identical(_envFutures[scope], future)) {
        _envFutures.remove(scope);
      }
    }
  }

  CookieManager _cookieManager(WebViewEnvironment? env) {
    if (Platform.isWindows && env != null) {
      return CookieManager.instance(webViewEnvironment: env);
    }
    return CookieManager.instance();
  }

  /// Syncs cookies for all declared plugin domains + matching real User-Agent
  /// from the persistent WebView CookieManager back into [bridge].
  Future<int> syncCookiesAndUaToBridge({
    required PluginHostBridge bridge,
    required List<String> domains,
    required String? userAgent,
    String? currentHost,
  }) async {
    final env = await ensureWebViewEnvironment(pluginKey: bridge.pluginKey);
    final cm = _cookieManager(env);
    final allowed = _normalizeDomains(domains);
    final rawCookies = <({String host, String? domain, String name, String value})>[];
    final succeededHosts = <String>[];

    for (final host in cookieQueryHosts(allowed, currentHost: currentHost)) {
      try {
        final cookies = await cm.getCookies(url: WebUri('https://$host/'));
        succeededHosts.add(host);
        for (final c in cookies) {
          if (c.name.isEmpty || c.value == null) continue;
          final value = c.value.toString();
          if (value.isEmpty) continue;
          rawCookies.add((host: host, domain: c.domain, name: c.name, value: value));
        }
      } catch (_) {}
    }

    final byDomain = resolveSyncedCookieBuckets(
      rawCookies: rawCookies,
      allowedDomains: allowed,
    );

    var total = 0;
    if (byDomain.isNotEmpty || succeededHosts.isNotEmpty) {
      total = await bridge.importCookiesByDomain(
        byDomain,
        replaceDomains: succeededHosts,
      );
    }

    if (userAgent != null && userAgent.trim().isNotEmpty) {
      await bridge.setUserAgentOverride(userAgent.trim());
    }
    return total;
  }

  Future<void> clearCookiesForDomains(List<String> domains, {String? pluginKey}) async {
    try {
      final env = await ensureWebViewEnvironment(pluginKey: pluginKey);
      final cm = _cookieManager(env);
      final allowed = _normalizeDomains(domains);
      for (final host in cookieQueryHosts(allowed)) {
        try {
          await cm.deleteCookies(url: WebUri('https://$host/'));
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> fetchDocumentInHeadlessWebView({
    required PluginHostBridge bridge,
    required Uri url,
    required List<String> allowedDomains,
    required Duration timeout,
    CancelToken? cancelToken,
  }) async {
    if (!(Platform.isAndroid || Platform.isWindows || Platform.isIOS || Platform.isMacOS)) {
      return null;
    }
    if (cancelToken?.isCancelled == true) return null;

    final allowed = _normalizeDomains(allowedDomains);
    PluginUrlGuard.validateUrl(url, allowedDomains: allowed);

    final lockKey = bridge.pluginKey;
    final previous = _headlessLocks[lockKey];
    final gate = Completer<void>();
    _headlessLocks[lockKey] = gate.future;
    if (previous != null) {
      await previous.catchError((_) {});
    }

    HeadlessInAppWebView? headless;
    Timer? hardTimer;
    Timer? challengeGraceTimer;
    Timer? challengeRecheckTimer;
    try {
      if (cancelToken?.isCancelled == true) return null;

      final env = await ensureWebViewEnvironment(pluginKey: bridge.pluginKey);
      final cm = _cookieManager(env);

      // Seed missing bridge cookies into the WebView cookie store without
      // overwriting existing WebView HttpOnly cookies (e.g. cf_clearance).
      try {
        final bridgeCookies = await bridge.cookiesForHost(url.host);
        if (bridgeCookies.isNotEmpty) {
          final targetUri = WebUri('https://${url.host}/');
          final existingNames = <String>{};
          try {
            final existing = await cm.getCookies(url: targetUri);
            for (final c in existing) {
              if (c.name.isNotEmpty) existingNames.add(c.name);
            }
          } catch (_) {}
          for (final entry in bridgeCookies.entries) {
            if (entry.key.isEmpty || entry.value.isEmpty) continue;
            if (existingNames.contains(entry.key)) continue;
            try {
              await cm.setCookie(
                url: targetUri,
                name: entry.key,
                value: entry.value,
                isSecure: true,
              );
            } catch (_) {}
          }
        }
      } catch (_) {}

      if (cancelToken?.isCancelled == true) return null;

      final effectiveTimeout = Duration(milliseconds: timeout.inMilliseconds.clamp(5000, 12000));
      const challengeGrace = Duration(milliseconds: 4500);
      final completer = Completer<Map<String, dynamic>?>();
      int? mainFrameHttpStatus;
      var inspectSeq = 0;

      void finish(Map<String, dynamic>? result) {
        hardTimer?.cancel();
        challengeGraceTimer?.cancel();
        challengeRecheckTimer?.cancel();
        if (!completer.isCompleted) {
          completer.complete(result);
        }
      }

      Future<void> inspectAndMaybeComplete(InAppWebViewController ctrl) async {
        final seq = ++inspectSeq;
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (completer.isCompleted || seq != inspectSeq || cancelToken?.isCancelled == true) {
          return;
        }
        try {
          final currentWebUri = await ctrl.getUrl();
          final finalUri = Uri.tryParse(currentWebUri?.toString() ?? '') ?? url;
          try {
            PluginUrlGuard.validateUrl(finalUri, allowedDomains: allowed);
          } catch (_) {
            finish(null);
            return;
          }

          final rawInspection = await ctrl.evaluateJavascript(source: _inspectPageStateJs);
          if (completer.isCompleted || seq != inspectSeq || cancelToken?.isCancelled == true) {
            return;
          }
          final inspection = parsePageInspectionResult(rawInspection);
          if (!inspection.ok) {
            finish(null);
            return;
          }

          final isChallengeStatus =
              mainFrameHttpStatus == 403 || mainFrameHttpStatus == 503 || mainFrameHttpStatus == 429;
          if (inspection.isChallenge) {
            challengeGraceTimer ??= Timer(challengeGrace, () => finish(null));
            challengeRecheckTimer?.cancel();
            challengeRecheckTimer = Timer(const Duration(milliseconds: 1200), () {
              if (!completer.isCompleted) {
                unawaited(inspectAndMaybeComplete(ctrl));
              }
            });
            return;
          }

          final isPlainOrJson = inspection.contentType.contains('json') ||
              inspection.contentType.startsWith('text/plain');
          String? body;
          if (isPlainOrJson) {
            final rawText = await ctrl.evaluateJavascript(
              source: '(function(){ return document.body ? document.body.innerText : ""; })();',
            );
            body = rawText?.toString();
          } else {
            body = await ctrl.getHtml();
            if (body == null || body.isEmpty) {
              final rawHtml = await ctrl.evaluateJavascript(
                source:
                    '(function(){ return document.documentElement ? document.documentElement.outerHTML : ""; })();',
              );
              body = rawHtml?.toString();
            }
          }

          if (completer.isCompleted || seq != inspectSeq || cancelToken?.isCancelled == true) {
            return;
          }

          if (body == null || body.isEmpty) {
            if (isChallengeStatus) {
              challengeGraceTimer ??= Timer(challengeGrace, () => finish(null));
              challengeRecheckTimer?.cancel();
              challengeRecheckTimer = Timer(const Duration(milliseconds: 1200), () {
                if (!completer.isCompleted) {
                  unawaited(inspectAndMaybeComplete(ctrl));
                }
              });
            } else {
              finish(null);
            }
            return;
          }

          if (body.length > PluginHostBridge.maxTextResponseBytes) {
            finish(null);
            return;
          }

          String? ua;
          try {
            final rawUa = await ctrl.evaluateJavascript(source: 'navigator.userAgent');
            if (rawUa is String && rawUa.trim().isNotEmpty) {
              ua = rawUa.trim();
            }
          } catch (_) {}

          final finalHost = finalUri.host.toLowerCase();
          final matchingDomains = allowed
              .where((d) => finalHost == d || finalHost.endsWith('.$d'))
              .toList(growable: false);
          await syncCookiesAndUaToBridge(
            bridge: bridge,
            domains: matchingDomains.isNotEmpty ? matchingDomains : allowed,
            userAgent: ua,
            currentHost: finalUri.host,
          );

          final status = mainFrameHttpStatus ?? 200;
          finish({
            'status': status,
            'headers': <String, String>{
              'content-type': inspection.contentType.isNotEmpty
                  ? inspection.contentType
                  : 'text/html; charset=utf-8',
            },
            'body': body,
            'url': finalUri.toString(),
          });
        } catch (_) {
          finish(null);
        }
      }

      headless = HeadlessInAppWebView(
        initialSize: const Size(1280, 720),
        webViewEnvironment: env,
        initialUrlRequest: URLRequest(url: WebUri(url.toString())),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          javaScriptCanOpenWindowsAutomatically: false,
          supportMultipleWindows: false,
          useShouldOverrideUrlLoading: true,
          allowFileAccess: false,
          allowContentAccess: false,
          transparentBackground: false,
        ),
        shouldOverrideUrlLoading: (_, navAction) async {
          final reqUrl = navAction.request.url;
          final parsed = reqUrl != null ? Uri.tryParse(reqUrl.toString()) : null;
          final ok = BrowserTransport.isNavigationAllowed(
            uri: parsed,
            isMainFrame: navAction.isForMainFrame,
            allowedNavigationDomains: allowed,
            mode: BrowserSessionMode.challenge,
          );
          return ok ? NavigationActionPolicy.ALLOW : NavigationActionPolicy.CANCEL;
        },
        onPermissionRequest: (_, permissionRequest) async => PermissionResponse(
          resources: permissionRequest.resources,
          action: PermissionResponseAction.DENY,
        ),
        onLoadStart: (_, __) {
          mainFrameHttpStatus = null;
          challengeRecheckTimer?.cancel();
        },
        onReceivedError: (_, request, __) {
          if (request.isForMainFrame != false) {
            finish(null);
          }
        },
        onReceivedHttpError: (ctrl, request, errorResponse) {
          if (request.isForMainFrame != false) {
            mainFrameHttpStatus = errorResponse.statusCode;
            unawaited(inspectAndMaybeComplete(ctrl));
          }
        },
        onLoadStop: (ctrl, _) {
          unawaited(inspectAndMaybeComplete(ctrl));
        },
      );

      hardTimer = Timer(effectiveTimeout, () => finish(null));
      if (cancelToken != null) {
        unawaited(cancelToken.whenCancel.then((_) => finish(null)));
      }

      try {
        await headless.run();
      } on MissingPluginException {
        finish(null);
      } on UnsupportedError {
        finish(null);
      } catch (_) {
        finish(null);
      }

      return await completer.future;
    } finally {
      hardTimer?.cancel();
      challengeGraceTimer?.cancel();
      challengeRecheckTimer?.cancel();
      if (headless != null) {
        try {
          await headless.dispose();
        } catch (_) {}
      }
      if (identical(_headlessLocks[lockKey], gate.future)) {
        _headlessLocks.remove(lockKey);
      }
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
  }

  Future<bool> openInteractiveBrowser({
    required BuildContext context,
    required InstalledPluginRecord plugin,
    required PluginHostBridge bridge,
    required String initialUrl,
    required BrowserSessionMode mode,
    String? title,
    List<String> requiredCookies = const [],
  }) async {
    final uri = Uri.tryParse(initialUrl.trim());
    if (uri == null) {
      throw const PluginException(PluginErrorCode.config, '仅支持打开公网 HTTPS 验证或登录页面');
    }
    final cookieDomains = _normalizeDomains(plugin.manifest.domains);
    final navigationDomains = navigationDomainsForMode(
      pluginDomains: cookieDomains,
      loginDomains: plugin.manifest.account?.loginDomains ?? const [],
      mode: mode,
    );
    PluginUrlGuard.validateUrl(uri, allowedDomains: navigationDomains);

    final defaultTitle = switch (mode) {
      BrowserSessionMode.login => '${plugin.manifest.name} · 网页登录',
      BrowserSessionMode.confirm => '${plugin.manifest.name} · 访问确认',
      BrowserSessionMode.challenge => '${plugin.manifest.name} · 安全验证',
    };

    final result = await Navigator.of(context, rootNavigator: true).push<bool>(
      CupertinoPageRoute(
        fullscreenDialog: true,
        builder: (_) => _InteractiveBrowserPage(
          pluginKey: plugin.key,
          title: title ?? defaultTitle,
          initialUrl: uri.toString(),
          cookieDomains: cookieDomains,
          navigationDomains: navigationDomains,
          requiredCookies: requiredCookies,
          mode: mode,
          bridge: bridge,
        ),
      ),
    );
    return result == true;
  }
}

Future<PermissionResponse> _handleInteractivePermissionRequest({
  required BuildContext context,
  required bool Function() isMounted,
  required PermissionRequest request,
  required List<String> navigationDomains,
  required Set<String> grantedMediaPermissions,
}) async {
  final origin = Uri.tryParse(request.origin.toString());
  if (!BrowserTransport.isMediaPermissionOriginAllowed(
        origin: origin,
        allowedNavigationDomains: navigationDomains,
      ) ||
      !BrowserTransport.isSupportedMediaPermissionRequest(request.resources)) {
    return PermissionResponse(
      resources: request.resources,
      action: PermissionResponseAction.DENY,
    );
  }
  final sortedValues = request.resources.map((r) => r.toValue()).toList()
    ..sort();
  final cacheKey = '${origin!.host.toLowerCase()}|${sortedValues.join(',')}';
  if (grantedMediaPermissions.contains(cacheKey)) {
    return PermissionResponse(
      resources: request.resources,
      action: PermissionResponseAction.GRANT,
    );
  }
  if (!isMounted()) {
    return PermissionResponse(
      resources: request.resources,
      action: PermissionResponseAction.DENY,
    );
  }
  final labels = <String>[];
  for (final value in sortedValues) {
    final label = switch (value) {
      'CAMERA' => '摄像头',
      'MICROPHONE' => '麦克风',
      'CAMERA_AND_MICROPHONE' => '摄像头与麦克风',
      _ => value,
    };
    if (!labels.contains(label)) labels.add(label);
  }
  final resourceLabel = labels.join('、');
  final approved = await showCupertinoDialog<bool>(
    context: context,
    builder: (dialogCtx) => CupertinoAlertDialog(
      title: const Text('权限请求'),
      content: Text(
        '${origin.host} 请求访问$resourceLabel，用于完成登录或真人验证。是否允许？',
      ),
      actions: [
        CupertinoDialogAction(
          onPressed: () => Navigator.of(dialogCtx).pop(false),
          child: const Text('拒绝'),
        ),
        CupertinoDialogAction(
          isDefaultAction: true,
          onPressed: () => Navigator.of(dialogCtx).pop(true),
          child: const Text('允许'),
        ),
      ],
    ),
  );
  if (approved == true) {
    grantedMediaPermissions.add(cacheKey);
    return PermissionResponse(
      resources: request.resources,
      action: PermissionResponseAction.GRANT,
    );
  }
  return PermissionResponse(
    resources: request.resources,
    action: PermissionResponseAction.DENY,
  );
}

class _InteractiveBrowserPage extends StatefulWidget {
  final String pluginKey;
  final String title;
  final String initialUrl;
  final List<String> cookieDomains;
  final List<String> navigationDomains;
  final List<String> requiredCookies;
  final BrowserSessionMode mode;
  final PluginHostBridge bridge;

  const _InteractiveBrowserPage({
    required this.pluginKey,
    required this.title,
    required this.initialUrl,
    required this.cookieDomains,
    required this.navigationDomains,
    required this.requiredCookies,
    required this.mode,
    required this.bridge,
  });

  @override
  State<_InteractiveBrowserPage> createState() => _InteractiveBrowserPageState();
}

class _InteractiveBrowserPageState extends State<_InteractiveBrowserPage> {
  InAppWebViewController? _controller;
  WebViewEnvironment? _env;
  bool _envReady = false;
  bool _loading = true;
  bool _syncing = false;
  bool _sawChallengePage = false;
  String? _initialClearanceSignature;
  String _currentHost = '';
  double _progress = 0;
  final Set<String> _grantedMediaPermissions = <String>{};

  @override
  void initState() {
    super.initState();
    _currentHost = Uri.tryParse(widget.initialUrl)?.host ?? '';
    _initEnv();
  }

  Future<String?> _readClearanceCookieSignature({String? currentHost}) async {
    try {
      final cm = BrowserTransport.instance._cookieManager(_env);
      final entries = <String>[];
      for (final host in BrowserTransport.cookieQueryHosts(
        widget.cookieDomains,
        currentHost: currentHost,
      )) {
        try {
          final cookies = await cm.getCookies(url: WebUri('https://$host/'));
          for (final c in cookies) {
            if (c.name.toLowerCase() == 'cf_clearance' &&
                c.value != null &&
                c.value.toString().isNotEmpty) {
              entries.add('$host=${c.value}');
            }
          }
        } catch (_) {}
      }
      if (entries.isEmpty) return null;
      entries.sort();
      return entries.join('&');
    } catch (_) {
      return null;
    }
  }

  Future<void> _initEnv() async {
    final env = await BrowserTransport.instance.ensureWebViewEnvironment(
      pluginKey: widget.pluginKey,
    );
    if (!mounted) return;
    _env = env;
    if (widget.mode == BrowserSessionMode.challenge) {
      _initialClearanceSignature =
          await _readClearanceCookieSignature(currentHost: _currentHost);
    }
    if (mounted) {
      setState(() {
        _envReady = true;
      });
    }
  }

  Future<void> _completeAndExtract() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      String? ua;
      try {
        final rawUa = await _controller?.evaluateJavascript(source: 'navigator.userAgent');
        if (rawUa is String && rawUa.trim().isNotEmpty) {
          ua = rawUa.trim();
        }
      } catch (_) {}
      String? currentHost;
      try {
        final currentUrl = await _controller?.getUrl();
        final host = currentUrl?.host.toLowerCase() ?? '';
        if (host.isNotEmpty) currentHost = host;
      } catch (_) {}
      await BrowserTransport.instance.syncCookiesAndUaToBridge(
        bridge: widget.bridge,
        domains: widget.cookieDomains,
        userAgent: ua,
        currentHost: currentHost,
      );
      if (widget.mode == BrowserSessionMode.login) {
        try {
          final host = currentHost ?? '';
          if (host.isNotEmpty &&
              PluginUrlGuard.matchesDomain(host, widget.cookieDomains)) {
            final rawTokens = await _controller?.evaluateJavascript(
              source: '''
                (function(){
                  try {
                    return JSON.stringify({
                      access_token: localStorage.getItem('access_token') || '',
                      refresh_token: localStorage.getItem('refresh_token') || ''
                    });
                  } catch (_) { return ''; }
                })();
              ''',
            );
            if (rawTokens is String && rawTokens.trim().isNotEmpty) {
              final decoded = jsonDecode(rawTokens);
              if (decoded is Map) {
                final accessToken = decoded['access_token']?.toString().trim() ?? '';
                final refreshToken = decoded['refresh_token']?.toString().trim() ?? '';
                if (accessToken.isNotEmpty) {
                  await widget.bridge.saveSecureStoreValue(
                    '__auth_access_token',
                    accessToken,
                  );
                }
                if (refreshToken.isNotEmpty) {
                  await widget.bridge.saveSecureStoreValue(
                    '__auth_refresh_token',
                    refreshToken,
                  );
                }
              }
            }
          }
        } catch (_) {}
      }
      if (mounted) Navigator.of(context).pop(true);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _checkAutoComplete() async {
    final ctrl = _controller;
    if (ctrl == null || _syncing || !mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (!mounted || _syncing) return;

    try {
      if (widget.mode == BrowserSessionMode.challenge ||
          widget.mode == BrowserSessionMode.confirm) {
        final url = await ctrl.getUrl();
        final host = url?.host.toLowerCase() ?? '';
        if (!PluginUrlGuard.matchesDomain(host, widget.cookieDomains)) return;
        final rawInspection =
            await ctrl.evaluateJavascript(source: BrowserTransport._inspectPageStateJs);
        final inspection = BrowserTransport.parsePageInspectionResult(rawInspection);
        if (!inspection.ok) return;
        if (inspection.isChallenge) {
          _sawChallengePage = true;
          return;
        }

        var clearanceChanged = false;
        if (widget.mode == BrowserSessionMode.challenge) {
          final currentClearance =
              await _readClearanceCookieSignature(currentHost: host);
          clearanceChanged =
              currentClearance != null && currentClearance != _initialClearanceSignature;
        }

        var allRequiredPresent = false;
        if (widget.requiredCookies.isNotEmpty) {
          final cm = BrowserTransport.instance._cookieManager(_env);
          final found = <String>{};
          for (final d in BrowserTransport.cookieQueryHosts(
            widget.cookieDomains,
            currentHost: host.isNotEmpty ? host : null,
          )) {
            final cookies = await cm.getCookies(url: WebUri('https://$d/'));
            for (final c in cookies) {
              if (c.name.isNotEmpty && c.value != null && c.value.toString().isNotEmpty) {
                found.add(c.name);
              }
            }
          }
          allRequiredPresent = widget.requiredCookies.every(found.contains);
        }

        final shouldClose = BrowserTransport.shouldAutoCompleteChallenge(
          mode: widget.mode,
          isStillChallenge: inspection.isChallenge,
          hasConfirmationGate: inspection.hasGate,
          sawChallengePage: _sawChallengePage,
          clearanceCookieChanged: clearanceChanged,
          hasRequiredCookies: widget.requiredCookies.isNotEmpty,
          allRequiredCookiesPresent: allRequiredPresent,
        );
        if (shouldClose) {
          await _completeAndExtract();
        }
      } else if (widget.requiredCookies.isNotEmpty) {
        final url = await ctrl.getUrl();
        final currentHost = (url?.host.isNotEmpty == true ? url!.host : _currentHost).toLowerCase();
        final cm = BrowserTransport.instance._cookieManager(_env);
        final found = <String>{};
        for (final d in BrowserTransport.cookieQueryHosts(
          widget.cookieDomains,
          currentHost: currentHost.isNotEmpty ? currentHost : null,
        )) {
          final cookies = await cm.getCookies(url: WebUri('https://$d/'));
          for (final c in cookies) {
            if (c.name.isNotEmpty && c.value != null && c.value.toString().isNotEmpty) {
              found.add(c.name);
            }
          }
        }
        if (widget.requiredCookies.every(found.contains)) {
          await _completeAndExtract();
        }
      }
    } catch (_) {}
  }

  Future<void> _openPopupWindow(CreateWindowAction action) async {
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      CupertinoPageRoute(
        fullscreenDialog: true,
        builder: (_) => _InteractiveBrowserPopupPage(
          windowId: action.windowId,
          env: _env,
          title: widget.title,
          initialHost: action.request.url?.host.isNotEmpty == true
              ? action.request.url!.host
              : _currentHost,
          navigationDomains: widget.navigationDomains,
          mode: widget.mode,
          grantedMediaPermissions: _grantedMediaPermissions,
        ),
      ),
    );
    if (!mounted) return;
    unawaited(_checkAutoComplete());
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 1500), () {
        if (mounted) unawaited(_checkAutoComplete());
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allowPopups = widget.mode == BrowserSessionMode.login;
    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      navigationBar: CupertinoNavigationBar(
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        middle: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            if (_currentHost.isNotEmpty)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(CupertinoIcons.lock_fill, size: 10),
                  const SizedBox(width: 3),
                  Text(
                    _currentHost,
                    style: TextStyle(fontSize: 10.5, color: LiquidTokens.muted(context)),
                  ),
                ],
              ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: Size.zero,
              onPressed: () => _controller?.reload(),
              child: const Icon(CupertinoIcons.refresh, size: 18),
            ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              onPressed: _syncing ? null : _completeAndExtract,
              child: Text(
                _syncing ? '提取中…' : '完成',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            if (_loading && _progress < 1.0)
              Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: _progress.clamp(0.05, 1.0),
                  child: Container(
                    height: 2,
                    color: LiquidTokens.accentStrong(context),
                  ),
                ),
              ),
            if (widget.mode == BrowserSessionMode.challenge ||
                widget.mode == BrowserSessionMode.confirm)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                color: LiquidTokens.accentSoft(context),
                child: Text(
                  widget.mode == BrowserSessionMode.confirm
                      ? '请在页面中完成年龄或访问确认，然后点击右上角「完成」'
                      : '请完成安全验证；若页面已正常显示，请点击右上角「完成」',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: LiquidTokens.accentStrong(context),
                  ),
                ),
              ),
            Expanded(
              child: !_envReady
                  ? const Center(child: CupertinoActivityIndicator())
                  : InAppWebView(
                      webViewEnvironment: _env,
                      initialUrlRequest: URLRequest(url: WebUri(widget.initialUrl)),
                      initialSettings: InAppWebViewSettings(
                        javaScriptEnabled: true,
                        javaScriptCanOpenWindowsAutomatically: allowPopups,
                        supportMultipleWindows: allowPopups,
                        useShouldOverrideUrlLoading: true,
                        allowFileAccess: false,
                        allowContentAccess: false,
                        transparentBackground: false,
                      ),
                      onWebViewCreated: (ctrl) {
                        _controller = ctrl;
                      },
                      onProgressChanged: (_, p) {
                        if (mounted) setState(() => _progress = p / 100.0);
                      },
                      onLoadStart: (_, url) {
                        if (mounted) {
                          setState(() {
                            _loading = true;
                            if (url != null && url.host.isNotEmpty) {
                              _currentHost = url.host;
                            }
                          });
                        }
                      },
                      onReceivedHttpError: (_, request, errorResponse) {
                        if (request.isForMainFrame != false &&
                            (errorResponse.statusCode == 403 ||
                                errorResponse.statusCode == 503 ||
                                errorResponse.statusCode == 429)) {
                          _sawChallengePage = true;
                        }
                      },
                      onLoadStop: (_, url) {
                        if (mounted) {
                          setState(() {
                            _loading = false;
                            if (url != null && url.host.isNotEmpty) {
                              _currentHost = url.host;
                            }
                          });
                        }
                        unawaited(_checkAutoComplete());
                      },
                      shouldOverrideUrlLoading: (_, navAction) async {
                        final reqUrl = navAction.request.url;
                        final parsed = reqUrl != null ? Uri.tryParse(reqUrl.toString()) : null;
                        final allowed = BrowserTransport.isNavigationAllowed(
                          uri: parsed,
                          isMainFrame: navAction.isForMainFrame,
                          allowedNavigationDomains: widget.navigationDomains,
                          mode: widget.mode,
                        );
                        return allowed
                            ? NavigationActionPolicy.ALLOW
                            : NavigationActionPolicy.CANCEL;
                      },
                      onCreateWindow: allowPopups
                          ? (_, createWindowAction) async {
                              final reqUrl = createWindowAction.request.url;
                              final parsed =
                                  reqUrl != null ? Uri.tryParse(reqUrl.toString()) : null;
                              if (!BrowserTransport.isPopupWindowAllowed(
                                uri: parsed,
                                allowedNavigationDomains: widget.navigationDomains,
                                mode: widget.mode,
                              )) {
                                return false;
                              }
                              unawaited(_openPopupWindow(createWindowAction));
                              return true;
                            }
                          : null,
                      onPermissionRequest: (_, permissionRequest) =>
                          _handleInteractivePermissionRequest(
                        context: context,
                        isMounted: () => mounted,
                        request: permissionRequest,
                        navigationDomains: widget.navigationDomains,
                        grantedMediaPermissions: _grantedMediaPermissions,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InteractiveBrowserPopupPage extends StatefulWidget {
  final int windowId;
  final WebViewEnvironment? env;
  final String title;
  final String initialHost;
  final List<String> navigationDomains;
  final BrowserSessionMode mode;
  final Set<String> grantedMediaPermissions;

  const _InteractiveBrowserPopupPage({
    required this.windowId,
    required this.env,
    required this.title,
    required this.initialHost,
    required this.navigationDomains,
    required this.mode,
    required this.grantedMediaPermissions,
  });

  @override
  State<_InteractiveBrowserPopupPage> createState() =>
      _InteractiveBrowserPopupPageState();
}

class _InteractiveBrowserPopupPageState
    extends State<_InteractiveBrowserPopupPage> {
  InAppWebViewController? _controller;
  bool _loading = true;
  bool _closed = false;
  String _currentHost = '';
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    _currentHost = widget.initialHost;
  }

  void _closePopup() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  Future<void> _openNestedPopup(CreateWindowAction action) async {
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      CupertinoPageRoute(
        fullscreenDialog: true,
        builder: (_) => _InteractiveBrowserPopupPage(
          windowId: action.windowId,
          env: widget.env,
          title: widget.title,
          initialHost: action.request.url?.host.isNotEmpty == true
              ? action.request.url!.host
              : _currentHost,
          navigationDomains: widget.navigationDomains,
          mode: widget.mode,
          grantedMediaPermissions: widget.grantedMediaPermissions,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allowPopups = widget.mode == BrowserSessionMode.login;
    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      navigationBar: CupertinoNavigationBar(
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: _closePopup,
          child: const Text('关闭'),
        ),
        middle: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            if (_currentHost.isNotEmpty)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(CupertinoIcons.lock_fill, size: 10),
                  const SizedBox(width: 3),
                  Text(
                    _currentHost,
                    style: TextStyle(fontSize: 10.5, color: LiquidTokens.muted(context)),
                  ),
                ],
              ),
          ],
        ),
        trailing: CupertinoButton(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          minimumSize: Size.zero,
          onPressed: () => _controller?.reload(),
          child: const Icon(CupertinoIcons.refresh, size: 18),
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            if (_loading && _progress < 1.0)
              Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: _progress.clamp(0.05, 1.0),
                  child: Container(
                    height: 2,
                    color: LiquidTokens.accentStrong(context),
                  ),
                ),
              ),
            Expanded(
              child: InAppWebView(
                windowId: widget.windowId,
                webViewEnvironment: widget.env,
                initialSettings: InAppWebViewSettings(
                  javaScriptEnabled: true,
                  javaScriptCanOpenWindowsAutomatically: allowPopups,
                  supportMultipleWindows: allowPopups,
                  useShouldOverrideUrlLoading: true,
                  allowFileAccess: false,
                  allowContentAccess: false,
                  transparentBackground: false,
                ),
                onWebViewCreated: (ctrl) {
                  _controller = ctrl;
                },
                onProgressChanged: (_, p) {
                  if (mounted) setState(() => _progress = p / 100.0);
                },
                onLoadStart: (_, url) {
                  if (mounted) {
                    setState(() {
                      _loading = true;
                      if (url != null && url.host.isNotEmpty) {
                        _currentHost = url.host;
                      }
                    });
                  }
                },
                onLoadStop: (_, url) {
                  if (mounted) {
                    setState(() {
                      _loading = false;
                      if (url != null && url.host.isNotEmpty) {
                        _currentHost = url.host;
                      }
                    });
                  }
                },
                onCloseWindow: (_) => _closePopup(),
                shouldOverrideUrlLoading: (_, navAction) async {
                  final reqUrl = navAction.request.url;
                  final parsed = reqUrl != null ? Uri.tryParse(reqUrl.toString()) : null;
                  final allowed = BrowserTransport.isNavigationAllowed(
                    uri: parsed,
                    isMainFrame: navAction.isForMainFrame,
                    allowedNavigationDomains: widget.navigationDomains,
                    mode: widget.mode,
                    allowAboutBlank: true,
                  );
                  return allowed
                      ? NavigationActionPolicy.ALLOW
                      : NavigationActionPolicy.CANCEL;
                },
                onCreateWindow: allowPopups
                    ? (_, createWindowAction) async {
                        final reqUrl = createWindowAction.request.url;
                        final parsed =
                            reqUrl != null ? Uri.tryParse(reqUrl.toString()) : null;
                        if (!BrowserTransport.isPopupWindowAllowed(
                          uri: parsed,
                          allowedNavigationDomains: widget.navigationDomains,
                          mode: widget.mode,
                        )) {
                          return false;
                        }
                        unawaited(_openNestedPopup(createWindowAction));
                        return true;
                      }
                    : null,
                onPermissionRequest: (_, permissionRequest) =>
                    _handleInteractivePermissionRequest(
                  context: context,
                  isMounted: () => mounted,
                  request: permissionRequest,
                  navigationDomains: widget.navigationDomains,
                  grantedMediaPermissions: widget.grantedMediaPermissions,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Isolated WebView fallback for video plugins that only expose `webVideo()`.
class WebVideoFallbackScreen extends StatefulWidget {
  final String title;
  final String url;
  final List<String> navigationDomains;
  final String? pluginKey;

  const WebVideoFallbackScreen({
    super.key,
    required this.title,
    required this.url,
    required this.navigationDomains,
    this.pluginKey,
  });

  @override
  State<WebVideoFallbackScreen> createState() => _WebVideoFallbackScreenState();
}

class _WebVideoFallbackScreenState extends State<WebVideoFallbackScreen> {
  WebViewEnvironment? _env;
  bool _ready = false;
  String? _validationError;
  late final List<String> _allowedDomains;

  @override
  void initState() {
    super.initState();
    _allowedDomains = BrowserTransport._normalizeDomains(widget.navigationDomains);
    final uri = Uri.tryParse(widget.url.trim());
    if (uri == null) {
      _validationError = '无效的视频页面地址';
      return;
    }
    try {
      PluginUrlGuard.validateUrl(
        uri,
        allowedDomains: _allowedDomains.isNotEmpty ? _allowedDomains : null,
      );
    } on PluginException catch (e) {
      _validationError = e.message;
      return;
    }
    BrowserTransport.instance.ensureWebViewEnvironment(pluginKey: widget.pluginKey).then((env) {
      if (mounted) {
        setState(() {
          _env = env;
          _ready = true;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: const Color(0xFF000000),
      navigationBar: CupertinoNavigationBar(
        middle: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        backgroundColor: const Color(0xCC0E1619),
      ),
      child: SafeArea(
        child: _validationError != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    _validationError!,
                    style: const TextStyle(color: CupertinoColors.white, fontSize: 14),
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : !_ready
                ? const Center(child: CupertinoActivityIndicator())
                : InAppWebView(
                    webViewEnvironment: _env,
                    initialUrlRequest: URLRequest(url: WebUri(widget.url)),
                    initialSettings: InAppWebViewSettings(
                      javaScriptEnabled: true,
                      javaScriptCanOpenWindowsAutomatically: false,
                      supportMultipleWindows: false,
                      useShouldOverrideUrlLoading: true,
                      allowFileAccess: false,
                      allowContentAccess: false,
                    ),
                    shouldOverrideUrlLoading: (_, navAction) async {
                      final reqUrl = navAction.request.url;
                      if (reqUrl == null) return NavigationActionPolicy.CANCEL;
                      final parsed = Uri.tryParse(reqUrl.toString());
                      if (parsed == null) return NavigationActionPolicy.CANCEL;
                      try {
                        PluginUrlGuard.validateUrl(
                          parsed,
                          allowedDomains: _allowedDomains.isNotEmpty ? _allowedDomains : null,
                        );
                        return NavigationActionPolicy.ALLOW;
                      } catch (_) {
                        return NavigationActionPolicy.CANCEL;
                      }
                    },
                  ),
      ),
    );
  }
}
