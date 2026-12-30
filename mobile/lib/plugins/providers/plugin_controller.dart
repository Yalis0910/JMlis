import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/media_disk_cache.dart';
import '../media/plugin_image_provider.dart';
import '../models/plugin_models.dart';
import '../repository/plugin_repository_manager.dart';
import '../runtime/browser_transport.dart';
import '../runtime/plugin_host_bridge.dart';
import '../runtime/plugin_runtime_pool.dart';
import '../storage/plugin_lan_sync.dart';
import '../storage/plugin_library_store.dart';

class PluginState {
  final bool initialized;
  final bool busy;
  final String mirrorPrefix;
  final List<PluginRepoSubscription> repos;
  final List<InstalledPluginRecord> plugins;
  final Map<String, PluginAccountStatus> accountStatuses;
  final Map<String, int> cacheBytes;
  final String? lastError;

  const PluginState({
    this.initialized = false,
    this.busy = false,
    this.mirrorPrefix = '',
    this.repos = const [],
    this.plugins = const [],
    this.accountStatuses = const {},
    this.cacheBytes = const {},
    this.lastError,
  });

  List<InstalledPluginRecord> get enabledPlugins =>
      plugins.where((p) => p.isRunnable).toList(growable: false);

  PluginState copyWith({
    bool? initialized,
    bool? busy,
    String? mirrorPrefix,
    List<PluginRepoSubscription>? repos,
    List<InstalledPluginRecord>? plugins,
    Map<String, PluginAccountStatus>? accountStatuses,
    Map<String, int>? cacheBytes,
    String? lastError,
    bool clearError = false,
  }) {
    return PluginState(
      initialized: initialized ?? this.initialized,
      busy: busy ?? this.busy,
      mirrorPrefix: mirrorPrefix ?? this.mirrorPrefix,
      repos: repos ?? this.repos,
      plugins: plugins ?? this.plugins,
      accountStatuses: accountStatuses ?? this.accountStatuses,
      cacheBytes: cacheBytes ?? this.cacheBytes,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

class PluginController extends StateNotifier<PluginState> {
  static const int _accountCacheTtlMs = 10 * 60 * 1000;

  final PluginRuntimePool runtimePool;
  final PluginRepositoryManager repoManager;
  final PluginImageService imageService;

  PluginController._({
    required this.runtimePool,
    required this.repoManager,
    required this.imageService,
  }) : super(const PluginState());

  @visibleForTesting
  PluginController.forTesting({
    required this.runtimePool,
    required this.repoManager,
    this.imageService = const PluginImageService(),
    PluginState initialState = const PluginState(initialized: true),
  }) : super(initialState);

  factory PluginController({
    PluginRuntimePool? runtimePool,
    PluginRepositoryManager? repoManager,
    PluginImageService? imageService,
  }) {
    final pool = runtimePool ?? PluginRuntimePool();
    return PluginController._(
      runtimePool: pool,
      repoManager: repoManager ?? PluginRepositoryManager(runtimePool: pool),
      imageService: imageService ?? const PluginImageService(),
    );
  }

  Future<void>? _initFuture;

  Future<void> ensureInitialized() {
    if (state.initialized) return Future<void>.value();
    final pending = _initFuture;
    if (pending != null) return pending;
    final future = () async {
      await repoManager.ensureInitialized();
      PluginLanSyncHub.instance.attach(
        repoManager: repoManager,
        libraryStore: PluginLibraryStore.instance,
        onMerged: () {
          if (mounted) _syncState();
        },
      );
      if (!mounted) return;
      _syncState(initialized: true);
      unawaited(refreshAllCacheSizes());
    }();
    _initFuture = future;
    future.whenComplete(() {
      if (mounted && !state.initialized && identical(_initFuture, future)) {
        _initFuture = null;
      }
    });
    return future;
  }

  void _syncState({
    bool? initialized,
    bool? busy,
    String? lastError,
    bool clearError = false,
  }) {
    if (!mounted) return;
    state = state.copyWith(
      initialized: initialized,
      busy: busy,
      mirrorPrefix: repoManager.mirrorPrefix,
      repos: repoManager.repos,
      plugins: repoManager.installedPlugins,
      lastError: lastError,
      clearError: clearError,
    );
  }

  InstalledPluginRecord? pluginByKey(String key) => repoManager.getInstalled(key);

  Map<String, dynamic> settingsFor(String key) => repoManager.getPluginSettings(key);

  Future<PluginHostBridge> bridgeFor(String pluginKey) async {
    await ensureInitialized();
    final plugin = repoManager.getInstalled(pluginKey);
    if (plugin == null) {
      throw PluginException(PluginErrorCode.notFound, '未安装插件: $pluginKey');
    }
    return runtimePool.bridgeFor(plugin);
  }

  Future<void> setMirrorPrefix(String prefix) async {
    await ensureInitialized();
    await repoManager.setMirrorPrefix(prefix);
    _syncState(clearError: true);
  }

  Future<PluginRepoSubscription> addOrRefreshRepo(String rawInput) async {
    await ensureInitialized();
    _syncState(busy: true, clearError: true);
    try {
      final sub = await repoManager.addOrRefreshRepo(rawInput);
      _syncState(busy: false);
      return sub;
    } catch (e) {
      _syncState(busy: false, lastError: '$e');
      rethrow;
    }
  }

  Future<void> removeRepo(String normalizedUrl) async {
    await ensureInitialized();
    await repoManager.removeRepo(normalizedUrl);
    _syncState();
  }

  Future<InstalledPluginRecord> installPlugin({
    required String repoUrl,
    required PluginRepoEntry entry,
  }) async {
    await ensureInitialized();
    _syncState(busy: true, clearError: true);
    try {
      final rec = await repoManager.installFromRepo(
        normalizedRepoUrl: repoUrl,
        entry: entry,
      );
      _syncState(busy: false);
      return rec;
    } catch (e) {
      _syncState(busy: false, lastError: '$e');
      rethrow;
    }
  }

  Future<List<({InstalledPluginRecord current, PluginRepoEntry update, String repoUrl})>>
      checkUpdates() async {
    await ensureInitialized();
    _syncState(busy: true, clearError: true);
    try {
      final updates = await repoManager.checkUpdates();
      _syncState(busy: false);
      return updates;
    } catch (e) {
      _syncState(busy: false, lastError: '$e');
      rethrow;
    }
  }

  Future<void> setPluginEnabled(String key, bool enabled) async {
    await ensureInitialized();
    await repoManager.setPluginEnabled(key, enabled);
    _syncState();
  }

  Future<void> savePluginSettings(String key, Map<String, dynamic> settings) async {
    await ensureInitialized();
    await repoManager.savePluginSettings(key, settings);
    final plugin = repoManager.getInstalled(key);
    if (plugin != null && plugin.isRunnable && plugin.manifest.capabilities.onSettingsChanged) {
      try {
        await _invoke(key, 'onSettingsChanged', const []);
      } catch (_) {}
    }
    _syncState();
  }

  Future<InstalledPluginRecord> mountLocalDevPlugin(String folderPath) async {
    await ensureInitialized();
    final rec = await repoManager.mountLocalDevPlugin(folderPath);
    _syncState();
    return rec;
  }

  Future<InstalledPluginRecord> reloadLocalDevPlugin(String key) async {
    await ensureInitialized();
    final rec = await repoManager.reloadLocalDevPlugin(key);
    _syncState();
    return rec;
  }

  Future<void> uninstallPlugin(
    String key, {
    bool clearLibraryData = false,
    PluginLibraryStore? libraryStore,
  }) async {
    await ensureInitialized();
    await repoManager.uninstallPlugin(key);
    await MediaDiskCache.instance.clearPluginBucket(key);
    if (clearLibraryData) {
      await (libraryStore ?? PluginLibraryStore.instance).clearPluginData(key);
    }
    final nextAccounts = Map<String, PluginAccountStatus>.from(state.accountStatuses)
      ..remove(key);
    final nextCache = Map<String, int>.from(state.cacheBytes)..remove(key);
    if (!mounted) return;
    state = state.copyWith(
      accountStatuses: nextAccounts,
      cacheBytes: nextCache,
      plugins: repoManager.installedPlugins,
    );
  }

  Future<void> refreshAllCacheSizes() async {
    final map = <String, int>{};
    for (final p in repoManager.installedPlugins) {
      try {
        map[p.key] = await MediaDiskCache.instance.getPluginBucketBytes(p.key);
      } catch (_) {}
    }
    if (mounted) {
      state = state.copyWith(cacheBytes: map);
    }
  }

  Future<void> clearPluginCache(String key) async {
    await MediaDiskCache.instance.clearPluginBucket(key);
    if (!mounted) return;
    final next = Map<String, int>.from(state.cacheBytes)..[key] = 0;
    state = state.copyWith(cacheBytes: next);
  }

  Future<String> exportConfigJson() async {
    await ensureInitialized();
    return repoManager.exportAsJson();
  }

  Future<String> exportShareUri() async {
    await ensureInitialized();
    return repoManager.exportAsShareUri();
  }

  Future<({int reposAdded, int pluginsRestored})> importConfig(String raw) async {
    await ensureInitialized();
    _syncState(busy: true, clearError: true);
    try {
      final res = await repoManager.importDesensitizedConfig(raw);
      _syncState(busy: false);
      return res;
    } catch (e) {
      _syncState(busy: false, lastError: '$e');
      rethrow;
    }
  }

  // ===== Plugin Invocation Helpers =====

  Future<dynamic> _invoke(
    String pluginKey,
    String method,
    List<dynamic> args, {
    CancelToken? cancelToken,
    Duration timeout = PluginRuntimePool.defaultInvokeTimeout,
  }) async {
    await ensureInitialized();
    final plugin = repoManager.getInstalled(pluginKey);
    if (plugin == null) {
      throw PluginException(PluginErrorCode.notFound, '未安装插件: $pluginKey');
    }
    final source = await repoManager.readPluginScript(pluginKey);
    return runtimePool.invoke(
      plugin,
      scriptSource: source,
      scriptHash: plugin.sha256,
      method: method,
      args: args,
      settingsSnapshot: repoManager.getPluginSettings(pluginKey),
      cancelToken: cancelToken,
      timeout: timeout,
    );
  }

  Future<PluginWorkPage> fetchFeed(
    String pluginKey, {
    required String feedKey,
    int page = 1,
    String? cursor,
    Map<String, String> options = const {},
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'feed',
      [
        feedKey,
        {
          'page': page,
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
          'options': options,
        },
      ],
      cancelToken: cancelToken,
    );
    return PluginWorkPage.fromJson(
      data is Map ? Map<String, dynamic>.from(data) : const {},
      fallbackPage: page,
    );
  }

  Future<PluginWorkPage> search(
    String pluginKey, {
    required String keyword,
    int page = 1,
    String? cursor,
    Map<String, dynamic> filters = const {},
    String? mediaType,
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'search',
      [
        {
          'keyword': keyword,
          'page': page,
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
          'filters': filters,
          if (mediaType != null && mediaType.isNotEmpty) 'mediaType': mediaType,
        },
      ],
      cancelToken: cancelToken,
    );
    return PluginWorkPage.fromJson(
      data is Map ? Map<String, dynamic>.from(data) : const {},
      fallbackPage: page,
    );
  }

  Future<PluginWorkPage> fetchFavorites(
    String pluginKey, {
    String? folder,
    int page = 1,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'favorites',
      [
        {
          if (folder != null && folder.isNotEmpty) 'folder': folder,
          'page': page,
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        },
      ],
      cancelToken: cancelToken,
    );
    return PluginWorkPage.fromJson(
      data is Map ? Map<String, dynamic>.from(data) : const {},
      fallbackPage: page,
    );
  }

  Future<List<PluginFavoriteFolder>> fetchFavoriteFolders(
    String pluginKey, {
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'favoriteFolders',
      const [],
      cancelToken: cancelToken,
    );
    final rawList = data is List
        ? data
        : (data is Map ? (data['folders'] ?? data['items']) : null);
    if (rawList is List) {
      return rawList
          .whereType<Map>()
          .map((e) => PluginFavoriteFolder.fromJson(Map<String, dynamic>.from(e)))
          .where((f) => f.id.isNotEmpty || f.name.isNotEmpty)
          .toList(growable: false);
    }
    return const [];
  }

  /// Side-effecting write call (favorite / like / etc.): never retried and never
  /// attached to a UI cancel token.
  Future<PluginInteractionResult> invokeInteraction(
    String pluginKey, {
    required String workId,
    required String type,
    dynamic value,
    String? folder,
  }) async {
    final data = await _invoke(
      pluginKey,
      'interaction',
      [
        workId,
        {
          'type': type,
          if (value != null) 'value': value,
          if (folder != null && folder.isNotEmpty) 'folder': folder,
        },
      ],
    );
    if (data is Map) {
      return PluginInteractionResult.fromJson(Map<String, dynamic>.from(data));
    }
    return PluginInteractionResult(
      ok: data != false,
      favorited: data is bool ? data : null,
    );
  }

  Future<List<PluginOptionChoice>> fetchFilterOptions(
    String pluginKey, {
    required String scope,
    String? feed,
    required String filter,
    Map<String, dynamic> values = const {},
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'filterOptions',
      [
        {
          'scope': scope,
          if (feed != null && feed.isNotEmpty) 'feed': feed,
          'filter': filter,
          if (values.isNotEmpty) 'values': values,
        },
      ],
      cancelToken: cancelToken,
    );
    if (data is List) {
      return data
          .whereType<Map>()
          .map((e) => PluginOptionChoice.fromJson(Map<String, dynamic>.from(e)))
          .toList(growable: false);
    }
    return const [];
  }

  Future<PluginWorkDetail> fetchDetail(
    String pluginKey,
    String workId, {
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'detail',
      [workId],
      cancelToken: cancelToken,
    );
    return PluginWorkDetail.fromJson(
      data is Map ? Map<String, dynamic>.from(data) : const {},
    );
  }

  Future<PluginCommentPage> fetchComments(
    String pluginKey,
    String workId, {
    int page = 1,
    String? parentId,
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'comments',
      [
        workId,
        {
          'page': page,
          if (parentId != null && parentId.isNotEmpty) 'parentId': parentId,
        },
      ],
      cancelToken: cancelToken,
    );
    return PluginCommentPage.fromJson(
      data is Map ? Map<String, dynamic>.from(data) : const {},
    );
  }

  Future<PluginWorkPage> fetchRelated(
    String pluginKey,
    String workId, {
    int page = 1,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'related',
      [
        workId,
        {
          'page': page,
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        },
      ],
      cancelToken: cancelToken,
    );
    return PluginWorkPage.fromJson(
      data is Map ? Map<String, dynamic>.from(data) : const {},
      fallbackPage: page,
    );
  }

  Future<List<String>> fetchSearchSuggestions(
    String pluginKey,
    String keyword, {
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'searchSuggestions',
      [keyword],
      cancelToken: cancelToken,
    );
    if (data is List) {
      final seen = <String>{};
      final out = <String>[];
      for (final e in data) {
        String text = '';
        if (e is String) {
          text = e.trim();
        } else if (e is Map) {
          final raw = e['text'] ?? e['keyword'] ?? e['name'] ?? e['label'];
          if (raw != null) text = raw.toString().trim();
        }
        if (text.isEmpty || !seen.add(text)) continue;
        out.add(text);
        if (out.length >= 12) break;
      }
      return List.unmodifiable(out);
    }
    return const [];
  }

  Future<List<PluginPageImage>> fetchChapterPages(
    String pluginKey, {
    required String workId,
    required String chapterId,
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'chapter',
      [workId, chapterId],
      cancelToken: cancelToken,
    );
    if (data is Map && data['pages'] is List) {
      return (data['pages'] as List)
          .whereType<Map>()
          .map((e) => PluginPageImage.fromJson(Map<String, dynamic>.from(e)))
          .toList(growable: false);
    }
    return const [];
  }

  Future<PluginPageImage> resolveImagePage(
    String pluginKey, {
    required String workId,
    required String chapterId,
    required int index,
    required String token,
    int retry = 0,
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'resolveImage',
      [
        {
          'workId': workId,
          'chapterId': chapterId,
          'index': index,
          'token': token,
          'retry': retry,
        },
      ],
      cancelToken: cancelToken,
    );
    return PluginPageImage.fromJson(
      data is Map ? Map<String, dynamic>.from(data) : const {},
    );
  }

  Future<PluginTextChapter> fetchTextChapter(
    String pluginKey, {
    required String workId,
    required String chapterId,
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'textChapter',
      [workId, chapterId],
      cancelToken: cancelToken,
    );
    return PluginTextChapter.fromJson(
      data is Map ? Map<String, dynamic>.from(data) : const {},
    );
  }

  /// Always resolves video URLs fresh (NEVER cached to disk) since most
  /// video CDNs embed short-lived signatures.
  Future<List<PluginVideoSource>> fetchVideoSources(
    String pluginKey, {
    required String workId,
    required String episodeId,
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'videos',
      [workId, episodeId],
      cancelToken: cancelToken,
    );
    if (data is List) {
      return data
          .whereType<Map>()
          .map((e) => PluginVideoSource.fromJson(Map<String, dynamic>.from(e)))
          .where((s) => s.url.isNotEmpty)
          .toList(growable: false);
    }
    return const [];
  }

  Future<({String url, List<String> navigationDomains})?> fetchWebVideo(
    String pluginKey, {
    required String workId,
    required String episodeId,
    CancelToken? cancelToken,
  }) async {
    final data = await _invoke(
      pluginKey,
      'webVideo',
      [workId, episodeId],
      cancelToken: cancelToken,
    );
    if (data is Map) {
      final url = data['url']?.toString() ?? '';
      if (url.isEmpty) return null;
      final domains = (data['navigationDomains'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList(growable: false) ??
          const [];
      return (url: url, navigationDomains: domains);
    }
    return null;
  }

  // ===== Account & Cookie Management =====

  Future<PluginAccountStatus> checkAccount(
    String pluginKey, {
    bool force = false,
  }) async {
    await ensureInitialized();
    final now = DateTime.now().millisecondsSinceEpoch;
    final cached = state.accountStatuses[pluginKey];
    if (!force && cached != null && now - cached.checkedAtMs < _accountCacheTtlMs) {
      return cached;
    }
    final plugin = repoManager.getInstalled(pluginKey);
    if (plugin == null) {
      return const PluginAccountStatus(loggedIn: false);
    }
    PluginAccountStatus status;
    if (plugin.manifest.capabilities.checkAccount) {
      try {
        final data = await _invoke(pluginKey, 'checkAccount', const []);
        final map = data is Map ? Map<String, dynamic>.from(data) : const {};
        status = PluginAccountStatus(
          loggedIn: map['loggedIn'] == true,
          username: map['username']?.toString() ?? '',
          checkedAtMs: now,
        );
      } catch (_) {
        status = PluginAccountStatus(loggedIn: false, checkedAtMs: now);
      }
    } else if (plugin.manifest.account?.type == PluginAccountType.cookies) {
      final bridge = await bridgeFor(pluginKey);
      final names = await bridge.listCookieNames();
      final req = plugin.manifest.account!.requiredCookies;
      final ok = req.isEmpty ? names.isNotEmpty : req.every(names.contains);
      status = PluginAccountStatus(
        loggedIn: ok,
        username: ok ? 'Cookie (${names.length})' : '',
        checkedAtMs: now,
      );
    } else {
      status = PluginAccountStatus(loggedIn: false, checkedAtMs: now);
    }
    if (mounted) {
      final next = Map<String, PluginAccountStatus>.from(state.accountStatuses)
        ..[pluginKey] = status;
      state = state.copyWith(accountStatuses: next);
    }
    return status;
  }

  Future<PluginAccountStatus> loginWithPassword(
    String pluginKey, {
    required String username,
    required String password,
  }) async {
    await ensureInitialized();
    final bridge = await bridgeFor(pluginKey);
    final data = await _invoke(pluginKey, 'login', [
      {'username': username, 'password': password},
    ]);
    await bridge.saveAccountCredentials(username: username, password: password);
    final map = data is Map ? Map<String, dynamic>.from(data) : const {};
    final status = PluginAccountStatus(
      loggedIn: true,
      username: map['username']?.toString().isNotEmpty == true
          ? map['username'].toString()
          : username,
      checkedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (mounted) {
      final next = Map<String, PluginAccountStatus>.from(state.accountStatuses)
        ..[pluginKey] = status;
      state = state.copyWith(accountStatuses: next);
    }
    return status;
  }

  Future<int> importCookies(
    String pluginKey, {
    required String rawCookieHeader,
    String? domain,
  }) async {
    await ensureInitialized();
    final bridge = await bridgeFor(pluginKey);
    final count = await bridge.importCookieHeader(rawCookieHeader, domain: domain);
    await checkAccount(pluginKey, force: true);
    return count;
  }

  Future<void> logout(String pluginKey) async {
    await ensureInitialized();
    final plugin = repoManager.getInstalled(pluginKey);
    if (plugin != null && plugin.isRunnable && plugin.manifest.capabilities.logout) {
      try {
        await _invoke(pluginKey, 'logout', const []);
      } catch (_) {}
    }
    final bridge = await bridgeFor(pluginKey);
    await bridge.clearAllAuthData();
    if (plugin != null && plugin.manifest.domains.isNotEmpty) {
      try {
        await BrowserTransport.instance.clearCookiesForDomains(
          plugin.manifest.domains,
          pluginKey: pluginKey,
        );
      } catch (_) {}
    }
    if (mounted) {
      final next = Map<String, PluginAccountStatus>.from(state.accountStatuses)
        ..remove(pluginKey);
      state = state.copyWith(accountStatuses: next);
    }
  }

  File? peekCachedCoverSync({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
  }) {
    final hasAny = coverUrl.trim().isNotEmpty || fallbackUrls.any((u) => u.trim().isNotEmpty);
    if (!hasAny) return null;
    return imageService.peekCachedCoverSync(
      pluginKey: pluginKey,
      url: coverUrl,
      fallbackUrls: fallbackUrls,
      fallbackOrigin: repoManager.getInstalled(pluginKey)?.manifest.homepage,
    );
  }

  Future<void> invalidateCachedCover({
    required String pluginKey,
    required String coverUrl,
  }) async {
    await imageService.invalidateCachedCover(
      pluginKey: pluginKey,
      url: coverUrl,
      fallbackOrigin: repoManager.getInstalled(pluginKey)?.manifest.homepage,
    );
  }

  Future<File?> fetchCoverFile({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
  }) async {
    final hasAny = coverUrl.trim().isNotEmpty || fallbackUrls.any((u) => u.trim().isNotEmpty);
    if (!hasAny) return null;
    await ensureInitialized();
    final plugin = repoManager.getInstalled(pluginKey);
    if (plugin == null) return null;
    final bridge = await bridgeFor(pluginKey);
    return imageService.fetchCoverFile(
      pluginKey: pluginKey,
      bridge: bridge,
      url: coverUrl,
      fallbackUrls: fallbackUrls,
      fallbackOrigin: plugin.manifest.homepage,
      headers: plugin.manifest.imageHeaders,
      decrypt: plugin.manifest.imageDecrypt,
    );
  }

  @override
  void dispose() {
    unawaited(runtimePool.disposeAll());
    super.dispose();
  }
}

final pluginControllerProvider =
    StateNotifierProvider<PluginController, PluginState>(
  (ref) => PluginController(),
);
