import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/network/jm_crypto.dart';
import '../../core/network/jm_image_decoder.dart';
import '../../core/storage/secure_credential_store.dart';
import '../../core/utils/html_cleaner.dart';
import '../../core/utils/worker_pool.dart';
import '../models/comic_models.dart';
import 'comic_data_source.dart';

class _ApiDecryptArgs {
  final String encoded;
  final String ts;

  const _ApiDecryptArgs(this.encoded, this.ts);
}

class _ApiDecryptResult {
  final bool isJson;
  final dynamic parsed;
  final String raw;

  const _ApiDecryptResult({
    required this.isJson,
    this.parsed,
    required this.raw,
  });
}

_ApiDecryptResult _decodeApiPayloadWorkerEntry(_ApiDecryptArgs args) {
  final decoded = JmCrypto.decodeRespData(args.encoded, args.ts);
  try {
    return _ApiDecryptResult(
      isJson: true,
      parsed: jsonDecode(decoded),
      raw: decoded,
    );
  } on FormatException {
    return _ApiDecryptResult(
      isJson: false,
      raw: decoded,
    );
  }
}

class DirectDomainProbeResult {
  final String domain;
  final bool reachable;
  final int? latencyMs;
  final int? statusCode;
  final String error;

  const DirectDomainProbeResult({
    required this.domain,
    required this.reachable,
    this.latencyMs,
    this.statusCode,
    this.error = '',
  });
}

class _DomainHealthEntry {
  int failCount = 0;
  DateTime? demotedUntil;
  int? latencyMs;
  DateTime? lastSuccessAt;
  int consecutiveSlowCount = 0;
}

/// 节点健康追踪与动态调度器：
/// - 失败采用指数退避冷却 (60s -> 180s -> 600s)
/// - 成功采用 EWMA 平滑延迟并清零冷却
/// - 健康非置顶节点按延迟择优，并使用滞回阈值防止微小波动抖动切换
/// - 置顶节点健康时优先，冷却期临时让位给健康节点，恢复后自动回归
class DomainHealthTracker {
  static const List<Duration> defaultBackoff = [
    Duration(seconds: 60),
    Duration(seconds: 180),
    Duration(seconds: 600),
  ];
  static const double hysteresisRatio = 0.80;
  static const int hysteresisMinDeltaMs = 100;
  static const int slowLatencyThresholdMs = 1500;
  static const int consecutiveSlowToReprobe = 2;

  final DateTime Function() _clock;
  final List<Duration> _backoff;
  final Map<String, _DomainHealthEntry> _entries = {};
  String? _currentLeader;

  DomainHealthTracker({
    DateTime Function()? clock,
    List<Duration>? backoff,
  })  : _clock = clock ?? DateTime.now,
        _backoff = (backoff != null && backoff.isNotEmpty) ? backoff : defaultBackoff;

  DateTime get _now => _clock();

  static String _normalizeHost(String raw) {
    return raw.trim().replaceFirst(RegExp(r'^https?://'), '').split('/').first;
  }

  _DomainHealthEntry _entryFor(String host) {
    return _entries.putIfAbsent(host, _DomainHealthEntry.new);
  }

  bool isDemoted(String host) {
    final clean = _normalizeHost(host);
    final entry = _entries[clean];
    final until = entry?.demotedUntil;
    if (until == null) return false;
    if (!_now.isBefore(until)) {
      entry!.demotedUntil = null;
      return false;
    }
    return true;
  }

  int? latencyOf(String host) => _entries[_normalizeHost(host)]?.latencyMs;

  List<String> demotedHosts(Iterable<String> hosts) {
    final out = <String>[];
    for (final h in hosts) {
      final clean = _normalizeHost(h);
      if (clean.isNotEmpty && isDemoted(clean)) {
        out.add(clean);
      }
    }
    return out;
  }

  Map<String, int> latencyMap(Iterable<String> hosts) {
    final out = <String, int>{};
    for (final h in hosts) {
      final clean = _normalizeHost(h);
      final lat = _entries[clean]?.latencyMs;
      if (clean.isNotEmpty && lat != null) {
        out[clean] = lat;
      }
    }
    return out;
  }

  void recordSuccess(
    String host, {
    int? latencyMs,
    bool resetEwma = false,
  }) {
    final clean = _normalizeHost(host);
    if (clean.isEmpty) return;
    final entry = _entryFor(clean);
    entry.failCount = 0;
    entry.demotedUntil = null;
    entry.lastSuccessAt = _now;
    if (latencyMs != null && latencyMs >= 0) {
      if (resetEwma || entry.latencyMs == null) {
        entry.latencyMs = latencyMs;
      } else {
        entry.latencyMs = (entry.latencyMs! * 0.7 + latencyMs * 0.3).round();
      }
      if (latencyMs >= slowLatencyThresholdMs) {
        entry.consecutiveSlowCount += 1;
      } else {
        entry.consecutiveSlowCount = 0;
      }
    }
  }

  void recordFailure(String host) {
    final clean = _normalizeHost(host);
    if (clean.isEmpty) return;
    final entry = _entryFor(clean);
    entry.failCount += 1;
    entry.consecutiveSlowCount = 0;
    final idx = min(entry.failCount - 1, _backoff.length - 1);
    entry.demotedUntil = _now.add(_backoff[idx]);
    if (_currentLeader == clean) {
      _currentLeader = null;
    }
  }

  void clearHostCooldown(String host) {
    final clean = _normalizeHost(host);
    final entry = _entries[clean];
    if (entry == null) return;
    entry.failCount = 0;
    entry.demotedUntil = null;
    entry.consecutiveSlowCount = 0;
  }

  void setPreferredLeader(String? host) {
    _currentLeader = (host == null || host.trim().isEmpty) ? null : _normalizeHost(host);
  }

  bool shouldReprobeLeader(String host) {
    final clean = _normalizeHost(host);
    final entry = _entries[clean];
    if (entry == null) return false;
    return entry.consecutiveSlowCount >= consecutiveSlowToReprobe;
  }

  void clear() {
    _entries.clear();
    _currentLeader = null;
  }

  List<String> order(
    List<String> baseDomains, {
    List<String> pinned = const [],
    bool sortUnpinnedByLatency = true,
  }) {
    final seen = <String>{};
    final pinnedClean = <String>[];
    for (final raw in pinned) {
      final clean = _normalizeHost(raw);
      if (clean.isNotEmpty && seen.add(clean)) {
        pinnedClean.add(clean);
      }
    }
    final unpinnedClean = <String>[];
    for (final raw in baseDomains) {
      final clean = _normalizeHost(raw);
      if (clean.isNotEmpty && seen.add(clean)) {
        unpinnedClean.add(clean);
      }
    }

    final healthyPinned = <String>[];
    final healthyUnpinned = <String>[];
    final demoted = <String>[];

    for (final h in pinnedClean) {
      if (isDemoted(h)) {
        demoted.add(h);
      } else {
        healthyPinned.add(h);
      }
    }
    for (final h in unpinnedClean) {
      if (isDemoted(h)) {
        demoted.add(h);
      } else {
        healthyUnpinned.add(h);
      }
    }

    if (sortUnpinnedByLatency && healthyUnpinned.length > 1) {
      final indexMap = <String, int>{
        for (var i = 0; i < healthyUnpinned.length; i++) healthyUnpinned[i]: i,
      };
      healthyUnpinned.sort((a, b) {
        final la = _entries[a]?.latencyMs;
        final lb = _entries[b]?.latencyMs;
        if (la != null && lb != null) {
          final cmp = la.compareTo(lb);
          return cmp != 0 ? cmp : indexMap[a]!.compareTo(indexMap[b]!);
        }
        if (la != null) return -1;
        if (lb != null) return 1;
        return indexMap[a]!.compareTo(indexMap[b]!);
      });

      final fastest = healthyUnpinned.first;
      final fastestLat = _entries[fastest]?.latencyMs;
      final cur = _currentLeader;
      if (cur != null &&
          cur != fastest &&
          healthyUnpinned.contains(cur) &&
          _entries[cur]?.latencyMs != null &&
          fastestLat != null) {
        final curLat = _entries[cur]!.latencyMs!;
        final significantlyFaster =
            fastestLat <= curLat * hysteresisRatio && (curLat - fastestLat) >= hysteresisMinDeltaMs;
        if (!significantlyFaster) {
          healthyUnpinned.remove(cur);
          healthyUnpinned.insert(0, cur);
        }
      }
    }

    if (healthyPinned.isNotEmpty) {
      _currentLeader = healthyPinned.first;
    } else if (healthyUnpinned.isNotEmpty) {
      _currentLeader = healthyUnpinned.first;
    } else {
      _currentLeader = null;
    }

    // 所有冷却节点按过期时间升序兜底，保证即使全部失败仍可完整重试
    demoted.sort((a, b) {
      final ua = _entries[a]?.demotedUntil ?? _now;
      final ub = _entries[b]?.demotedUntil ?? _now;
      return ua.compareTo(ub);
    });

    return [...healthyPinned, ...healthyUnpinned, ...demoted];
  }
}

