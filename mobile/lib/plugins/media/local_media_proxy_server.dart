import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../../core/network/app_proxy.dart';
import '../models/plugin_models.dart';
import '../runtime/plugin_host_bridge.dart';
import '../security/plugin_url_guard.dart';

class _ProxySession {
  final String token;
  final String pluginKey;
  final String targetUrl;
  final Uri targetUri;
  final Map<String, String> headers;
  final List<String> allowedDomains;
  final PluginHostBridge? bridge;
  final PluginHlsEnvelope? hlsEnvelope;
  final DateTime createdAt;
  final HttpClient client;
  bool revoked = false;

  _ProxySession({
    required this.token,
    required this.pluginKey,
    required this.targetUrl,
    required this.targetUri,
    required this.headers,
    required this.allowedDomains,
    required this.client,
    this.bridge,
    this.hlsEnvelope,
  }) : createdAt = DateTime.now();

  void revoke() {
    if (revoked) return;
    revoked = true;
    try {
      client.close(force: true);
    } catch (_) {}
  }
}

/// Pure-Dart loopback media proxy bound to `127.0.0.1:0` with 128-bit random
/// one-session tokens. Fixes `media_kit` / FFmpeg dropping custom `Referer` /
/// `Cookie` headers on HLS sub-segments and ignoring Dart's `AppProxyManager`.
class LocalMediaProxyServer {
  static const int maxSessions = 32;
  static const Duration sessionTtl = Duration(hours: 6);
  static const int maxPlaylistBytes = 4 * 1024 * 1024; // 4 MiB hard cap

  static final LocalMediaProxyServer instance = LocalMediaProxyServer._();

  final bool _allowLocalUpstreamForTesting;
  final DnsLookupFn _dnsLookup;
  final bool Function() _isExplicitProxyActive;

  HttpServer? _server;
  Future<void>? _startFuture;
  final LinkedHashMap<String, _ProxySession> _sessions =
      LinkedHashMap<String, _ProxySession>();
  final Random _rng = Random.secure();

  LocalMediaProxyServer._({
    bool allowLocalUpstreamForTesting = false,
    DnsLookupFn? dnsLookup,
    bool Function()? isExplicitProxyActive,
  })  : _allowLocalUpstreamForTesting = allowLocalUpstreamForTesting,
        _dnsLookup = dnsLookup ?? InternetAddress.lookup,
        _isExplicitProxyActive =
            isExplicitProxyActive ?? (() => AppProxyManager.instance.isProxyActive);

  factory LocalMediaProxyServer.forTesting({
    bool allowLocalUpstreamForTesting = false,
    DnsLookupFn? dnsLookup,
    bool Function()? isExplicitProxyActive,
  }) {
    return LocalMediaProxyServer._(
      allowLocalUpstreamForTesting: allowLocalUpstreamForTesting,
      dnsLookup: dnsLookup,
      isExplicitProxyActive: isExplicitProxyActive,
    );
  }

  String _generateToken() {
    final bytes = List<int>.generate(16, (_) => _rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  void _pruneSessions() {
    final now = DateTime.now();
    final expired = <String>[];
    _sessions.forEach((k, s) {
      if (s.revoked || now.difference(s.createdAt) >= sessionTtl) {
        expired.add(k);
      }
    });
    for (final k in expired) {
      _sessions.remove(k)?.revoke();
    }
    while (_sessions.length >= maxSessions) {
      final oldest = _sessions.keys.first;
      _sessions.remove(oldest)?.revoke();
    }
  }

  Future<HttpServer> _ensureStarted() async {
    final existing = _server;
    if (existing != null) return existing;
    final pending = _startFuture;
    if (pending != null) {
      await pending;
      final after = _server;
      if (after != null) return after;
    }
    final future = () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.autoCompress = false;
      _server = server;
      server.listen(
        (req) => unawaited(_handleRequest(req)),
        onError: (_) {},
      );
    }();
    _startFuture = future;
    try {
      await future;
    } finally {
      if (_server == null && identical(_startFuture, future)) {
        _startFuture = null;
      }
    }
    final started = _server;
    if (started == null) {
      throw const PluginException(PluginErrorCode.internal, '本地媒体代理已关闭');
    }
    return started;
  }

  String get _proxyOrigin {
    final s = _server;
    if (s == null) return '';
    return 'http://127.0.0.1:${s.port}';
  }

  Future<void> _validateTargetUrl(Uri uri) async {
    if (_allowLocalUpstreamForTesting) {
      final scheme = uri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') {
        throw PluginException(PluginErrorCode.config, '无效媒体协议: $scheme');
      }
      return;
    }
    PluginUrlGuard.validateUrl(uri, allowHttp: false);
    if (_isExplicitProxyActive()) {
      if (AppProxyManager.instance.isLanHost(uri.host)) {
        throw PluginException(PluginErrorCode.config, '禁止访问本机或局域网服务地址: ${uri.host}');
      }
      return;
    }
    final addrs = await _dnsLookup(uri.host);
    PluginUrlGuard.validateResolvedAddresses(
      uri.host,
      addrs,
      isExplicitProxyActive: false,
    );
  }

