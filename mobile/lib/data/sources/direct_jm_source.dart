import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/network/jm_crypto.dart';
import '../../core/network/jm_image_decoder.dart';
import '../../core/utils/html_cleaner.dart';
import '../models/comic_models.dart';
import 'comic_data_source.dart';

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

class DirectJmSource implements ComicDataSource {
  static const List<String> defaultApiDomains = [
    'www.cdnbtd.cc',
    'www.cdnutc.cc',
    'www.cdngwc.cc',
    'www.cdngwc.net',
    'www.cdngwc.club',
    'www.cdnhjk.net',
  ];

  static const List<String> defaultImageDomains = [
    'cdn-msp2.jmapiproxy3.cc',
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
  static const _kPassword = 'direct_jm_password';
  static const _kAvs = 'direct_jm_avs';
  static const _kProfile = 'direct_jm_profile';
  static const _kPinnedApiDomains = 'direct_jm_pinned_api_domains';
  static const _kPinnedImageDomains = 'direct_jm_pinned_image_domains';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 7),
      receiveTimeout: const Duration(seconds: 20),
      headers: {
        'Accept-Encoding': 'gzip, deflate',
        'user-agent':
            'Mozilla/5.0 (Linux; Android 9; V1938CT Build/PQ3A.190705.11211812; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/91.0.4472.114 Safari/537.36',
      },
    ),
  );

  List<String> _apiDomains = List.of(defaultApiDomains);
  List<String> _imageDomains = List.of(defaultImageDomains);
  List<String> _pinnedApiDomains = const [];
  List<String> _pinnedImageDomains = const [];
  final Map<String, DateTime> _demotedImageHosts = {};
  bool _domainsInitialized = false;
  DateTime? _lastInitAttempt;
  Future<void>? _readyFuture;
  bool _sessionLoaded = false;
  final Map<String, String> _cookies = {};
  final Map<String, ({DateTime fetchedAt, PagedComicsResult result})> _pagedCache = {};
  UserAccountStatus _account = UserAccountStatus.empty;

  bool _isHostDemoted(String host) {
    final until = _demotedImageHosts[host];
    if (until == null) return false;
    if (DateTime.now().isAfter(until)) {
      _demotedImageHosts.remove(host);
      return false;
    }
    return true;
  }

  List<String> get _orderedImageDomains {
    final healthy = <String>[];
    final demoted = <String>[];
    for (final d in _imageDomains) {
      if (_isHostDemoted(d)) {
        demoted.add(d);
      } else {
        healthy.add(d);
      }
    }
    return [...healthy, ...demoted];
  }

  void _demoteImageHost(String host) {
    if (host.isEmpty) return;
    _demotedImageHosts[host] = DateTime.now().add(const Duration(minutes: 2));
  }

  /// 代理开关或地址变更后重建连接池，使新路由立即生效。
  void resetHttpClient() {
    _dio.httpClientAdapter.close(force: true);
    _dio.httpClientAdapter = IOHttpClientAdapter();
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

  String get _cookieHeader {
    if (_cookies.isEmpty) return '';
    return _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  void _absorbSetCookies(List<String>? setCookies) {
    if (setCookies == null) return;
    for (final raw in setCookies) {
      final pair = raw.split(';').first.trim();
      final eq = pair.indexOf('=');
      if (eq > 0) {
        final key = pair.substring(0, eq).trim();
        final val = pair.substring(eq + 1).trim();
        if (val.isNotEmpty && val != 'deleted') {
          _cookies[key] = val;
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
    }
    if (_pinnedImageDomains.isNotEmpty) {
      _imageDomains = _mergePinnedFirst(_pinnedImageDomains, _imageDomains);
    }
  }

  Future<void> _ensureSessionLoaded() async {
    if (_sessionLoaded) return;
    _sessionLoaded = true;
    final prefs = await SharedPreferences.getInstance();
    final avs = prefs.getString(_kAvs) ?? '';
    final rawProfile = prefs.getString(_kProfile);
    _pinnedApiDomains = prefs.getStringList(_kPinnedApiDomains) ?? const [];
    _pinnedImageDomains = prefs.getStringList(_kPinnedImageDomains) ?? const [];
    _applyPinnedDomains();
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
  }

  Future<void> _persistSession(UserAccountStatus account, {String? password}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kUsername, account.username);
    if (password != null) {
      await prefs.setString(_kPassword, password);
    }
    final avs = _cookies['AVS'] ?? '';
    await prefs.setString(_kAvs, avs);
    await prefs.setString(_kProfile, jsonEncode(account.toJson()));
  }

  Future<void> _ensureReady() {
    if (_domainsInitialized) return _ensureSessionLoaded();
    final lastTry = _lastInitAttempt;
    if (lastTry != null && DateTime.now().difference(lastTry) < const Duration(seconds: 20)) {
      return _ensureSessionLoaded();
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
            _apiDomains = _mergePinnedFirst(_pinnedApiDomains, servers);
            gotDomains = true;
            break;
          }
        } catch (_) {}
      }
      var gotSetting = false;
      try {
        gotSetting = await _reqSetting();
      } catch (_) {}
      _lastInitAttempt = DateTime.now();
      if (gotDomains || gotSetting) {
        _domainsInitialized = true;
      }
    }();

    _readyFuture = future;
    future.whenComplete(() {
      if (identical(_readyFuture, future)) _readyFuture = null;
    });
    return future;
  }

  Future<bool> _reqSetting() async {
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final auth = JmCrypto.buildHeadersAuth(ts);
    for (final domain in _apiDomains) {
      try {
        final resp = await _dio.get<String>(
          'https://$domain/setting',
          options: Options(headers: {'token': auth.token, 'tokenparam': auth.tokenparam}),
        );
        _absorbSetCookies(resp.headers['set-cookie']);
        final bodyStr = resp.data ?? '';
        if (bodyStr.isNotEmpty) {
          final jsonMap = jsonDecode(bodyStr) as Map<String, dynamic>;
          final encoded = '${jsonMap['data'] ?? ''}';
          if (encoded.isNotEmpty) {
            final data = jsonDecode(JmCrypto.decodeRespData(encoded, '$ts'));
            if (data is Map) {
              final imgHost = '${data['img_host'] ?? ''}'.replaceFirst(RegExp(r'^https?://'), '').replaceAll('/', '');
              if (imgHost.isNotEmpty) {
                _imageDomains = _mergePinnedFirst(
                  _pinnedImageDomains,
                  [imgHost, ..._imageDomains.where((d) => d != imgHost)],
                );
                _demotedImageHosts.remove(imgHost);
              }
              final jm3Ver = '${data['jm3_version'] ?? ''}'.trim();
              if (jm3Ver.isNotEmpty) {
                JmCrypto.appVersion = jm3Ver;
              }
              return true;
            }
          }
        }
        return true;
      } catch (_) {}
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
  }) async {
    await _ensureReady();
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final auth = JmCrypto.buildHeadersAuth(ts, secret: secret);

    Object? lastErr;
    for (final domain in _apiDomains) {
      try {
        final headers = <String, String>{
          'token': auth.token,
          'tokenparam': auth.tokenparam,
          if (_cookieHeader.isNotEmpty) 'Cookie': _cookieHeader,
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
        _absorbSetCookies(resp.headers['set-cookie']);
        final bodyStr = resp.data ?? '';
        if (!decodeData) return bodyStr;
        final jsonMap = jsonDecode(bodyStr) as Map<String, dynamic>;
        final code = jsonMap['code'];
        if (code != null && code != 200 && code != 0) {
          throw Exception(jsonMap['errorMsg'] ?? jsonMap['msg'] ?? 'API code=$code');
        }
        final encoded = '${jsonMap['data'] ?? ''}';
        if (encoded.isEmpty) {
          if (validate != null && !validate(const {})) {
            throw const FormatException('empty api payload');
          }
          return {};
        }
        final decoded = JmCrypto.decodeRespData(encoded, '$ts');
        final parsed = jsonDecode(decoded);
        if (validate != null && !validate(parsed)) {
          throw const FormatException('invalid or incomplete api payload');
        }
        return parsed;
      } on DioException catch (e) {
        lastErr = e;
        final sc = e.response?.statusCode;
        if (sc == 401 || sc == 403) {
          rethrow;
        }
      } catch (e) {
        lastErr = e;
      }
    }
    throw Exception('直连禁漫 API 失败: $lastErr');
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
      api: List<String>.unmodifiable(_apiDomains),
      image: List<String>.unmodifiable(_imageDomains),
    );
  }

  Future<({List<DirectDomainProbeResult> api, List<DirectDomainProbeResult> image})> probeDomains() async {
    await _ensureSessionLoaded();
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final auth = JmCrypto.buildHeadersAuth(ts);

    Future<DirectDomainProbeResult> probeApi(String dom) async {
      final clean = dom.trim().split('/').first;
      final sw = Stopwatch()..start();
      try {
        final resp = await _dio
            .get<String>(
              'https://$clean/setting',
              options: Options(
                receiveTimeout: const Duration(seconds: 5),
                headers: {
                  'token': auth.token,
                  'tokenparam': auth.tokenparam,
                  if (_cookieHeader.isNotEmpty) 'Cookie': _cookieHeader,
                },
              ),
            )
            .timeout(const Duration(seconds: 6));
        sw.stop();
        final status = resp.statusCode ?? 0;
        final ok = status >= 200 && status < 400 && (resp.data?.isNotEmpty ?? false);
        return DirectDomainProbeResult(
          domain: clean,
          reachable: ok,
          latencyMs: ok ? sw.elapsedMilliseconds : null,
          statusCode: status,
          error: ok ? '' : 'HTTP $status',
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

    Future<DirectDomainProbeResult> probeImage(String dom) async {
      final clean = dom.trim().split('/').first;
      final sw = Stopwatch()..start();
      try {
        final resp = await _dio
            .get<List<int>>(
              'https://$clean/media/albums/220980_3x4.jpg',
              options: Options(
                responseType: ResponseType.bytes,
                receiveTimeout: const Duration(seconds: 5),
                headers: {
                  'X-Requested-With': 'com.JMComic3.app',
                  'Referer': 'https://${_apiDomains.first}',
                },
              ),
            )
            .timeout(const Duration(seconds: 6));
        sw.stop();
        final status = resp.statusCode ?? 0;
        final ok = status >= 200 && status < 400 && (resp.data?.isNotEmpty ?? false);
        return DirectDomainProbeResult(
          domain: clean,
          reachable: ok,
          latencyMs: ok ? sw.elapsedMilliseconds : null,
          statusCode: status,
          error: ok ? '' : 'HTTP $status',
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

    int compareProbe(DirectDomainProbeResult a, DirectDomainProbeResult b) {
      if (a.reachable != b.reachable) return a.reachable ? -1 : 1;
      return (a.latencyMs ?? 999999).compareTo(b.latencyMs ?? 999999);
    }

    final results = await Future.wait([
      Future.wait(_apiDomains.map(probeApi)),
      Future.wait(_imageDomains.map(probeImage)),
    ]);
    final apiRes = List<DirectDomainProbeResult>.of(results[0])..sort(compareProbe);
    final imgRes = List<DirectDomainProbeResult>.of(results[1])..sort(compareProbe);
    return (api: apiRes, image: imgRes);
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
        _domainsInitialized = true;
        await prefs.setStringList(_kPinnedApiDomains, merged);
      }
    } else if (kind == 'image') {
      final merged = _mergePinnedFirst(targetInput, _imageDomains);
      if (merged.isNotEmpty) {
        _pinnedImageDomains = merged;
        _imageDomains = merged;
        _demotedImageHosts.clear();
        await prefs.setStringList(_kPinnedImageDomains, merged);
      }
    }
    return getDomainSnapshot();
  }

  Future<({List<String> api, List<String> image})> resetPinnedDomains() async {
    final prefs = await SharedPreferences.getInstance();
    _pinnedApiDomains = const [];
    _pinnedImageDomains = const [];
    _apiDomains = List.of(defaultApiDomains);
    _imageDomains = List.of(defaultImageDomains);
    _demotedImageHosts.clear();
    _domainsInitialized = false;
    _lastInitAttempt = null;
    await prefs.remove(_kPinnedApiDomains);
    await prefs.remove(_kPinnedImageDomains);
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
    final raw = await _reqApi('/promote', query: {'page': 1});
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((sec) {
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
    final raw = await _reqApi('/categories');
    final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final catMap = <String, String>{
      for (final c in CategoryMetaResult.fallbackCategories) c.value: c.label,
    };
    final seenLabels = <String>{
      for (final c in CategoryMetaResult.fallbackCategories) c.label.toLowerCase(),
    };
    for (final item in (d['categories'] as List?) ?? const []) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final slug = '${m['slug'] ?? ''}'.trim();
      if ('${m['type'] ?? ''}' == 'search' && !CategoryMetaResult.allowedSearchCategorySlugs.contains(slug)) continue;
      final id = '${m['id'] ?? ''}'.trim();
      final val = slug.isNotEmpty ? slug : id;
      final label = '${m['name'] ?? m['title'] ?? ''}'.trim();
      if (val.isNotEmpty && label.isNotEmpty && !catMap.containsKey(val) && seenLabels.add(label.toLowerCase())) {
        catMap[val] = label;
      }
    }
    final hotTags = <String>[];
    final seen = <String>{};
    for (final b in (d['blocks'] as List?) ?? const []) {
      if (b is! Map) continue;
      for (final entry in (b['content'] as List?) ?? const []) {
        final t = entry is Map ? '${entry['name'] ?? entry['title'] ?? ''}'.trim() : '$entry'.trim();
        if (t.isNotEmpty && seen.add(t)) {
          hotTags.add(t);
        }
      }
    }
    return CategoryMetaResult(
      categories: catMap.entries.map((e) => CategoryOptionItem(value: e.key, label: e.value)).toList(),
      hotTags: hotTags,
      subCategories: const {},
    );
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
  Future<ComicDetail> getAlbumDetail(String albumId) async {
    dynamic raw;
    try {
      raw = await _reqApi('/album', query: {'id': albumId});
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
    return ComicDetail(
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

  @override
  Future<List<ChapterImageItem>> getChapterImages(String photoId) async {
    Future<dynamic> fetchValidatedChapter() => _reqApi(
          '/chapter',
          query: {'id': photoId},
          validate: (decoded) => decoded is Map && _extractImageNames(decoded['images']).isNotEmpty,
        );

    final scrambleFuture = _reqApi(
      '/chapter_view_template',
      query: {
        'id': photoId,
        'mode': 'vertical',
        'page': '0',
        'app_img_shunt': '1',
        'express': 'off',
        'v': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      },
      secret: JmCrypto.appTokenSecret2,
      decodeData: false,
    ).catchError((_) => '');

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
    final scrambleHtml = await scrambleFuture;
    final match = RegExp(r'var scramble_id = (\d+);').firstMatch('$scrambleHtml');
    final scrambleId = int.tryParse(match?.group(1) ?? '') ?? 220980;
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

  @override
  Future<Uint8List> fetchChapterImageBytes(
    ChapterImageItem item, {
    CancelToken? cancelToken,
    bool fastDecode = false,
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

    Object? lastErr;
    for (final targetUrl in candidateUrls) {
      if (cancelToken?.isCancelled ?? false) {
        throw DioException.requestCancelled(requestOptions: RequestOptions(path: targetUrl), reason: 'cancelled');
      }
      final host = Uri.tryParse(targetUrl)?.host ?? '';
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
              'Referer': 'https://${_apiDomains.first}',
            },
          ),
        );
        final raw = Uint8List.fromList(resp.data ?? const []);
        if (raw.isEmpty) {
          _demoteImageHost(host);
          continue;
        }
        _demotedImageHosts.remove(host);
        final num = JmImageDecoder.getNumByUrl(item.scrambleId, targetUrl);
        return await JmImageDecoder.decodeStrips(raw, num, fastBmp: fastDecode);
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        _demoteImageHost(host);
        lastErr = e;
      } catch (e) {
        _demoteImageHost(host);
        lastErr = e;
      }
    }
    throw Exception('图片加载失败: $lastErr');
  }

  // ---------- 账号认证 / 收藏 / 每日签到（直连 APP 端协议） ----------

  @override
  Future<UserAccountStatus> login(String username, String password) async {
    final res = await _reqApi(
      '/login',
      get: false,
      formData: {'username': username, 'password': password},
    );
    if (res is! Map) {
      throw Exception('登录响应格式异常');
    }
    final data = Map<String, dynamic>.from(res);
    final avs = '${data['s'] ?? ''}';
    if (avs.isNotEmpty) {
      _cookies['AVS'] = avs;
    }
    final status = UserAccountStatus(
      isLoggedIn: true,
      uid: '${data['uid'] ?? ''}',
      username: '${data['username'] ?? username}',
      levelName: '${data['level_name'] ?? ''}',
      level: parseJsonInt(data['level'], 1),
      coin: parseJsonInt(data['coin']),
      exp: '${data['exp'] ?? '0'}',
      expPercent: parseJsonDouble(data['expPercent'] ?? data['exp_percent']),
      favoritesCount: parseJsonInt(data['album_favorites']),
      favoritesMax: parseJsonInt(data['album_favorites_max']),
    );
    _account = status;
    await _persistSession(status, password: password);
    return status;
  }

  @override
  Future<void> logout() async {
    await _ensureSessionLoaded();
    _cookies.remove('AVS');
    _account = UserAccountStatus.empty;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kUsername);
    await prefs.remove(_kPassword);
    await prefs.remove(_kAvs);
    await prefs.remove(_kProfile);
  }

  @override
  Future<UserAccountStatus> getUserStatus() async {
    await _ensureSessionLoaded();
    return _account;
  }

  Future<bool> _trySilentRelogin() async {
    final prefs = await SharedPreferences.getInstance();
    final u = prefs.getString(_kUsername) ?? '';
    final p = prefs.getString(_kPassword) ?? '';
    if (u.isEmpty || p.isEmpty) return false;
    try {
      await login(u, p);
      return true;
    } catch (_) {
      return false;
    }
  }

  bool _isAuthError(Object error) {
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
      throw Exception('请先登录 JM 账号');
    }
    var relogged = false;
    if ((_cookies['AVS'] ?? '').isEmpty) {
      relogged = await _trySilentRelogin();
    }
    try {
      return await action();
    } catch (e) {
      if (!relogged && _isAuthError(e) && await _trySilentRelogin()) {
        return await action();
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
  Future<void> addFavorite(String albumId, {String folderId = '0'}) {
    return _toggleFavorite(
      albumId,
      expectedType: 'add',
      folderId: folderId,
      allowMoveToFolder: true,
    );
  }

  @override
  Future<void> removeFavorite(String albumId) {
    return _toggleFavorite(albumId, expectedType: 'remove');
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

  @override
  Future<void> postComment(String albumId, String comment, {String? commentId, bool spoiler = false}) {
    throw UnsupportedError('直连模式下仅支持浏览评论，发表评论请切换至局域网服务端模式');
  }
}
