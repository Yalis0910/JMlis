import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart' show VoidCallback;

import '../../core/network/app_proxy.dart';
import '../repository/plugin_repository_manager.dart';
import '../security/plugin_url_guard.dart';
import 'plugin_library_store.dart';

/// Delegate implemented for `DesktopLanServer`'s `/api/v2/sync/plugins` route.
abstract class DesktopLanPluginSyncDelegate {
  Future<Map<String, dynamic>> handleLanMergePlugins(Map<String, dynamic> incoming);
}

/// Coordinates credential-free bidirectional LWW synchronization of plugin
/// subscriptions, enabled states, and multi-source library records between
/// PC and Android over LAN.
class PluginLanSyncCoordinator {
  static const String syncFormat = 'jmlis-plugins-sync-v1';

  static final Set<String> _forbiddenSecretKeys = {
    'cookie',
    'cookies',
    'password',
    'passwd',
    'token',
    'secret',
    'authorization',
    'localdevdir',
    'proxy-authorization',
    'set-cookie',
  };

  /// Recursively strips credential / local-only keys before storing or returning payloads.
  static Map<String, dynamic> sanitizePayload(Map<String, dynamic> raw) {
    dynamic cleanValue(dynamic value) {
      if (value is Map) {
        final out = <String, dynamic>{};
        value.forEach((k, v) {
          final key = k.toString();
          if (_forbiddenSecretKeys.contains(key.toLowerCase())) return;
          out[key] = cleanValue(v);
        });
        return out;
      }
      if (value is List) {
        return value.map(cleanValue).toList(growable: false);
      }
      return value;
    }

    return Map<String, dynamic>.from(cleanValue(raw) as Map);
  }

  static Future<Map<String, dynamic>> buildOutgoingPayload({
    required PluginRepositoryManager repoManager,
    required PluginLibraryStore libraryStore,
  }) async {
    await repoManager.ensureInitialized();
    await libraryStore.ensureLoaded();

    final pluginEntries = <Map<String, dynamic>>[];
    for (final p in repoManager.installedPlugins) {
      if (p.localDevDir != null) continue;
      pluginEntries.add({
        'key': p.key,
        'originRepoUrl': p.originRepoUrl,
        'enabled': p.enabled,
        'updatedAtMs': p.updatedAtMs,
      });
    }

    return sanitizePayload({
      'format': syncFormat,
      'mirrorPrefix': repoManager.mirrorPrefix,
      'repos': repoManager.repos.map((r) => r.normalizedUrl).toList(growable: false),
      'plugins': pluginEntries,
      'library': libraryStore.buildSyncPayload(),
    });
  }

  static Future<Map<String, dynamic>> mergeIncomingPayload(
    Map<String, dynamic> incoming, {
    required PluginRepositoryManager repoManager,
    required PluginLibraryStore libraryStore,
    bool autoInstallMissing = false,
    VoidCallback? onBackgroundInstalled,
  }) async {
    await repoManager.ensureInitialized();
    await libraryStore.ensureLoaded();

    final safe = sanitizePayload(incoming);

    final mirror = safe['mirrorPrefix']?.toString() ?? '';
    if (mirror.isNotEmpty && repoManager.mirrorPrefix.isEmpty) {
      try {
        await repoManager.setMirrorPrefix(mirror);
      } catch (_) {}
    }

    final existingRepoUrls = repoManager.repos.map((r) => r.normalizedUrl).toSet();
    final incomingRepos = safe['repos'];
    if (incomingRepos is List) {
      for (final rawUrl in incomingRepos) {
        try {
          final normalized = PluginRepositoryManager.normalizeRepoUrl(rawUrl.toString());
          PluginUrlGuard.validateUrl(Uri.parse(normalized));
          if (!existingRepoUrls.contains(normalized)) {
            await repoManager.addOrRefreshRepo(normalized);
            existingRepoUrls.add(normalized);
          }
        } catch (_) {}
      }
    }

    final incomingPlugins = safe['plugins'];
    if (incomingPlugins is List) {
      for (final item in incomingPlugins.whereType<Map>()) {
        final key = item['key']?.toString() ?? '';
        final origin = item['originRepoUrl']?.toString() ?? '';
        final enabled = item['enabled'] != false;
        final updatedAtMs = (item['updatedAtMs'] as num?)?.toInt() ?? 0;
        if (!PluginUrlGuard.isValidPluginKey(key)) continue;
        final installed = repoManager.getInstalled(key);
        if (installed != null) {
          if (installed.localDevDir == null && updatedAtMs > installed.updatedAtMs) {
            await repoManager.setPluginEnabled(key, enabled, updatedAtMs: updatedAtMs);
          }
        } else if (autoInstallMissing && origin.isNotEmpty) {
          final repo = repoManager.repos.where((r) => r.normalizedUrl == origin).firstOrNull;
          final entry = repo?.lastIndex?.plugins.where((e) => e.key == key).firstOrNull;
          if (entry != null) {
            unawaited(() async {
              try {
                await repoManager.installFromRepo(normalizedRepoUrl: origin, entry: entry);
                await repoManager.setPluginEnabled(key, enabled, updatedAtMs: updatedAtMs);
                onBackgroundInstalled?.call();
              } catch (_) {}
            }());
          }
        }
      }
    }

    final libMap = safe['library'];
    if (libMap is Map) {
      await libraryStore.mergeSyncPayload(Map<String, dynamic>.from(libMap));
    }

    return buildOutgoingPayload(
      repoManager: repoManager,
      libraryStore: libraryStore,
    );
  }