  Future<({String token, Uri proxyUri})> registerSession({
    required String pluginKey,
    required String targetUrl,
    Map<String, String> headers = const {},
    List<String> allowedDomains = const [],
    PluginHostBridge? bridge,
    PluginHlsEnvelope? hlsEnvelope,
  }) async {
    final uri = Uri.tryParse(targetUrl.trim());
    if (uri == null) {
      throw const PluginException(PluginErrorCode.config, '无效视频地址');
    }
    await _validateTargetUrl(uri);

    final server = await _ensureStarted();
    _pruneSessions();
    final client = HttpClient();
    client.autoUncompress = false;
    client.connectionTimeout = const Duration(seconds: 20);
    client.idleTimeout = const Duration(seconds: 45);
    client.maxConnectionsPerHost = 6;
    if (!_allowLocalUpstreamForTesting) {
      AppProxyManager.instance.attachClient(client, bypassLanHost: false);
    }

    final token = _generateToken();
    _sessions[token] = _ProxySession(
      token: token,
      pluginKey: pluginKey,
      targetUrl: uri.toString(),
      targetUri: uri,
      headers: Map<String, String>.from(headers),
      allowedDomains: allowedDomains.map((d) => d.trim().toLowerCase()).toList(growable: false),
      client: client,
      bridge: bridge,
      hlsEnvelope: hlsEnvelope,
    );

    final isHls = hlsEnvelope != null || uri.path.toLowerCase().contains('.m3u8');
    final suffix = isHls ? 'stream.m3u8' : 'stream';
    final proxyUri = Uri.parse('http://127.0.0.1:${server.port}/s/$token/$suffix');
    return (token: token, proxyUri: proxyUri);
  }

  void revokeSession(String? token) {
    if (token == null || token.isEmpty) return;
    final session = _sessions.remove(token);
    session?.revoke();
  }

  void revokeAll() {
    for (final s in _sessions.values) {
      s.revoke();
    }
    _sessions.clear();
  }

  Future<void> close() async {
    revokeAll();
    final s = _server;
    _server = null;
    _startFuture = null;
    if (s != null) {
      await s.close(force: true);
    }
  }

  static bool _isHlsPlaylist({
    required Uri uri,
    required String contentType,
    String? bodyPreview,
  }) {
    final ct = contentType.toLowerCase();
    if (ct.contains('mpegurl')) return true;
    if (uri.path.toLowerCase().contains('.m3u8')) return true;
    if (bodyPreview != null && bodyPreview.trimLeft().startsWith('#EXTM3U')) return true;
    return false;
  }

  static String _buildSegProxyUrl(String proxyOrigin, String token, Uri resolved) {
    final encoded = base64UrlEncode(utf8.encode(resolved.toString()));
    return '$proxyOrigin/s/$token/seg?u=$encoded';
  }

  static String _buildKeyProxyUrl(String proxyOrigin, String token, String keyUri) {
    final encoded = base64UrlEncode(utf8.encode(keyUri));
    return '$proxyOrigin/s/$token/key?k=$encoded';
  }