class DirectJmSource implements ComicDataSource {
  DirectJmSource({
    Dio? dio,
    DateTime Function()? clock,
    bool enableBackgroundProbe = true,
    SecureCredentialStore? credentialStore,
    Duration foregroundHedgeDelay = const Duration(milliseconds: 2500),
  })  : _clock = clock ?? DateTime.now,
        _enableBackgroundProbe = enableBackgroundProbe,
        _credentialStore = credentialStore ?? const FlutterSecureCredentialStore(),
        _foregroundHedgeDelay = foregroundHedgeDelay,
        _apiHealth = DomainHealthTracker(clock: clock),
        _imageHealth = DomainHealthTracker(clock: clock),
        _ownsDio = dio == null,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 7),
                receiveTimeout: const Duration(seconds: 20),
                headers: {
                  'Accept-Encoding': 'gzip, deflate',
                  'user-agent':
                      'Mozilla/5.0 (Linux; Android 9; V1938CT Build/PQ3A.190705.11211812; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/91.0.4472.114 Safari/537.36',
                },
              ),
            ) {
    if (_ownsDio) {
      _dio.httpClientAdapter = _buildOptimalAdapter();
    }
  }

  static HttpClientAdapter _buildOptimalAdapter() {
    return IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.idleTimeout = const Duration(seconds: 30);
        client.maxConnectionsPerHost = 12;
        client.autoUncompress = true;
        return client;
      },
    );
  }
  static const List<String> defaultApiDomains = [
    'www.cdnbtd.cc',
    'www.cdnutc.cc',
    'www.cdngwc.cc',
    'www.cdngwc.net',
    'www.cdngwc.club',
    'www.cdnhjk.net',
    'www.cdnbtd.net',
  ];

  static const List<String> defaultImageDomains = [
    'cdn-msp2.jmdanjonproxy.vip',
    'cdn-msp3.jmdanjonproxy.vip',
    'cdn-msp.jmdanjonproxy.xyz',
    'cdn-msp3.jmapiproxy1.cc',
    'cdn-msp2.jmapiproxy3.cc',
    'cdn-msp3.jmapiproxy3.cc',
    'cdn-msp.jmapiproxy1.cc',
    'cdn-msp.jmapiproxy2.cc',
    'cdn-msp2.jmapiproxy2.cc',
    'cdn-msp3.jmapiproxy2.cc',
    'cdn-msp.jmapinodeudzn.net',
  ];

  static const List<String> domainServers = [
    'https://rup4a04-c03.tos-cn-beijing.bytepluses.com.cn/newsvr-2025.txt',
    'https://rup4a04-c02.tos-cn-hongkong.bytepluses.com/newsvr-2025.txt',
    'https://rup4a04-c01.tos-ap-southeast-1.bytepluses.com/newsvr-2025.txt',
  ];

  static const _kUsername = 'direct_jm_username';
  static const _kLegacyPassword = 'direct_jm_password';
  static const _kAvs = 'direct_jm_avs';
  static const _kCookies = 'direct_jm_cookies';
  static const _kSessionDomain = 'direct_jm_session_domain';
  static const _kProfile = 'direct_jm_profile';
  static const _kPinnedApiDomains = 'direct_jm_pinned_api_domains';
  static const _kCustomApiDomains = 'direct_jm_custom_api_domains';
  static const _kCustomImageDomains = 'direct_jm_custom_image_domains';
  static const _kLastFastApiDomains = 'direct_jm_last_fast_api_domains';
  static const _kLastFastImageDomains = 'direct_jm_last_fast_image_domains';
  static const _kCachedScrambleId = 'direct_jm_cached_scramble_id';
  static const _kCachedScrambleIdAt = 'direct_jm_cached_scramble_id_at';
  static const _kAlbumTagsCache = 'direct_album_tags_cache_v1';

  static const _autoProbeInterval = Duration(minutes: 10);
  static const _minReprobeGap = Duration(minutes: 2);
  static const _scrambleIdTtl = Duration(hours: 24);

  final Map<String, List<String>> _albumTagsMemCache = <String, List<String>>{};
  Future<void>? _albumTagsLoadFuture;
  Timer? _albumTagsSaveTimer;
  DateTime _tagEnrichBlockedUntil = DateTime.fromMillisecondsSinceEpoch(0);
  int _activeForegroundRequests = 0;
  static const _kPinnedImageDomains = 'direct_jm_pinned_image_domains';

  final DateTime Function() _clock;
  final bool _enableBackgroundProbe;
  final SecureCredentialStore _credentialStore;
  final Duration _foregroundHedgeDelay;
  final DomainHealthTracker _apiHealth;
  final DomainHealthTracker _imageHealth;
  final bool _ownsDio;
  final Dio _dio;

  List<String> _apiDomains = List.of(defaultApiDomains);
  List<String> _imageDomains = List.of(defaultImageDomains);
  List<String> _pinnedApiDomains = const [];
  List<String> _pinnedImageDomains = const [];
  List<String> _customApiDomains = const [];
  List<String> _customImageDomains = const [];
  bool _hasSavedFastDomains = false;
  int? _cachedScrambleId;
  DateTime? _cachedScrambleIdAt;
  bool _backgroundRefreshInFlight = false;
  DateTime? _lastApiProbeAt;
  DateTime? _lastBackgroundProbeAttempt;
  bool _apiProbeInFlight = false;
  bool _domainsInitialized = false;
  DateTime? _lastInitAttempt;
  Future<void>? _readyFuture;
  Future<void>? _sessionLoadFuture;
  Future<bool>? _reloginFuture;
  int _authGeneration = 0;
  final Map<String, String> _cookies = {};
  String _sessionDomain = '';
  String _username = '';
  String _password = '';
  final Map<String, ({DateTime fetchedAt, PagedComicsResult result})> _pagedCache = {};
  ({DateTime fetchedAt, List<PromoteSection> data})? _promoteCache;
  ({DateTime fetchedAt, CategoryMetaResult data})? _categoriesMetaCache;
  ({DateTime fetchedAt, List<String> data})? _hotTagsCache;
  final Map<String, ({DateTime fetchedAt, ComicDetail data})> _albumDetailCache = {};
  UserAccountStatus _account = UserAccountStatus.empty;

  bool _isHostDemoted(String host) => _imageHealth.isDemoted(host);

  List<String> get _orderedApiDomains {
    final effectivePinned = _pinnedApiDomains.isNotEmpty
        ? _pinnedApiDomains
        : (_sessionDomain.isNotEmpty ? [_sessionDomain] : const <String>[]);
    final ordered = _apiHealth.order(
      _apiDomains,
      pinned: effectivePinned,
      sortUnpinnedByLatency: true,
    );
    return ordered.isNotEmpty ? ordered : List.of(defaultApiDomains);
  }

  List<String> get _orderedImageDomains {
    final ordered = _imageHealth.order(
      _imageDomains,
      pinned: _pinnedImageDomains,
      sortUnpinnedByLatency: true,
    );
    return ordered.isNotEmpty ? ordered : List.of(defaultImageDomains);
  }

  void _demoteImageHost(String host) => _imageHealth.recordFailure(host);

  void _maybeTriggerBackgroundApiProbe() {
    if (!_enableBackgroundProbe || _pinnedApiDomains.isNotEmpty || _apiProbeInFlight) return;
    final now = _clock();
    final lastAttempt = _lastBackgroundProbeAttempt;
    if (lastAttempt != null && now.difference(lastAttempt) < _minReprobeGap) {
      return;
    }
    final lastProbe = _lastApiProbeAt;
    final stale = lastProbe == null || now.difference(lastProbe) >= _autoProbeInterval;
    final leaderSlow = _apiHealth.shouldReprobeLeader(_orderedApiDomains.first);
    if (!stale && !leaderSlow) return;

    _lastBackgroundProbeAttempt = now;
    _apiProbeInFlight = true;
    unawaited(
      _probeApiDomainsOnly().whenComplete(() {
        _apiProbeInFlight = false;
      }),
    );
  }

  /// 代理开关或地址变更后重建连接池，使新路由立即生效。
  void resetHttpClient() {
    if (!_ownsDio) return;
    _dio.httpClientAdapter.close(force: true);
    _dio.httpClientAdapter = _buildOptimalAdapter();
  }

  @override
  ActiveMode get mode => ActiveMode.directJm;

  @override
  bool get supportsPostingComments => false;

  @override
  bool get supportsWebOnlyFilters => false;

  @override
  bool get supportsServerDownload => false;

  @override
  Future<String> createServerDownload(
    String albumId, {
    String downloadType = 'folder',
    String? photoId,
    String packageMode = 'album',
  }) {
    throw UnsupportedError('直连模式不支持创建服务端下载任务');
  }

  String _buildCookieHeader({bool excludeSessionAffinity = false}) {
    if (_cookies.isEmpty) return '';
    final entries = excludeSessionAffinity
        ? _cookies.entries.where((e) {
            final upper = e.key.toUpperCase();
            return upper != 'AVS' && upper != '__CFLB';
          })
        : _cookies.entries;
    return entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  void _absorbSetCookies(
    List<String>? setCookies, {
    bool allowOverwriteAvs = false,
    bool allowOverwriteSessionAffinity = false,
  }) {
    if (setCookies == null) return;
    for (final raw in setCookies) {
      final pair = raw.split(';').first.trim();
      final eq = pair.indexOf('=');
      if (eq > 0) {
        final key = pair.substring(0, eq).trim();
        final val = pair.substring(eq + 1).trim();
        if (val.isNotEmpty && val != 'deleted') {
          final upper = key.toUpperCase();
          final isAvs = upper == 'AVS';
          if (isAvs && !allowOverwriteAvs && (_cookies['AVS'] ?? '').isNotEmpty) {
            continue;
          }
          final isAffinity = upper == '__CFLB';
          if (isAffinity &&
              !allowOverwriteSessionAffinity &&
              (_cookies['AVS'] ?? '').isNotEmpty &&
              (_cookies['__cflb'] ?? '').isNotEmpty) {
            continue;
          }
          _cookies[isAvs ? 'AVS' : (isAffinity ? '__cflb' : key)] = val;
        }
      }
    }
  }

  static List<String> _mergePinnedFirst(List<String> pinned, List<String> candidates) {
    final out = <String>[];
    final seen = <String>{};
    for (final raw in [...pinned, ...candidates]) {
      final clean = raw.trim().replaceFirst(RegExp(r'^https?://'), '').split('/').first;
      if (clean.isNotEmpty && seen.add(clean)) {
        out.add(clean);
      }
    }
    return out;
  }

  void _applyPinnedDomains() {
    if (_pinnedApiDomains.isNotEmpty) {
      _apiDomains = _mergePinnedFirst(_pinnedApiDomains, _apiDomains);
    } else if (_sessionDomain.isNotEmpty) {
      _apiDomains = _mergePinnedFirst([_sessionDomain], _apiDomains);
      _apiHealth.setPreferredLeader(_sessionDomain);
    }
    if (_pinnedImageDomains.isNotEmpty) {
      _imageDomains = _mergePinnedFirst(_pinnedImageDomains, _imageDomains);
    }
  }

  Future<void> _ensureSessionLoaded() {
    final existing = _sessionLoadFuture;
    if (existing != null) return existing;
    final future = () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        // 清理旧版本遗留的明文密码
        if (prefs.containsKey(_kLegacyPassword)) {
          await prefs.remove(_kLegacyPassword);
        }
        final savedUsername = (prefs.getString(_kUsername) ?? '').trim();
        final avs = prefs.getString(_kAvs) ?? '';
        final rawCookies = prefs.getString(_kCookies);
        final rawSessionDomain = (prefs.getString(_kSessionDomain) ?? '')
            .trim()
            .replaceFirst(RegExp(r'^https?://'), '')
            .split('/')
            .first;
        final rawProfile = prefs.getString(_kProfile);
        _pinnedApiDomains = prefs.getStringList(_kPinnedApiDomains) ?? const [];
        _pinnedImageDomains = prefs.getStringList(_kPinnedImageDomains) ?? const [];
        _customApiDomains = prefs.getStringList(_kCustomApiDomains) ?? const [];
        _customImageDomains = prefs.getStringList(_kCustomImageDomains) ?? const [];
        final lastFastApi = prefs.getStringList(_kLastFastApiDomains) ?? const [];
        final lastFastImg = prefs.getStringList(_kLastFastImageDomains) ?? const [];
        if (lastFastApi.isNotEmpty) {
          _apiDomains = _mergePinnedFirst(lastFastApi, _apiDomains);
          _hasSavedFastDomains = true;
        }
        if (lastFastImg.isNotEmpty) {
          _imageDomains = _mergePinnedFirst(lastFastImg, _imageDomains);
        }
        if (_customApiDomains.isNotEmpty) {
          _apiDomains = _mergePinnedFirst(_apiDomains, _customApiDomains);
        }
        if (_customImageDomains.isNotEmpty) {
          _imageDomains = _mergePinnedFirst(_imageDomains, _customImageDomains);
        }
        final savedSid = prefs.getInt(_kCachedScrambleId);
        final savedSidAtMs = prefs.getInt(_kCachedScrambleIdAt);
        if (savedSid != null && savedSid > 0 && savedSidAtMs != null) {
          _cachedScrambleId = savedSid;
          _cachedScrambleIdAt = DateTime.fromMillisecondsSinceEpoch(savedSidAtMs);
        }
        _sessionDomain = rawSessionDomain;
        _username = savedUsername;
        _password = (await _credentialStore.readDirectSessionPassword()) ?? '';
        _applyPinnedDomains();
        if (rawCookies != null && rawCookies.isNotEmpty) {
          try {
            final decoded = jsonDecode(rawCookies);
            if (decoded is Map) {
              decoded.forEach((k, v) {
                final key = '$k'.trim();
                final val = '$v'.trim();
                if (key.isNotEmpty && val.isNotEmpty && val != 'deleted') {
                  final upper = key.toUpperCase();
                  final normKey = upper == 'AVS'
                      ? 'AVS'
                      : (upper == '__CFLB' ? '__cflb' : key);
                  _cookies[normKey] = val;
                }
              });
            }
          } catch (_) {}
        }
        if (avs.isNotEmpty) {
          _cookies['AVS'] = avs;
        }
        if (rawProfile != null && rawProfile.isNotEmpty) {
          try {
            _account = UserAccountStatus.fromJson(
              Map<String, dynamic>.from(jsonDecode(rawProfile) as Map),
            );
          } catch (_) {}
        }
      } catch (_) {
        _sessionLoadFuture = null;
        rethrow;
      }
    }();
    _sessionLoadFuture = future;
    return future;
  }

  Future<void> _persistSession(
    UserAccountStatus account, {
    String? loginUsername,
    String? loginPassword,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveUser = (loginUsername ?? _username).trim().isNotEmpty
        ? (loginUsername ?? _username).trim()
        : account.username;
    await prefs.setString(_kUsername, effectiveUser);
    await prefs.remove(_kLegacyPassword);
    final avs = _cookies['AVS'] ?? '';
    await prefs.setString(_kAvs, avs);
    await prefs.setString(_kCookies, jsonEncode(_cookies));
    if (_sessionDomain.isNotEmpty) {
      await prefs.setString(_kSessionDomain, _sessionDomain);
    } else {
      await prefs.remove(_kSessionDomain);
    }
    await prefs.setString(_kProfile, jsonEncode(account.toJson()));
    if (loginPassword != null && loginPassword.isNotEmpty) {
      await _credentialStore.writeDirectSessionPassword(loginPassword);
    }
  }

  void _persistFastDomainsAsync() {
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList(_kLastFastApiDomains, _orderedApiDomains.take(6).toList());
        await prefs.setStringList(_kLastFastImageDomains, _orderedImageDomains.take(6).toList());
      } catch (_) {}
    }());
  }

  Future<void> _fetchDomainServersAndSetting() async {
    for (final url in domainServers) {
      try {
        final resp = await _dio.get<String>(
          url,
          options: Options(
            sendTimeout: const Duration(seconds: 4),
            receiveTimeout: const Duration(seconds: 4),
          ),
        );
        var text = (resp.data ?? '').trim();
        while (text.isNotEmpty && text.codeUnitAt(0) > 127) {
          text = text.substring(1);
        }
        final decoded = JmCrypto.decodeRespData(
          text,
          '',
          secret: JmCrypto.apiDomainServerSecret,
        );
        final parsed = jsonDecode(decoded) as Map<String, dynamic>;
        final servers = (parsed['Server'] as List?)?.map((e) => '$e').toList();
        if (servers != null && servers.isNotEmpty) {
          final leading = _pinnedApiDomains.isNotEmpty
              ? _pinnedApiDomains
              : (_sessionDomain.isNotEmpty ? [_sessionDomain] : const <String>[]);
          _apiDomains = _mergePinnedFirst(leading, [...servers, ..._customApiDomains]);
          break;
        }
      } catch (_) {}
    }
    try {
      await _reqSetting();
    } catch (_) {}
  }

  void _triggerBackgroundDomainRefresh() {
    if (_backgroundRefreshInFlight) return;
    _backgroundRefreshInFlight = true;
    unawaited(
      _fetchDomainServersAndSetting().whenComplete(() {
        _backgroundRefreshInFlight = false;
      }),
    );
  }

  Future<void> _ensureReady() async {
    if (_domainsInitialized) return _ensureSessionLoaded();
    await _ensureSessionLoaded();
    // 已持久化的上次可用节点直接放行首个业务请求，探测放到后台静默完成，消除冷启动阻塞
    if (_hasSavedFastDomains) {
      _domainsInitialized = true;
      _lastInitAttempt = _clock();
      if (_enableBackgroundProbe) {
        _triggerBackgroundDomainRefresh();
      }
      return;
    }
    final lastTry = _lastInitAttempt;
    if (lastTry != null && DateTime.now().difference(lastTry) < const Duration(seconds: 20)) {
      return;
    }
    final existing = _readyFuture;
    if (existing != null) return existing;

    final future = () async {
      await _ensureSessionLoaded();
      var gotDomains = false;
      for (final url in domainServers) {
        try {
          final resp = await _dio.get<String>(
            url,
            options: Options(
              sendTimeout: const Duration(seconds: 4),
              receiveTimeout: const Duration(seconds: 4),
            ),
          );
          var text = (resp.data ?? '').trim();
          while (text.isNotEmpty && text.codeUnitAt(0) > 127) {
            text = text.substring(1);
          }
          final decoded = JmCrypto.decodeRespData(
            text,
            '',
            secret: JmCrypto.apiDomainServerSecret,
          );
          final parsed = jsonDecode(decoded) as Map<String, dynamic>;
          final servers = (parsed['Server'] as List?)?.map((e) => '$e').toList();
          if (servers != null && servers.isNotEmpty) {
            final leading = _pinnedApiDomains.isNotEmpty
                ? _pinnedApiDomains
                : (_sessionDomain.isNotEmpty ? [_sessionDomain] : const <String>[]);
            _apiDomains = _mergePinnedFirst(leading, [...servers, ..._customApiDomains]);
            gotDomains = true;
            break;
          }
        } catch (_) {}
      }
      var gotSetting = false;
      try {
        gotSetting = await _reqSetting();
      } catch (_) {}
      _lastInitAttempt = _clock();
      if (gotDomains || gotSetting) {
        _domainsInitialized = true;
        _maybeTriggerBackgroundApiProbe();
      }
    }();

    _readyFuture = future;
    future.whenComplete(() {
      if (identical(_readyFuture, future)) _readyFuture = null;
    });
    return future;
  }

  Future<bool> _reqSetting() async {
    final ts = _clock().millisecondsSinceEpoch ~/ 1000;
    final auth = JmCrypto.buildHeadersAuth(ts);
    final hasSavedSession = (_cookies['AVS'] ?? '').isNotEmpty;
    for (final domain in _orderedApiDomains) {
      final sw = Stopwatch()..start();
      try {
        final resp = await _dio.get<String>(
          'https://$domain/setting',
          options: Options(
            headers: {
              'token': auth.token,
              'tokenparam': auth.tokenparam,
            },
          ),
        );
        sw.stop();
        // 已登录时 /setting 仅用于匿名拉取图床与版本号，不携带也不覆盖登录态 AVS / __cflb 亲和 Cookie
        if (!hasSavedSession) {
          _absorbSetCookies(resp.headers['set-cookie'], allowOverwriteAvs: false);
        }
        final bodyStr = resp.data ?? '';
        if (bodyStr.isNotEmpty) {
          final jsonMap = jsonDecode(bodyStr) as Map<String, dynamic>;
          final encoded = '${jsonMap['data'] ?? ''}';
          if (encoded.isNotEmpty) {
            final data = jsonDecode(JmCrypto.decodeRespData(encoded, '$ts'));
            if (data is Map) {
              _apiHealth.recordSuccess(domain, latencyMs: sw.elapsedMilliseconds);
              final imgHost = '${data['img_host'] ?? ''}'.replaceFirst(RegExp(r'^https?://'), '').replaceAll('/', '');
              if (imgHost.isNotEmpty) {
                // 不无条件清空冷却状态，避免已失效的远程 img_host 反复“复活”占领队首
                final nextBase = [imgHost, ..._imageDomains.where((d) => d != imgHost)];
                _imageDomains = _pinnedImageDomains.isNotEmpty
                    ? _mergePinnedFirst(_pinnedImageDomains, nextBase)
                    : _mergePinnedFirst(const [], nextBase);
              }
              final jm3Ver = '${data['jm3_version'] ?? ''}'.trim();
              if (jm3Ver.isNotEmpty) {
                JmCrypto.appVersion = jm3Ver;
              }
              _persistFastDomainsAsync();
              return true;
            }
          }
          _apiHealth.recordSuccess(domain, latencyMs: sw.elapsedMilliseconds);
          _persistFastDomainsAsync();
          return true;
        }
        _apiHealth.recordFailure(domain);
      } catch (_) {
        sw.stop();
        _apiHealth.recordFailure(domain);
      }
    }
    return false;
  }

  Future<dynamic> _reqApi(
    String path, {
    bool get = true,
    Map<String, dynamic>? query,
    Map<String, dynamic>? formData,
    String secret = JmCrypto.appTokenSecret,
    bool decodeData = true,
    bool Function(dynamic decoded)? validate,
    bool allowAvsUpdate = false,
    bool isBackground = false,
    void Function(String domain)? onSuccessDomain,
  }) async {
    await _ensureReady();
    _maybeTriggerBackgroundApiProbe();
    final ts = _clock().millisecondsSinceEpoch ~/ 1000;
    final auth = JmCrypto.buildHeadersAuth(ts, secret: secret);

    if (!isBackground) _activeForegroundRequests++;
    try {
      Object? lastErr;
      for (final domain in _orderedApiDomains) {
        final sw = Stopwatch()..start();
        try {
          final outgoingCookie = _buildCookieHeader(excludeSessionAffinity: allowAvsUpdate);
          final headers = <String, String>{
            'token': auth.token,
            'tokenparam': auth.tokenparam,
            if (outgoingCookie.isNotEmpty) 'Cookie': outgoingCookie,
          };
          final Response<String> resp;
          if (get) {
            resp = await _dio.get<String>(
              'https://$domain$path',
              queryParameters: query,
              options: Options(headers: headers),
            );
          } else {
            resp = await _dio.post<String>(
              'https://$domain$path',
              queryParameters: query,
              data: formData,
              options: Options(
                headers: headers,
                contentType: Headers.formUrlEncodedContentType,
              ),
            );
          }
          sw.stop();
          final bodyStr = resp.data ?? '';
          if (bodyStr.isEmpty) {
            throw const FormatException('empty response body');
          }
          void commitCookies() {
            if (allowAvsUpdate) {
              _cookies.clear();
              _absorbSetCookies(
                resp.headers['set-cookie'],
                allowOverwriteAvs: true,
                allowOverwriteSessionAffinity: true,
              );
            } else if ((_cookies['AVS'] ?? '').isEmpty ||
                _sessionDomain.isEmpty ||
                domain == _sessionDomain) {
              _absorbSetCookies(resp.headers['set-cookie'], allowOverwriteAvs: false);
            }
          }
          if (!decodeData) {
            commitCookies();
            _apiHealth.recordSuccess(domain, latencyMs: sw.elapsedMilliseconds);
            onSuccessDomain?.call(domain);
            return bodyStr;
          }
          final jsonMap = jsonDecode(bodyStr) as Map<String, dynamic>;
          final code = jsonMap['code'];
          if (code != null && code != 200 && code != 0) {
            throw _JmApiBusinessException('${jsonMap['errorMsg'] ?? jsonMap['msg'] ?? 'API code=$code'}');
          }
          final encoded = '${jsonMap['data'] ?? ''}';
          if (encoded.isEmpty) {
            if (validate != null && !validate(const {})) {
              throw const FormatException('empty api payload');
            }
            commitCookies();
            _apiHealth.recordSuccess(domain, latencyMs: sw.elapsedMilliseconds);
            onSuccessDomain?.call(domain);
            return {};
          }
          final String decoded;
          dynamic parsed;
          var parsedAsJson = true;
          if (encoded.length >= 16384) {
            final workerRes = await BackgroundWorkerPool.instance.run<_ApiDecryptArgs, _ApiDecryptResult>(
              _decodeApiPayloadWorkerEntry,
              _ApiDecryptArgs(encoded, '$ts'),
            );
            decoded = workerRes.raw;
            parsedAsJson = workerRes.isJson;
            parsed = workerRes.parsed;
          } else {
            decoded = JmCrypto.decodeRespData(encoded, '$ts');
            try {
              parsed = jsonDecode(decoded);
            } on FormatException {
              parsedAsJson = false;
            }
          }
          if (!parsedAsJson) {
            if (validate != null) {
              throw const FormatException('expected JSON payload');
            }
            commitCookies();
            _apiHealth.recordSuccess(domain, latencyMs: sw.elapsedMilliseconds);
            onSuccessDomain?.call(domain);
            return decoded;
          }
          if (validate != null && !validate(parsed)) {
            throw const FormatException('invalid or incomplete api payload');
          }
          commitCookies();
          _apiHealth.recordSuccess(domain, latencyMs: sw.elapsedMilliseconds);
          onSuccessDomain?.call(domain);
          return parsed;
        } on _JmApiBusinessException {
          sw.stop();
          // 业务错误不代表节点不可用，避免误冷却全部 API 节点
          rethrow;
        } on DioException catch (e) {
          sw.stop();
          if (CancelToken.isCancel(e)) rethrow;
          final sc = e.response?.statusCode;
          // 401 代表会话/账号未授权，交给 _runAuthed 静默重登，不误降级健康节点
          if (sc == 401) {
            rethrow;
          }
          // 403 多为单节点 WAF/Cloudflare/地区封禁，记入冷却并继续回退备用节点
          _apiHealth.recordFailure(domain);
          lastErr = e;
        } catch (e) {
          sw.stop();
          _apiHealth.recordFailure(domain);
          lastErr = e;
        }
      }
      if (lastErr is DioException && lastErr.response?.statusCode == 403) {
        throw lastErr;
      }
      throw Exception('直连禁漫 API 失败: $lastErr');
    } finally {
      if (!isBackground && _activeForegroundRequests > 0) {
        _activeForegroundRequests--;
      }
    }
  }

  List<String> _coverUrls(String albumId) {
    return _orderedImageDomains
        .take(3)
        .map((host) => 'https://$host/media/albums/${albumId}_3x4.jpg')
        .toList();
  }

  Future<({List<String> api, List<String> image})> getDomainSnapshot() async {
    await _ensureSessionLoaded();
    return (
      api: List<String>.unmodifiable(_orderedApiDomains),
      image: List<String>.unmodifiable(_orderedImageDomains),
    );
  }

  Future<
      ({
        List<String> pinnedApi,
        List<String> pinnedImage,
        List<String> demotedApi,
        List<String> demotedImage,
        Map<String, int> apiLatencies,
        Map<String, int> imageLatencies,
      })> getDomainStatus() async {
    await _ensureSessionLoaded();
    return (
      pinnedApi: List<String>.unmodifiable(_pinnedApiDomains),
      pinnedImage: List<String>.unmodifiable(_pinnedImageDomains),
      demotedApi: List<String>.unmodifiable(_apiHealth.demotedHosts(_apiDomains)),
      demotedImage: List<String>.unmodifiable(_imageHealth.demotedHosts(_imageDomains)),
      apiLatencies: Map<String, int>.unmodifiable(_apiHealth.latencyMap(_apiDomains)),
      imageLatencies: Map<String, int>.unmodifiable(_imageHealth.latencyMap(_imageDomains)),
    );
  }

  static int _compareProbeResults(DirectDomainProbeResult a, DirectDomainProbeResult b) {
    if (a.reachable != b.reachable) return a.reachable ? -1 : 1;
    return (a.latencyMs ?? 999999).compareTo(b.latencyMs ?? 999999);
  }

  void _applyProbeResults(
    DomainHealthTracker tracker,
    List<DirectDomainProbeResult> results,
  ) {
    for (final r in results) {
      if (r.reachable) {
        tracker.recordSuccess(r.domain, latencyMs: r.latencyMs, resetEwma: true);
      } else {
        tracker.recordFailure(r.domain);
      }
    }
  }

  static Future<List<R>> _mapWithConcurrency<T, R>(
    List<T> items,
    int maxConcurrency,
    Future<R> Function(T item) task,
  ) async {
    if (items.isEmpty) return <R>[];
    final results = List<R?>.filled(items.length, null);
    var nextIndex = 0;
    final workerCount = min(max(1, maxConcurrency), items.length);
    Future<void> worker() async {
      while (true) {
        final idx = nextIndex++;
        if (idx >= items.length) break;
        results[idx] = await task(items[idx]);
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));
    return [for (final item in results) item as R];
  }

  Future<List<DirectDomainProbeResult>> _probeApiDomainsOnly() async {
    await _ensureSessionLoaded();
    final ts = _clock().millisecondsSinceEpoch ~/ 1000;
    final auth = JmCrypto.buildHeadersAuth(ts);
    final raw = await _mapWithConcurrency(_apiDomains, 4, (dom) async {
      final clean = dom.trim().split('/').first;
      final sw = Stopwatch()..start();
      try {
        final resp = await _dio
            .get<String>(
              'https://$clean/setting',
              options: Options(
                sendTimeout: const Duration(seconds: 5),
                receiveTimeout: const Duration(seconds: 7),
                headers: {
                  'token': auth.token,
                  'tokenparam': auth.tokenparam,
                },
              ),
            )
            .timeout(const Duration(seconds: 8));
        sw.stop();
        final status = resp.statusCode ?? 0;
        final body = (resp.data ?? '').trim();
        var ok = status >= 200 && status < 400 && body.isNotEmpty;
        var error = ok ? '' : 'HTTP $status';
        if (ok) {
          try {
            final parsed = jsonDecode(body);
            if (parsed is! Map) {
              ok = false;
              error = 'Invalid JSON';
            }
          } catch (_) {
            ok = false;
            error = 'Invalid JSON';
          }
        }
        return DirectDomainProbeResult(
          domain: clean,
          reachable: ok,
          latencyMs: ok ? sw.elapsedMilliseconds : null,
          statusCode: status,
          error: error,
        );
      } catch (e) {
        sw.stop();
        return DirectDomainProbeResult(
          domain: clean,
          reachable: false,
          error: e is DioException ? (e.message ?? 'Timeout') : '$e',
        );
      }
    });
    final sorted = List<DirectDomainProbeResult>.of(raw)..sort(_compareProbeResults);
    _applyProbeResults(_apiHealth, sorted);
    _lastApiProbeAt = _clock();
    return sorted;
  }

  Future<({List<DirectDomainProbeResult> api, List<DirectDomainProbeResult> image})> probeDomains() async {
    await _ensureSessionLoaded();

    // 先测 API 再测图床，避免弱网下十几路请求同时争抢带宽与握手，并确保 Referer 使用最新最快可用 API 节点
    final apiRes = await _probeApiDomainsOnly();
    final refererHost = _orderedApiDomains.isNotEmpty ? _orderedApiDomains.first : defaultApiDomains.first;
    final probeHeaders = <String, String>{
      'X-Requested-With': 'com.JMComic3.app',
      'Referer': 'https://$refererHost',
    };

    Future<DirectDomainProbeResult> probeImage(String dom) async {
      final clean = dom.trim().split('/').first;
      final url = 'https://$clean/media/albums/blank.jpg';
      final sw = Stopwatch()..start();
      try {
        final resp = await _dio
            .head<void>(
              url,
              options: Options(
                sendTimeout: const Duration(seconds: 5),
                receiveTimeout: const Duration(seconds: 8),
                validateStatus: (s) => s != null && s < 600,
                headers: probeHeaders,
              ),
            )
            .timeout(const Duration(seconds: 9));
        sw.stop();
        final status = resp.statusCode ?? 0;
        final contentType = (resp.headers.value(Headers.contentTypeHeader) ?? '').toLowerCase();

        if (status == 405 || status == 501 || status == 403) {
          sw
            ..reset()
            ..start();
          final fbResp = await _dio
              .get<List<int>>(
                url,
                options: Options(
                  responseType: ResponseType.bytes,
                  sendTimeout: const Duration(seconds: 5),
                  receiveTimeout: const Duration(seconds: 8),
                  validateStatus: (s) => s != null && s < 600,
                  headers: {
                    ...probeHeaders,
                    'Range': 'bytes=0-1023',
                  },
                ),
              )
              .timeout(const Duration(seconds: 9));
          sw.stop();
          final fbStatus = fbResp.statusCode ?? 0;
          final fbContentType = (fbResp.headers.value(Headers.contentTypeHeader) ?? '').toLowerCase();
          final isHtml = fbContentType.contains('text/html');
          final hasBytes = fbResp.data?.isNotEmpty ?? false;
          final ok = fbStatus >= 200 && fbStatus < 400 && hasBytes && !isHtml;
          final error = ok ? '' : (isHtml ? 'Blocked HTML' : (hasBytes ? 'HTTP $fbStatus' : 'Empty body'));
          return DirectDomainProbeResult(
            domain: clean,
            reachable: ok,
            latencyMs: ok ? sw.elapsedMilliseconds : null,
            statusCode: fbStatus,
            error: error,
          );
        }

        final isHtml = contentType.contains('text/html');
        final ok = status >= 200 && status < 400 && !isHtml;
        final error = ok ? '' : (isHtml ? 'Blocked HTML' : 'HTTP $status');
        return DirectDomainProbeResult(
          domain: clean,
          reachable: ok,
          latencyMs: ok ? sw.elapsedMilliseconds : null,
          statusCode: status,
          error: error,
        );
      } catch (e) {
        sw.stop();
        return DirectDomainProbeResult(
          domain: clean,
          reachable: false,
          error: e is DioException ? (e.message ?? 'Timeout') : '$e',
        );
      }
    }

    final rawImg = await _mapWithConcurrency(_imageDomains, 4, probeImage);
    final imgRes = List<DirectDomainProbeResult>.of(rawImg)..sort(_compareProbeResults);
    _applyProbeResults(_imageHealth, imgRes);
    _persistFastDomainsAsync();
    return (api: apiRes, image: imgRes);
  }

  static String _normalizeDomainInput(String raw) {
    var clean = raw.trim().toLowerCase();
    clean = clean.replaceFirst(RegExp(r'^https?://'), '');
    clean = clean.split('/').first.split('?').first.split('#').first.trim();
    return clean;
  }

  static bool _isValidCustomHost(String host) {
    if (host.isEmpty || host.length > 253) return false;
    if (host.contains(' ') || host.contains('@') || host.contains(':')) return false;
    return RegExp(r'^[a-z0-9.-]+\.[a-z]{2,}$').hasMatch(host);
  }

  Future<({List<String> api, List<String> image})> getCustomDomains() async {
    await _ensureSessionLoaded();
    return (
      api: List<String>.unmodifiable(_customApiDomains),
      image: List<String>.unmodifiable(_customImageDomains),
    );
  }

  Future<({List<String> api, List<String> image})> addCustomDomain({
    required String kind,
    required String host,
  }) async {
    await _ensureSessionLoaded();
    final clean = _normalizeDomainInput(host);
    if (!_isValidCustomHost(clean)) {
      throw ArgumentError('请输入有效的域名（如 www.cdnhth.net）');
    }
    final prefs = await SharedPreferences.getInstance();
    if (kind == 'api') {
      _customApiDomains = _mergePinnedFirst([clean], _customApiDomains);
      _apiDomains = _mergePinnedFirst([clean], _apiDomains);
      _apiHealth.clearHostCooldown(clean);
      _domainsInitialized = true;
      await prefs.setStringList(_kCustomApiDomains, _customApiDomains);
    } else if (kind == 'image') {
      _customImageDomains = _mergePinnedFirst([clean], _customImageDomains);
      _imageDomains = _mergePinnedFirst([clean], _imageDomains);
      _imageHealth.clearHostCooldown(clean);
      await prefs.setStringList(_kCustomImageDomains, _customImageDomains);
    } else {
      throw ArgumentError('不支持的域名类型: $kind');
    }
    return getDomainSnapshot();
  }

  Future<({List<String> api, List<String> image})> removeCustomDomain({
    required String kind,
    required String host,
  }) async {
    await _ensureSessionLoaded();
    final clean = _normalizeDomainInput(host);
    final prefs = await SharedPreferences.getInstance();
    if (kind == 'api') {
      _customApiDomains = _customApiDomains.where((d) => d != clean).toList();
      _pinnedApiDomains = _pinnedApiDomains.where((d) => d != clean).toList();
      _apiDomains = _mergePinnedFirst(
        _pinnedApiDomains,
        [..._apiDomains.where((d) => d != clean), ...defaultApiDomains, ..._customApiDomains],
      );
      await prefs.setStringList(_kCustomApiDomains, _customApiDomains);
      await prefs.setStringList(_kPinnedApiDomains, _pinnedApiDomains);
      final prevFastApi = prefs.getStringList(_kLastFastApiDomains);
      if (prevFastApi != null) {
        final filteredFastApi = prevFastApi.where((d) => d != clean).toList();
        if (filteredFastApi.isEmpty) {
          await prefs.remove(_kLastFastApiDomains);
          _hasSavedFastDomains = false;
        } else {
          await prefs.setStringList(_kLastFastApiDomains, filteredFastApi);
        }
      }
    } else if (kind == 'image') {
      _customImageDomains = _customImageDomains.where((d) => d != clean).toList();
      _pinnedImageDomains = _pinnedImageDomains.where((d) => d != clean).toList();
      _imageDomains = _mergePinnedFirst(
        _pinnedImageDomains,
        [..._imageDomains.where((d) => d != clean), ...defaultImageDomains, ..._customImageDomains],
      );
      await prefs.setStringList(_kCustomImageDomains, _customImageDomains);
      await prefs.setStringList(_kPinnedImageDomains, _pinnedImageDomains);
      final prevFastImg = prefs.getStringList(_kLastFastImageDomains);
      if (prevFastImg != null) {
        final filteredFastImg = prevFastImg.where((d) => d != clean).toList();
        if (filteredFastImg.isEmpty) {
          await prefs.remove(_kLastFastImageDomains);
        } else {
          await prefs.setStringList(_kLastFastImageDomains, filteredFastImg);
        }
      }
    }
    return getDomainSnapshot();
  }

  Future<({List<DirectDomainProbeResult> api, List<DirectDomainProbeResult> image})> refreshOfficialDomains() async {
    await _ensureSessionLoaded();
    await _fetchDomainServersAndSetting();
    return probeDomains();
  }

  Future<({List<String> api, List<String> image})> pinDomains({
    required String kind,
    String? domain,
    List<String>? order,
  }) async {
    await _ensureSessionLoaded();
    final prefs = await SharedPreferences.getInstance();
    final targetInput = <String>[
      if (order != null) ...order,
      if (domain != null && domain.trim().isNotEmpty) domain.trim(),
    ];
    if (kind == 'api') {
      final merged = _mergePinnedFirst(targetInput, _apiDomains);
      if (merged.isNotEmpty) {
        _pinnedApiDomains = merged;
        _apiDomains = merged;
        // 显式置顶的目标节点立即清除旧冷却状态，允许立刻试探
        for (final h in targetInput) {
          _apiHealth.clearHostCooldown(h);
        }
        _apiHealth.setPreferredLeader(merged.first);
        _domainsInitialized = true;
        await prefs.setStringList(_kPinnedApiDomains, merged);
      }
    } else if (kind == 'image') {
      final merged = _mergePinnedFirst(targetInput, _imageDomains);
      if (merged.isNotEmpty) {
        _pinnedImageDomains = merged;
        _imageDomains = merged;
        for (final h in targetInput) {
          _imageHealth.clearHostCooldown(h);
        }
        _imageHealth.setPreferredLeader(merged.first);
        await prefs.setStringList(_kPinnedImageDomains, merged);
      }
    }
    return getDomainSnapshot();
  }

  Future<({List<String> api, List<String> image})> resetPinnedDomains() async {
    final prefs = await SharedPreferences.getInstance();
    _pinnedApiDomains = const [];
    _pinnedImageDomains = const [];
    _apiDomains = _mergePinnedFirst(const [], [...defaultApiDomains, ..._customApiDomains]);
    _imageDomains = _mergePinnedFirst(const [], [...defaultImageDomains, ..._customImageDomains]);
    _hasSavedFastDomains = false;
    _apiHealth.clear();
    _imageHealth.clear();
    _applyPinnedDomains();
    _lastApiProbeAt = null;
    _lastBackgroundProbeAttempt = null;
    _domainsInitialized = false;
    _lastInitAttempt = null;
    await prefs.remove(_kPinnedApiDomains);
    await prefs.remove(_kPinnedImageDomains);
    await prefs.remove(_kLastFastApiDomains);
    await prefs.remove(_kLastFastImageDomains);
    return getDomainSnapshot();
  }

  ComicSummary _parseRawAlbum(Map<String, dynamic> m) {
    final id = '${m['id'] ?? ''}';
    final author = m['author'] is List ? (m['author'] as List).join(', ') : '${m['author'] ?? ''}';
    final cat = m['category'];
    final category = (cat is Map ? '${cat['title'] ?? ''}' : '${cat ?? ''}').trim();
    final covers = _coverUrls(id);
    return ComicSummary(
      albumId: id,
      title: '${m['name'] ?? ''}'.trim(),
      author: author,
      category: category,
      tags: (m['tags'] as List?)?.map((e) => '$e').toList() ?? const [],
      coverUrl: covers.first,
      coverFallbacks: covers.skip(1).toList(),
    );
  }

  CommentItemModel _parseRawComment(Map<String, dynamic> c) {
    final expinfo = c['expinfo'] is Map ? Map<String, dynamic>.from(c['expinfo']) : const {};
    final rawReplies = (c['replys'] as List?) ?? const [];
    final replies = rawReplies
        .map((r) {
          final rep = Map<String, dynamic>.from(r);
          return CommentReplyModel(
            cid: '${rep['CID'] ?? ''}',
            username: '${rep['username'] ?? rep['nickname'] ?? ''}',
            content: cleanCommentHtml('${rep['content'] ?? ''}'),
            addtime: '${rep['addtime'] ?? ''}',
          );
        })
        .toList();

    return CommentItemModel(
      cid: '${c['CID'] ?? ''}',
      albumId: '${c['AID'] ?? ''}',
      username: '${c['username'] ?? c['nickname'] ?? ''}',
      levelName: '${expinfo['level_name'] ?? ''}',
      content: cleanCommentHtml('${c['content'] ?? ''}'),
      likes: '${c['likes'] ?? '0'}',
      addtime: '${c['addtime'] ?? ''}',
      spoiler: '${c['spoiler'] ?? '0'}' == '1',
      replies: replies,
    );
  }

  PagedComicsResult _parsePagedApiResult(dynamic data) {
    if (data is! Map) return const PagedComicsResult();
    final list = (data['content'] as List?) ?? const [];
    final albums = list.map((a) => _parseRawAlbum(Map<String, dynamic>.from(a))).toList();
    final total = parseJsonInt(data['total'], albums.length);
    const pageSize = 80;
    final pageCount = max(1, (total / pageSize).ceil());
    return PagedComicsResult(albums: albums, total: total, pageCount: pageCount, pageSize: pageSize);
  }

  Future<PagedComicsResult> _fetchVirtualPaged(
    String cachePrefix,
    int page,
    Future<dynamic> Function(int upstreamPage) fetcher,
  ) async {
    const targetSize = 40;
    const upstreamSize = 80;
    final safePage = max(1, page);
    final upstreamPage = ((safePage - 1) * targetSize) ~/ upstreamSize + 1;
    final offset = ((safePage - 1) * targetSize) % upstreamSize;
    final cacheKey = '$cachePrefix|$upstreamPage';

    PagedComicsResult? cached;
    final hit = _pagedCache[cacheKey];
    if (hit != null && DateTime.now().difference(hit.fetchedAt).inSeconds < 60) {
      cached = hit.result;
    }

    if (cached == null) {
      final raw = await fetcher(upstreamPage);
      if (raw is Map && raw['redirect_aid'] != null) {
        final detail = await getAlbumDetail('${raw['redirect_aid']}');
        return PagedComicsResult(
          albums: [
            ComicSummary(
              albumId: detail.albumId,
              title: detail.title,
              author: detail.authors.join(', '),
              tags: detail.tags,
              coverUrl: detail.coverUrl,
              coverFallbacks: detail.coverFallbacks,
            ),
          ],
          total: 1,
          pageCount: 1,
          pageSize: targetSize,
        );
      }
      cached = _parsePagedApiResult(raw);
      if (_pagedCache.length >= 40) {
        _pagedCache.remove(_pagedCache.keys.first);
      }
      _pagedCache[cacheKey] = (fetchedAt: DateTime.now(), result: cached);
    }

    final sliced = offset >= cached.albums.length
        ? const <ComicSummary>[]
        : cached.albums.skip(offset).take(targetSize).toList();
    final effTotal = max(cached.total, (upstreamPage - 1) * upstreamSize + cached.albums.length);
    final effPages = effTotal > 0 ? max(1, (effTotal / targetSize).ceil()) : 1;
    return PagedComicsResult(
      albums: sliced,
      total: effTotal,
      pageCount: effPages,
      pageSize: targetSize,
    );
  }

  @override
  Future<List<PromoteSection>> getPromoteSections() async {
    final now = _clock();
    final cached = _promoteCache;
    if (cached != null && now.difference(cached.fetchedAt) < const Duration(seconds: 120)) {
      return cached.data;
    }
    final raw = await _reqApi('/promote', query: {'page': 1});
    if (raw is! List) return const [];
    final sections = raw.whereType<Map>().map((sec) {
      final m = Map<String, dynamic>.from(sec);
      final list = (m['content'] as List?) ?? const [];
      return PromoteSection(
        id: '${m['id'] ?? ''}'.trim(),
        title: '${m['title'] ?? '推荐'}',
        slug: '${m['slug'] ?? ''}'.trim(),
        type: '${m['type'] ?? ''}'.trim(),
        filterVal: '${m['filter_val'] ?? ''}'.trim(),
        albums: list.map((a) => _parseRawAlbum(Map<String, dynamic>.from(a))).toList(),
      );
    }).toList();
    if (sections.isNotEmpty) {
      _promoteCache = (fetchedAt: now, data: sections);
    }
    return sections;
  }

  @override
  Future<PagedComicsResult> getPromoteList(String promoteId, {int page = 1}) async {
    final safePage = max(1, page);
    final raw = await _reqApi('/promote_list', query: {'id': promoteId, 'page': safePage});
    final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final list = (d['list'] as List?) ?? const [];
    final albums = list.map((a) => _parseRawAlbum(Map<String, dynamic>.from(a))).toList();
    final rawTotal = parseJsonInt(d['total'], albums.length);
    const pageSize = 27;
    final int pageCount;
    if (albums.isEmpty) {
      pageCount = max(1, safePage);
    } else if (albums.length < pageSize) {
      pageCount = safePage;
    } else if (rawTotal > pageSize) {
      pageCount = max(safePage + 1, ((rawTotal - pageSize) / pageSize).ceil());
    } else if (rawTotal > 0) {
      pageCount = max(safePage, (rawTotal / pageSize).ceil());
    } else {
      pageCount = safePage + 1;
    }
    final total = max(rawTotal, (safePage - 1) * pageSize + albums.length);
    return PagedComicsResult(
      albums: albums,
      total: total,
      pageCount: pageCount,
      pageSize: pageSize,
    );
  }

  @override
  Future<List<ComicSummary>> getLatest({int page = 1}) async {
    final raw = await _reqApi('/latest', query: {'page': page});
    if (raw is! List) return const [];
    return raw.map((a) => _parseRawAlbum(Map<String, dynamic>.from(a))).toList();
  }

  @override
  Future<CategoryMetaResult> getCategoriesMeta() async {
    final now = _clock();
    final cached = _categoriesMetaCache;
    if (cached != null && now.difference(cached.fetchedAt) < const Duration(minutes: 30)) {
      return cached.data;
    }
    final raw = await _reqApi('/categories');
    final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final catMap = <String, CategoryOptionItem>{
      for (final c in CategoryMetaResult.fallbackCategories) c.value: c,
    };
    final seenLabels = <String>{
      for (final c in CategoryMetaResult.fallbackCategories) c.label.toLowerCase(),
    };
    final subMap = <String, List<SubCategoryOptionItem>>{...CategoryMetaResult.fallbackSubCategories};
    for (final item in (d['categories'] as List?) ?? const []) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final slug = '${m['slug'] ?? ''}'.trim();
      if ('${m['type'] ?? ''}' == 'search' && !CategoryMetaResult.allowedSearchCategorySlugs.contains(slug)) continue;
      final id = '${m['id'] ?? ''}'.trim();
      final val = slug.isNotEmpty ? slug : id;
      final label = '${m['name'] ?? m['title'] ?? ''}'.trim();
      final totalRaw = '${m['total_albums'] ?? ''}'.trim();
      final totalAlbums = (totalRaw.isNotEmpty && totalRaw != '0') ? totalRaw : '';
      if (val.isNotEmpty && label.isNotEmpty) {
        final existing = catMap[val];
        if (existing != null) {
          if (totalAlbums.isNotEmpty && existing.totalAlbums.isEmpty) {
            catMap[val] = CategoryOptionItem(value: existing.value, label: existing.label, totalAlbums: totalAlbums);
          }
        } else if (seenLabels.add(label.toLowerCase())) {
          catMap[val] = CategoryOptionItem(value: val, label: label, totalAlbums: totalAlbums);
        }
      }
      final rawSubs = (m['sub_categories'] as List?) ?? const [];
      if (val.isNotEmpty && rawSubs.isNotEmpty) {
        final parsedSubs = <SubCategoryOptionItem>[];
        final seenSub = <String>{};
        for (final scRaw in rawSubs) {
          if (scRaw is! Map) continue;
          final sc = Map<String, dynamic>.from(scRaw);
          final scSlug = '${sc['slug'] ?? ''}'.trim();
          final scName = '${sc['name'] ?? sc['title'] ?? ''}'.trim();
          if (scSlug.isEmpty || !seenSub.add(scSlug)) continue;
          parsedSubs.add(SubCategoryOptionItem(
            cid: '${sc['CID'] ?? sc['cid'] ?? sc['id'] ?? ''}'.trim(),
            slug: scSlug,
            name: scName.isNotEmpty ? scName : scSlug,
          ));
        }
        if (parsedSubs.isNotEmpty) {
          for (final ex in subMap[val] ?? const <SubCategoryOptionItem>[]) {
            if (seenSub.add(ex.slug)) parsedSubs.add(ex);
          }
          subMap[val] = parsedSubs;
        }
      }
    }
    final hotTags = <String>[];
    final seen = <String>{};
    final blocks = <CategoryBlockItem>[];
    for (final b in (d['blocks'] as List?) ?? const []) {
      if (b is! Map) continue;
      final blockTitle = '${b['title'] ?? ''}'.trim();
      final blockTags = <String>[];
      final seenBlock = <String>{};
      for (final entry in (b['content'] as List?) ?? const []) {
        final t = entry is Map ? '${entry['name'] ?? entry['title'] ?? ''}'.trim() : '$entry'.trim();
        if (t.isNotEmpty) {
          if (seenBlock.add(t)) blockTags.add(t);
          if (seen.add(t)) hotTags.add(t);
        }
      }
      if (blockTags.isNotEmpty) {
        blocks.add(CategoryBlockItem(title: blockTitle, tags: blockTags));
      }
    }
    final meta = CategoryMetaResult(
      categories: catMap.values.toList(),
      hotTags: hotTags,
      subCategories: subMap,
      blocks: blocks,
    );
    if (meta.categories.isNotEmpty) {
      _categoriesMetaCache = (fetchedAt: now, data: meta);
    }
    return meta;
  }

  @override
  Future<List<String>> getHotTags() async {
    final now = _clock();
    final cached = _hotTagsCache;
    if (cached != null && now.difference(cached.fetchedAt) < const Duration(minutes: 10)) {
      return cached.data;
    }
    final tags = <String>[];
    final seen = <String>{};
    void addEntry(dynamic entry) {
      final t = entry is Map
          ? '${entry['name'] ?? entry['tag'] ?? entry['title'] ?? ''}'.trim()
          : '$entry'.trim();
      if (t.isNotEmpty && seen.add(t)) {
        tags.add(t);
      }
    }

    try {
      final raw = await _reqApi('/hot_tags');
      if (raw is List) {
        for (final entry in raw) {
          addEntry(entry);
        }
      } else if (raw is Map) {
        final list = (raw['list'] as List?) ?? (raw['tags'] as List?) ?? (raw['data'] as List?) ?? const [];
        for (final entry in list) {
          addEntry(entry);
        }
      }
    } catch (_) {}

    if (tags.isEmpty) {
      final meta = await getCategoriesMeta();
      return meta.hotTags;
    }
    _hotTagsCache = (fetchedAt: now, data: tags);
    return tags;
  }

  @override
  Future<WeekMetaResult> getWeekMeta() async {
    final raw = await _reqApi('/week');
    final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final cats = ((d['categories'] as List?) ?? const [])
        .whereType<Map>()
        .map((c) {
          final id = '${c['id'] ?? ''}'.trim();
          final title = '${c['title'] ?? ''}'.trim();
          final timeStr = '${c['time'] ?? ''}'.trim();
          final label = (timeStr.isNotEmpty && title.isNotEmpty)
              ? '$timeStr · $title'
              : (title.isNotEmpty ? title : (timeStr.isNotEmpty ? timeStr : '第$id期'));
          return WeekCategoryOption(id: id, title: label, time: timeStr);
        })
        .where((c) => c.id.isNotEmpty)
        .toList();
    const fallbacks = {'manga': '日漫', 'hanman': '韩漫', 'another': '其他'};
    final types = ((d['type'] as List?) ?? const [])
        .whereType<Map>()
        .map((t) {
          final id = '${t['id'] ?? ''}'.trim();
          final title = '${t['title'] ?? ''}'.trim();
          return WeekTypeOption(id: id, title: title.isNotEmpty ? title : (fallbacks[id] ?? id));
        })
        .where((t) => t.id.isNotEmpty)
        .toList();
    return WeekMetaResult(categories: cats, types: types);
  }

  @override
  Future<List<ComicSummary>> getWeekFilter(String categoryId, {String typeId = 'manga'}) async {
    final raw = await _reqApi('/week/filter', query: {'id': categoryId, 'type': typeId});
    final list = (raw is Map ? raw['list'] as List? : null) ?? const [];
    return list.map((a) => _parseRawAlbum(Map<String, dynamic>.from(a))).toList();
  }

  static String _normalizeCategory(String category) {
    final c = category.trim();
    if (c.isEmpty || c == 'ALL') return '0';
    if (c == 'english_site') return 'meiman';
    if (c == 'doujin_cosplay') return 'another_cosplay';
    if (c == '禁漫汉化组') return '禁漫漢化組';
    return c;
  }

  @override
  Future<PagedComicsResult> getRanking(String type, {int page = 1, String category = '0'}) async {
    final cat = _normalizeCategory(category);
    if (cat == '禁漫漢化組') {
      final (time, orderBy) = switch (type) {
        'day' => ('t', 'mv'),
        'week' => ('w', 'mv'),
        'month' => ('m', 'mv'),
        'all' => ('a', 'mv'),
        'likes' => ('a', 'tf'),
        'latest' => ('a', 'mr'),
        _ => ('t', 'mv'),
      };
      return search('禁漫漢化組', type: 'all', page: page, orderBy: orderBy, time: time);
    }
    final o = switch (type) {
      'day' => 'mv_t',
      'week' => 'mv_w',
      'month' => 'mv_m',
      'all' => 'mv',
      'likes' => 'tf',
      'latest' => 'mr',
      _ => 'mv_t',
    };
    return _fetchVirtualPaged(
      'rank|$type|$cat',
      page,
      (upPage) => _reqApi(
        '/categories/filter',
        query: {'page': upPage, 'order': '', 'c': cat, 'o': o},
      ),
    );
  }

  @override
  Future<PagedComicsResult> getCategoryFilter({
    int page = 1,
    String time = 'a',
    String orderBy = 'mv',
    String category = '0',
    String? subCategory,
  }) async {
    final cat = _normalizeCategory(category);
    final safeOrder = (orderBy == 'tr' || orderBy == 'md') ? 'mv' : orderBy;
    if (cat == '禁漫漢化組') {
      return search('禁漫漢化組', type: 'all', page: page, orderBy: safeOrder, time: time);
    }
    final o = time == 'a' ? safeOrder : '${safeOrder}_$time';
    return _fetchVirtualPaged(
      'filter|$time|$safeOrder|$cat',
      page,
      (upPage) => _reqApi(
        '/categories/filter',
        query: {'page': upPage, 'order': '', 'c': cat, 'o': o},
      ),
    );
  }

  @override
  Future<PagedComicsResult> search(
    String query, {
    String type = 'all',
    int page = 1,
    String orderBy = 'mr',
    String time = 'a',
    String category = '0',
    String? subCategory,
  }) async {
    final mainTag = switch (type) {
      'work' => 1,
      'author' => 2,
      'tag' => 3,
      'actor' => 4,
      _ => 0,
    };
    final safeOrder = (orderBy == 'tr' || orderBy == 'md') ? 'mr' : orderBy;
    return _fetchVirtualPaged(
      'search|$query|$mainTag|$safeOrder|$time',
      page,
      (upPage) => _reqApi(
        '/search',
        query: {'main_tag': mainTag, 'search_query': query, 'page': upPage, 'o': safeOrder, 't': time},
      ),
    );
  }

  @override
  Future<List<CommentItemModel>> getForumComments({int page = 1}) async {
    final data = await _reqApi('/forum', query: {'mode': 'all', 'page': page});
    final list = (data['list'] as List?) ?? const [];
    return list.map((raw) => _parseRawComment(Map<String, dynamic>.from(raw))).toList();
  }

  @override
  Future<ComicDetail> getAlbumDetail(String albumId) =>
      _fetchAlbumDetailInternal(albumId, persistTagCache: true);

  Future<ComicDetail> _fetchAlbumDetailInternal(
    String albumId, {
    bool persistTagCache = true,
    bool isBackground = false,
  }) async {
    final cleanId = albumId.trim();
    if (!isBackground && cleanId.isNotEmpty) {
      final hit = _albumDetailCache[cleanId];
      if (hit != null && _clock().difference(hit.fetchedAt) < const Duration(seconds: 120)) {
        return hit.data;
      }
    }
    dynamic raw;
    try {
      raw = await _reqApi('/album', query: {'id': albumId}, isBackground: isBackground);
    } catch (e) {
      final msg = '$e';
      if (RegExp(r'不存在|未找到|not\s*found|invalid\s*album|404', caseSensitive: false).hasMatch(msg)) {
        throw AlbumNotFoundException(albumId);
      }
      rethrow;
    }
    if (raw is! Map || raw.isEmpty) {
      throw AlbumNotFoundException(albumId);
    }
    final d = Map<String, dynamic>.from(raw);
    final series = (d['series'] as List?) ?? const [];
    final rawName = '${d['name'] ?? ''}'.trim();
    if (rawName.isEmpty && series.isEmpty) {
      throw AlbumNotFoundException(albumId);
    }
    final episodes = series.isEmpty
        ? [ComicEpisode(photoId: albumId, index: 1, name: rawName)]
        : series
            .map(
              (s) => ComicEpisode(
                photoId: '${s['id']}',
                index: int.tryParse('${s['sort']}') ?? 1,
                name: '${s['name'] ?? ''}',
              ),
            )
            .toList();

    final covers = _coverUrls('${d['id']}');
    final detail = ComicDetail(
      albumId: '${d['id']}',
      title: '${d['name'] ?? ''}',
      authors: (d['author'] as List?)?.map((e) => '$e').toList() ?? const [],
      works: (d['works'] as List?)?.map((e) => '$e').toList() ?? const [],
      actors: (d['actors'] as List?)?.map((e) => '$e').toList() ?? const [],
      tags: (d['tags'] as List?)?.map((e) => '$e').toList() ?? const [],
      description: cleanCommentHtml('${d['description'] ?? ''}'),
      views: '${d['total_views'] ?? '0'}',
      likes: '${d['likes'] ?? '0'}',
      commentCount: int.tryParse('${d['comment_total'] ?? '0'}') ?? 0,
      pageCount: parseJsonInt(d['total_photos'] ?? d['page_count']),
      pubDate: '${d['pub_date'] ?? ''}',
      updateDate: '${d['update_date'] ?? ''}',
      coverUrl: covers.first,
      coverFallbacks: covers.skip(1).toList(),
      episodes: episodes,
      related: ((d['related_list'] as List?) ?? const [])
          .map((r) => _parseRawAlbum(Map<String, dynamic>.from(r)))
          .toList(),
      isFavorite: d['is_favorite'] == true,
      liked: d['liked'] == true,
    );
    if (_albumDetailCache.length >= 80) {
      _albumDetailCache.remove(_albumDetailCache.keys.first);
    }
    _albumDetailCache[detail.albumId] = (fetchedAt: _clock(), data: detail);
    if (persistTagCache) {
      unawaited(_saveAlbumTagsCache({detail.albumId: detail.tags}));
    } else {
      await _ensureAlbumTagsCacheLoaded();
      _albumTagsMemCache.remove(detail.albumId);
      _albumTagsMemCache[detail.albumId] = detail.tags;
    }
    return detail;
  }

  Future<void> _ensureAlbumTagsCacheLoaded() {
    return _albumTagsLoadFuture ??= () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_kAlbumTagsCache);
        if (raw == null || raw.isEmpty) return;
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is List) {
              _albumTagsMemCache.putIfAbsent(
                '$k',
                () => v.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList(),
              );
            }
          });
        }
      } catch (_) {}
    }();
  }

  Future<void> _saveAlbumTagsCache(Map<String, List<String>> additions) async {
    if (additions.isEmpty) return;
    await _ensureAlbumTagsCacheLoaded();
    additions.forEach((aid, tags) {
      final clean = aid.trim();
      if (clean.isEmpty) return;
      _albumTagsMemCache.remove(clean);
      _albumTagsMemCache[clean] = tags;
    });
    while (_albumTagsMemCache.length > 1000) {
      _albumTagsMemCache.remove(_albumTagsMemCache.keys.first);
    }
    // 2 秒防抖异步写盘，避免每次打开详情都同步编码整张千条缓存表阻塞返回
    _albumTagsSaveTimer?.cancel();
    _albumTagsSaveTimer = Timer(const Duration(seconds: 2), () {
      unawaited(() async {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_kAlbumTagsCache, jsonEncode(_albumTagsMemCache));
        } catch (_) {}
      }());
    });
  }

  @override
  Future<Map<String, List<String>>> fetchAlbumTagsBatch(
    List<String> albumIds, {
    Map<String, dynamic>? htmlHint,
  }) async {
    await _ensureAlbumTagsCacheLoaded();
    final cleanIds = albumIds.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet().toList();
    if (cleanIds.isEmpty) return const {};

    final result = <String, List<String>>{};
    final missing = <String>[];
    for (final aid in cleanIds) {
      final hit = _albumTagsMemCache[aid];
      if (hit != null) {
        result[aid] = hit;
      } else {
        missing.add(aid);
      }
    }

    if (missing.isEmpty || DateTime.now().isBefore(_tagEnrichBlockedUntil)) {
      return result;
    }

    final targets = missing.where((aid) => RegExp(r'^\d+$').hasMatch(aid)).take(12).toList();
    final fetched = <String, List<String>>{};
    var consecutiveFails = 0;

    for (final aid in targets) {
      if (DateTime.now().isBefore(_tagEnrichBlockedUntil)) break;
      // 前台有活跃请求时主动让路，避免后台补全标签抢占连接与限流配额
      if (_activeForegroundRequests > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      try {
        final detail = await _fetchAlbumDetailInternal(
          aid,
          persistTagCache: false,
          isBackground: true,
        );
        fetched[aid] = detail.tags;
        result[aid] = detail.tags;
        consecutiveFails = 0;
      } catch (_) {
        consecutiveFails += 1;
        if (consecutiveFails >= 3) {
          _tagEnrichBlockedUntil = DateTime.now().add(const Duration(seconds: 60));
        }
      }
    }

    if (fetched.isNotEmpty) {
      unawaited(_saveAlbumTagsCache(fetched));
    }
    return result;
  }

  static List<String> _extractImageNames(dynamic raw) {
    if (raw is List) {
      return raw.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList();
    }
    if (raw is Map) {
      return raw.values.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList();
    }
    return const [];
  }

  Future<int?> _fetchAndCacheScrambleId(String photoId) async {
    try {
      final html = await _reqApi(
        '/chapter_view_template',
        query: {
          'id': photoId,
          'mode': 'vertical',
          'page': '0',
          'app_img_shunt': '1',
          'express': 'off',
          'v': _clock().millisecondsSinceEpoch ~/ 1000,
        },
        secret: JmCrypto.appTokenSecret2,
        decodeData: false,
        isBackground: true,
      );
      final match = RegExp(r'var scramble_id = (\d+);').firstMatch('$html');
      final parsed = int.tryParse(match?.group(1) ?? '');
      if (parsed != null && parsed > 0) {
        _cachedScrambleId = parsed;
        _cachedScrambleIdAt = _clock();
        unawaited(() async {
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setInt(_kCachedScrambleId, parsed);
            await prefs.setInt(_kCachedScrambleIdAt, _cachedScrambleIdAt!.millisecondsSinceEpoch);
          } catch (_) {}
        }());
        return parsed;
      }
    } catch (_) {}
    return null;
  }

  @override
  Future<List<ChapterImageItem>> getChapterImages(String photoId) async {
    await _ensureSessionLoaded();
    Future<dynamic> fetchValidatedChapter() => _reqApi(
          '/chapter',
          query: {'id': photoId},
          validate: (decoded) => decoded is Map && _extractImageNames(decoded['images']).isNotEmpty,
        );

    final now = _clock();
    final hasValidCachedSid = _cachedScrambleId != null &&
        _cachedScrambleId! > 0 &&
        _cachedScrambleIdAt != null &&
        now.difference(_cachedScrambleIdAt!) < _scrambleIdTtl;

    final Future<int?>? scrambleFuture = hasValidCachedSid
        ? null
        : _fetchAndCacheScrambleId(photoId);

    dynamic rawChapter;
    try {
      rawChapter = await fetchValidatedChapter();
    } catch (_) {
      // If domains were stale or a node transiently returned empty images, force one quick setting refresh & retry.
      _domainsInitialized = false;
      _lastInitAttempt = null;
      try {
        rawChapter = await fetchValidatedChapter();
      } catch (_) {
        rawChapter = await _reqApi('/chapter', query: {'id': photoId});
      }
    }

    if (rawChapter is! Map || rawChapter.isEmpty) {
      throw Exception('章节数据为空 (photoId=$photoId)');
    }
    final d = Map<String, dynamic>.from(rawChapter);
    final int scrambleId;
    if (hasValidCachedSid) {
      scrambleId = _cachedScrambleId!;
    } else if (_cachedScrambleId != null && _cachedScrambleId! > 0) {
      // 存在过期缓存时先直接放行首图加载，让模板刷新在后台完成
      scrambleId = _cachedScrambleId!;
      if (scrambleFuture != null) unawaited(scrambleFuture);
    } else {
      scrambleId = (await scrambleFuture) ?? 220980;
    }
    final hosts = _orderedImageDomains;
    final imgHost = (_pinnedImageDomains.isNotEmpty && hosts.isNotEmpty && !_isHostDemoted(hosts.first))
        ? hosts.first
        : hosts[Random().nextInt(min(2, hosts.length))];
    final images = _extractImageNames(d['images']);
    if (images.isEmpty) {
      throw Exception('章节暂无图片 (photoId=$photoId)');
    }

    return List.generate(images.length, (idx) {
      final filename = images[idx];
      return ChapterImageItem(
        index: idx + 1,
        url: 'https://$imgHost/media/photos/$photoId/$filename',
        scrambleId: scrambleId,
      );
    });
  }

  @override
  Future<List<CommentItemModel>> getComments(String albumId, {int page = 1}) async {
    final data = await _reqApi('/forum', query: {'mode': 'manhua', 'aid': albumId, 'page': page});
    final list = (data['list'] as List?) ?? const [];
    return list.map((raw) => _parseRawComment(Map<String, dynamic>.from(raw))).toList();
  }

  Future<({Uint8List bytes, int scrambleNum})> _fetchImageFromSingleUrl(
    ChapterImageItem item,
    String targetUrl, {
    required CancelToken? cancelToken,
  }) async {
    final host = Uri.tryParse(targetUrl)?.host ?? '';
    final sw = Stopwatch()..start();
    try {
      final resp = await _dio.get<List<int>>(
        targetUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.bytes,
          sendTimeout: const Duration(seconds: 6),
          receiveTimeout: const Duration(seconds: 12),
          headers: {
            'X-Requested-With': 'com.JMComic3.app',
            'Referer': 'https://${_orderedApiDomains.first}',
          },
        ),
      );
      sw.stop();
      final data = resp.data;
      final raw = (data == null || data.isEmpty)
          ? Uint8List(0)
          : (data is Uint8List ? data : Uint8List.fromList(data));
      final contentType = resp.headers.value(Headers.contentTypeHeader);
      if (raw.isEmpty || !JmImageDecoder.isSupportedImageBytes(raw, contentType: contentType)) {
        _demoteImageHost(host);
        throw FormatException(
          'Invalid image payload (${contentType ?? 'unknown'}, ${raw.length}B) from $host',
        );
      }
      _imageHealth.recordSuccess(host, latencyMs: sw.elapsedMilliseconds);
      final num = JmImageDecoder.getNumByUrl(item.scrambleId, targetUrl);
      return (bytes: raw, scrambleNum: num);
    } on _JmApiBusinessException {
      sw.stop();
      rethrow;
    } on DioException catch (e) {
      sw.stop();
      if (CancelToken.isCancel(e)) rethrow;
      _demoteImageHost(host);
      rethrow;
    } catch (_) {
      sw.stop();
      _demoteImageHost(host);
      rethrow;
    }
  }

  /// Races the top two CDN candidates for a foreground page: launches [secondaryUrl]
  /// after [_foregroundHedgeDelay] if [primaryUrl] hasn't returned yet, returning
  /// whichever finishes first and cancelling the loser without demoting healthy hosts.
  Future<({({Uint8List bytes, int scrambleNum})? value, Object? lastError})> _fetchHedgedPair(
    ChapterImageItem item,
    String primaryUrl,
    String secondaryUrl, {
    required CancelToken? parentToken,
  }) async {
    final primaryToken = CancelToken();
    final secondaryToken = CancelToken();
    final winner = Completer<({({Uint8List bytes, int scrambleNum})? value, Object? lastError})>();
    Object? lastErr;
    var finishedCount = 0;
    var secondaryStarted = false;
    Timer? hedgeTimer;

    void cancelChild(CancelToken child, String reason) {
      if (!child.isCancelled) {
        child.cancel(reason);
      }
    }

    if (parentToken != null) {
      parentToken.whenCancel.then((_) {
        hedgeTimer?.cancel();
        cancelChild(primaryToken, 'parent cancelled');
        cancelChild(secondaryToken, 'parent cancelled');
        if (!winner.isCompleted) {
          winner.completeError(
            DioException.requestCancelled(
              requestOptions: RequestOptions(path: primaryUrl),
              reason: 'cancelled',
            ),
          );
        }
      }, onError: (_) {});
    }

    void launchSecondary() {
      if (secondaryStarted || winner.isCompleted || (parentToken?.isCancelled ?? false)) {
        return;
      }
      secondaryStarted = true;
      unawaited(
        _fetchImageFromSingleUrl(item, secondaryUrl, cancelToken: secondaryToken).then((res) {
          hedgeTimer?.cancel();
          if (!winner.isCompleted) {
            cancelChild(primaryToken, 'hedged winner');
            winner.complete((value: res, lastError: null));
          }
        }).catchError((Object err, StackTrace st) {
          if (parentToken?.isCancelled ?? false) {
            if (!winner.isCompleted) winner.completeError(err, st);
            return;
          }
          if (err is DioException && CancelToken.isCancel(err)) {
            return;
          }
          lastErr = err;
          finishedCount++;
          if (finishedCount >= 2 && !winner.isCompleted) {
            winner.complete((value: null, lastError: lastErr));
          }
        }),
      );
    }

    hedgeTimer = Timer(_foregroundHedgeDelay, launchSecondary);

    unawaited(
      _fetchImageFromSingleUrl(item, primaryUrl, cancelToken: primaryToken).then((res) {
        hedgeTimer?.cancel();
        if (!winner.isCompleted) {
          if (secondaryStarted) {
            cancelChild(secondaryToken, 'hedged winner');
          }
          winner.complete((value: res, lastError: null));
        }
      }).catchError((Object err, StackTrace st) {
        hedgeTimer?.cancel();
        if (parentToken?.isCancelled ?? false) {
          if (!winner.isCompleted) winner.completeError(err, st);
          return;
        }
        if (err is DioException && CancelToken.isCancel(err)) {
          return;
        }
        lastErr = err;
        finishedCount++;
        if (!secondaryStarted) {
          launchSecondary();
        } else if (finishedCount >= 2 && !winner.isCompleted) {
          winner.complete((value: null, lastError: lastErr));
        }
      }),
    );

    final result = await winner.future;
    hedgeTimer.cancel();
    return result;
  }

  @override
  Future<({Uint8List bytes, int scrambleNum})> fetchChapterImageRaw(
    ChapterImageItem item, {
    CancelToken? cancelToken,
    bool foreground = false,
  }) async {
    final uri = Uri.tryParse(item.url);
    final candidateUrls = <String>[];
    final seenUrls = <String>{};
    if (uri != null && uri.path.isNotEmpty) {
      final ordered = _orderedImageDomains;
      if (uri.host.isNotEmpty && !_isHostDemoted(uri.host) && seenUrls.add(item.url)) {
        candidateUrls.add(item.url);
      }
      for (final domain in ordered) {
        final nextUrl = uri.replace(host: domain).toString();
        if (seenUrls.add(nextUrl)) {
          candidateUrls.add(nextUrl);
        }
      }
    }
    if (candidateUrls.isEmpty) {
      candidateUrls.add(item.url);
    }

    if (cancelToken?.isCancelled ?? false) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: candidateUrls.first),
        reason: 'cancelled',
      );
    }

    var startIdx = 0;
    Object? lastErr;
    if (foreground && candidateUrls.length >= 2) {
      try {
        final hedged = await _fetchHedgedPair(
          item,
          candidateUrls[0],
          candidateUrls[1],
          parentToken: cancelToken,
        );
        if (hedged.value != null) return hedged.value!;
        lastErr = hedged.lastError ?? lastErr;
        startIdx = 2;
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        lastErr = e;
        startIdx = 2;
      } catch (e) {
        lastErr = e;
        startIdx = 2;
      }
    }

    for (var i = startIdx; i < candidateUrls.length; i++) {
      final targetUrl = candidateUrls[i];
      if (cancelToken?.isCancelled ?? false) {
        throw DioException.requestCancelled(requestOptions: RequestOptions(path: targetUrl), reason: 'cancelled');
      }
      try {
        return await _fetchImageFromSingleUrl(
          item,
          targetUrl,
          cancelToken: cancelToken,
        );
      } on _JmApiBusinessException {
        rethrow;
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        lastErr = e;
      } catch (e) {
        lastErr = e;
      }
    }
    throw Exception('图片加载失败: $lastErr');
  }

  @override
  Future<Uint8List> fetchChapterImageBytes(
    ChapterImageItem item, {
    CancelToken? cancelToken,
    bool fastDecode = false,
  }) async {
    final res = await fetchChapterImageRaw(item, cancelToken: cancelToken);
    return JmImageDecoder.decodeStrips(res.bytes, res.scrambleNum, fastBmp: fastDecode);
  }

  // ---------- 账号认证 / 收藏 / 每日签到（直连 APP 端协议） ----------

  @override
  Future<UserAccountStatus> login(String username, String password) async {
    final cleanUser = username.trim();
    final startGen = _authGeneration;
    var loginDomain = '';
    final res = await _reqApi(
      '/login',
      get: false,
      formData: {'username': cleanUser, 'password': password},
      allowAvsUpdate: true,
      onSuccessDomain: (dom) => loginDomain = dom,
    );
    if (res is! Map) {
      throw Exception('登录响应格式异常');
    }
    if (_authGeneration != startGen) {
      _cookies.clear();
      throw const SessionExpiredException('登录期间账号状态已变更，请重试');
    }
    final data = Map<String, dynamic>.from(res);
    final avs = '${data['s'] ?? ''}'.trim();
    if (avs.isNotEmpty) {
      _cookies['AVS'] = avs;
    }
    if (loginDomain.isNotEmpty) {
      _sessionDomain = loginDomain;
      if (_pinnedApiDomains.isEmpty) {
        _apiDomains = _mergePinnedFirst([loginDomain], _apiDomains);
        _apiHealth.setPreferredLeader(loginDomain);
      }
    }
    final status = UserAccountStatus(
      isLoggedIn: true,
      uid: '${data['uid'] ?? ''}',
      username: '${data['username'] ?? cleanUser}',
      levelName: '${data['level_name'] ?? ''}',
      level: parseJsonInt(data['level'], 1),
      coin: parseJsonInt(data['coin']),
      exp: '${data['exp'] ?? '0'}',
      expPercent: parseJsonDouble(data['expPercent'] ?? data['exp_percent']),
      favoritesCount: parseJsonInt(data['album_favorites']),
      favoritesMax: parseJsonInt(data['album_favorites_max']),
    );
    _username = cleanUser;
    _password = password;
    _account = status;
    _albumDetailCache.clear();
    _pagedCache.clear();
    await _persistSession(
      status,
      loginUsername: cleanUser,
      loginPassword: password,
    );
    return status;
  }

  @override
  Future<void> logout() async {
    await _ensureSessionLoaded();
    _authGeneration += 1;
    _cookies.clear();
    _sessionDomain = '';
    _username = '';
    _password = '';
    _account = UserAccountStatus.empty;
    _albumDetailCache.clear();
    _pagedCache.clear();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kUsername);
    await prefs.remove(_kLegacyPassword);
    await prefs.remove(_kAvs);
    await prefs.remove(_kCookies);
    await prefs.remove(_kSessionDomain);
    await prefs.remove(_kProfile);
    await _credentialStore.deleteDirectSessionPassword();
  }

  @override
  Future<UserAccountStatus> getUserStatus() async {
    await _ensureSessionLoaded();
    return _account;
  }

  Future<bool> _trySilentRelogin() {
    final existing = _reloginFuture;
    if (existing != null) return existing;
    final future = () async {
      await _ensureSessionLoaded();
      final startGen = _authGeneration;
      final user = _username.trim().isNotEmpty ? _username.trim() : _account.username.trim();
      var pass = _password;
      if (pass.isEmpty) {
        pass = (await _credentialStore.readDirectSessionPassword()) ?? '';
        if (_authGeneration == startGen) {
          _password = pass;
        }
      }
      if (user.isEmpty || pass.isEmpty || _authGeneration != startGen) {
        return false;
      }
      try {
        await login(user, pass);
        return _authGeneration == startGen;
      } catch (_) {
        return false;
      }
    }();
    _reloginFuture = future;
    future.whenComplete(() {
      if (identical(_reloginFuture, future)) {
        _reloginFuture = null;
      }
    });
    return future;
  }

  bool _isAuthError(Object error) {
    if (error is SessionExpiredException) return true;
    if (error is DioException && error.response?.statusCode == 401) {
      return true;
    }
    final msg = '$error'.toLowerCase();
    return msg.contains('401') ||
        msg.contains('登入') ||
        msg.contains('登录') ||
        msg.contains('登錄') ||
        msg.contains('unauthorized');
  }

  Future<T> _runAuthed<T>(Future<T> Function() action) async {
    await _ensureSessionLoaded();
    if (!_account.isLoggedIn) {
      throw const SessionExpiredException('请先登录 JM 账号');
    }
    var relogged = false;
    if ((_cookies['AVS'] ?? '').isEmpty) {
      relogged = await _trySilentRelogin();
    }
    try {
      return await action();
    } catch (e) {
      if (_isAuthError(e)) {
        if (!relogged && await _trySilentRelogin()) {
          try {
            return await action();
          } catch (retryErr) {
            if (_isAuthError(retryErr)) {
              throw const SessionExpiredException();
            }
            rethrow;
          }
        }
        throw const SessionExpiredException();
      }
      rethrow;
    }
  }

  @override
  Future<FavoritePageResult> getFavorites({
    int page = 1,
    String folderId = '0',
    String orderBy = 'mr',
  }) async {
    return _runAuthed(() async {
      final raw = await _reqApi(
        '/favorite',
        query: {'page': page, 'folder_id': folderId, 'o': orderBy},
      );
      if (raw is! Map) {
        return const FavoritePageResult();
      }
      var parsed = _parseFavoriteMap(Map<String, dynamic>.from(raw));
      if (parsed.albums.isEmpty &&
          parsed.folders.isEmpty &&
          _account.favoritesCount > 0 &&
          await _trySilentRelogin()) {
        final retryData = await _reqApi(
          '/favorite',
          query: {'page': page, 'folder_id': folderId, 'o': orderBy},
        );
        if (retryData is Map) {
          parsed = _parseFavoriteMap(Map<String, dynamic>.from(retryData));
        }
      }
      return parsed;
    });
  }

  FavoritePageResult _parseFavoriteMap(Map<String, dynamic> map) {
    final list = (map['list'] as List?) ?? const [];
    final albums = list.map((a) => _parseRawAlbum(Map<String, dynamic>.from(a))).toList();

    final rawFolders = map['folder_list'];
    final Iterable<dynamic> folderItems = switch (rawFolders) {
      List l => l,
      Map m => m.values,
      _ => const [],
    };
    final folders = <FavoriteFolder>[];
    for (final f in folderItems) {
      if (f is! Map) continue;
      final fm = Map<String, dynamic>.from(f);
      final fid = '${fm['FID'] ?? fm['fid'] ?? fm['id'] ?? fm['0'] ?? ''}'.trim();
      final name = '${fm['name'] ?? fm['folder_name'] ?? fm['2'] ?? ''}'.trim();
      if (fid.isNotEmpty && name.isNotEmpty) {
        folders.add(FavoriteFolder(folderId: fid, name: name));
      }
    }

    final total = int.tryParse('${map['total'] ?? albums.length}') ?? albums.length;
    final count = int.tryParse('${map['count'] ?? 20}') ?? 20;
    final pageCount = count > 0 ? max(1, (total / count).ceil()) : 1;

    return FavoritePageResult(
      albums: albums,
      folders: folders,
      total: total,
      pageCount: pageCount,
    );
  }

  Future<void> _toggleFavorite(
    String albumId, {
    required String expectedType,
    String folderId = '0',
    bool allowMoveToFolder = false,
  }) {
    final form = <String, dynamic>{
      'aid': albumId,
      if (folderId.isNotEmpty && folderId != '0') 'fid': folderId,
    };
    return _runAuthed(() async {
      final res = Map<String, dynamic>.from(
        await _reqApi('/favorite', get: false, formData: form),
      );
      final actualType = '${res['type'] ?? ''}';
      if (actualType == expectedType) return;
      if (actualType == 'add' || actualType == 'remove') {
        // 移动端 /favorite 为 Toggle 接口；若目标为加入/移动收藏夹且首次返回 remove，再请求一次即可写入目标 fid
        final second = Map<String, dynamic>.from(
          await _reqApi('/favorite', get: false, formData: form),
        );
        if (allowMoveToFolder &&
            expectedType == 'add' &&
            actualType == 'remove' &&
            '${second['type'] ?? ''}' == 'add') {
          return;
        }
      }
      throw Exception(res['msg'] ?? '收藏状态与预期不符');
    });
  }

  @override
  Future<void> addFavorite(String albumId, {String folderId = '0'}) async {
    await _toggleFavorite(
      albumId,
      expectedType: 'add',
      folderId: folderId,
      allowMoveToFolder: true,
    );
    _albumDetailCache.remove(albumId.trim());
  }

  @override
  Future<void> removeFavorite(String albumId) async {
    await _toggleFavorite(albumId, expectedType: 'remove');
    _albumDetailCache.remove(albumId.trim());
  }

  void _checkFolderOpResponse(dynamic res, String fallbackMsg) {
    if (res is Map) {
      final status = '${res['status'] ?? ''}'.trim().toLowerCase();
      if (status.isNotEmpty && status != 'ok') {
        final msg = '${res['msg'] ?? ''}'.trim();
        throw Exception(msg.isNotEmpty ? msg : fallbackMsg);
      }
    }
  }

  Future<bool> _ensureAlbumFavorited(String albumId) async {
    bool? wasFav;
    try {
      final rawDetail = await _reqApi('/album', query: {'id': albumId});
      if (rawDetail is Map && rawDetail['is_favorite'] is bool) {
        wasFav = rawDetail['is_favorite'] as bool;
      }
    } catch (_) {
      wasFav = null;
    }

    if (wasFav == true) return true;

    final res = await _reqApi('/favorite', get: false, formData: {'aid': albumId});
    final typeStr = res is Map ? '${res['type'] ?? ''}'.trim().toLowerCase() : '';
    if (typeStr == 'remove') {
      await _reqApi('/favorite', get: false, formData: {'aid': albumId});
      return true;
    }
    return false;
  }

  @override
  Future<void> manageFavoriteFolder({
    required String type,
    String? folderId,
    String? folderName,
    String? albumId,
  }) {
    return _runAuthed(() async {
      final op = type.trim().toLowerCase() == 'rename' ? 'edit' : type.trim().toLowerCase();
      if (op == 'move' && albumId != null && albumId.isNotEmpty) {
        await _ensureAlbumFavorited(albumId);
      }
      final res = await _reqApi(
        '/favorite_folder',
        get: false,
        formData: {
          'type': op,
          if (folderId != null && folderId.isNotEmpty) 'folder_id': folderId,
          if (folderName != null && folderName.isNotEmpty) 'folder_name': folderName,
          if (albumId != null && albumId.isNotEmpty) 'aid': albumId,
        },
      );
      _checkFolderOpResponse(res, '收藏夹操作失败');
      if (albumId != null && albumId.trim().isNotEmpty) {
        _albumDetailCache.remove(albumId.trim());
      }
    });
  }

  static List<FavoriteTagItem> parseTagFavorites(dynamic raw) {
    if (raw is! Map) return const [];
    final list = (raw['list'] as List?) ?? const [];
    final out = <FavoriteTagItem>[];
    final seen = <String>{};
    for (final item in list) {
      if (item is! Map) continue;
      final parsed = FavoriteTagItem.fromJson(Map<String, dynamic>.from(item));
      if (parsed.tag.isNotEmpty && seen.add(parsed.tag)) {
        out.add(parsed);
      }
    }
    return out;
  }

  @override
  Future<List<FavoriteTagItem>> getFavoriteTags() {
    return _runAuthed(() async {
      final raw = await _reqApi('/tags_favorite');
      return parseTagFavorites(raw);
    });
  }

  Future<List<FavoriteTagItem>> _updateFavoriteTags(String opType, List<String> tags) {
    final cleaned = <String>[];
    final seen = <String>{};
    for (final t in tags) {
      final v = t.trim();
      if (v.isNotEmpty && seen.add(v)) {
        cleaned.add(v);
      }
    }
    if (cleaned.isEmpty) {
      throw Exception('标签不能为空');
    }
    return _runAuthed(() async {
      final res = await _reqApi(
        '/tags_favorite_update',
        get: false,
        formData: {'type': opType, 'tags': cleaned.join(',')},
      );
      if (res is Map) {
        final status = '${res['status'] ?? ''}'.trim().toLowerCase();
        if (status != 'ok') {
          final msg = '${res['msg'] ?? ''}'.trim();
          throw Exception(msg.isNotEmpty ? msg : '更新云端收藏标签失败');
        }
      }
      return getFavoriteTags();
    });
  }

  @override
  Future<List<FavoriteTagItem>> addFavoriteTags(List<String> tags) {
    return _updateFavoriteTags('add', tags);
  }

  @override
  Future<List<FavoriteTagItem>> removeFavoriteTags(List<String> tags) {
    return _updateFavoriteTags('remove', tags);
  }

  @override
  Future<DailyCheckinInfo> getDailyInfo() {
    return _runAuthed(() async {
      if (_account.uid.isEmpty) {
        throw Exception('请先登录 JM 账号');
      }
      final raw = await _reqApi('/daily', query: {'user_id': _account.uid});
      if (raw is! Map) {
        return const DailyCheckinInfo();
      }
      final d = Map<String, dynamic>.from(raw);
      final days = <DailyDayStatus>[];
      for (final week in (d['record'] as List?) ?? const []) {
        if (week is! List) continue;
        for (final cell in week) {
          if (cell is! Map) continue;
          final label = '${cell['date'] ?? ''}'.trim();
          if (label.isEmpty) continue;
          days.add(
            DailyDayStatus(
              day: parseJsonInt(label),
              label: label,
              signed: cell['signed'] is bool ? cell['signed'] as bool : null,
              bonus: cell['bonus'] == true,
            ),
          );
        }
      }
      return DailyCheckinInfo(
        dailyId: '${d['daily_id'] ?? ''}',
        eventName: '${d['event_name'] ?? '每日签到'}',
        progressText: '${d['currentProgress'] ?? ''}',
        streakDays: days.where((e) => e.signed == true).length,
        threeDaysCoin: '${d['three_days_coin'] ?? ''}',
        threeDaysExp: '${d['three_days_exp'] ?? ''}',
        sevenDaysCoin: '${d['seven_days_coin'] ?? ''}',
        sevenDaysExp: '${d['seven_days_exp'] ?? ''}',
        days: days,
      );
    });
  }

  @override
  Future<CheckinResult> dailyCheckin() {
    return _runAuthed(() async {
      if (_account.uid.isEmpty) {
        throw Exception('请先登录 JM 账号');
      }
      final daily = Map<String, dynamic>.from(
        await _reqApi('/daily', query: {'user_id': _account.uid}),
      );
      final dailyId = '${daily['daily_id'] ?? ''}';
      if (dailyId.isEmpty) {
        throw Exception('无法获取签到任务 ID');
      }
      final chk = Map<String, dynamic>.from(
        await _reqApi('/daily_chk', get: false, formData: {'user_id': _account.uid, 'daily_id': dailyId}),
      );
      final msg = '${chk['msg'] ?? '签到完成'}';
      final already = msg.contains('簽到過') || msg.contains('签到过');
      return CheckinResult(alreadyCheckedIn: already, message: msg);
    });
  }

  static bool _parseBoolValue(dynamic raw) {
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    if (raw is String) {
      final s = raw.trim().toLowerCase();
      return s == 'true' || s == '1' || s == 'yes';
    }
    if (raw is Map) {
      for (final k in const ['tracking', 'is_tracking', 'sertracking', 'status', 'result']) {
        if (raw.containsKey(k)) return _parseBoolValue(raw[k]);
      }
    }
    return false;
  }

  @override
  Future<CloudTrackingPageResult> getCloudTrackingList({int page = 1}) {
    return _runAuthed(() async {
      final raw = await _reqApi('/album_tracking', get: false, formData: {'page': '$page'});
      final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
      final total = parseJsonInt(d['totalCnt'] ?? d['total'], 0);
      final items = <CloudTrackingItemModel>[];
      for (final entry in (d['item'] as List?) ?? const []) {
        if (entry is! Map) continue;
        final m = Map<String, dynamic>.from(entry);
        final aid = '${m['id'] ?? m['album_id'] ?? ''}'.trim();
        if (aid.isEmpty) continue;
        final covers = _coverUrls(aid);
        items.add(CloudTrackingItemModel(
          albumId: aid,
          title: cleanCommentHtml('${m['name'] ?? m['title'] ?? ''}'),
          coverUrl: covers.first,
          coverFallbacks: covers.skip(1).toList(),
          updateAt: '${m['update_at'] ?? ''}'.trim(),
        ));
      }
      return CloudTrackingPageResult(
        total: max(total, items.length),
        page: page,
        items: items,
      );
    });
  }

  @override
  Future<bool> getCloudTrackingStatus(String albumId) {
    return _runAuthed(() async {
      final raw = await _reqApi('/album_sertracking', query: {'id': albumId});
      return _parseBoolValue(raw);
    });
  }

  @override
  Future<bool> toggleCloudTracking(String albumId) {
    return _runAuthed(() async {
      await _reqApi('/album_sertracking', get: false, formData: {'id': albumId});
      return getCloudTrackingStatus(albumId);
    });
  }

  Map<String, String> get _imageHeaders => {
        'X-Requested-With': 'com.JMComic3.app',
        'Referer': 'https://${_orderedApiDomains.first}',
      };

  List<String> _resolveAssetUrls(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return const [];
    final ordered = _orderedImageDomains;
    if (!s.startsWith('http://') && !s.startsWith('https://') && !s.startsWith('//')) {
      final cleanPath = s.replaceFirst(RegExp(r'^/+'), '');
      return ordered.take(3).map((host) => 'https://$host/$cleanPath').toList();
    }
    final normalized = s.startsWith('//') ? 'https:$s' : s;
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.host.isEmpty || uri.path.isEmpty) {
      return [normalized];
    }
    final primaryHost = uri.host.trim();
    final canRewriteHost = uri.path.startsWith('/media/') || _imageDomains.contains(primaryHost);
    if (!canRewriteHost) {
      return [normalized];
    }

    final out = <String>[];
    final seen = <String>{};
    void addCandidate(String url) {
      if (url.isNotEmpty && seen.add(url)) {
        out.add(url);
      }
    }

    final pinnedSet = _pinnedImageDomains.map((h) => h.trim()).where((h) => h.isNotEmpty).toSet();
    final primaryDemoted = _isHostDemoted(primaryHost);
    final preferPinnedFirst = pinnedSet.isNotEmpty &&
        !pinnedSet.contains(primaryHost) &&
        pinnedSet.any((h) => !_isHostDemoted(h));

    if (preferPinnedFirst) {
      for (final host in ordered) {
        if (pinnedSet.contains(host) && !_isHostDemoted(host)) {
          addCandidate(uri.replace(host: host).toString());
          break;
        }
      }
      if (!primaryDemoted && out.length < 3) {
        addCandidate(normalized);
      }
    } else if (!primaryDemoted) {
      addCandidate(normalized);
    }
    for (final host in ordered) {
      if (out.length >= 3) break;
      if (!_isHostDemoted(host)) {
        addCandidate(uri.replace(host: host).toString());
      }
    }
    if (out.isEmpty || (primaryDemoted && out.length < 3)) {
      addCandidate(normalized);
    }
    for (final host in ordered) {
      if (out.length >= 3) break;
      addCandidate(uri.replace(host: host).toString());
    }
    return out;
  }

  String _resolveAssetUrl(String raw) {
    final urls = _resolveAssetUrls(raw);
    return urls.isNotEmpty ? urls.first : '';
  }

  NovelSummaryModel _parseDirectNovelSummary(Map<String, dynamic> m) {
    final rawImg = '${m['image'] ?? m['pic_s'] ?? m['images'] ?? ''}';
    final covers = _resolveAssetUrls(rawImg);
    return NovelSummaryModel(
      id: '${m['id'] ?? m['nid'] ?? ''}'.trim(),
      name: cleanCommentHtml('${m['name'] ?? m['title'] ?? ''}'),
      author: cleanCommentHtml('${m['author'] ?? ''}'),
      coverUrl: covers.isNotEmpty ? covers.first : '',
      coverFallbacks: covers.length > 1 ? covers.skip(1).toList() : const [],
      coverHeaders: covers.isNotEmpty ? _imageHeaders : const {},
      liked: m['liked'] == true,
      isFavorite: m['is_favorite'] is bool ? m['is_favorite'] as bool : null,
      updateAt: '${m['update_at'] ?? m['chapter_update_at'] ?? ''}'.trim(),
      likes: '${m['likes'] ?? '0'}',
      lastChapterIndex: '${m['last_chapter_index'] ?? ''}',
      lastChapterTitle: cleanCommentHtml('${m['last_chapter_title'] ?? ''}'),
    );
  }

  @override
  Future<({List<NovelSummaryModel> novels, int total, int page})> getNovelList({
    String order = 'mr',
    int page = 1,
  }) async {
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final raw = await _reqApi('/novels', query: {'o': order, 't': '$ts', 'page': page});
    final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final list = ((d['list'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseDirectNovelSummary(Map<String, dynamic>.from(e)))
        .where((e) => e.id.isNotEmpty)
        .toList();
    return (novels: list, total: max(parseJsonInt(d['total'], 0), list.length), page: page);
  }

  @override
  Future<({List<NovelSummaryModel> novels, int total, int page})> searchNovels(
    String query, {
    int page = 1,
  }) async {
    final raw = await _reqApi('/search_novels', query: {'search_query': query, 'page': page});
    final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final list = ((d['list'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseDirectNovelSummary(Map<String, dynamic>.from(e)))
        .where((e) => e.id.isNotEmpty)
        .toList();
    return (novels: list, total: max(parseJsonInt(d['total'], 0), list.length), page: page);
  }

  @override
  Future<NovelDetailModel> getNovelDetail(String novelId) async {
    final raw = await _reqApi('/novel', query: {'nid': novelId});
    final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final chapters = <NovelChapterMetaModel>[];
    var idx = 0;
    for (final entry in (d['series'] as List?) ?? const []) {
      if (entry is! Map) continue;
      idx++;
      final m = Map<String, dynamic>.from(entry);
      chapters.add(NovelChapterMetaModel(
        ncid: '${m['NCID'] ?? m['ncid'] ?? m['id'] ?? ''}',
        title: cleanCommentHtml('${m['title'] ?? m['name'] ?? '第 $idx 章'}'),
        sort: '${m['sort'] ?? idx}',
        createdAt: '${m['created_at'] ?? ''}',
        isNeedBuyNc: '${m['is_need_buy_nc'] ?? '0'}' == '1',
        isNeedLogin: '${m['is_need_login'] ?? '0'}' == '1',
        isNew: m['new'] == true,
        purchased: m['purchased'] == true,
      ));
    }
    final related = ((d['related_list'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseDirectNovelSummary(Map<String, dynamic>.from(e)))
        .toList();
    final comments = ((d['comment_total'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseRawComment(Map<String, dynamic>.from(e)))
        .toList();
    final covers = _resolveAssetUrls('${d['images'] ?? d['image'] ?? ''}');
    return NovelDetailModel(
      id: '${d['id'] ?? novelId}',
      name: cleanCommentHtml('${d['name'] ?? ''}'),
      coverUrl: covers.isNotEmpty ? covers.first : '',
      coverFallbacks: covers.length > 1 ? covers.skip(1).toList() : const [],
      coverHeaders: covers.isNotEmpty ? _imageHeaders : const {},
      description: cleanCommentHtml('${d['description'] ?? ''}'),
      totalViews: '${d['total_views'] ?? '0'}',
      likes: '${d['likes'] ?? '0'}',
      isEnd: '${d['is_end'] ?? '0'}' == '1',
      serialStatus: cleanCommentHtml('${d['serial_status'] ?? ''}'),
      author: cleanCommentHtml('${d['author'] ?? ''}'),
      tags: ((d['tags'] as List?) ?? const []).map((e) => cleanCommentHtml('$e')).where((e) => e.isNotEmpty).toList(),
      liked: d['liked'] == true,
      isFavorite: d['is_favorite'] is bool ? d['is_favorite'] as bool : null,
      chapters: chapters,
      related: related,
      comments: comments,
    );
  }

  @override
  Future<NovelChapterContentModel> getNovelChapter(String chapterId, {String lang = '0'}) async {
    final raw = await _reqApi('/novelchapters', query: {'ncid': chapterId, 'lang': lang});
    final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final contentText = cleanCommentHtml('${d['content'] ?? ''}');
    final paragraphs = contentText.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    return NovelChapterContentModel(
      ncid: '${d['ncid'] ?? chapterId}',
      nid: '${d['nid'] ?? ''}',
      name: cleanCommentHtml('${d['name'] ?? ''}'),
      title: cleanCommentHtml('${d['title'] ?? ''}'),
      contentText: contentText,
      paragraphs: paragraphs,
      adddt: '${d['adddt'] ?? ''}',
    );
  }

  @override
  Future<void> toggleNovelLike(String novelId) {
    return _runAuthed(() async {
      await _reqApi('/like', get: false, formData: {'id': novelId, 'like_type': 'novel'});
    });
  }

  Future<bool> _ensureNovelFavorited(String novelId) async {
    bool? wasFav;
    try {
      final rawDetail = await _reqApi('/novel', query: {'nid': novelId});
      if (rawDetail is Map && rawDetail['is_favorite'] is bool) {
        wasFav = rawDetail['is_favorite'] as bool;
      }
    } catch (_) {
      wasFav = null;
    }

    if (wasFav == true) return true;

    final res = await _reqApi('/novel_favorites', get: false, formData: {'nid': novelId});
    final typeStr = res is Map ? '${res['type'] ?? ''}'.trim().toLowerCase() : '';
    if (typeStr == 'remove') {
      await _reqApi('/novel_favorites', get: false, formData: {'nid': novelId});
      return true;
    }
    return false;
  }

  @override
  Future<void> toggleNovelFavorite(String novelId, {String? folderId}) {
    return _runAuthed(() async {
      if (folderId == null) {
        await _reqApi('/novel_favorites', get: false, formData: {'nid': novelId});
        return;
      }
      final wasFav = await _ensureNovelFavorited(novelId);
      final targetFid = folderId.trim();
      if ((targetFid.isNotEmpty && targetFid != '0') || wasFav) {
        await _reqApi(
          '/novel_favorites_folder',
          get: false,
          formData: {
            'type': 'move',
            'folder_id': targetFid.isNotEmpty ? targetFid : '0',
            'nid': novelId,
          },
        );
      }
    });
  }

  @override
  Future<NovelFavoritesPageResult> getNovelFavorites({
    int page = 1,
    String folderId = '',
    String order = 'mr',
  }) {
    return _runAuthed(() async {
      final raw = await _reqApi(
        '/novel_favorites',
        query: {
          'page': page,
          'o': order,
          if (folderId.isNotEmpty && folderId != '0') 'folder_id': folderId,
        },
      );
      final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
      final novels = ((d['list'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => _parseDirectNovelSummary(Map<String, dynamic>.from(e)))
          .toList();
      final folders = <FavoriteFolder>[];
      final rawFolders = d['folder_list'];
      final Iterable<dynamic> folderEntries = switch (rawFolders) {
        List l => l,
        Map m => m.values,
        _ => const [],
      };
      for (final f in folderEntries) {
        if (f is! Map) continue;
        final fm = Map<String, dynamic>.from(f);
        final fid = '${fm['FID'] ?? fm['fid'] ?? fm['folder_id'] ?? fm['id'] ?? ''}'.trim();
        final fname = cleanCommentHtml('${fm['name'] ?? fm['folder_name'] ?? ''}');
        if (fid.isNotEmpty) {
          folders.add(FavoriteFolder(folderId: fid, name: fname.isNotEmpty ? fname : fid));
        }
      }
      return NovelFavoritesPageResult(
        novels: novels,
        folders: folders,
        total: max(parseJsonInt(d['total'], 0), novels.length),
        page: page,
      );
    });
  }

  @override
  Future<void> manageNovelFavoriteFolder({
    required String type,
    String? folderId,
    String? folderName,
    String? novelId,
  }) {
    return _runAuthed(() async {
      final op = type.trim().toLowerCase() == 'rename' ? 'edit' : type.trim().toLowerCase();
      if (op == 'move' && novelId != null && novelId.isNotEmpty) {
        await _ensureNovelFavorited(novelId);
      }
      final res = await _reqApi(
        '/novel_favorites_folder',
        get: false,
        formData: {
          'type': op,
          if (folderId != null && folderId.isNotEmpty) 'folder_id': folderId,
          if (folderName != null && folderName.isNotEmpty) 'folder_name': folderName,
          if (novelId != null && novelId.isNotEmpty) 'nid': novelId,
        },
      );
      _checkFolderOpResponse(res, '小说收藏夹操作失败');
    });
  }

  @override
  Future<({List<CommentItemModel> comments, int total, int page})> getNovelComments(
    String novelId, {
    String? chapterId,
    int page = 1,
  }) async {
    final raw = await _reqApi('/forum', query: {
      'nid': novelId,
      'mode': 'novel',
      'page': page,
      if (chapterId != null && chapterId.isNotEmpty) 'ncid': chapterId,
    });
    final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final list = ((d['list'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseRawComment(Map<String, dynamic>.from(e)))
        .toList();
    return (
      comments: list,
      total: max(parseJsonInt(d['total'], list.length), list.length),
      page: page,
    );
  }

  @override
  Future<void> postNovelComment(String novelId, String comment, {String? commentId, String? chapterId}) {
    return _runAuthed(() async {
      await _reqApi(
        '/comment',
        get: false,
        formData: {
          'nid': novelId,
          'comment': comment,
          if (commentId != null && commentId.isNotEmpty) 'comment_id': commentId,
          if (chapterId != null && chapterId.isNotEmpty) 'ncid': chapterId,
        },
      );
    });
  }

  CreatorWorkMetaModel _parseDirectCreatorWork(Map<String, dynamic> m, {String fallbackAuthorId = ''}) {
    final rawImg = '${m['work_image'] ?? m['image'] ?? ''}';
    return CreatorWorkMetaModel(
      id: '${m['id'] ?? ''}',
      name: cleanCommentHtml('${m['name'] ?? m['work_title'] ?? ''}'),
      coverUrl: _resolveAssetUrl(rawImg),
      platformName: '${m['platform_name'] ?? ''}',
      workDate: '${m['work_date'] ?? ''}',
      authorName: cleanCommentHtml('${m['author_name'] ?? ''}'),
      authorId: '${m['author_id'] ?? fallbackAuthorId}',
    );
  }

  @override
  Future<({List<CreatorAuthorMetaModel> authors, int total, int page})> getCreatorAuthors({
    int page = 1,
    String query = '',
  }) async {
    final raw = await _reqApi('/creator_author', query: {
      'page': page,
      if (query.isNotEmpty) 'search_query': query,
    });
    final root = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final d = root['data'] is Map ? Map<String, dynamic>.from(root['data']) : root;
    final authors = ((d['content'] as List?) ?? const []).whereType<Map>().map((entry) {
      final m = Map<String, dynamic>.from(entry);
      return CreatorAuthorMetaModel(
        id: '${m['id'] ?? ''}',
        name: cleanCommentHtml('${m['author_name'] ?? m['name'] ?? ''}'),
        avatarUrl: _resolveAssetUrl('${m['author_avatar'] ?? ''}'),
        backgroundUrl: _resolveAssetUrl('${m['background_image'] ?? ''}'),
        updateDate: '${m['update_date'] ?? ''}',
      );
    }).where((e) => e.id.isNotEmpty).toList();
    return (authors: authors, total: max(parseJsonInt(d['total'], 0), authors.length), page: page);
  }

  @override
  Future<({List<CreatorWorkMetaModel> works, int total, int page, Map<String, dynamic> filters})> getCreatorWorks({
    int page = 1,
    String query = '',
    String lang = '',
    String source = '',
  }) async {
    final raw = await _reqApi('/creator_work', query: {
      'page': page,
      if (query.isNotEmpty) 'search_value': query,
      if (lang.isNotEmpty) 'lang': lang,
      if (source.isNotEmpty) 'source': source,
    });
    final root = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final d = root['data'] is Map ? Map<String, dynamic>.from(root['data']) : root;
    final works = ((d['content'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseDirectCreatorWork(Map<String, dynamic>.from(e)))
        .where((e) => e.id.isNotEmpty)
        .toList();
    final filters = d['filters'] is Map ? Map<String, dynamic>.from(d['filters']) : const <String, dynamic>{};
    return (
      works: works,
      total: max(parseJsonInt(d['total'], 0), works.length),
      page: page,
      filters: filters,
    );
  }

  @override
  Future<CreatorAuthorWorksPageResult> getCreatorAuthorWorks(
    String creatorId, {
    int page = 1,
    String lang = '',
    String source = '',
  }) async {
    final raw = await _reqApi('/creator_author_work', query: {
      'id': creatorId,
      'page': page,
      if (lang.isNotEmpty) 'lang': lang,
      if (source.isNotEmpty) 'source': source,
    });
    final root = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    if (root['error'] != null && '${root['error']}'.isNotEmpty) {
      return CreatorAuthorWorksPageResult(creatorId: creatorId, error: '${root['error']}');
    }
    final d = root['data'] is Map ? Map<String, dynamic>.from(root['data']) : root;
    final sponsors = ((d['sponsor'] as List?) ?? const [])
        .whereType<Map>()
        .map((sp) => CreatorSponsorModel(
              platformUrl: '${sp['platform_url'] ?? ''}',
              platformName: '${sp['platform_name'] ?? ''}',
            ))
        .where((s) => s.platformUrl.isNotEmpty)
        .toList();
    final works = ((d['related_works'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseDirectCreatorWork(Map<String, dynamic>.from(e), fallbackAuthorId: creatorId))
        .toList();
    final filters = d['filters'] is Map ? Map<String, dynamic>.from(d['filters']) : const <String, dynamic>{};
    return CreatorAuthorWorksPageResult(
      creatorId: creatorId,
      workTitle: cleanCommentHtml('${d['work_title'] ?? ''}'),
      authorName: cleanCommentHtml('${d['author_name'] ?? ''}'),
      workDate: '${d['work_date'] ?? ''}',
      avatarUrl: _resolveAssetUrl('${d['author_avatar'] ?? ''}'),
      backgroundUrl: _resolveAssetUrl('${d['background_image'] ?? ''}'),
      sponsors: sponsors,
      works: works,
      filters: filters,
    );
  }

  @override
  Future<CreatorWorkInfoModel> getCreatorWorkInfo(String workId) async {
    final raw = await _reqApi('/creator_work_info', query: {'id': workId});
    final root = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final d = root['data'] is Map ? Map<String, dynamic>.from(root['data']) : root;
    final related = ((d['related_works'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseDirectCreatorWork(Map<String, dynamic>.from(e)))
        .toList();
    return CreatorWorkInfoModel(
      workId: workId,
      workDate: '${d['work_date'] ?? ''}',
      authorName: cleanCommentHtml('${d['author_name'] ?? ''}'),
      workTitle: cleanCommentHtml('${d['work_title'] ?? ''}'),
      relatedWorks: related,
    );
  }

  @override
  Future<CreatorWorkDetailModel> getCreatorWorkDetail(String workId) async {
    final raw = await _reqApi('/creator_work_info_detail', query: {'id': workId});
    final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    var idx = 0;
    final images = <CreatorWorkImageItem>[];
    for (final entry in (d['images'] as List?) ?? const []) {
      if (entry is! Map) continue;
      idx++;
      final m = Map<String, dynamic>.from(entry);
      final u = _resolveAssetUrl('${m['image'] ?? ''}');
      if (u.isNotEmpty) {
        images.add(CreatorWorkImageItem(page: parseJsonInt(m['page'], idx), url: u));
      }
    }
    return CreatorWorkDetailModel(
      id: '${d['id'] ?? workId}',
      name: cleanCommentHtml('${d['name'] ?? ''}'),
      totalPage: parseJsonInt(d['total_page'], images.length),
      images: images,
      content: cleanCommentHtml('${d['content'] ?? ''}'),
      adddt: '${d['adddt'] ?? ''}',
    );
  }

  @override
  Future<void> postComment(String albumId, String comment, {String? commentId, bool spoiler = false}) {
    throw UnsupportedError('直连模式下仅支持浏览评论，发表评论请切换至局域网服务端模式');
  }
}

class _JmApiBusinessException implements Exception {
  final String message;
  const _JmApiBusinessException(this.message);

  @override
  String toString() => message;
}
