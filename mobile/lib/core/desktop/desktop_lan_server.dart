import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../data/models/comic_models.dart';
import '../../plugins/storage/plugin_lan_sync.dart';
import '../network/app_updater.dart';

/// Immutable snapshot of the built-in PC LAN sync & shared-library server.
class DesktopLanHostStatus {
  final bool running;
  final bool starting;
  final int port;
  final List<String> lanUrls;
  final String pairingUri;
  final bool pinEnabled;
  final String activeToken;
  final String? error;
  final int? lastSyncAtMs;
  final String? lastClientIp;

  const DesktopLanHostStatus({
    this.running = false,
    this.starting = false,
    this.port = 8800,
    this.lanUrls = const [],
    this.pairingUri = '',
    this.pinEnabled = false,
    this.activeToken = '',
    this.error,
    this.lastSyncAtMs,
    this.lastClientIp,
  });

  DesktopLanHostStatus copyWith({
    bool? running,
    bool? starting,
    int? port,
    List<String>? lanUrls,
    String? pairingUri,
    bool? pinEnabled,
    String? activeToken,
    String? error,
    bool clearError = false,
    int? lastSyncAtMs,
    String? lastClientIp,
    bool clearLastSync = false,
  }) =>
      DesktopLanHostStatus(
        running: running ?? this.running,
        starting: starting ?? this.starting,
        port: port ?? this.port,
        lanUrls: lanUrls ?? this.lanUrls,
        pairingUri: pairingUri ?? this.pairingUri,
        pinEnabled: pinEnabled ?? this.pinEnabled,
        activeToken: activeToken ?? this.activeToken,
        error: clearError ? null : (error ?? this.error),
        lastSyncAtMs: clearLastSync ? null : (lastSyncAtMs ?? this.lastSyncAtMs),
        lastClientIp: clearLastSync ? null : (lastClientIp ?? this.lastClientIp),
      );
}

const List<String> _kVirtualInterfaceKeywords = [
  'vethernet',
  'wsl',
  'hyper-v',
  'docker',
  'vmware',
  'virtualbox',
  'vbox',
  'clash',
  'mihomo',
  'sing-box',
  'utun',
  'tun',
  'tap',
  'meta',
  'tailscale',
  'zerotier',
  'loopback',
  'npcap',
  'bluetooth',
  'hamachi',
];

const List<String> _kPhysicalInterfaceKeywords = [
  'wi-fi',
  'wlan',
  'ethernet',
  '以太网',
  'en0',
  'eth0',
];

/// Pure helper that filters, scores, deduplicates, and sorts LAN IPv4 URLs.
List<String> selectLanIpv4Urls(
  List<({String name, String address})> interfaces,
  int port,
) {
  final bestScoreByIp = <String, int>{};

  for (final entry in interfaces) {
    final ip = entry.address.trim();
    final parts = ip.split('.');
    if (parts.length != 4) continue;
    final octets = parts.map(int.tryParse).toList(growable: false);
    if (octets.any((o) => o == null || o < 0 || o > 255)) continue;
    final a = octets[0]!;
    final b = octets[1]!;

    // Exclude loopback, link-local, unspecified, and Clash/TUN fake-IP ranges.
    if (a == 0 || a == 127) continue;
    if (a == 169 && b == 254) continue;
    if (a == 198 && (b == 18 || b == 19)) continue;

    final lowerName = entry.name.toLowerCase();
    var score = 0;

    if (a == 192 && b == 168) {
      score += 100;
    } else if (a == 10) {
      score += 80;
    } else if (a == 172 && b >= 16 && b <= 31) {
      score += 70;
    } else {
      score += 30;
    }

    if (_kPhysicalInterfaceKeywords.any(lowerName.contains)) {
      score += 20;
    }
    if (_kVirtualInterfaceKeywords.any(lowerName.contains)) {
      score -= 60;
    }

    final prev = bestScoreByIp[ip];
    if (prev == null || score > prev) {
      bestScoreByIp[ip] = score;
    }
  }

  final sorted = bestScoreByIp.entries.toList()
    ..sort((x, y) {
      final cmp = y.value.compareTo(x.value);
      if (cmp != 0) return cmp;
      return x.key.compareTo(y.key);
    });

  return sorted.map((e) => 'http://${e.key}:$port').toList(growable: false);
}

/// Discovers LAN IPv4 addresses from the host machine's active network interfaces.
Future<List<String>> discoverLanIpv4Urls(int port) async {
  try {
    final ifaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    final entries = <({String name, String address})>[
      for (final iface in ifaces)
        for (final addr in iface.addresses)
          (name: iface.name, address: addr.address),
    ];
    return selectLanIpv4Urls(entries, port);
  } catch (_) {
    return const [];
  }
}

