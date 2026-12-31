import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';

import '../../presentation/theme/liquid_glass_theme.dart';
import '../models/plugin_models.dart';
import '../security/plugin_url_guard.dart';
import 'plugin_host_bridge.dart';

enum BrowserSessionMode {
  challenge,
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

  final Map<String, WebViewEnvironment> _webViewEnvs = {};
  final Map<String, Future<WebViewEnvironment?>> _envFutures = {};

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

    final result = await Navigator.of(context, rootNavigator: true).push<bool>(
      CupertinoPageRoute(
        fullscreenDialog: true,
        builder: (_) => _InteractiveBrowserPage(
          pluginKey: plugin.key,
          title: title ??
              (mode == BrowserSessionMode.login
                  ? '${plugin.manifest.name} · 网页登录'
                  : '${plugin.manifest.name} · 安全验证'),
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
  String _currentHost = '';
  double _progress = 0;
  final Set<String> _grantedMediaPermissions = <String>{};

  @override
  void initState() {
    super.initState();
    _currentHost = Uri.tryParse(widget.initialUrl)?.host ?? '';
    _initEnv();
  }

  Future<void> _initEnv() async {
    final env = await BrowserTransport.instance.ensureWebViewEnvironment(
      pluginKey: widget.pluginKey,
    );
    if (mounted) {
      setState(() {
        _env = env;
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
      if (widget.mode == BrowserSessionMode.challenge) {
        final url = await ctrl.getUrl();
        final host = url?.host.toLowerCase() ?? '';
        if (!PluginUrlGuard.matchesDomain(host, widget.cookieDomains)) return;
        final isStillChallenge = await ctrl.evaluateJavascript(
          source: '''
            (function(){
              var t = (document.title || '').toLowerCase();
              if (t.indexOf('just a moment') >= 0 || t.indexOf('attention required') >= 0) return true;
              if (document.querySelector('#challenge-running, #cf-challenge-running, .cf-browser-verification')) return true;
              return false;
            })();
          ''',
        );
        if (isStillChallenge == false) {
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