  static final RegExp _uriAttrRegex = RegExp(
    r'URI="([^"]+)"',
    caseSensitive: false,
  );
  static final RegExp _keyTagRegex = RegExp(
    r'^#EXT-X-(?:SESSION-)?KEY\b',
    caseSensitive: false,
  );
  static final RegExp _tagWithUriRegex = RegExp(
    r'^#(?:EXT-X-KEY|EXT-X-SESSION-KEY|EXT-X-MAP|EXT-X-MEDIA|EXT-X-I-FRAME-STREAM-INF|EXT-X-PART|EXT-X-PRELOAD-HINT|EXT-X-RENDITION-REPORT|EXT-X-SESSION-DATA)\b',
    caseSensitive: false,
  );

  /// Rewrites every media segment, nested playlist, and `URI="..."` attribute
  /// inside an HLS `.m3u8` playlist to route back through this loopback proxy.
  static String rewriteHlsPlaylist(
    String content,
    Uri baseUri,
    String proxyOrigin,
    String token, {
    Set<String> inlineKeyUris = const {},
  }) {
    final lines = content.split(RegExp(r'\r?\n'));
    final out = StringBuffer();
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        out.writeln();
        continue;
      }
      if (trimmed.startsWith('#')) {
        if (_tagWithUriRegex.hasMatch(trimmed)) {
          final isKeyTag = _keyTagRegex.hasMatch(trimmed);
          final rewritten = line.replaceAllMapped(_uriAttrRegex, (match) {
            final rawUri = match.group(1) ?? '';
            if (rawUri.isEmpty) return match.group(0)!;
            if (isKeyTag && inlineKeyUris.contains(rawUri)) {
              return 'URI="${_buildKeyProxyUrl(proxyOrigin, token, rawUri)}"';
            }
            try {
              final resolved = baseUri.resolve(rawUri);
              final resolvedStr = resolved.toString();
              if (isKeyTag && inlineKeyUris.contains(resolvedStr)) {
                return 'URI="${_buildKeyProxyUrl(proxyOrigin, token, resolvedStr)}"';
              }
              final proxied = _buildSegProxyUrl(proxyOrigin, token, resolved);
              return 'URI="$proxied"';
            } catch (_) {
              return match.group(0)!;
            }
          });
          out.writeln(rewritten);
        } else {
          out.writeln(line);
        }
        continue;
      }
      try {
        final resolved = baseUri.resolve(trimmed);
        out.writeln(_buildSegProxyUrl(proxyOrigin, token, resolved));
      } catch (_) {
        out.writeln(line);
      }
    }
    return out.toString();
  }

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

  Future<void> _sendForbidden(HttpResponse res) async {
    res.statusCode = HttpStatus.forbidden;
    res.write('Forbidden');
    await res.close();
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      await _handleRequestInner(req);
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _handleRequestInner(HttpRequest req) async {
    final remote = req.connectionInfo?.remoteAddress;
    if (remote != null && !remote.isLoopback) {
      await _sendForbidden(req.response);
      return;
    }

    final segs = req.uri.pathSegments;
    if (segs.length < 3 || segs[0] != 's') {
      await _sendForbidden(req.response);
      return;
    }

    final token = segs[1];
    final session = _sessions[token];
    if (session == null || session.revoked) {
      await _sendForbidden(req.response);
      return;
    }

    final action = segs[2];
    if (action == 'key') {
      final encoded = req.uri.queryParameters['k'] ?? '';
      if (encoded.isEmpty) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final String keyUri;
      try {
        keyUri = utf8.decode(base64Url.decode(base64Url.normalize(encoded)));
      } catch (_) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final keyB64 = session.hlsEnvelope?.keys[keyUri];
      if (keyB64 == null || keyB64.trim().isEmpty) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final Uint8List keyBytes;
      try {
        keyBytes = base64Decode(base64.normalize(keyB64.trim()));
      } catch (_) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      if (keyBytes.isEmpty) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
      req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      req.response.headers.set(HttpHeaders.contentLengthHeader, keyBytes.length);
      if (req.method != 'HEAD') {
        req.response.add(keyBytes);
      }
      await req.response.close();
      return;
    }

    String targetUrl;
    if (action == 'stream' || action == 'stream.m3u8') {
      final envelope = session.hlsEnvelope;
      if (envelope != null) {
        final rewritten = rewriteHlsPlaylist(
          envelope.manifest,
          session.targetUri,
          _proxyOrigin,
          token,
          inlineKeyUris: envelope.keys.keys.toSet(),
        );
        final outBytes = utf8.encode(rewritten);
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/vnd.apple.mpegurl; charset=utf-8',
        );
        req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        req.response.headers.set(HttpHeaders.contentLengthHeader, outBytes.length);
        if (req.method != 'HEAD') {
          req.response.add(outBytes);
        }
        await req.response.close();
        return;
      }
      targetUrl = session.targetUrl;
    } else if (action == 'seg') {
      final encoded = req.uri.queryParameters['u'] ?? '';
      if (encoded.isEmpty) {
        req.response.statusCode = HttpStatus.badRequest;
        await req.response.close();
        return;
      }
      try {
        targetUrl = utf8.decode(base64Url.decode(base64Url.normalize(encoded)));
      } catch (_) {
        req.response.statusCode = HttpStatus.badRequest;
        await req.response.close();
        return;
      }
    } else {
      await _sendForbidden(req.response);
      return;
    }

    final initialUri = Uri.tryParse(targetUrl);
    if (initialUri == null) {
      req.response.statusCode = HttpStatus.badRequest;
      await req.response.close();
      return;
    }

    final client = session.client;
    var responseHeadersSent = false;
    try {
      var currentUri = initialUri;
      // Never forward session Authorization/Cookie to a third-party origin on /seg?u=.
      Map<String, String> initialHeaders() =>
          action == 'seg' && !PluginUrlGuard.isSameOrigin(session.targetUri, initialUri)
              ? _stripSensitiveHeaders(session.headers)
              : Map<String, String>.from(session.headers);

      HttpClientResponse? upstreamResp;
      for (var attempt = 0; attempt < 2; attempt++) {
        currentUri = initialUri;
        var currentHeaders = initialHeaders();
        try {
          var redirectFailed = false;
          for (var hop = 0; hop <= 5; hop++) {
            if (session.revoked) {
              responseHeadersSent = true;
              await _sendForbidden(req.response);
              return;
            }
            await _validateTargetUrl(currentUri);

            final upReq = await client.openUrl(req.method == 'HEAD' ? 'HEAD' : 'GET', currentUri);
            upReq.followRedirects = false;

            currentHeaders.forEach((k, v) {
              final lk = k.toLowerCase();
              if (lk == 'host' || lk == 'content-length' || lk == 'accept-encoding') return;
              upReq.headers.set(k, v);
            });
            // Disable upstream gzip so Content-Length / Content-Range match raw passthrough bytes.
            upReq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');

            final requestLooksHls = action == 'stream.m3u8' ||
                currentUri.path.toLowerCase().contains('.m3u8');
            if (!requestLooksHls) {
              // Forward Range / If-Range headers from media_kit for smooth seeking on media files.
              final range = req.headers.value(HttpHeaders.rangeHeader);
              if (range != null && range.isNotEmpty) {
                upReq.headers.set(HttpHeaders.rangeHeader, range);
              }
              final ifRange = req.headers.value(HttpHeaders.ifRangeHeader);
              if (ifRange != null && ifRange.isNotEmpty) {
                upReq.headers.set(HttpHeaders.ifRangeHeader, ifRange);
              }
            }

            // Inject plugin cookies & WebView UA override strictly when matching declared domains.
            final bridge = session.bridge;
            if (bridge != null &&
                session.allowedDomains.isNotEmpty &&
                PluginUrlGuard.matchesDomain(currentUri.host, session.allowedDomains)) {
              final hasUa = currentHeaders.keys.any((k) => k.toLowerCase() == 'user-agent');
              if (!hasUa) {
                final ua = await bridge.getUserAgentOverride();
                if (ua != null && ua.isNotEmpty) {
                  upReq.headers.set(HttpHeaders.userAgentHeader, ua);
                }
              }
              final hasCookie = currentHeaders.keys.any((k) => k.toLowerCase() == 'cookie');
              if (!hasCookie) {
                final cookieHeader = await bridge.handleCookieOp('get', {'url': currentUri.toString()});
                if (cookieHeader is String && cookieHeader.isNotEmpty) {
                  upReq.headers.set(HttpHeaders.cookieHeader, cookieHeader);
                }
              }
            }

            final resp = await upReq.close();
            final status = resp.statusCode;
            if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
              final loc = resp.headers.value(HttpHeaders.locationHeader);
              await resp.drain<void>();
              if (loc == null || loc.isEmpty || hop == 5) {
                responseHeadersSent = true;
                req.response.statusCode = HttpStatus.badGateway;
                await req.response.close();
                redirectFailed = true;
                break;
              }
              final nextUri = currentUri.resolve(loc);
              if (!PluginUrlGuard.isSameOrigin(currentUri, nextUri)) {
                currentHeaders = _stripSensitiveHeaders(currentHeaders);
              }
              currentUri = nextUri;
              continue;
            }
            upstreamResp = resp;
            break;
          }
          if (redirectFailed) return;
          break;
        } catch (e) {
          final isTransient = e is IOException || e is TimeoutException;
          if (attempt == 0 && !session.revoked && isTransient) {
            continue;
          }
          rethrow;
        }
      }

      if (upstreamResp == null || session.revoked) {
        if (upstreamResp != null) await upstreamResp.drain<void>();
        responseHeadersSent = true;
        await _sendForbidden(req.response);
        return;
      }

      final ct = (upstreamResp.headers.value(HttpHeaders.contentTypeHeader) ?? '').toLowerCase();
      final isExplicitHls = _isHlsPlaylist(uri: currentUri, contentType: ct);
      final isAmbiguousText = !isExplicitHls &&
          action == 'stream' &&
          upstreamResp.statusCode == HttpStatus.ok &&
          (ct.isEmpty || ct.contains('text/plain') || ct.contains('application/octet-stream')) &&
          upstreamResp.contentLength > 0 &&
          upstreamResp.contentLength <= 2 * 1024 * 1024;

      if ((isExplicitHls || isAmbiguousText) &&
          req.method != 'HEAD' &&
          upstreamResp.statusCode == HttpStatus.ok) {
        final builder = BytesBuilder(copy: false);
        var tooLarge = false;
        await for (final chunk in upstreamResp) {
          if (builder.length + chunk.length > maxPlaylistBytes) {
            tooLarge = true;
            break;
          }
          builder.add(chunk);
        }
        if (tooLarge) {
          responseHeadersSent = true;
          req.response.statusCode = HttpStatus.badGateway;
          await req.response.close();
          return;
        }
        final bytes = builder.takeBytes();
        final rawText = utf8.decode(bytes, allowMalformed: true);
        if (_isHlsPlaylist(uri: currentUri, contentType: ct, bodyPreview: rawText)) {
          final rewritten = rewriteHlsPlaylist(
            rawText,
            currentUri,
            _proxyOrigin,
            token,
            inlineKeyUris: session.hlsEnvelope?.keys.keys.toSet() ?? const {},
          );
          final outBytes = utf8.encode(rewritten);
          responseHeadersSent = true;
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl; charset=utf-8');
          req.response.headers.set(HttpHeaders.contentLengthHeader, outBytes.length);
          req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
          req.response.add(outBytes);
          await req.response.close();
          return;
        }
        // Not actually an HLS playlist; return the buffered bytes as-is.
        responseHeadersSent = true;
        req.response.statusCode = upstreamResp.statusCode;
        final origCt = upstreamResp.headers.value(HttpHeaders.contentTypeHeader);
        if (origCt != null && origCt.isNotEmpty) {
          req.response.headers.set(HttpHeaders.contentTypeHeader, origCt);
        }
        req.response.headers.set(HttpHeaders.contentLengthHeader, bytes.length);
        req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        req.response.add(bytes);
        await req.response.close();
        return;
      }

      // Direct stream passthrough for MP4, .ts, .m4s, and encryption keys.
      responseHeadersSent = true;
      req.response.statusCode = upstreamResp.statusCode;
      for (final h in const [
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentLengthHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
      ]) {
        final v = upstreamResp.headers.value(h);
        if (v != null && v.isNotEmpty) {
          req.response.headers.set(h, v);
        }
      }
      req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      if (req.method != 'HEAD') {
        await upstreamResp.pipe(req.response);
      } else {
        await upstreamResp.drain<void>();
        await req.response.close();
      }
    } catch (_) {
      if (!responseHeadersSent) {
        try {
          req.response.statusCode = session.revoked ? HttpStatus.forbidden : HttpStatus.badGateway;
        } catch (_) {}
      }
      try {
        await req.response.close();
      } catch (_) {}
    }
  }
}
