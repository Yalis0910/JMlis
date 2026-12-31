import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../../core/network/app_proxy.dart';
import '../models/plugin_models.dart';
import '../security/plugin_secure_storage.dart';
import '../security/plugin_url_guard.dart';

typedef DnsLookupFn = Future<List<InternetAddress>> Function(String host);

typedef BrowserHtmlFetchFn = Future<Map<String, dynamic>?> Function({
  required PluginHostBridge bridge,
  required Uri url,
  required List<String> allowedDomains,
  required Duration timeout,
  CancelToken? cancelToken,
});

/// Per-plugin isolated host bridge implementing the 6 `Jmlis.__native` primitives:
/// `request`, `html`, `crypto`, `cookies`, `store`, `log`.
class PluginHostBridge {
  static const int maxStoreBytes = 2 * 1024 * 1024; // 2 MiB hard quota per plugin
  static const int maxSecureValueBytes = 64 * 1024; // 64 KiB cap per secure store slot
  static const int maxTextResponseBytes = 10 * 1024 * 1024; // 10 MiB hard cap for text/HTML
  static const int maxLogEntries = 200;
  static const int maxRedirects = 5;
  static const int maxImageBytes = 20 * 1024 * 1024; // 20 MiB hard cap
  static const String _defaultBrowserUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const String _cookiesSlot = 'cookies_json';
  static const String _uaSlot = 'user_agent';
  static const String _credsSlot = 'account_creds';
  static const String _secureStoreKeyPrefix = '__auth_';
  static final RegExp _validSecureKeyRegex = RegExp(r'^__auth_[A-Za-z0-9_-]{1,64}$');

  static bool _isSecureStoreKey(String key) =>
      key.startsWith(_secureStoreKeyPrefix);

  static final RegExp _secretKeyPattern = RegExp(
    r'cookie|authorization|token|password|secret|passwd|session|set-cookie',
    caseSensitive: false,
  );

  final String pluginKey;
  final List<String> allowedDomains;
  final PluginNetworkMode networkMode;
  final Map<String, String> defaultNetworkHeaders;
  final Directory storeDir;
  final PluginSecureStorage secureStorage;
  final Dio _dio;
  final bool _ownsDio;
  final DnsLookupFn _dnsLookup;
  final bool Function() _isExplicitProxyActive;
  final BrowserHtmlFetchFn? _browserHtmlFetcher;

  final Map<String, Set<CancelToken>> _activeTokensByInvocation = {};
  final LinkedHashSet<String> _cancelledInvocations = LinkedHashSet<String>();
  final Map<String, ({InternetAddress addr, DateTime expiresAt})> _pinnedDnsCache = {};
  final Queue<PluginLogEntry> _logs = Queue<PluginLogEntry>();

  Map<String, dynamic>? _storeCache;
  Future<Map<String, dynamic>>? _storeLoadFuture;
  Future<void> _storePersistTail = Future<void>.value();
  // Domain -> cookieName -> cookieValue
  Map<String, Map<String, String>>? _cookieJar;
  Future<Map<String, Map<String, String>>>? _cookiesLoadFuture;
  String? _userAgentOverride;
  bool _userAgentLoaded = false;

  PluginHostBridge({
    required this.pluginKey,
    required this.allowedDomains,
    required this.storeDir,
    required this.secureStorage,
    this.networkMode = PluginNetworkMode.native,
    this.defaultNetworkHeaders = const {},
    Dio? dio,
    DnsLookupFn? dnsLookup,
    bool Function()? isExplicitProxyActive,
    this._browserHtmlFetcher,
  })  : _dio = dio ?? Dio(),
        _ownsDio = dio == null,
        _dnsLookup = dnsLookup ?? InternetAddress.lookup,
        _isExplicitProxyActive =
            isExplicitProxyActive ?? (() => AppProxyManager.instance.isProxyActive) {
    PluginUrlGuard.validatePluginKey(pluginKey);
    if (_ownsDio) {
      _configureIsolatedDio(_dio);
    }
  }