/// Builds a `jmlis://connect?...` pairing URI compatible with `parsePairingPayload`.
String buildDesktopPairingUri({
  required List<String> lanUrls,
  required int port,
  String token = '',
}) {
  final primary = lanUrls.isNotEmpty ? lanUrls.first : 'http://127.0.0.1:$port';
  final parts = <String>['url=${Uri.encodeQueryComponent(primary)}'];
  final cleanToken = token.trim();
  if (cleanToken.isNotEmpty) {
    parts.add('token=${Uri.encodeQueryComponent(cleanToken)}');
  }
  final alts = lanUrls.skip(1).take(4);
  for (final alt in alts) {
    if (alt.trim().isNotEmpty && alt.trim() != primary) {
      parts.add('alt=${Uri.encodeQueryComponent(alt.trim())}');
    }
  }
  return 'jmlis://connect?${parts.join('&')}';
}

/// Derives a deterministic SHA-256 bearer token from PIN and per-install salt.
String deriveDesktopLanToken({required String pin, required String salt}) {
  final cleanPin = pin.trim();
  if (cleanPin.isEmpty) return '';
  return sha256.convert(utf8.encode('jmlis_desktop_lan_v1|$salt|$cleanPin')).toString();
}

/// Generates a random hex salt for deriving PIN tokens.
String generateDesktopLanSalt() {
  final rng = math.Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

class _PinRateLimiter {
  static const int maxAttempts = 5;
  static const Duration window = Duration(seconds: 60);

  final Map<String, List<DateTime>> _failures = {};

  bool isLocked(String ip, {DateTime? now}) {
    final ts = now ?? DateTime.now();
    final list = _failures[ip];
    if (list == null || list.isEmpty) return false;
    final cutoff = ts.subtract(window);
    list.removeWhere((t) => t.isBefore(cutoff));
    if (list.isEmpty) {
      _failures.remove(ip);
      return false;
    }
    return list.length >= maxAttempts;
  }

  void recordFailure(String ip, {DateTime? now}) {
    final ts = now ?? DateTime.now();
    final cutoff = ts.subtract(window);
    final list = _failures.putIfAbsent(ip, () => <DateTime>[]);
    list.removeWhere((t) => t.isBefore(cutoff));
    list.add(ts);
  }

  void clear(String ip) {
    _failures.remove(ip);
  }
}

/// Delegate implemented by `HybridController` (and test doubles) to back sync & library routes.
abstract class DesktopLanSyncDelegate {
  // History
  Future<List<HistoryRecord>> handleLanMergeHistory(List<HistoryRecord> incoming);
  Future<void> handleLanDeleteHistoryItem(String albumId);
  Future<void> handleLanClearHistory();

  // Bookmarks
  Future<List<BookmarkRecord>> handleLanMergeBookmarks(List<BookmarkRecord> incoming);
  Future<void> handleLanDeleteBookmark(String bookmarkId);

  // Tracked comics
  Future<List<TrackedComicRecord>> handleLanListTracked();
  Future<List<TrackedComicRecord>> handleLanMergeTracked(List<TrackedComicRecord> incoming);
  Future<TrackedComicRecord> handleLanUpsertTracked(TrackedComicRecord item);
  Future<void> handleLanUntrackComic(String albumId);
  Future<TrackedComicRecord> handleLanAckTracked(
    String albumId, {
    int? knownChapterCount,
    String? latestPhotoId,
  });

  // Preferences
  Future<SyncPreferencesResult> handleLanGetPreferences();
  Future<SyncPreferencesResult> handleLanUpdatePreferences({
    List<String>? blockedTags,
    int? blockedTagsUpdatedAt,
    List<String>? localFavoriteTags,
    int? localFavoriteTagsUpdatedAt,
    bool merge = false,
  });

  // Local shelves
  Future<List<LocalShelfModel>> handleLanListShelves();
  Future<LocalShelfModel> handleLanSaveShelf(String name, {String? shelfId});
  Future<void> handleLanDeleteShelf(String shelfId);
  Future<List<String>> handleLanListAlbumShelves(String albumId);
  Future<List<LocalShelfItemModel>> handleLanListShelfItems(String shelfId);
  Future<void> handleLanAddShelfItem(String shelfId, LocalShelfItemModel item);
  Future<void> handleLanRemoveShelfItem(String shelfId, String albumId);
  Future<List<({LocalShelfModel shelf, List<LocalShelfItemModel> items})>> handleLanMergeShelves({
    required List<LocalShelfModel> shelves,
    required List<LocalShelfItemModel> items,
  });
  Future<List<({LocalShelfModel shelf, List<LocalShelfItemModel> items})>> handleLanGetShelvesSnapshot();

  // Shared offline library
  Future<List<LocalLibraryItem>> handleLanListLibrary({bool rescan = false});
  Future<List<ComicEpisode>?> handleLanGetLibraryAlbum(String albumId);
  Future<List<({int index, String fileName})>?> handleLanGetLibraryChapterPages(
    String albumId,
    String chapterId,
  );
  Future<File?> handleLanGetLibraryCoverFile(String albumId);
  Future<File?> handleLanGetLibraryPageFile(String albumId, String chapterId, int pageIndex);
}

class _BodyTooLargeException implements Exception {
  const _BodyTooLargeException();
}

/// Pure-Dart embedded HTTP server providing `desktop_sync` mode (sync + shared offline library).
class DesktopLanServer {
  static const int maxRequestBodyBytes = 10 * 1024 * 1024; // 10 MB

  final DesktopLanSyncDelegate delegate;
  final DesktopLanPluginSyncDelegate? pluginSyncDelegate;
  final void Function(String clientIp, int timestampMs)? onClientActivity;
  final _PinRateLimiter _rateLimiter = _PinRateLimiter();

  HttpServer? _server;
  String _pin = '';
  String _activeToken = '';
  DesktopLanHostStatus _status = const DesktopLanHostStatus();

  DesktopLanServer({
    required this.delegate,
    this.pluginSyncDelegate,
    this.onClientActivity,
  });

  DesktopLanHostStatus get status => _status;
  bool get isRunning => _server != null;
  int get boundPort => _server?.port ?? _status.port;

  Future<DesktopLanHostStatus> start({
    required int port,
    String pin = '',
    String salt = '',
    InternetAddress? bindAddress,
  }) async {
    await stop();
    final safePort = port == 0 ? 0 : port.clamp(1024, 65535);
    final cleanPin = pin.trim();
    final resolvedSalt = salt.isNotEmpty ? salt : generateDesktopLanSalt();
    final token = deriveDesktopLanToken(pin: cleanPin, salt: resolvedSalt);

    _status = DesktopLanHostStatus(
      running: false,
      starting: true,
      port: safePort,
      pinEnabled: cleanPin.isNotEmpty,
      activeToken: token,
    );

    try {
      final server = await HttpServer.bind(
        bindAddress ?? InternetAddress.anyIPv4,
        safePort,
        shared: false,
      );
      _server = server;
      _pin = cleanPin;
      _activeToken = token;
      _rateLimiter._failures.clear();

      final actualPort = server.port;
      final lanUrls = bindAddress != null && bindAddress.isLoopback
          ? <String>['http://${bindAddress.address}:$actualPort']
          : await discoverLanIpv4Urls(actualPort);
      final pairingUri = buildDesktopPairingUri(
        lanUrls: lanUrls,
        port: actualPort,
        token: token,
      );

      _status = DesktopLanHostStatus(
        running: true,
        starting: false,
        port: actualPort,
        lanUrls: lanUrls,
        pairingUri: pairingUri,
        pinEnabled: cleanPin.isNotEmpty,
        activeToken: token,
      );

      unawaited(_listen(server));
      return _status;
    } on SocketException catch (e) {
      final isBusy = e.osError?.errorCode == 10048 ||
          e.osError?.errorCode == 48 ||
          e.osError?.errorCode == 98 ||
          e.message.toLowerCase().contains('address already in use') ||
          e.message.toLowerCase().contains('only one usage');
      _status = DesktopLanHostStatus(
        running: false,
        starting: false,
        port: safePort,
        pinEnabled: cleanPin.isNotEmpty,
        error: isBusy ? '端口 $safePort 已被占用，请更换端口后重试' : '启动局域网服务失败：${e.message}',
      );
      return _status;
    } catch (e) {
      _status = DesktopLanHostStatus(
        running: false,
        starting: false,
        port: safePort,
        pinEnabled: cleanPin.isNotEmpty,
        error: '启动局域网服务失败：$e',
      );
      return _status;
    }
  }

  Future<DesktopLanHostStatus> stop() async {
    final existing = _server;
    _server = null;
    if (existing != null) {
      try {
        await existing.close(force: true);
      } catch (_) {}
    }
    _pin = '';
    _activeToken = '';
    _status = DesktopLanHostStatus(
      running: false,
      starting: false,
      port: _status.port,
      pinEnabled: false,
      activeToken: '',
    );
    return _status;
  }

  Future<DesktopLanHostStatus> refreshNetworkInfo() async {
    final server = _server;
    if (server == null) return _status;
    final actualPort = server.port;
    final lanUrls = server.address.isLoopback
        ? <String>['http://${server.address.address}:$actualPort']
        : await discoverLanIpv4Urls(actualPort);
    final pairingUri = buildDesktopPairingUri(
      lanUrls: lanUrls,
      port: actualPort,
      token: _activeToken,
    );
    _status = _status.copyWith(
      port: actualPort,
      lanUrls: lanUrls,
      pairingUri: pairingUri,
    );
    return _status;
  }

  Future<void> _listen(HttpServer server) async {
    try {
      await for (final req in server) {
        unawaited(_handleRequest(req));
      }
    } catch (_) {
      // Closed via stop()
    }
  }

  void _applyCors(HttpResponse res) {
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Access-Control-Allow-Methods', 'GET, POST, PUT, DELETE, OPTIONS');
    res.headers.set('Access-Control-Allow-Headers', 'Content-Type, X-Panel-Token');
  }

  Future<void> _sendJson(
    HttpResponse res,
    int statusCode,
    Map<String, dynamic> body,
  ) async {
    res.statusCode = statusCode;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }

  Future<void> _sendOk(HttpResponse res, dynamic data) => _sendJson(
        res,
        HttpStatus.ok,
        {'code': 0, 'data': data},
      );

  Future<void> _sendError(HttpResponse res, int statusCode, String message) => _sendJson(
        res,
        statusCode,
        {'code': statusCode, 'detail': message, 'message': message},
      );

  bool _isAuthorized(HttpRequest req) {
    if (_pin.isEmpty || _activeToken.isEmpty) return true;
    final headerToken = (req.headers.value('x-panel-token') ?? '').trim();
    if (headerToken.isNotEmpty && _constantTimeEquals(headerToken, _activeToken)) {
      return true;
    }
    final queryToken = (req.uri.queryParameters['token'] ?? '').trim();
    if (queryToken.isNotEmpty && _constantTimeEquals(queryToken, _activeToken)) {
      return true;
    }
    return false;
  }

  bool _constantTimeEquals(String a, String b) {
    final ab = utf8.encode(a);
    final bb = utf8.encode(b);
    if (ab.length != bb.length) return false;
    var diff = 0;
    for (var i = 0; i < ab.length; i++) {
      diff |= ab[i] ^ bb[i];
    }
    return diff == 0;
  }

  Future<Map<String, dynamic>> _readJsonMap(HttpRequest req) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in req) {
      if (builder.length + chunk.length > maxRequestBodyBytes) {
        throw const _BodyTooLargeException();
      }
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) return const {};
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
    return const {};
  }

  String _contentTypeForPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.avif')) return 'image/avif';
    if (lower.endsWith('.bmp')) return 'image/bmp';
    return 'image/jpeg';
  }

  Future<void> _sendFile(HttpResponse res, File file) async {
    if (!await file.exists()) {
      await _sendError(res, HttpStatus.notFound, '文件不存在');
      return;
    }
    res.statusCode = HttpStatus.ok;
    res.headers.set('Content-Type', _contentTypeForPath(file.path));
    res.headers.set('Cache-Control', 'private, max-age=3600');
    final len = await file.length();
    res.contentLength = len;
    await file.openRead().pipe(res);
  }

  bool _isSafeSegment(String value) {
    if (value.isEmpty) return false;
    if (value.contains('..') || value.contains('/') || value.contains('\\')) {
      return false;
    }
    return true;
  }

  void _recordClientActivity(HttpRequest req) {
    final ip = req.connectionInfo?.remoteAddress.address ?? '';
    final now = DateTime.now().millisecondsSinceEpoch;
    _status = _status.copyWith(lastSyncAtMs: now, lastClientIp: ip);
    onClientActivity?.call(ip, now);
  }

  Map<String, dynamic> _shelfSnapshotJson(
    LocalShelfModel shelf,
    List<LocalShelfItemModel> items,
  ) =>
      {
        ...shelf.toJson(),
        'item_count': items.length,
        'items': items.map((e) => e.toJson()).toList(),
      };

  Map<String, dynamic> _prefsJson(SyncPreferencesResult p) => {
        'blocked_tags': p.blockedTags,
        'blocked_tags_updated_at': p.blockedTagsUpdatedAt,
        'updated_at': p.blockedTagsUpdatedAt,
        'local_favorite_tags': p.localFavoriteTags,
        'local_favorite_tags_updated_at': p.localFavoriteTagsUpdatedAt,
      };

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    _applyCors(res);

    if (req.method == 'OPTIONS') {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }

    try {
      final method = req.method.toUpperCase();
      final rawSegments = req.uri.pathSegments.where((s) => s.isNotEmpty).toList();
      final segs = rawSegments.map(Uri.decodeComponent).toList(growable: false);

      // Must start with /api/v2/
      if (segs.length < 3 || segs[0] != 'api' || segs[1] != 'v2') {
        await _sendError(res, HttpStatus.notFound, 'Not Found');
        return;
      }

      // Public endpoints
      if (segs.length == 4 && segs[2] == 'system' && segs[3] == 'health' && method == 'GET') {
        await _sendOk(res, {
          'status': 'ok',
          'version': kAppVersion,
          'pin_enabled': _pin.isNotEmpty,
          'server_kind': 'desktop_sync',
          'capabilities': const ['sync', 'library'],
        });
        return;
      }

      if (segs.length == 4 && segs[2] == 'system' && segs[3] == 'unlock' && method == 'POST') {
        final ip = req.connectionInfo?.remoteAddress.address ?? 'unknown';
        if (_rateLimiter.isLocked(ip)) {
          await _sendError(res, HttpStatus.tooManyRequests, 'PIN 尝试次数过多，请 1 分钟后再试');
          return;
        }
        final body = await _readJsonMap(req);
        final inputPin = '${body['pin'] ?? ''}'.trim();
        if (_pin.isEmpty) {
          _rateLimiter.clear(ip);
          await _sendOk(res, {'token': ''});
          return;
        }
        if (_constantTimeEquals(inputPin, _pin)) {
          _rateLimiter.clear(ip);
          _recordClientActivity(req);
          await _sendOk(res, {'token': _activeToken});
          return;
        }
        _rateLimiter.recordFailure(ip);
        await _sendError(res, HttpStatus.unauthorized, 'PIN 码不正确');
        return;
      }

      // Auth gate for all remaining endpoints
      if (!_isAuthorized(req)) {
        await _sendError(res, HttpStatus.unauthorized, '需要有效的 PIN Token');
        return;
      }

      // /api/v2/system/*
      if (segs[2] == 'system') {
        if (segs.length == 4 && segs[3] == 'settings' && method == 'GET') {
          await _sendOk(res, {
            'pin_enabled': _pin.isNotEmpty,
            'server_kind': 'desktop_sync',
          });
          return;
        }
        if (segs.length == 4 && segs[3] == 'network-info' && method == 'GET') {
          final current = await refreshNetworkInfo();
          await _sendOk(res, {
            'port': current.port,
            'urls': current.lanUrls,
            'pin_enabled': current.pinEnabled,
            'pairing_uri': current.pairingUri,
          });
          return;
        }
        await _sendError(res, HttpStatus.notFound, 'Not Found');
        return;
      }

      // /api/v2/sync/*
      if (segs[2] == 'sync') {
        await _handleSyncRoute(req, res, method, segs.sublist(3));
        return;
      }

      // /api/v2/library/*
      if (segs[2] == 'library') {
        await _handleLibraryRoute(req, res, method, segs.sublist(3));
        return;
      }

      // /api/v2/media/cover/:albumId (best-effort fallback for shared library covers)
      if (segs.length == 5 &&
          segs[2] == 'media' &&
          segs[3] == 'cover' &&
          method == 'GET') {
        final albumId = segs[4];
        if (!_isSafeSegment(albumId)) {
          await _sendError(res, HttpStatus.badRequest, '无效的作品 ID');
          return;
        }
        final file = await delegate.handleLanGetLibraryCoverFile(albumId);
        if (file == null) {
          await _sendError(res, HttpStatus.notFound, '封面不存在');
          return;
        }
        await _sendFile(res, file);
        return;
      }

      await _sendError(res, HttpStatus.notFound, 'Not Found');
    } on _BodyTooLargeException {
      await _sendError(res, HttpStatus.requestEntityTooLarge, '请求体过大（上限 10MB）');
    } on FormatException catch (e) {
      await _sendError(res, HttpStatus.badRequest, 'JSON 格式无效：${e.message}');
    } catch (e) {
      try {
        await _sendError(res, HttpStatus.internalServerError, '服务端内部错误：$e');
      } catch (_) {}
    }
  }

  Future<void> _handleSyncRoute(
    HttpRequest req,
    HttpResponse res,
    String method,
    List<String> sub,
  ) async {
    if (sub.isEmpty) {
      await _sendError(res, HttpStatus.notFound, 'Not Found');
      return;
    }

    // history
    if (sub[0] == 'history') {
      if (sub.length == 2 && sub[1] == 'merge' && method == 'POST') {
        final body = await _readJsonMap(req);
        final rawItems = (body['items'] as List?) ?? const [];
        final incoming = rawItems
            .whereType<Map>()
            .map((e) => HistoryRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final merged = await delegate.handleLanMergeHistory(incoming);
        _recordClientActivity(req);
        await _sendOk(res, {
          'items': merged.map((e) => e.toJson()).toList(),
        });
        return;
      }
      if (sub.length == 1 && method == 'DELETE') {
        await delegate.handleLanClearHistory();
        _recordClientActivity(req);
        await _sendOk(res, {'ok': true});
        return;
      }
      if (sub.length == 2 && method == 'DELETE') {
        await delegate.handleLanDeleteHistoryItem(sub[1]);
        _recordClientActivity(req);
        await _sendOk(res, {'ok': true});
        return;
      }
    }

    // bookmarks
    if (sub[0] == 'bookmarks') {
      if (sub.length == 2 && sub[1] == 'merge' && method == 'POST') {
        final body = await _readJsonMap(req);
        final rawItems = (body['items'] as List?) ?? const [];
        final incoming = rawItems
            .whereType<Map>()
            .map((e) => BookmarkRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final merged = await delegate.handleLanMergeBookmarks(incoming);
        _recordClientActivity(req);
        await _sendOk(res, {
          'items': merged.map((e) => e.toJson()).toList(),
        });
        return;
      }
      if (sub.length == 2 && method == 'DELETE') {
        await delegate.handleLanDeleteBookmark(sub[1]);
        _recordClientActivity(req);
        await _sendOk(res, {'ok': true});
        return;
      }
    }

    // tracked
    if (sub[0] == 'tracked') {
      if (sub.length == 1 && method == 'GET') {
        final items = await delegate.handleLanListTracked();
        _recordClientActivity(req);
        await _sendOk(res, items.map((e) => e.toJson()).toList());
        return;
      }
      if (sub.length == 1 && method == 'POST') {
        final body = await _readJsonMap(req);
        final item = TrackedComicRecord.fromJson({
          ...body,
          'updated_at': body['updated_at'] ?? DateTime.now().millisecondsSinceEpoch,
        });
        final saved = await delegate.handleLanUpsertTracked(item);
        _recordClientActivity(req);
        await _sendOk(res, saved.toJson());
        return;
      }
      if (sub.length == 2 && sub[1] == 'merge' && method == 'POST') {
        final body = await _readJsonMap(req);
        final rawItems = (body['items'] as List?) ?? const [];
        final incoming = rawItems
            .whereType<Map>()
            .map((e) => TrackedComicRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final merged = await delegate.handleLanMergeTracked(incoming);
        _recordClientActivity(req);
        await _sendOk(res, {
          'items': merged.map((e) => e.toJson()).toList(),
        });
        return;
      }
      if (sub.length == 2 && method == 'DELETE') {
        await delegate.handleLanUntrackComic(sub[1]);
        _recordClientActivity(req);
        await _sendOk(res, {'ok': true});
        return;
      }
      if (sub.length == 3 && sub[2] == 'ack' && method == 'POST') {
        final knownStr = req.uri.queryParameters['known_chapter_count'];
        final latestPid = req.uri.queryParameters['latest_photo_id'];
        final updated = await delegate.handleLanAckTracked(
          sub[1],
          knownChapterCount: knownStr != null ? int.tryParse(knownStr) : null,
          latestPhotoId: latestPid,
        );
        _recordClientActivity(req);
        await _sendOk(res, updated.toJson());
        return;
      }
    }

    // preferences
    if (sub[0] == 'preferences' && sub.length == 1) {
      if (method == 'GET') {
        final prefs = await delegate.handleLanGetPreferences();
        _recordClientActivity(req);
        await _sendOk(res, _prefsJson(prefs));
        return;
      }
      if (method == 'PUT') {
        final body = await _readJsonMap(req);
        final hasBlocked = body.containsKey('blocked_tags') && body['blocked_tags'] is List;
        final hasFav = body.containsKey('local_favorite_tags') && body['local_favorite_tags'] is List;
        final updated = await delegate.handleLanUpdatePreferences(
          blockedTags: hasBlocked
              ? (body['blocked_tags'] as List).map((e) => '$e').toList()
              : null,
          blockedTagsUpdatedAt: body.containsKey('blocked_tags_updated_at') ||
                  body.containsKey('updated_at')
              ? parseJsonInt(body['blocked_tags_updated_at'] ?? body['updated_at'])
              : null,
          localFavoriteTags: hasFav
              ? (body['local_favorite_tags'] as List).map((e) => '$e').toList()
              : null,
          localFavoriteTagsUpdatedAt: body.containsKey('local_favorite_tags_updated_at')
              ? parseJsonInt(body['local_favorite_tags_updated_at'])
              : null,
          merge: body['merge'] == true,
        );
        _recordClientActivity(req);
        await _sendOk(res, _prefsJson(updated));
        return;
      }
    }

    // shelves
    if (sub[0] == 'shelves') {
      if (sub.length == 1 && method == 'GET') {
        final shelves = await delegate.handleLanListShelves();
        _recordClientActivity(req);
        await _sendOk(res, shelves.map((e) => e.toJson()).toList());
        return;
      }
      if (sub.length == 1 && method == 'POST') {
        final body = await _readJsonMap(req);
        final name = '${body['name'] ?? ''}'.trim();
        final shelfId = body['shelf_id']?.toString().trim();
        if (name.isEmpty) {
          await _sendError(res, HttpStatus.badRequest, '书单名称不能为空');
          return;
        }
        final saved = await delegate.handleLanSaveShelf(
          name,
          shelfId: (shelfId != null && shelfId.isNotEmpty) ? shelfId : null,
        );
        _recordClientActivity(req);
        await _sendOk(res, saved.toJson());
        return;
      }
      if (sub.length == 2 && sub[1] == 'snapshot' && method == 'GET') {
        final snap = await delegate.handleLanGetShelvesSnapshot();
        _recordClientActivity(req);
        await _sendOk(
          res,
          snap.map((e) => _shelfSnapshotJson(e.shelf, e.items)).toList(),
        );
        return;
      }
      if (sub.length == 2 && sub[1] == 'merge' && method == 'POST') {
        final body = await _readJsonMap(req);
        final rawShelves = (body['shelves'] as List?) ?? const [];
        final rawItems = (body['items'] as List?) ?? const [];
        final shelves = rawShelves
            .whereType<Map>()
            .map((e) => LocalShelfModel.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final items = rawItems
            .whereType<Map>()
            .map((e) => LocalShelfItemModel.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final snap = await delegate.handleLanMergeShelves(shelves: shelves, items: items);
        _recordClientActivity(req);
        await _sendOk(res, {
          'snapshot': snap.map((e) => _shelfSnapshotJson(e.shelf, e.items)).toList(),
        });
        return;
      }
      if (sub.length == 3 && sub[1] == 'by-album' && method == 'GET') {
        final ids = await delegate.handleLanListAlbumShelves(sub[2]);
        _recordClientActivity(req);
        await _sendOk(res, ids);
        return;
      }
      if (sub.length == 2 && method == 'DELETE') {
        await delegate.handleLanDeleteShelf(sub[1]);
        _recordClientActivity(req);
        await _sendOk(res, {'ok': true});
        return;
      }
      if (sub.length == 3 && sub[2] == 'items' && method == 'GET') {
        final items = await delegate.handleLanListShelfItems(sub[1]);
        _recordClientActivity(req);
        await _sendOk(res, items.map((e) => e.toJson()).toList());
        return;
      }
      if (sub.length == 3 && sub[2] == 'items' && method == 'POST') {
        final body = await _readJsonMap(req);
        final item = LocalShelfItemModel.fromJson({
          ...body,
          'shelf_id': sub[1],
          'updated_at': body['updated_at'] ?? DateTime.now().millisecondsSinceEpoch,
        });
        await delegate.handleLanAddShelfItem(sub[1], item);
        _recordClientActivity(req);
        await _sendOk(res, {'ok': true});
        return;
      }
      if (sub.length == 4 && sub[2] == 'items' && method == 'DELETE') {
        await delegate.handleLanRemoveShelfItem(sub[1], sub[3]);
        _recordClientActivity(req);
        await _sendOk(res, {'ok': true});
        return;
      }
    }

    // plugins (credential-free LWW sync for repos, enabled flags, and multi-source library)
    if (sub[0] == 'plugins' &&
        (sub.length == 1 || (sub.length == 2 && sub[1] == 'merge')) &&
        method == 'POST') {
      final body = await _readJsonMap(req);
      final pluginDelegate = pluginSyncDelegate;
      final merged = pluginDelegate != null
          ? await pluginDelegate.handleLanMergePlugins(body)
          : const <String, dynamic>{
              'format': PluginLanSyncCoordinator.syncFormat,
              'repos': <String>[],
              'plugins': <Map<String, dynamic>>[],
              'library': <String, dynamic>{},
            };
      _recordClientActivity(req);
      await _sendOk(res, PluginLanSyncCoordinator.sanitizePayload(merged));
      return;
    }

    await _sendError(res, HttpStatus.notFound, 'Not Found');
  }

  Future<void> _handleLibraryRoute(
    HttpRequest req,
    HttpResponse res,
    String method,
    List<String> sub,
  ) async {
    // GET /api/v2/library
    if (sub.isEmpty && method == 'GET') {
      final items = await delegate.handleLanListLibrary();
      _recordClientActivity(req);
      await _sendOk(
        res,
        items
            .map(
              (it) => {
                'album_id': it.albumId,
                'title': it.title,
                'author': it.author,
                'tags': it.tags,
                'format': it.format,
                'chapter_count': it.chapterCount,
                'page_count': it.pageCount,
                'size_bytes': it.sizeBytes,
                'cover_url': '/api/v2/library/${Uri.encodeComponent(it.albumId)}/cover',
                'from_jmlis': it.fromJmlis,
              },
            )
            .toList(),
      );
      return;
    }

    // POST /api/v2/library/scan
    if (sub.length == 1 && sub[0] == 'scan' && method == 'POST') {
      final items = await delegate.handleLanListLibrary(rescan: true);
      _recordClientActivity(req);
      await _sendOk(res, {'count': items.length});
      return;
    }

    if (sub.isEmpty || !_isSafeSegment(sub[0])) {
      await _sendError(res, HttpStatus.badRequest, '无效的作品 ID');
      return;
    }
    final albumId = sub[0];

    // GET /api/v2/library/:albumId
    if (sub.length == 1 && method == 'GET') {
      final eps = await delegate.handleLanGetLibraryAlbum(albumId);
      if (eps == null) {
        await _sendError(res, HttpStatus.notFound, '作品不存在');
        return;
      }
      _recordClientActivity(req);
      await _sendOk(res, {
        'album_id': albumId,
        'chapters': eps
            .map(
              (ep) => {
                'chapter_id': ep.photoId,
                'index': ep.index,
                'name': ep.name,
              },
            )
            .toList(),
      });
      return;
    }

    // GET /api/v2/library/:albumId/cover
    if (sub.length == 2 && sub[1] == 'cover' && method == 'GET') {
      final file = await delegate.handleLanGetLibraryCoverFile(albumId);
      if (file == null) {
        await _sendError(res, HttpStatus.notFound, '封面不存在');
        return;
      }
      await _sendFile(res, file);
      return;
    }

    // /api/v2/library/:albumId/chapters/:chapterId
    if (sub.length >= 3 && sub[1] == 'chapters') {
      final chapterId = sub[2];
      if (!_isSafeSegment(chapterId)) {
        await _sendError(res, HttpStatus.badRequest, '无效的章节 ID');
        return;
      }

      if (sub.length == 3 && method == 'GET') {
        final pages = await delegate.handleLanGetLibraryChapterPages(albumId, chapterId);
        if (pages == null) {
          await _sendError(res, HttpStatus.notFound, '章节不存在');
          return;
        }
        _recordClientActivity(req);
        final encAlbum = Uri.encodeComponent(albumId);
        final encChapter = Uri.encodeComponent(chapterId);
        await _sendOk(res, {
          'pages': pages
              .map(
                (p) => {
                  'index': p.index,
                  'url': '/api/v2/library/$encAlbum/chapters/$encChapter/pages/${p.index}',
                },
              )
              .toList(),
        });
        return;
      }

      // GET /api/v2/library/:albumId/chapters/:chapterId/pages/:pageIndex
      if (sub.length == 5 && sub[3] == 'pages' && method == 'GET') {
        final pageIndex = int.tryParse(sub[4]);
        if (pageIndex == null || pageIndex < 0) {
          await _sendError(res, HttpStatus.badRequest, '无效的页码');
          return;
        }
        final file = await delegate.handleLanGetLibraryPageFile(albumId, chapterId, pageIndex);
        if (file == null) {
          await _sendError(res, HttpStatus.notFound, '图片不存在');
          return;
        }
        await _sendFile(res, file);
        return;
      }
    }

    await _sendError(res, HttpStatus.notFound, 'Not Found');
  }
}