  static Future<bool> syncWithLanPeer({
    required String serverUrl,
    String panelToken = '',
    required PluginRepositoryManager repoManager,
    required PluginLibraryStore libraryStore,
    Dio? dio,
    VoidCallback? onBackgroundInstalled,
  }) async {
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return false;
    final ownsDio = dio == null;
    final client = dio ??
        () {
          final d = Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 20),
              sendTimeout: const Duration(seconds: 8),
              validateStatus: (_) => true,
            ),
          );
          d.httpClientAdapter = IOHttpClientAdapter(
            createHttpClient: () {
              final hc = HttpClient();
              hc.idleTimeout = const Duration(seconds: 15);
              return AppProxyManager.instance.attachClient(hc, bypassLanHost: true);
            },
          );
          return d;
        }();
    try {
      final payload = await buildOutgoingPayload(
        repoManager: repoManager,
        libraryStore: libraryStore,
      );
      final headers = <String, String>{
        'Content-Type': 'application/json',
        if (panelToken.trim().isNotEmpty) 'X-Panel-Token': panelToken.trim(),
      };
      final resp = await client.post<dynamic>(
        '$base/api/v2/sync/plugins',
        data: payload,
        options: Options(headers: headers),
      );
      final status = resp.statusCode ?? 0;
      // Older Python NAS servers won't have this endpoint; fail silently.
      if (status == 404 || status == 405 || status == 501) return false;
      if (status < 200 || status >= 300) return false;
      final body = resp.data;
      if (body is Map) {
        final inner = body['data'] is Map
            ? Map<String, dynamic>.from(body['data'] as Map)
            : Map<String, dynamic>.from(body);
        await mergeIncomingPayload(
          inner,
          repoManager: repoManager,
          libraryStore: libraryStore,
          autoInstallMissing: true,
          onBackgroundInstalled: onBackgroundInstalled,
        );
        return true;
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      if (ownsDio) {
        try {
          client.close(force: true);
        } catch (_) {}
      }
    }
  }
}

/// Process-wide bridge allowing `HybridController` and `DesktopLanServer` to
/// sync plugin state without coupling directly to Riverpod providers.
class PluginLanSyncHub implements DesktopLanPluginSyncDelegate {
  PluginLanSyncHub._();

  static final PluginLanSyncHub instance = PluginLanSyncHub._();

  PluginRepositoryManager? _repoManager;
  PluginLibraryStore? _libraryStore;
  VoidCallback? _onMerged;
  final Set<VoidCallback> _listeners = {};

  void addListener(VoidCallback listener) {
    _listeners.add(listener);
  }

  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  void _notifyAll() {
    _onMerged?.call();
    for (final listener in _listeners.toList(growable: false)) {
      try {
        listener();
      } catch (_) {}
    }
  }

  void attach({
    required PluginRepositoryManager repoManager,
    required PluginLibraryStore libraryStore,
    VoidCallback? onMerged,
  }) {
    _repoManager = repoManager;
    _libraryStore = libraryStore;
    _onMerged = onMerged;
  }

  @override
  Future<Map<String, dynamic>> handleLanMergePlugins(Map<String, dynamic> incoming) async {
    final repo = _repoManager;
    final lib = _libraryStore ?? PluginLibraryStore.instance;
    if (repo == null) {
      final mergedLib = await lib.mergeSyncPayload(
        incoming['library'] is Map
            ? Map<String, dynamic>.from(incoming['library'] as Map)
            : const {},
      );
      _notifyAll();
      return PluginLanSyncCoordinator.sanitizePayload({
        'format': PluginLanSyncCoordinator.syncFormat,
        'repos': const [],
        'plugins': const [],
        'library': mergedLib,
      });
    }
    final result = await PluginLanSyncCoordinator.mergeIncomingPayload(
      incoming,
      repoManager: repo,
      libraryStore: lib,
      autoInstallMissing: true,
      onBackgroundInstalled: _notifyAll,
    );
    _notifyAll();
    return result;
  }

  Future<bool> syncWithPeer({
    required String serverUrl,
    String panelToken = '',
  }) async {
    final repo = _repoManager;
    final lib = _libraryStore ?? PluginLibraryStore.instance;
    if (repo == null) return false;
    final ok = await PluginLanSyncCoordinator.syncWithLanPeer(
      serverUrl: serverUrl,
      panelToken: panelToken,
      repoManager: repo,
      libraryStore: lib,
      onBackgroundInstalled: _notifyAll,
    );
    if (ok) _notifyAll();
    return ok;
  }
}