  void _configureIsolatedDio(Dio dio) {
    dio.options = BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
      followRedirects: false,
      validateStatus: (_) => true,
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.idleTimeout = const Duration(seconds: 25);
        client.maxConnectionsPerHost = 6;
        client.autoUncompress = true;
        AppProxyManager.instance.attachClient(client, bypassLanHost: false);
        if (!_isExplicitProxyActive()) {
          client.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) async {
            if (proxyHost == null && !_isExplicitProxyActive()) {
              final pinned = _lookupPinnedAddress(uri.host);
              if (pinned != null) {
                if (uri.scheme == 'https') {
                  final Future<SecureSocket> secFuture = () async {
                    final raw = await Socket.connect(pinned, uri.port);
                    return SecureSocket.secure(raw, host: uri.host);
                  }();
                  return ConnectionTask.fromSocket(
                    secFuture,
                    () => secFuture.then((s) => s.close().ignore(), onError: (_) {}).ignore(),
                  );
                }
                return Socket.startConnect(pinned, uri.port);
              }
            }
            if (uri.scheme == 'https') {
              final sec = SecureSocket.connect(uri.host, uri.port);
              return ConnectionTask.fromSocket(
                sec,
                () => sec.then((s) => s.close().ignore(), onError: (_) {}).ignore(),
              );
            }
            return Socket.startConnect(uri.host, uri.port);
          };
        }
        return client;
      },
    );
  }

  InternetAddress? _lookupPinnedAddress(String host) {
    final key = host.trim().toLowerCase();
    final entry = _pinnedDnsCache[key];
    if (entry == null) return null;
    if (DateTime.now().isAfter(entry.expiresAt)) {
      _pinnedDnsCache.remove(key);
      return null;
    }
    return entry.addr;
  }

  void dispose() {
    for (final set in _activeTokensByInvocation.values) {
      for (final t in set) {
        if (!t.isCancelled) t.cancel('bridge disposed');
      }
    }
    _activeTokensByInvocation.clear();
    _pinnedDnsCache.clear();
    if (_ownsDio) {
      try {
        _dio.close(force: true);
      } catch (_) {}
    }
  }

  /// JS snippet injected right after `jmlis_bridge_bootstrap.js` and before `jmlis_runtime.js`.
  static const String nativeBindingJs = r'''
(function (root) {
  root.Jmlis = root.Jmlis || {};
  root.Jmlis.__native = {
    request: function (opts) {
      return root.__jmlisCallNative('request', opts);
    },
    html: function (op, args) {
      return root.__jmlisCallNative('html', { op: op, args: args || {} });
    },
    crypto: function (op, args) {
      return root.__jmlisCallNative('crypto', { op: op, args: args || {} });
    },
    cookies: function (op, args) {
      return root.__jmlisCallNative('cookies', { op: op, args: args || {} });
    },
    store: function (op, args) {
      return root.__jmlisCallNative('store', { op: op, args: args || {} });
    },
    log: function (level, payload) {
      root.__jmlisCallNative('log', { level: String(level || 'info'), payload: payload }).catch(function () {});
    }
  };
})(typeof globalThis !== 'undefined' ? globalThis : this);
''';

  List<PluginLogEntry> get logs => List<PluginLogEntry>.unmodifiable(_logs);

  void clearLogs() => _logs.clear();

  void cancelInvocation(String invocationId) {
    if (invocationId.isNotEmpty) {
      _cancelledInvocations.add(invocationId);
      while (_cancelledInvocations.length > 256) {
        _cancelledInvocations.remove(_cancelledInvocations.first);
      }
    }
    final tokens = _activeTokensByInvocation.remove(invocationId);
    if (tokens == null) return;
    for (final t in tokens) {
      if (!t.isCancelled) t.cancel('invocation cancelled');
    }
  }

  void _registerToken(String invocationId, CancelToken token) {
    if (invocationId.isEmpty) return;
    (_activeTokensByInvocation[invocationId] ??= <CancelToken>{}).add(token);
  }

  void _unregisterToken(String invocationId, CancelToken token) {
    if (invocationId.isEmpty) return;
    final set = _activeTokensByInvocation[invocationId];
    if (set == null) return;
    set.remove(token);
    if (set.isEmpty) _activeTokensByInvocation.remove(invocationId);
  }

  Future<String> handleNativeCall(String handler, String payloadJson) async {
    final decoded = payloadJson.isNotEmpty ? jsonDecode(payloadJson) : null;
    final map = decoded is Map ? Map<String, dynamic>.from(decoded) : const <String, dynamic>{};

    switch (handler) {
      case 'request':
        final rawRetries = (map['retries'] as num?)?.toInt();
        final res = await performRequest(
          url: map['url']?.toString() ?? '',
          method: (map['method']?.toString() ?? 'GET').toUpperCase(),
          headers: _stringMap(map['headers']),
          body: map['body'],
          timeoutMs: (map['timeout'] as num?)?.toInt() ?? 15000,
          followRedirects: map['followRedirects'] != false,
          invocationId: map['invocationId']?.toString() ?? '',
          maxAttemptsOverride: rawRetries,
        );
        return jsonEncode(res);
      case 'html':
        final res = handleHtmlOp(
          map['op']?.toString() ?? '',
          map['args'] is Map ? Map<String, dynamic>.from(map['args'] as Map) : const {},
        );
        return jsonEncode(res);
      case 'crypto':
        final res = handleCryptoOp(
          map['op']?.toString() ?? '',
          map['args'] is Map ? Map<String, dynamic>.from(map['args'] as Map) : const {},
        );
        return jsonEncode(res);
      case 'cookies':
        final res = await handleCookieOp(
          map['op']?.toString() ?? '',
          map['args'] is Map ? Map<String, dynamic>.from(map['args'] as Map) : const {},
        );
        return jsonEncode(res);
      case 'store':
        final res = await handleStoreOp(
          map['op']?.toString() ?? '',
          map['args'] is Map ? Map<String, dynamic>.from(map['args'] as Map) : const {},
        );
        return jsonEncode(res);
      case 'log':
        appendLog(map['level']?.toString() ?? 'info', map['payload']);
        return 'null';
      default:
        throw PluginException(PluginErrorCode.unsupported, '未知宿主原语: $handler');
    }
  }

  static Map<String, String> _stringMap(dynamic raw) {
    if (raw is! Map) return <String, String>{};
    final out = <String, String>{};
    raw.forEach((k, v) {
      if (k != null && v != null) out[k.toString()] = v.toString();
    });
    return out;
  }

  // ===== 1. HTTP Request (SSRF guard, domain cookies, manual redirect loop) =====

  Future<void> _validateHopUrl(Uri uri, {bool allowUnlistedDomains = false}) async {
    PluginUrlGuard.validateUrl(
      uri,
      allowHttp: false,
      allowedDomains: allowUnlistedDomains ? null : (allowedDomains.isEmpty ? null : allowedDomains),
    );
    if (_isExplicitProxyActive()) {
      if (AppProxyManager.instance.isLanHost(uri.host)) {
        throw PluginException(
          PluginErrorCode.config,
          '禁止访问本机或局域网服务地址: ${uri.host}',
        );
      }
      return;
    }
    final addrs = await _dnsLookup(uri.host);
    PluginUrlGuard.validateResolvedAddresses(
      uri.host,
      addrs,
      isExplicitProxyActive: false,
    );
    if (addrs.isNotEmpty) {
      if (_pinnedDnsCache.length > 128) {
        _pinnedDnsCache.clear();
      }
      _pinnedDnsCache[uri.host.trim().toLowerCase()] = (
        addr: addrs.first,
        expiresAt: DateTime.now().add(const Duration(seconds: 30)),
      );
    }
  }

  Future<Map<String, dynamic>> performRequest({
    required String url,
    String method = 'GET',
    Map<String, String> headers = const {},
    dynamic body,
    int timeoutMs = 15000,
    bool followRedirects = true,
    String invocationId = '',
    bool allowUnlistedDomains = false,
    int? maxAttemptsOverride,
  }) async {
    final upperMethod = method.toUpperCase();
    final isSafeRead = (upperMethod == 'GET' || upperMethod == 'HEAD') && body == null;
    final defaultAttempts = isSafeRead ? 3 : 1;
    final maxAttempts = maxAttemptsOverride != null
        ? maxAttemptsOverride.clamp(1, 3)
        : defaultAttempts;

    PluginException? lastErr;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (invocationId.isNotEmpty && _cancelledInvocations.contains(invocationId)) {
        throw const PluginException(
          PluginErrorCode.timeout,
          '请求已取消',
          extra: {'cancelled': true},
        );
      }
      try {
        return await _executeRequestWithRedirects(
          initialUrl: url,
          method: upperMethod,
          headers: headers,
          body: body,
          timeout: Duration(milliseconds: timeoutMs.clamp(1000, 30000)),
          followRedirects: followRedirects,
          invocationId: invocationId,
          allowUnlistedDomains: allowUnlistedDomains,
        );
      } on PluginException catch (e) {
        final isCancelled = (e.extra is Map && (e.extra as Map)['cancelled'] == true) ||
            (invocationId.isNotEmpty && _cancelledInvocations.contains(invocationId));
        if (isCancelled) rethrow;
        if (e.code == PluginErrorCode.network || e.code == PluginErrorCode.timeout) {
          lastErr = e;
          if (attempt + 1 < maxAttempts) {
            await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
            continue;
          }
        }
        rethrow;
      }
    }
    throw lastErr ?? const PluginException(PluginErrorCode.network, '网络请求失败');
  }

  static bool _hasHeaderIgnoreCase(Map<String, String> headers, String lowerName) {
    for (final k in headers.keys) {
      if (k.toLowerCase() == lowerName) return true;
    }
    return false;
  }

  static String? _findHeaderIgnoreCase(Map<String, String> headers, String lowerName) {
    for (final e in headers.entries) {
      if (e.key.toLowerCase() == lowerName) return e.value;
    }
    return null;
  }

  void _applySafeMediaHeaders(
    Map<String, String> reqHeaders, {
    required bool isImage,
    required bool includeDefaultReferer,
  }) {
    if (!_hasHeaderIgnoreCase(reqHeaders, 'user-agent')) {
      final defaultUa = _findHeaderIgnoreCase(defaultNetworkHeaders, 'user-agent')?.trim();
      reqHeaders['User-Agent'] =
          (defaultUa != null && defaultUa.isNotEmpty) ? defaultUa : _defaultBrowserUserAgent;
    }
    if (!_hasHeaderIgnoreCase(reqHeaders, 'accept-language')) {
      final defaultLang = _findHeaderIgnoreCase(defaultNetworkHeaders, 'accept-language')?.trim();
      if (defaultLang != null && defaultLang.isNotEmpty) {
        reqHeaders['Accept-Language'] = defaultLang;
      }
    }
    if (includeDefaultReferer && !_hasHeaderIgnoreCase(reqHeaders, 'referer')) {
      final defaultRef = _findHeaderIgnoreCase(defaultNetworkHeaders, 'referer')?.trim();
      if (defaultRef != null && defaultRef.isNotEmpty) {
        reqHeaders['Referer'] = defaultRef;
      }
    }
    if (isImage && !_hasHeaderIgnoreCase(reqHeaders, 'accept')) {
      reqHeaders['Accept'] = 'image/webp,image/png,image/jpeg,image/*;q=0.8';
    }
  }

  Future<Uint8List> fetchBinaryBytes({
    required String url,
    Map<String, String> headers = const {},
    int timeoutMs = 20000,
    int maxBytes = maxImageBytes,
    String invocationId = '',
    CancelToken? cancelToken,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) {
      throw const PluginException(PluginErrorCode.config, '无效的图片地址');
    }
    final token = cancelToken ?? CancelToken();
    _registerToken(invocationId, token);
    try {
      const maxAttempts = 2;
      for (var attempt = 0; attempt < maxAttempts; attempt++) {
        try {
          return await _fetchBinaryBytesOnce(
            initialUri: uri,
            headers: headers,
            timeoutMs: timeoutMs,
            maxBytes: maxBytes,
            token: token,
          );
        } on PluginException catch (e) {
          final isCancelled = token.isCancelled ||
              (e.extra is Map && (e.extra as Map)['cancelled'] == true) ||
              (invocationId.isNotEmpty && _cancelledInvocations.contains(invocationId));
          final retryable = !isCancelled &&
              (e.code == PluginErrorCode.network || e.code == PluginErrorCode.timeout);
          if (retryable && attempt + 1 < maxAttempts) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            continue;
          }
          rethrow;
        }
      }
      throw const PluginException(PluginErrorCode.network, '图片下载失败');
    } finally {
      _unregisterToken(invocationId, token);
    }
  }

  Future<Uint8List> _fetchBinaryBytesOnce({
    required Uri initialUri,
    required Map<String, String> headers,
    required int timeoutMs,
    required int maxBytes,
    required CancelToken token,
  }) async {
    var currentUri = initialUri;
    var currentHeaders = Map<String, String>.from(headers);
    try {
      for (var hop = 0; hop <= maxRedirects; hop++) {
        await _validateHopUrl(currentUri, allowUnlistedDomains: true);
        final reqHeaders = await _prepareHeaders(
          currentUri,
          currentHeaders,
          includeDefaultNetworkHeaders: false,
        );
        _applySafeMediaHeaders(
          reqHeaders,
          isImage: true,
          includeDefaultReferer: hop == 0,
        );
        final resp = await _dio.request<ResponseBody>(
          currentUri.toString(),
          cancelToken: token,
          options: Options(
            method: 'GET',
            headers: reqHeaders,
            responseType: ResponseType.stream,
            followRedirects: false,
            validateStatus: (_) => true,
            sendTimeout: Duration(milliseconds: timeoutMs.clamp(2000, 30000)),
            receiveTimeout: Duration(milliseconds: timeoutMs.clamp(2000, 30000)),
          ),
        );
        final status = resp.statusCode ?? 0;
        if (_isRedirectStatus(status)) {
          await resp.data?.stream.drain<void>().catchError((_) {});
          final loc = resp.headers.value('location');
          if (loc == null || loc.trim().isEmpty) {
            throw const PluginException(PluginErrorCode.http, '重定向缺少 Location 头');
          }
          final nextUri = currentUri.resolve(loc.trim());
          if (!PluginUrlGuard.isSameOrigin(currentUri, nextUri)) {
            currentHeaders = _stripSensitiveHeaders(currentHeaders);
          }
          currentUri = nextUri;
          continue;
        }
        if (status < 200 || status >= 300) {
          await resp.data?.stream.drain<void>().catchError((_) {});
          throw PluginException(PluginErrorCode.http, '图片下载失败 (HTTP $status)', statusCode: status);
        }
        final clHeader = int.tryParse(resp.headers.value('content-length') ?? '');
        if (clHeader != null && clHeader > maxBytes) {
          await resp.data?.stream.drain<void>().catchError((_) {});
          throw PluginException(PluginErrorCode.blocked, '图片超出大小上限 (${maxBytes ~/ (1024 * 1024)} MiB)');
        }
        final body = resp.data;
        if (body == null) {
          throw const PluginException(PluginErrorCode.parse, '图片内容为空');
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in body.stream) {
          if (token.isCancelled) {
            throw const PluginException(
              PluginErrorCode.timeout,
              '请求已取消',
              extra: {'cancelled': true},
            );
          }
          if (builder.length + chunk.length > maxBytes) {
            throw PluginException(PluginErrorCode.blocked, '图片超出大小上限 (${maxBytes ~/ (1024 * 1024)} MiB)');
          }
          builder.add(chunk);
        }
        final bytes = builder.takeBytes();
        if (bytes.isEmpty) {
          throw const PluginException(PluginErrorCode.parse, '图片内容为空');
        }
        return bytes;
      }
      throw const PluginException(PluginErrorCode.http, '重定向次数过多');
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        throw const PluginException(
          PluginErrorCode.timeout,
          '请求已取消',
          extra: {'cancelled': true},
        );
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout) {
        throw const PluginException(PluginErrorCode.timeout, '图片下载超时');
      }
      throw PluginException(PluginErrorCode.network, '图片下载失败: ${e.message ?? e.type.name}');
    }
  }

  /// Streams a remote media file directly to [partFile] with HTTP `Range`
  /// resume support, per-hop SSRF validation, plugin cookies/UA, proxy routing,
  /// HTML error-page rejection, and immediate [CancelToken] abort.
  Future<({int totalBytes, String contentType})> downloadFileStream({
    required String url,
    required File partFile,
    Map<String, String> headers = const {},
    int timeoutMs = 30000,
    int maxBytes = 4 * 1024 * 1024 * 1024, // 4 GiB safety cap
    CancelToken? cancelToken,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    @visibleForTesting bool allowLocalUpstreamForTesting = false,
  }) async {
    final parsedInitial = Uri.tryParse(url.trim());
    if (parsedInitial == null) {
      throw const PluginException(PluginErrorCode.config, '无效的下载链接');
    }
    await partFile.parent.create(recursive: true);

    var resetOn416 = false;
    while (true) {
      if (cancelToken?.isCancelled == true) {
        throw const PluginException(PluginErrorCode.timeout, '下载已取消');
      }

      var existingOffset = 0;
      if (await partFile.exists()) {
        try {
          existingOffset = await partFile.length();
        } catch (_) {
          existingOffset = 0;
        }
      }

      final client = HttpClient();
      client.autoUncompress = false;
      client.connectionTimeout = Duration(milliseconds: timeoutMs.clamp(5000, 60000));
      client.idleTimeout = const Duration(seconds: 30);
      if (!allowLocalUpstreamForTesting) {
        AppProxyManager.instance.attachClient(client, bypassLanHost: false);
      }

      var aborted = false;
      cancelToken?.whenCancel.then((_) {
        aborted = true;
        try {
          client.close(force: true);
        } catch (_) {}
      });

      IOSink? sink;
      try {
        var currentUri = parsedInitial;
        var currentHeaders = Map<String, String>.from(headers);
        HttpClientResponse? response;

        for (var hop = 0; hop <= maxRedirects; hop++) {
          if (aborted || cancelToken?.isCancelled == true) {
            throw const PluginException(PluginErrorCode.timeout, '下载已取消');
          }
          if (!allowLocalUpstreamForTesting) {
            await _validateHopUrl(currentUri, allowUnlistedDomains: true);
          } else if (currentUri.scheme != 'http' && currentUri.scheme != 'https') {
            throw const PluginException(PluginErrorCode.config, '无效的下载协议');
          }

          final reqHeaders = await _prepareHeaders(
            currentUri,
            currentHeaders,
            includeDefaultNetworkHeaders: false,
          );
          final req = await client.getUrl(currentUri);
          req.followRedirects = false;
          reqHeaders.forEach((k, v) {
            if (k.toLowerCase() == 'range') return;
            req.headers.set(k, v);
          });
          if (existingOffset > 0) {
            req.headers.set(HttpHeaders.rangeHeader, 'bytes=$existingOffset-');
          }

          final resp = await req.close().timeout(
            Duration(milliseconds: timeoutMs.clamp(5000, 60000)),
          );
          final status = resp.statusCode;
          if (_isRedirectStatus(status)) {
            await resp.drain<void>().catchError((_) {});
            final loc = resp.headers.value(HttpHeaders.locationHeader);
            if (loc == null || loc.trim().isEmpty) {
              throw const PluginException(PluginErrorCode.http, '下载重定向缺少 Location 头');
            }
            final nextUri = currentUri.resolve(loc.trim());
            if (!PluginUrlGuard.isSameOrigin(currentUri, nextUri)) {
              currentHeaders = _stripSensitiveHeaders(currentHeaders);
            }
            currentUri = nextUri;
            continue;
          }
          response = resp;
          break;
        }

        if (response == null) {
          throw const PluginException(PluginErrorCode.http, '下载重定向次数过多');
        }

        final status = response.statusCode;
        if (status == HttpStatus.requestedRangeNotSatisfiable &&
            existingOffset > 0 &&
            !resetOn416) {
          await response.drain<void>().catchError((_) {});
          resetOn416 = true;
          if (await partFile.exists()) {
            await partFile.delete();
          }
          client.close(force: true);
          continue;
        }

        if (status != HttpStatus.ok && status != HttpStatus.partialContent) {
          await response.drain<void>().catchError((_) {});
          if (status == HttpStatus.forbidden) {
            throw const PluginException(
              PluginErrorCode.cloudflare,
              '下载链接被拒绝 (HTTP 403)，可能需要重新过盾或刷新直链',
              statusCode: 403,
            );
          }
          throw PluginException(
            PluginErrorCode.http,
            '媒体下载失败 (HTTP $status)',
            statusCode: status,
          );
        }

        final contentType = (response.headers.value(HttpHeaders.contentTypeHeader) ?? '')
            .trim()
            .toLowerCase();
        if (contentType.contains('text/html') || contentType.contains('application/xhtml')) {
          await response.drain<void>().catchError((_) {});
          throw const PluginException(
            PluginErrorCode.parse,
            '服务器返回了网页而非视频文件（可能需要重新过盾或登录）',
          );
        }

        final isPartial = status == HttpStatus.partialContent && existingOffset > 0;
        var received = isPartial ? existingOffset : 0;
        var totalBytes = 0;
        if (isPartial) {
          final contentRange = (response.headers.value('content-range') ?? '').trim();
          final rangeMatch = RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$', caseSensitive: false)
              .firstMatch(contentRange);
          final rangeStart = rangeMatch != null ? int.tryParse(rangeMatch.group(1)!) : null;
          if (rangeStart == null || rangeStart != existingOffset) {
            await response.drain<void>().catchError((_) {});
            if (!resetOn416) {
              resetOn416 = true;
              if (await partFile.exists()) {
                await partFile.delete();
              }
              client.close(force: true);
              continue;
            }
            throw const PluginException(
              PluginErrorCode.http,
              '服务器返回的 Content-Range 起始偏移与本地断点不一致',
            );
          }
          final totalStr = rangeMatch!.group(3);
          if (totalStr != null && totalStr != '*') {
            totalBytes = int.tryParse(totalStr) ?? 0;
          }
          if (totalBytes <= 0 && response.contentLength > 0) {
            totalBytes = existingOffset + response.contentLength;
          }
        } else if (response.contentLength > 0) {
          totalBytes = response.contentLength;
        }

        if (totalBytes > maxBytes) {
          await response.drain<void>().catchError((_) {});
          throw PluginException(
            PluginErrorCode.blocked,
            '视频文件超出上限 (${maxBytes ~/ (1024 * 1024)} MB)',
          );
        }

        sink = partFile.openWrite(mode: isPartial ? FileMode.append : FileMode.write);
        onProgress?.call(received, totalBytes);
        var lastPushMs = DateTime.now().millisecondsSinceEpoch;
        final chunkIdleTimeout = Duration(milliseconds: timeoutMs.clamp(5000, 60000));

        await for (final chunk in response.timeout(chunkIdleTimeout)) {
          if (aborted || cancelToken?.isCancelled == true) {
            throw const PluginException(PluginErrorCode.timeout, '下载已取消');
          }
          received += chunk.length;
          if (received > maxBytes) {
            throw PluginException(
              PluginErrorCode.blocked,
              '视频文件超出上限 (${maxBytes ~/ (1024 * 1024)} MB)',
            );
          }
          sink.add(chunk);
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (nowMs - lastPushMs >= 250 || (totalBytes > 0 && received >= totalBytes)) {
            lastPushMs = nowMs;
            onProgress?.call(received, totalBytes);
          }
        }

        await sink.flush();
        await sink.close();
        sink = null;
        if (received <= 0) {
          throw const PluginException(PluginErrorCode.parse, '下载的文件内容为空');
        }
        if (totalBytes > 0 && received < totalBytes) {
          throw PluginException(
            PluginErrorCode.network,
            '下载连接提前中断 ($received / $totalBytes 字节)',
          );
        }
        onProgress?.call(received, totalBytes > 0 ? totalBytes : received);
        return (totalBytes: received, contentType: contentType);
      } on PluginException {
        rethrow;
      } on SocketException catch (e) {
        if (aborted || cancelToken?.isCancelled == true) {
          throw const PluginException(PluginErrorCode.timeout, '下载已取消');
        }
        throw PluginException(PluginErrorCode.network, '下载连接中断: ${e.message}');
      } on HttpException catch (e) {
        if (aborted || cancelToken?.isCancelled == true) {
          throw const PluginException(PluginErrorCode.timeout, '下载已取消');
        }
        throw PluginException(PluginErrorCode.network, 'HTTP 下载异常: ${e.message}');
      } on TimeoutException {
        throw const PluginException(PluginErrorCode.timeout, '媒体下载超时');
      } catch (e) {
        if (aborted || cancelToken?.isCancelled == true) {
          throw const PluginException(PluginErrorCode.timeout, '下载已取消');
        }
        throw PluginException(PluginErrorCode.network, '下载失败: $e');
      } finally {
        if (sink != null) {
          try {
            await sink.flush();
          } catch (_) {}
          try {
            await sink.close();
          } catch (_) {}
        }
        try {
          client.close(force: true);
        } catch (_) {}
      }
    }
  }

  Future<Map<String, dynamic>> _executeRequestWithRedirects({
    required String initialUrl,
    required String method,
    required Map<String, String> headers,
    required dynamic body,
    required Duration timeout,
    required bool followRedirects,
    required String invocationId,
    required bool allowUnlistedDomains,
  }) async {
    final parsedInitial = Uri.tryParse(initialUrl.trim());
    if (parsedInitial == null) {
      throw PluginException(PluginErrorCode.config, '无效 URL: $initialUrl');
    }

    var currentUri = parsedInitial;
    var currentMethod = method;
    var currentHeaders = Map<String, String>.from(headers);
    dynamic currentBody = body;

    final cancelToken = CancelToken();
    _registerToken(invocationId, cancelToken);
    try {
      for (var hop = 0; hop <= maxRedirects; hop++) {
        await _validateHopUrl(currentUri, allowUnlistedDomains: allowUnlistedDomains);
        final reqHeaders = await _prepareHeaders(currentUri, currentHeaders);

        final resp = await _dio.request<String>(
          currentUri.toString(),
          data: currentBody,
          cancelToken: cancelToken,
          options: Options(
            method: currentMethod,
            headers: reqHeaders,
            responseType: ResponseType.plain,
            followRedirects: false,
            validateStatus: (_) => true,
            sendTimeout: timeout,
            receiveTimeout: timeout,
          ),
        );

        await _captureSetCookies(currentUri, resp.headers.map['set-cookie']);

        final status = resp.statusCode ?? 0;
        if (followRedirects && _isRedirectStatus(status)) {
          final loc = resp.headers.value('location');
          if (loc != null && loc.trim().isNotEmpty) {
            if (hop == maxRedirects) {
              throw const PluginException(PluginErrorCode.http, '重定向次数超过上限');
            }
            final nextUri = currentUri.resolve(loc.trim());
            if (!PluginUrlGuard.isSameOrigin(currentUri, nextUri)) {
              currentHeaders = _stripSensitiveHeaders(currentHeaders);
            }
            if (status == 303 || ((status == 301 || status == 302) && currentMethod == 'POST')) {
              currentMethod = 'GET';
              currentBody = null;
            }
            currentUri = nextUri;
            continue;
          }
        }

        final clHeader = int.tryParse(resp.headers.value('content-length') ?? '');
        if (clHeader != null && clHeader > maxTextResponseBytes) {
          throw PluginException(
            PluginErrorCode.blocked,
            '响应体超出大小上限 (${maxTextResponseBytes ~/ (1024 * 1024)} MiB)',
          );
        }
        final respBody = resp.data ?? '';
        if (respBody.length > maxTextResponseBytes) {
          throw PluginException(
            PluginErrorCode.blocked,
            '响应体超出大小上限 (${maxTextResponseBytes ~/ (1024 * 1024)} MiB)',
          );
        }
        final respHeaders = <String, String>{};
        resp.headers.forEach((k, values) {
          if (values.isNotEmpty) {
            respHeaders[k.toLowerCase()] = values.join(', ');
          }
        });

        if (_looksLikeCloudflareChallenge(status, respHeaders, respBody)) {
          final fetcher = _browserHtmlFetcher;
          if (fetcher != null &&
              canUseHeadlessBrowserFallback(
                method: currentMethod,
                body: currentBody,
                followRedirects: followRedirects,
                allowUnlistedDomains: allowUnlistedDomains,
                isExplicitProxyActive: _isExplicitProxyActive(),
                explicitHeaders: currentHeaders,
                uri: currentUri,
                allowedDomains: allowedDomains,
              )) {
            Map<String, dynamic>? browserRes;
            try {
              browserRes = await fetcher(
                bridge: this,
                url: currentUri,
                allowedDomains: allowedDomains,
                timeout: timeout,
                cancelToken: cancelToken,
              );
            } on PluginException catch (e) {
              if (e.code == PluginErrorCode.blocked ||
                  e.code == PluginErrorCode.timeout) {
                rethrow;
              }
            } catch (_) {}
            if (cancelToken.isCancelled) {
              throw const PluginException(PluginErrorCode.timeout, '请求已取消');
            }
            if (browserRes != null) {
              final bStatus = (browserRes['status'] as num?)?.toInt() ?? 200;
              final bBody = browserRes['body']?.toString() ?? '';
              final bUrl = browserRes['url']?.toString() ?? currentUri.toString();
              final bHeaders = _stringMap(browserRes['headers']);
              if (bBody.length > maxTextResponseBytes) {
                throw PluginException(
                  PluginErrorCode.blocked,
                  '响应体超出大小上限 (${maxTextResponseBytes ~/ (1024 * 1024)} MiB)',
                );
              }
              final bUri = Uri.tryParse(bUrl);
              if (bUri == null) {
                throw const PluginException(
                  PluginErrorCode.blocked,
                  '浏览器返回了无效地址',
                );
              }
              try {
                PluginUrlGuard.validateUrl(
                  bUri,
                  allowHttp: false,
                  allowedDomains: allowedDomains,
                );
              } on PluginException catch (e) {
                throw PluginException(
                  PluginErrorCode.blocked,
                  e.message,
                );
              }
              if (!_looksLikeCloudflareChallenge(bStatus, bHeaders, bBody)) {
                return {
                  'status': bStatus,
                  'headers': bHeaders,
                  'body': bBody,
                  'url': bUri.toString(),
                };
              }
            }
          }
          throw PluginException(
            PluginErrorCode.cloudflare,
            '站点触发 Cloudflare 安全验证，请完成验证后重试',
            statusCode: status,
            extra: {'url': currentUri.toString()},
          );
        }

        return {
          'status': status,
          'headers': respHeaders,
          'body': respBody,
          'url': currentUri.toString(),
        };
      }
      throw const PluginException(PluginErrorCode.http, '重定向次数超过上限');
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        throw const PluginException(PluginErrorCode.timeout, '请求已取消');
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout) {
        throw const PluginException(PluginErrorCode.timeout, '请求超时');
      }
      throw PluginException(PluginErrorCode.network, '网络错误: ${e.message ?? e.type.name}');
    } finally {
      _unregisterToken(invocationId, cancelToken);
    }
  }

  static bool _isRedirectStatus(int status) =>
      status == 301 || status == 302 || status == 303 || status == 307 || status == 308;

  static Map<String, String> _stripSensitiveHeaders(Map<String, String> headers) {
    final out = <String, String>{};
    headers.forEach((k, v) {
      final lk = k.toLowerCase();
      if (lk == 'authorization' || lk == 'cookie' || lk == 'proxy-authorization') {
        return;
      }
      out[k] = v;
    });
    return out;
  }

  /// Returns whether a Cloudflare-challenged request may safely fall back
  /// to a headless WebView fetch without leaking credentials or bypassing proxy.
  @visibleForTesting
  static bool canUseHeadlessBrowserFallback({
    required String method,
    required dynamic body,
    required bool followRedirects,
    required bool allowUnlistedDomains,
    required bool isExplicitProxyActive,
    required Map<String, String> explicitHeaders,
    required Uri uri,
    required List<String> allowedDomains,
  }) {
    if (method.toUpperCase() != 'GET') return false;
    if (body != null) return false;
    if (!followRedirects) return false;
    if (allowUnlistedDomains) return false;
    if (isExplicitProxyActive) return false;
    if (allowedDomains.isEmpty ||
        !PluginUrlGuard.matchesDomain(uri.host, allowedDomains)) {
      return false;
    }
    for (final key in explicitHeaders.keys) {
      final lk = key.toLowerCase();
      if (lk == 'authorization' ||
          lk == 'proxy-authorization' ||
          lk == 'cookie') {
        return false;
      }
    }
    return true;
  }

  static bool _looksLikeCloudflareChallenge(
    int status,
    Map<String, String> headers,
    String body,
  ) {
    if (status != 403 && status != 503 && status != 429) return false;
    final mitigated = (headers['cf-mitigated'] ?? '').toLowerCase();
    if (mitigated.contains('challenge')) return true;
    final sample = body.length > 8192 ? body.substring(0, 8192) : body;
    final lower = sample.toLowerCase();
    return lower.contains('challenges.cloudflare.com') ||
        (lower.contains('just a moment') && lower.contains('cf-browser-verification')) ||
        lower.contains('_cf_chl_opt');
  }

  Future<Map<String, String>> _prepareHeaders(
    Uri uri,
    Map<String, String> explicitHeaders, {
    bool includeDefaultNetworkHeaders = true,
  }) async {
    final out = <String, String>{};
    if (includeDefaultNetworkHeaders) {
      out.addAll(defaultNetworkHeaders);
    }
    final ua = await _getUserAgentOverride();
    if (ua != null && ua.isNotEmpty) {
      out.removeWhere((k, _) => k.toLowerCase() == 'user-agent');
      out['User-Agent'] = ua;
    }
    explicitHeaders.forEach((k, v) {
      out.removeWhere((ek, _) => ek.toLowerCase() == k.toLowerCase());
      out[k] = v;
    });
    if (includeDefaultNetworkHeaders && !_hasHeaderIgnoreCase(out, 'user-agent')) {
      out['User-Agent'] = _defaultBrowserUserAgent;
    }

    // Inject plugin cookies strictly when target host matches declared domains.
    if (allowedDomains.isNotEmpty && PluginUrlGuard.matchesDomain(uri.host, allowedDomains)) {
      final cookieHeader = await _buildCookieHeaderForHost(uri.host);
      if (cookieHeader.isNotEmpty) {
        final existingKey = out.keys.firstWhere(
          (k) => k.toLowerCase() == 'cookie',
          orElse: () => '',
        );
        if (existingKey.isEmpty) {
          out['Cookie'] = cookieHeader;
        }
      }
    }
    return out;
  }

  // ===== 2. HTML DOM Serialization (parsed by real HTML5 `package:html`) =====

  dynamic handleHtmlOp(String op, Map<String, dynamic> args) {
    switch (op) {
      case 'parse':
        final raw = args['html']?.toString() ?? '';
        final doc = html_parser.parse(raw);
        final root = doc.documentElement;
        if (root == null) return {'t': '#root', 'c': const []};
        return {'t': '#root', 'c': [_domNodeToAst(root)]};
      case 'paragraphs':
        final raw = args['html']?.toString() ?? '';
        final selector = args['selector']?.toString() ?? '';
        final doc = html_parser.parse(raw);
        final target = selector.isNotEmpty ? doc.querySelector(selector) : doc.body;
        if (target == null) return const <String>[];
        return _extractParagraphs(target);
      default:
        throw PluginException(PluginErrorCode.unsupported, '不支持的 HTML 操作: $op');
    }
  }

  static dynamic _domNodeToAst(dom.Node node) {
    if (node is dom.Text) {
      return node.text;
    }
    if (node is dom.Element) {
      final tag = node.localName?.toLowerCase() ?? '';
      if (tag.isEmpty) return null;
      final attrs = <String, String>{};
      node.attributes.forEach((k, v) {
        attrs[k.toString().toLowerCase()] = v;
      });
      final children = <dynamic>[];
      for (final child in node.nodes) {
        final converted = _domNodeToAst(child);
        if (converted != null) {
          if (converted is String && converted.isEmpty) continue;
          children.add(converted);
        }
      }
      return <String, dynamic>{
        't': tag,
        if (attrs.isNotEmpty) 'a': attrs,
        if (children.isNotEmpty) 'c': children,
      };
    }
    return null;
  }

  static List<String> _extractParagraphs(dom.Element root) {
    const blockTags = {
      'p', 'div', 'section', 'article', 'li',
      'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
      'blockquote', 'pre', 'tr',
    };
    const skipTags = {'script', 'style', 'noscript', 'template', 'svg'};
    final paras = <String>[];
    final buf = StringBuffer();

    void flush() {
      final text = buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
      buf.clear();
      if (text.isNotEmpty) paras.add(text);
    }

    void walk(dom.Node n) {
      if (n is dom.Text) {
        buf.write(n.text);
        return;
      }
      if (n is dom.Element) {
        final tag = n.localName?.toLowerCase() ?? '';
        if (skipTags.contains(tag)) return;
        if (tag == 'br') {
          flush();
          return;
        }
        final isBlock = blockTags.contains(tag);
        if (isBlock) flush();
        for (final c in n.nodes) {
          walk(c);
        }
        if (isBlock) flush();
      }
    }

    walk(root);
    flush();
    return paras;
  }

  // ===== 3. Crypto Primitives =====

  dynamic handleCryptoOp(String op, Map<String, dynamic> args) {
    switch (op) {
      case 'md5':
        return crypto.md5.convert(utf8.encode(args['input']?.toString() ?? '')).toString();
      case 'sha256':
        return crypto.sha256.convert(utf8.encode(args['input']?.toString() ?? '')).toString();
      case 'hmacSha256':
        final keyBytes = utf8.encode(args['key']?.toString() ?? '');
        final msgBytes = utf8.encode(args['input']?.toString() ?? '');
        return crypto.Hmac(crypto.sha256, keyBytes).convert(msgBytes).toString();
      case 'base64Encode':
        return base64Encode(utf8.encode(args['input']?.toString() ?? ''));
      case 'base64Decode':
        return utf8.decode(base64Decode(args['input']?.toString() ?? ''), allowMalformed: true);
      case 'xor':
        final data = base64Decode(args['dataBase64']?.toString() ?? '');
        final key = base64Decode(args['keyBase64']?.toString() ?? '');
        if (key.isEmpty) {
          throw const PluginException(PluginErrorCode.config, 'XOR key 不能为空');
        }
        final out = Uint8List(data.length);
        for (var i = 0; i < data.length; i++) {
          out[i] = data[i] ^ key[i % key.length];
        }
        return base64Encode(out);
      case 'aesEcbDecrypt':
        final data = base64Decode(args['dataBase64']?.toString() ?? '');
        final key = base64Decode(args['keyBase64']?.toString() ?? '');
        final decrypter = enc.Encrypter(enc.AES(enc.Key(key), mode: enc.AESMode.ecb));
        return base64Encode(decrypter.decryptBytes(enc.Encrypted(data)));
      case 'aesCbcDecrypt':
        final data = base64Decode(args['dataBase64']?.toString() ?? '');
        final key = base64Decode(args['keyBase64']?.toString() ?? '');
        final iv = base64Decode(args['ivBase64']?.toString() ?? '');
        final decrypter = enc.Encrypter(enc.AES(enc.Key(key), mode: enc.AESMode.cbc));
        return base64Encode(decrypter.decryptBytes(enc.Encrypted(data), iv: enc.IV(iv)));
      case 'aesCbcEncrypt':
        final data = base64Decode(args['dataBase64']?.toString() ?? '');
        final key = base64Decode(args['keyBase64']?.toString() ?? '');
        final iv = base64Decode(args['ivBase64']?.toString() ?? '');
        final encrypter = enc.Encrypter(enc.AES(enc.Key(key), mode: enc.AESMode.cbc));
        return base64Encode(encrypter.encryptBytes(data, iv: enc.IV(iv)).bytes);
      default:
        throw PluginException(PluginErrorCode.unsupported, '不支持的加密操作: $op');
    }
  }

  // ===== 4. Isolated Cookie Jar & Encrypted Credentials =====

  Future<Map<String, Map<String, String>>> _ensureCookiesLoaded() {
    final existing = _cookieJar;
    if (existing != null) return Future<Map<String, Map<String, String>>>.value(existing);
    final pending = _cookiesLoadFuture;
    if (pending != null) return pending;
    final future = () async {
      final loaded = <String, Map<String, String>>{};
      try {
        final raw = await secureStorage.read(pluginKey, _cookiesSlot);
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            decoded.forEach((domain, entries) {
              if (entries is Map) {
                final map = <String, String>{};
                entries.forEach((k, v) {
                  if (k != null && v != null) map[k.toString()] = v.toString();
                });
                if (map.isNotEmpty) loaded[domain.toString().toLowerCase()] = map;
              }
            });
          }
        }
      } catch (_) {}
      _cookieJar = loaded;
      return loaded;
    }();
    _cookiesLoadFuture = future;
    future.whenComplete(() {
      if (_cookieJar == null && identical(_cookiesLoadFuture, future)) {
        _cookiesLoadFuture = null;
      }
    });
    return future;
  }

  Future<void> _persistCookies() async {
    final jar = _cookieJar;
    if (jar == null || jar.isEmpty) {
      await secureStorage.delete(pluginKey, _cookiesSlot);
    } else {
      await secureStorage.write(pluginKey, _cookiesSlot, jsonEncode(jar));
    }
  }

  Future<String?> getUserAgentOverride() => _getUserAgentOverride();

  Future<String?> _getUserAgentOverride() async {
    if (_userAgentLoaded) return _userAgentOverride;
    _userAgentLoaded = true;
    _userAgentOverride = await secureStorage.read(pluginKey, _uaSlot);
    return _userAgentOverride;
  }

  Future<void> setUserAgentOverride(String? userAgent) async {
    _userAgentLoaded = true;
    final clean = userAgent?.trim() ?? '';
    _userAgentOverride = clean.isEmpty ? null : clean;
    if (clean.isEmpty) {
      await secureStorage.delete(pluginKey, _uaSlot);
    } else {
      await secureStorage.write(pluginKey, _uaSlot, clean);
    }
  }

  Future<Map<String, String>> cookiesForHost(String host) async {
    final jar = await _ensureCookiesLoaded();
    final h = host.trim().toLowerCase();
    final matchedDomains = jar.keys
        .where((domain) => h == domain || h.endsWith('.$domain'))
        .toList(growable: false)
      ..sort((a, b) => a.length.compareTo(b.length));
    final merged = <String, String>{};
    for (final domain in matchedDomains) {
      merged.addAll(jar[domain]!);
    }
    return merged;
  }

  Future<String> _buildCookieHeaderForHost(String host) async {
    final merged = await cookiesForHost(host);
    if (merged.isEmpty) return '';
    return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  Future<void> _captureSetCookies(Uri uri, List<String>? setCookieHeaders) async {
    if (setCookieHeaders == null || setCookieHeaders.isEmpty) return;
    if (allowedDomains.isEmpty || !PluginUrlGuard.matchesDomain(uri.host, allowedDomains)) return;
    final jar = await _ensureCookiesLoaded();
    var changed = false;
    final defaultDomain = uri.host.toLowerCase();

    for (final header in setCookieHeaders) {
      final parts = header.split(';');
      if (parts.isEmpty) continue;
      final kv = parts.first.trim();
      final eq = kv.indexOf('=');
      if (eq <= 0) continue;
      final name = kv.substring(0, eq).trim();
      final value = kv.substring(eq + 1).trim();
      var domain = defaultDomain;
      var rejectedDomain = false;
      var expired = false;
      final now = DateTime.now().toUtc();
      for (var i = 1; i < parts.length; i++) {
        final attr = parts[i].trim();
        final lower = attr.toLowerCase();
        if (lower.startsWith('domain=')) {
          final rawDomain = attr.substring(7).trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
          final hostMatchesDomain = defaultDomain == rawDomain || defaultDomain.endsWith('.$rawDomain');
          if (rawDomain.isEmpty ||
              !hostMatchesDomain ||
              !PluginUrlGuard.matchesDomain(rawDomain, allowedDomains)) {
            rejectedDomain = true;
            break;
          }
          domain = rawDomain;
        } else if (lower.startsWith('max-age=')) {
          final secs = int.tryParse(attr.substring(8).trim());
          if (secs != null && secs <= 0) expired = true;
        } else if (lower.startsWith('expires=')) {
          final rawExpires = attr.substring(8).trim();
          if (rawExpires.isNotEmpty) {
            try {
              final dt = HttpDate.parse(rawExpires).toUtc();
              if (!dt.isAfter(now)) expired = true;
            } catch (_) {}
          }
        }
      }
      if (rejectedDomain) continue;
      if (expired || value.isEmpty) {
        if (jar[domain]?.remove(name) != null) {
          if (jar[domain]!.isEmpty) jar.remove(domain);
          changed = true;
        }
      } else {
        (jar[domain] ??= {})[name] = value;
        changed = true;
      }
    }
    if (changed) await _persistCookies();
  }

  Future<dynamic> handleCookieOp(String op, Map<String, dynamic> args) async {
    final jar = await _ensureCookiesLoaded();
    switch (op) {
      case 'get':
        final rawUrl = args['url']?.toString() ?? '';
        final uri = Uri.tryParse(rawUrl);
        if (uri == null || uri.host.isEmpty) return '';
        if (!PluginUrlGuard.matchesDomain(uri.host, allowedDomains)) return '';
        return await _buildCookieHeaderForHost(uri.host);
      case 'set':
        final rawUrl = args['url']?.toString() ?? '';
        final cookie = args['cookie']?.toString() ?? '';
        final uri = Uri.tryParse(rawUrl);
        if (uri == null || !PluginUrlGuard.matchesDomain(uri.host, allowedDomains)) {
          throw const PluginException(PluginErrorCode.config, 'Cookie 域名不在白名单内');
        }
        await _captureSetCookies(uri, [cookie]);
        return true;
      case 'remove':
        final rawUrl = args['url']?.toString() ?? '';
        final name = args['name']?.toString() ?? '';
        final uri = Uri.tryParse(rawUrl);
        if (uri != null && name.isNotEmpty) {
          final domain = uri.host.toLowerCase();
          jar[domain]?.remove(name);
          if (jar[domain]?.isEmpty == true) jar.remove(domain);
          await _persistCookies();
        }
        return true;
      case 'clear':
        await clearAllCookies();
        return true;
      default:
        throw PluginException(PluginErrorCode.unsupported, '不支持的 Cookie 操作: $op');
    }
  }

  /// Imports a raw `Cookie` header string pasted by the user (Phase 1 login flow).
  Future<int> importCookieHeader(String rawCookieHeader, {String? domain}) async {
    final targetDomain = (domain?.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '') ??
            (allowedDomains.isNotEmpty ? allowedDomains.first.toLowerCase() : ''))
        .trim();
    if (targetDomain.isEmpty) {
      throw const PluginException(PluginErrorCode.config, '插件未声明域名，无法导入 Cookie');
    }
    if (allowedDomains.isNotEmpty && !PluginUrlGuard.matchesDomain(targetDomain, allowedDomains)) {
      throw PluginException(PluginErrorCode.config, 'Cookie 域名不在白名单内: $targetDomain');
    }
    final parsed = <String, String>{};
    final cleaned = rawCookieHeader.trim().replaceFirst(RegExp(r'^cookie:\s*', caseSensitive: false), '');
    for (final part in cleaned.split(';')) {
      final seg = part.trim();
      final eq = seg.indexOf('=');
      if (eq <= 0) continue;
      final name = seg.substring(0, eq).trim();
      final value = seg.substring(eq + 1).trim();
      if (name.isEmpty || value.isEmpty) continue;
      parsed[name] = value;
    }
    if (parsed.isEmpty) return 0;
    return importCookiesByDomain({targetDomain: parsed});
  }

  /// Merges cookies synced from the WebView cookie store keyed by their real
  /// host bucket (including host-only buckets such as `www.<domain>`).
  ///
  /// When [replaceDomains] is provided, those buckets are cleared before
  /// applying [cookiesByDomain] so stale or logged-out cookies are removed.
  Future<int> importCookiesByDomain(
    Map<String, Map<String, String>> cookiesByDomain, {
    Iterable<String> replaceDomains = const [],
  }) async {
    if (cookiesByDomain.isEmpty && replaceDomains.isEmpty) return 0;
    final jar = await _ensureCookiesLoaded();
    var changed = false;
    for (final rawDomain in replaceDomains) {
      final bucketDomain = rawDomain.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
      if (bucketDomain.isEmpty) continue;
      if (allowedDomains.isNotEmpty &&
          !PluginUrlGuard.matchesDomain(bucketDomain, allowedDomains)) {
        continue;
      }
      if (jar.remove(bucketDomain) != null) {
        changed = true;
      }
    }
    var imported = 0;
    cookiesByDomain.forEach((rawDomain, entries) {
      final bucketDomain = rawDomain.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
      if (bucketDomain.isEmpty) return;
      if (allowedDomains.isNotEmpty &&
          !PluginUrlGuard.matchesDomain(bucketDomain, allowedDomains)) {
        return;
      }
      final bucket = (jar[bucketDomain] ??= {});
      entries.forEach((name, value) {
        final cleanName = name.trim();
        final cleanValue = value.trim();
        if (cleanName.isEmpty || cleanValue.isEmpty) return;
        bucket[cleanName] = cleanValue;
        imported++;
        changed = true;
      });
      if (bucket.isEmpty) jar.remove(bucketDomain);
    });
    if (changed) await _persistCookies();
    return imported;
  }

  Future<List<String>> listCookieNames() async {
    final jar = await _ensureCookiesLoaded();
    final names = <String>{};
    for (final entries in jar.values) {
      names.addAll(entries.keys);
    }
    final sorted = names.toList()..sort();
    return sorted;
  }

  Future<void> clearAllCookies() async {
    _cookieJar = {};
    await secureStorage.delete(pluginKey, _cookiesSlot);
  }

  Future<void> saveAccountCredentials({
    required String username,
    required String password,
  }) async {
    await secureStorage.write(
      pluginKey,
      _credsSlot,
      jsonEncode({'username': username, 'password': password}),
    );
  }

  Future<({String username, String password})?> readAccountCredentials() async {
    final raw = await secureStorage.read(pluginKey, _credsSlot);
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw);
      if (map is Map) {
        return (
          username: map['username']?.toString() ?? '',
          password: map['password']?.toString() ?? '',
        );
      }
    } catch (_) {}
    return null;
  }

  Future<void> clearAllAuthData() async {
    _cookieJar = {};
    _userAgentOverride = null;
    _userAgentLoaded = true;
    await secureStorage.clearPlugin(pluginKey);
  }

  // ===== 5. Per-Plugin KV Store (2 MiB hard quota, atomic writes) =====

  File get _storeFile => File('${storeDir.path}${Platform.pathSeparator}kv.json');

  Future<Map<String, dynamic>> _ensureStoreLoaded() {
    final cached = _storeCache;
    if (cached != null) return Future<Map<String, dynamic>>.value(cached);
    final pending = _storeLoadFuture;
    if (pending != null) return pending;
    final future = () async {
      final loaded = <String, dynamic>{};
      try {
        final file = _storeFile;
        if (await file.exists()) {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map) {
            loaded.addAll(Map<String, dynamic>.from(decoded));
          }
        }
      } catch (_) {}
      _storeCache = loaded;
      return loaded;
    }();
    _storeLoadFuture = future;
    future.whenComplete(() {
      if (_storeCache == null && identical(_storeLoadFuture, future)) {
        _storeLoadFuture = null;
      }
    });
    return future;
  }

  Future<void> _persistStore() {
    final completer = Completer<void>();
    final prev = _storePersistTail;
    _storePersistTail = prev.then((_) => completer.future, onError: (_) => completer.future);
    return () async {
      try {
        await prev.catchError((_) {});
        final data = _storeCache ?? const <String, dynamic>{};
        final encoded = jsonEncode(data);
        final byteLen = utf8.encode(encoded).length;
        if (byteLen > maxStoreBytes) {
          throw const PluginException(
            PluginErrorCode.config,
            '插件存储超出 2 MiB 配额限制',
          );
        }
        await storeDir.create(recursive: true);
        final target = _storeFile;
        final tmp = File('${target.path}.tmp.${DateTime.now().microsecondsSinceEpoch}');
        await tmp.writeAsString(encoded, flush: false);
        try {
          await tmp.rename(target.path);
        } on FileSystemException {
          final bak = File('${target.path}.bak.${DateTime.now().microsecondsSinceEpoch}');
          var moved = false;
          try {
            if (await target.exists()) {
              await target.rename(bak.path);
              moved = true;
            }
            await tmp.rename(target.path);
            if (moved && await bak.exists()) {
              try {
                await bak.delete();
              } catch (_) {}
            }
          } catch (_) {
            if (moved && await bak.exists() && !await target.exists()) {
              try {
                await bak.rename(target.path);
              } catch (_) {}
            }
            try {
              if (await tmp.exists()) await tmp.delete();
            } catch (_) {}
            rethrow;
          }
        }
      } finally {
        if (!completer.isCompleted) completer.complete();
      }
    }();
  }

  static void _validateSecureStoreKey(String key) {
    if (!_validSecureKeyRegex.hasMatch(key)) {
      throw PluginException(PluginErrorCode.config, '非法安全存储键: $key');
    }
  }

  Future<void> saveSecureStoreValue(String key, String value) async {
    _validateSecureStoreKey(key);
    final encoded = jsonEncode(value);
    if (utf8.encode(encoded).length > maxSecureValueBytes) {
      throw const PluginException(PluginErrorCode.config, '安全存储值超出 64 KiB 上限');
    }
    await secureStorage.write(pluginKey, key, encoded);
  }

  Future<dynamic> handleStoreOp(String op, Map<String, dynamic> args) async {
    final rawKey = args['key']?.toString() ?? '';
    if (_isSecureStoreKey(rawKey)) {
      _validateSecureStoreKey(rawKey);
      switch (op) {
        case 'get':
          final raw = await secureStorage.read(pluginKey, rawKey);
          if (raw == null || raw.isEmpty) return null;
          try {
            return jsonDecode(raw);
          } catch (_) {
            return raw;
          }
        case 'set':
          final encoded = jsonEncode(args['value']);
          if (utf8.encode(encoded).length > maxSecureValueBytes) {
            throw const PluginException(PluginErrorCode.config, '安全存储值超出 64 KiB 上限');
          }
          await secureStorage.write(pluginKey, rawKey, encoded);
          return true;
        case 'remove':
          await secureStorage.delete(pluginKey, rawKey);
          return true;
        case 'flush':
          return true;
        default:
          throw PluginException(PluginErrorCode.unsupported, '不支持的存储操作: $op');
      }
    }
    final map = await _ensureStoreLoaded();
    switch (op) {
      case 'get':
        return map[args['key']?.toString() ?? ''];
      case 'set':
        final key = args['key']?.toString() ?? '';
        if (key.isEmpty || key.contains('..') || key.contains('/') || key.contains('\\')) {
          throw PluginException(PluginErrorCode.config, '非法存储键: $key');
        }
        final prevExists = map.containsKey(key);
        final prevVal = map[key];
        map[key] = args['value'];
        final sizeBytes = utf8.encode(jsonEncode(map)).length;
        if (sizeBytes > maxStoreBytes) {
          if (prevExists) {
            map[key] = prevVal;
          } else {
            map.remove(key);
          }
          throw const PluginException(
            PluginErrorCode.config,
            '插件存储超出 2 MiB 配额限制',
          );
        }
        await _persistStore();
        return true;
      case 'remove':
        map.remove(args['key']?.toString() ?? '');
        await _persistStore();
        return true;
      case 'flush':
        await _persistStore();
        return true;
      default:
        throw PluginException(PluginErrorCode.unsupported, '不支持的存储操作: $op');
    }
  }

  // ===== 6. Redacted Diagnostic Log Ring Buffer =====

  static dynamic _redactSensitive(dynamic input) {
    if (input is Map) {
      final out = <String, dynamic>{};
      input.forEach((k, v) {
        final key = k.toString();
        if (_secretKeyPattern.hasMatch(key)) {
          out[key] = '[REDACTED]';
        } else {
          out[key] = _redactSensitive(v);
        }
      });
      return out;
    }
    if (input is List) {
      return input.map(_redactSensitive).toList(growable: false);
    }
    if (input is String) {
      return input
          .replaceAllMapped(
            RegExp(r'(set-cookie|cookie)\s*[:=]\s*[^\r\n]+', caseSensitive: false),
            (m) => '${m.group(1)}=[REDACTED]',
          )
          .replaceAllMapped(
            RegExp(
              r'(proxy-authorization|authorization)\s*[:=]\s*(?:[a-z]+\s+)?[^\s,;]+',
              caseSensitive: false,
            ),
            (m) => '${m.group(1)}=[REDACTED]',
          )
          .replaceAllMapped(
            RegExp(r'(token|password|passwd|secret)\s*[:=]\s*[^\s,;]+', caseSensitive: false),
            (m) => '${m.group(1)}=[REDACTED]',
          );
    }
    return input;
  }

  void appendLog(String level, dynamic payload) {
    final safePayload = _redactSensitive(payload);
    final message = safePayload is String ? safePayload : jsonEncode(safePayload);
    if (_logs.length >= maxLogEntries) {
      _logs.removeFirst();
    }
    _logs.addLast(
      PluginLogEntry(
        timestamp: DateTime.now(),
        level: level.toLowerCase(),
        message: message.length > 1024 ? '${message.substring(0, 1024)}...' : message,
      ),
    );
  }
}
