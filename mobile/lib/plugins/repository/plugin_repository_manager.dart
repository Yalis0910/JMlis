import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/network/app_proxy.dart';
import '../../core/network/app_updater.dart';
import '../models/plugin_models.dart';
import '../runtime/plugin_runtime_pool.dart';
import '../security/plugin_url_guard.dart';

/// Manages multi-repository plugin subscriptions, SHA-256 verification, blank sandbox manifest probing, transactional installs
/// with crash rollback, origin pinning, local dev hot-reload, and desensitized
/// export/import.
class PluginRepositoryManager {
  static const int supportedApiVersion = 1;
  static const String currentAppVersion = kAppVersion;

  static const _kReposPref = 'jmlis_plugin_repos_v1';
  static const _kInstalledPref = 'jmlis_plugin_installed_v1';
  static const _kSettingsPrefix = 'jmlis_plugin_settings_v1_';

  final Directory? _customBaseDir;
  final SharedPreferences? _customPrefs;
  final Dio _dio;
  final bool _ownsDio;
  final PluginRuntimePool _runtimePool;
  final String _appVersion;

  Directory? _baseDir;
  SharedPreferences? _prefs;
  bool _initialized = false;
  Future<void>? _initFuture;
  final Map<String, Future<void>> _installLocks = {};

  final List<PluginRepoSubscription> _repos = [];
  final Map<String, InstalledPluginRecord> _installed = {};
  final Map<String, Map<String, dynamic>> _pluginSettings = {};

  PluginRepositoryManager({
    Directory? baseDir,
    SharedPreferences? prefs,
    Dio? dio,
    required PluginRuntimePool runtimePool,
    String appVersion = currentAppVersion,
  })  : _customBaseDir = baseDir,
        _customPrefs = prefs,
        _dio = dio ?? _createDio(),
        _ownsDio = dio == null,
        _runtimePool = runtimePool,
        _appVersion = appVersion;

  static Dio _createDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 20),
        followRedirects: false,
        validateStatus: (_) => true,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.idleTimeout = const Duration(seconds: 25);
        client.maxConnectionsPerHost = 6;
        client.autoUncompress = true;
        return AppProxyManager.instance.attachClient(client, bypassLanHost: false);
      },
    );
    return dio;
  }

  Future<Response<String>> _getTextWithSafeRedirects(
    String initialUrl, {
    bool bypassCache = false,
  }) async {
    final parsed = Uri.tryParse(initialUrl.trim());
    if (parsed == null) {
      throw PluginException(PluginErrorCode.config, '无效地址: $initialUrl');
    }
    var currentUri = parsed;
    for (var hop = 0; hop <= 5; hop++) {
      PluginUrlGuard.validateUrl(currentUri);
      if (_ownsDio) {
        if (AppProxyManager.instance.isProxyActive) {
          if (AppProxyManager.instance.isLanHost(currentUri.host)) {
            throw PluginException(
              PluginErrorCode.config,
              '禁止访问本机或局域网服务地址: ${currentUri.host}',
            );
          }
        } else {
          final addrs = await InternetAddress.lookup(currentUri.host);
          PluginUrlGuard.validateResolvedAddresses(
            currentUri.host,
            addrs,
            isExplicitProxyActive: false,
          );
        }
      }
      final resp = await _dio.get<String>(
        currentUri.toString(),
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: false,
          validateStatus: (_) => true,
          headers: bypassCache
              ? const {'Cache-Control': 'no-cache', 'Pragma': 'no-cache'}
              : null,
        ),
      );
      final status = resp.statusCode ?? 0;
      if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
        final loc = resp.headers.value('location');
        if (loc == null || loc.trim().isEmpty || hop == 5) {
          throw const PluginException(PluginErrorCode.http, '重定向无效或次数过多');
        }
        currentUri = currentUri.resolve(loc.trim());
        continue;
      }
      return resp;
    }
    throw const PluginException(PluginErrorCode.http, '重定向次数过多');
  }

  List<PluginRepoSubscription> get repos => List.unmodifiable(_repos);
  List<InstalledPluginRecord> get installedPlugins =>
      _installed.values.toList(growable: false);

  InstalledPluginRecord? getInstalled(String key) => _installed[key];

  Map<String, dynamic> getPluginSettings(String key) =>
      Map<String, dynamic>.from(_pluginSettings[key] ?? const {});

  Future<Directory> _resolveBaseDir() async {
    if (_baseDir != null) return _baseDir!;
    final dir = _customBaseDir ??
        Directory(
          '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}plugins',
        );
    await dir.create(recursive: true);
    _baseDir = dir;
    return dir;
  }

  Future<SharedPreferences> _resolvePrefs() async {
    if (_prefs != null) return _prefs!;
    _prefs = _customPrefs ?? await SharedPreferences.getInstance();
    return _prefs!;
  }

  Future<Directory> get _scriptsDir async =>
      Directory('${(await _resolveBaseDir()).path}${Platform.pathSeparator}scripts');

  Future<Directory> get _txDir async =>
      Directory('${(await _resolveBaseDir()).path}${Platform.pathSeparator}tx');

  Future<File> _scriptFileOf(String key) async {
    final safeKey = PluginUrlGuard.validatePluginKey(key);
    final dir = await _scriptsDir;
    return File('${dir.path}${Platform.pathSeparator}$safeKey${Platform.pathSeparator}main.js');
  }

  Future<void> ensureInitialized() {
    if (_initialized) return Future<void>.value();
    final pending = _initFuture;
    if (pending != null) return pending;
    final future = () async {
      await _resolveBaseDir();
      final prefs = await _resolvePrefs();

      _repos.clear();
      final rawRepos = prefs.getString(_kReposPref);
      if (rawRepos != null && rawRepos.isNotEmpty) {
        try {
          final list = jsonDecode(rawRepos);
          if (list is List) {
            for (final e in list.whereType<Map>()) {
              _repos.add(PluginRepoSubscription.fromJson(Map<String, dynamic>.from(e)));
            }
          }
        } catch (_) {}
      }

      _installed.clear();
      final rawInstalled = prefs.getString(_kInstalledPref);
      if (rawInstalled != null && rawInstalled.isNotEmpty) {
        try {
          final list = jsonDecode(rawInstalled);
          if (list is List) {
            for (final e in list.whereType<Map>()) {
              final rec = InstalledPluginRecord.fromJson(Map<String, dynamic>.from(e));
              if (PluginUrlGuard.isValidPluginKey(rec.key)) {
                final compat = evaluateCompatibility(
                  apiVersion: rec.manifest.apiVersion,
                  minAppVersion: rec.manifest.minAppVersion,
                  maxAppVersion: rec.manifest.maxAppVersion,
                );
                _installed[rec.key] = rec.copyWith(compatStatus: compat);
                final rawSet = prefs.getString('$_kSettingsPrefix${rec.key}');
                if (rawSet != null && rawSet.isNotEmpty) {
                  try {
                    final decoded = jsonDecode(rawSet);
                    if (decoded is Map) {
                      _pluginSettings[rec.key] = Map<String, dynamic>.from(decoded);
                    }
                  } catch (_) {}
                }
              }
            }
          }
        } catch (_) {}
      }

      await recoverIncompleteTransactions();
      _initialized = true;
    }();
    _initFuture = future;
    future.whenComplete(() {
      if (!_initialized && identical(_initFuture, future)) {
        _initFuture = null;
      }
    });
    return future;
  }

  Future<void> _saveRepos() async {
    final prefs = await _resolvePrefs();
    await prefs.setString(
      _kReposPref,
      jsonEncode(_repos.map((r) => r.toJson()).toList(growable: false)),
    );
  }

  Future<void> _saveInstalled() async {
    final prefs = await _resolvePrefs();
    await prefs.setString(
      _kInstalledPref,
      jsonEncode(_installed.values.map((r) => r.toJson()).toList(growable: false)),
    );
  }

  /// Normalizes `owner/repo`, `owner/repo@branch`, GitHub URL, or direct `index.json`.
  static String normalizeRepoUrl(String rawInput) {
    final input = rawInput.trim();
    if (input.isEmpty) {
      throw const PluginException(PluginErrorCode.config, '仓库地址不能为空');
    }

    // Direct HTTPS URL
    if (input.startsWith('http://') || input.startsWith('https://')) {
      final uri = Uri.tryParse(input);
      if (uri == null) {
        throw PluginException(PluginErrorCode.config, '无效的仓库地址: $input');
      }
      if (uri.host.toLowerCase() == 'github.com') {
        final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
        if (segs.length >= 2) {
          final owner = segs[0];
          final repo = segs[1].replaceFirst(RegExp(r'\.git$'), '');
          if (segs.length >= 4 && (segs[2] == 'tree' || segs[2] == 'blob')) {
            final branch = segs[3];
            if (segs.length > 4 && segs.last.endsWith('.json')) {
              final rel = segs.sublist(4).join('/');
              return 'https://raw.githubusercontent.com/$owner/$repo/$branch/$rel';
            }
            return 'https://raw.githubusercontent.com/$owner/$repo/$branch/index.json';
          }
          return 'https://raw.githubusercontent.com/$owner/$repo/main/index.json';
        }
      }
      PluginUrlGuard.validateUrl(uri);
      return uri.toString();
    }

    // Short syntax: owner/repo or owner/repo@branch
    final shortRe = RegExp(r'^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)(?:@([A-Za-z0-9_./-]+))?$');
    final m = shortRe.firstMatch(input);
    if (m != null) {
      final owner = m.group(1)!;
      final repo = m.group(2)!.replaceFirst(RegExp(r'\.git$'), '');
      final branch = m.group(3) ?? 'main';
      return 'https://raw.githubusercontent.com/$owner/$repo/$branch/index.json';
    }

    throw PluginException(PluginErrorCode.config, '无法识别的仓库格式: $input');
  }

  PluginCompatStatus evaluateCompatibility({
    required int apiVersion,
    required String minAppVersion,
    String? maxAppVersion,
  }) {
    if (apiVersion != supportedApiVersion) {
      return PluginCompatStatus.incompatibleApiVersion;
    }
    try {
      final appVer = Version.parse(_appVersion);
      final minVer = Version.parse(minAppVersion);
      if (appVer < minVer) {
        return PluginCompatStatus.incompatibleAppVersion;
      }
      if (maxAppVersion != null && maxAppVersion.trim().isNotEmpty) {
        final maxVer = Version.parse(maxAppVersion.trim());
        if (appVer >= maxVer) {
          return PluginCompatStatus.incompatibleAppVersion;
        }
      }
      return PluginCompatStatus.compatible;
    } catch (_) {
      return PluginCompatStatus.incompatibleAppVersion;
    }
  }

  Future<PluginRepoIndex> fetchRepoIndex(String normalizedRepoUrl) async {
    final resp = await _getTextWithSafeRedirects(normalizedRepoUrl, bypassCache: true);
    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      throw PluginException(
        PluginErrorCode.http,
        '拉取仓库索引失败 (HTTP ${resp.statusCode})',
        statusCode: resp.statusCode,
      );
    }
    final decoded = jsonDecode(resp.data ?? '');
    if (decoded is! Map) {
      throw const PluginException(PluginErrorCode.parse, '仓库索引格式无效');
    }
    final index = PluginRepoIndex.fromJson(Map<String, dynamic>.from(decoded));
    if (index.apiVersion > supportedApiVersion) {
      throw PluginException(
        PluginErrorCode.unsupported,
        '该仓库索引协议版本 (v${index.apiVersion}) 高于当前应用支持上限 (v$supportedApiVersion)，已保留原有插件继续运行',
      );
    }
    if (index.apiVersion != supportedApiVersion) {
      throw PluginException(
        PluginErrorCode.parse,
        '不支持的仓库索引协议版本: ${index.apiVersion}',
      );
    }
    return index;
  }

  Future<PluginRepoSubscription> addOrRefreshRepo(String rawInput) async {
    await ensureInitialized();
    final normalized = normalizeRepoUrl(rawInput);
    final index = await fetchRepoIndex(normalized);
    final sub = PluginRepoSubscription(
      normalizedUrl: normalized,
      name: index.name.isNotEmpty ? index.name : normalized,
      repoId: index.repoId,
      description: index.description,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      lastIndex: index,
    );
    final idx = _repos.indexWhere((r) => r.normalizedUrl == normalized);
    if (idx >= 0) {
      _repos[idx] = sub;
    } else {
      _repos.add(sub);
    }
    await _saveRepos();
    return sub;
  }

  Future<void> removeRepo(String normalizedUrl) async {
    await ensureInitialized();
    _repos.removeWhere((r) => r.normalizedUrl == normalizedUrl);
    await _saveRepos();
  }

  String _resolvePluginScriptUrl(String normalizedRepoUrl, String relativeFile) {
    final base = Uri.parse(normalizedRepoUrl);
    if (relativeFile.isEmpty ||
        relativeFile.contains('..') ||
        relativeFile.startsWith('/') ||
        relativeFile.contains('\\') ||
        relativeFile.contains('://')) {
      throw PluginException(PluginErrorCode.config, '非法插件文件路径: $relativeFile');
    }
    final resolved = base.resolve(relativeFile);
    if (!PluginUrlGuard.isSameOrigin(base, resolved)) {
      throw PluginException(PluginErrorCode.blocked, '插件脚本路径越界至其他域名: $relativeFile');
    }
    return resolved.toString();
  }

  static String computeSha256Hex(String source) {
    return crypto.sha256.convert(utf8.encode(source)).toString().toLowerCase();
  }

  /// Transactional plugin install/update with SHA-256 verification, blank
  /// sandbox manifest probe, origin-repo pinning, and crash rollback journal.
  Future<InstalledPluginRecord> installFromRepo({
    required String normalizedRepoUrl,
    required PluginRepoEntry entry,
  }) async {
    await ensureInitialized();
    final safeKey = PluginUrlGuard.validatePluginKey(entry.key);
    final prevLock = _installLocks[safeKey] ?? Future<void>.value();
    final completer = Completer<void>();
    final chained = prevLock.then((_) => completer.future, onError: (_) => completer.future);
    _installLocks[safeKey] = chained;
    try {
      await prevLock.catchError((_) {});
      return await _installFromRepoLocked(
        safeKey: safeKey,
        normalizedRepoUrl: normalizedRepoUrl,
        entry: entry,
      );
    } finally {
      if (!completer.isCompleted) completer.complete();
      if (identical(_installLocks[safeKey], chained)) {
        _installLocks.remove(safeKey);
      }
    }
  }

  void _validateEntryForInstall({
    required InstalledPluginRecord? existing,
    required String safeKey,
    required String normalizedRepoUrl,
    required PluginRepoEntry entry,
  }) {
    if (existing != null) {
      if (existing.localDevDir != null) {
        throw const PluginException(
          PluginErrorCode.config,
          '当前为本地调试挂载插件，请先卸载后再从仓库安装',
        );
      }
      if (existing.originRepoUrl.isNotEmpty &&
          existing.originRepoUrl != normalizedRepoUrl) {
        throw PluginException(
          PluginErrorCode.blocked,
          '安全拦截：插件 "$safeKey" 已由其他仓库安装，禁止跨仓库静默覆盖',
        );
      }
      try {
        final curVer = Version.parse(existing.version);
        final nextVer = Version.parse(entry.version);
        if (nextVer < curVer) {
          throw PluginException(
            PluginErrorCode.config,
            '不允许静默降级插件版本 (${existing.version} -> ${entry.version})',
          );
        }
      } on FormatException {
        throw PluginException(PluginErrorCode.config, '无效的语义化版本号: ${entry.version}');
      }
    }

    final compat = evaluateCompatibility(
      apiVersion: supportedApiVersion,
      minAppVersion: entry.minAppVersion,
      maxAppVersion: entry.maxAppVersion,
    );
    if (compat != PluginCompatStatus.compatible) {
      throw PluginException(
        PluginErrorCode.unsupported,
        '插件 "$safeKey" 需要应用版本 >= ${entry.minAppVersion}'
        '${entry.maxAppVersion != null ? ' 且 < ${entry.maxAppVersion}' : ''}',
      );
    }
  }

  Future<InstalledPluginRecord> _installFromRepoLocked({
    required String safeKey,
    required String normalizedRepoUrl,
    required PluginRepoEntry entry,
  }) async {
    final existing = _installed[safeKey];
    var activeEntry = entry;

    _validateEntryForInstall(
      existing: existing,
      safeKey: safeKey,
      normalizedRepoUrl: normalizedRepoUrl,
      entry: activeEntry,
    );

    final txDir = await _txDir;
    await txDir.create(recursive: true);
    final txFile = File('${txDir.path}${Platform.pathSeparator}plugin_install_$safeKey.json');
    final targetFile = await _scriptFileOf(safeKey);
    await targetFile.parent.create(recursive: true);
    final backupFile = File('${targetFile.path}.bak');

    if (await targetFile.exists()) {
      await targetFile.copy(backupFile.path);
    }

    final hadBackup = await backupFile.exists();
    final startedAtMs = DateTime.now().millisecondsSinceEpoch;
    await txFile.writeAsString(
      jsonEncode({
        'key': safeKey,
        'status': 'pending',
        'hadBackup': hadBackup,
        'targetPath': targetFile.path,
        'backupPath': backupFile.path,
        'targetSha256': activeEntry.sha256.toLowerCase(),
        'startedAtMs': startedAtMs,
      }),
      flush: true,
    );

    try {
      final scriptUrl = _resolvePluginScriptUrl(normalizedRepoUrl, activeEntry.file);
      final resp = await _getTextWithSafeRedirects(scriptUrl, bypassCache: true);
      if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
        throw PluginException(
          PluginErrorCode.http,
          '下载插件脚本失败 (HTTP ${resp.statusCode})',
          statusCode: resp.statusCode,
        );
      }
      var source = resp.data ?? '';
      var actualHash = computeSha256Hex(source);
      if (activeEntry.sha256.isEmpty || actualHash != activeEntry.sha256.toLowerCase()) {
        // Cached repo index may be stale; do one best-effort live refresh before failing.
        PluginRepoIndex? freshIndex;
        try {
          freshIndex = await fetchRepoIndex(normalizedRepoUrl);
        } catch (_) {}
        final freshEntry =
            freshIndex?.plugins.where((e) => e.key == safeKey).firstOrNull;
        if (freshEntry != null) {
          final fileChanged = freshEntry.file != activeEntry.file;
          if (fileChanged) {
            _validateEntryForInstall(
              existing: existing,
              safeKey: safeKey,
              normalizedRepoUrl: normalizedRepoUrl,
              entry: freshEntry,
            );
            final freshScriptUrl =
                _resolvePluginScriptUrl(normalizedRepoUrl, freshEntry.file);
            final freshResp =
                await _getTextWithSafeRedirects(freshScriptUrl, bypassCache: true);
            if ((freshResp.statusCode ?? 0) < 200 ||
                (freshResp.statusCode ?? 0) >= 300) {
              throw PluginException(
                PluginErrorCode.http,
                '下载插件脚本失败 (HTTP ${freshResp.statusCode})',
                statusCode: freshResp.statusCode,
              );
            }
            source = freshResp.data ?? '';
            actualHash = computeSha256Hex(source);
          }
          if (freshEntry.sha256.isNotEmpty &&
              actualHash == freshEntry.sha256.toLowerCase()) {
            if (!fileChanged) {
              _validateEntryForInstall(
                existing: existing,
                safeKey: safeKey,
                normalizedRepoUrl: normalizedRepoUrl,
                entry: freshEntry,
              );
            }
            activeEntry = freshEntry;
            final repoIdx =
                _repos.indexWhere((r) => r.normalizedUrl == normalizedRepoUrl);
            if (repoIdx >= 0 && freshIndex != null) {
              _repos[repoIdx] = PluginRepoSubscription(
                normalizedUrl: normalizedRepoUrl,
                name: freshIndex.name.isNotEmpty
                    ? freshIndex.name
                    : normalizedRepoUrl,
                repoId: freshIndex.repoId,
                description: freshIndex.description,
                updatedAtMs: DateTime.now().millisecondsSinceEpoch,
                lastIndex: freshIndex,
              );
              await _saveRepos();
            }
            await txFile.writeAsString(
              jsonEncode({
                'key': safeKey,
                'status': 'pending',
                'hadBackup': hadBackup,
                'targetPath': targetFile.path,
                'backupPath': backupFile.path,
                'targetSha256': activeEntry.sha256.toLowerCase(),
                'startedAtMs': startedAtMs,
              }),
              flush: true,
            );
          }
        }
      }
      if (activeEntry.sha256.isEmpty || actualHash != activeEntry.sha256.toLowerCase()) {
        throw const PluginException(
          PluginErrorCode.blocked,
          'SHA-256 校验失败，已拒绝安装（脚本可能被篡改或索引已过期）',
        );
      }

      // Blank sandbox probe (no init(), no network)
      final manifest = await _runtimePool.probeManifest(source);
      if (manifest.key != safeKey ||
          manifest.version != activeEntry.version ||
          manifest.type != activeEntry.type ||
          manifest.minAppVersion != activeEntry.minAppVersion ||
          manifest.apiVersion != supportedApiVersion) {
        throw const PluginException(
          PluginErrorCode.blocked,
          '插件脚本元数据与仓库索引不一致，已中止安装',
        );
      }
      if (activeEntry.type == PluginMediaType.mixed && activeEntry.mediaTypes.isNotEmpty) {
        final entrySet = activeEntry.effectiveMediaTypes.toSet();
        final manifestSet = manifest.effectiveMediaTypes.toSet();
        if (entrySet.length != manifestSet.length ||
            !entrySet.containsAll(manifestSet)) {
          throw const PluginException(
            PluginErrorCode.blocked,
            '插件脚本声明的媒体类型与仓库索引不一致，已中止安装',
          );
        }
      }
      if (activeEntry.domains.isNotEmpty) {
        final declared = activeEntry.domains.map((d) => d.trim().toLowerCase()).toSet();
        for (final dom in manifest.domains) {
          final norm = dom.trim().toLowerCase();
          if (!declared.contains(norm)) {
            throw PluginException(
              PluginErrorCode.blocked,
              '插件脚本声明了仓库索引未授权的域名: $norm',
            );
          }
        }
      }

      final tmpFile = File('${targetFile.path}.tmp');
      await tmpFile.writeAsString(source, flush: true);
      try {
        await tmpFile.rename(targetFile.path);
      } on FileSystemException {
        if (await targetFile.exists()) await targetFile.delete();
        await tmpFile.rename(targetFile.path);
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      final record = InstalledPluginRecord(
        key: safeKey,
        version: manifest.version,
        originRepoUrl: normalizedRepoUrl,
        enabled: existing?.enabled ?? true,
        sha256: actualHash,
        installedAtMs: existing?.installedAtMs ?? now,
        updatedAtMs: now,
        manifest: manifest,
        compatStatus: PluginCompatStatus.compatible,
      );
      final prevRecord = _installed[safeKey];
      _installed[safeKey] = record;
      try {
        await _saveInstalled();
      } catch (_) {
        if (prevRecord != null) {
          _installed[safeKey] = prevRecord;
        } else {
          _installed.remove(safeKey);
        }
        rethrow;
      }
      await _runtimePool.evict(safeKey);

      if (await backupFile.exists()) await backupFile.delete();
      if (await txFile.exists()) await txFile.delete();
      return record;
    } catch (_) {
      await _rollbackSingleTx(txFile);
      rethrow;
    }
  }

  /// Scans leftover `plugin_install_<key>.json` transaction journals and rolls
  /// back interrupted installs/updates cleanly.
  Future<int> recoverIncompleteTransactions() async {
    final txDir = await _txDir;
    if (!await txDir.exists()) return 0;
    var recovered = 0;
    await for (final entity in txDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.path.split(Platform.pathSeparator).last;
      if (!name.startsWith('plugin_install_') || !name.endsWith('.json')) continue;
      await _rollbackSingleTx(entity);
      recovered++;
    }
    return recovered;
  }

  Future<void> _rollbackSingleTx(File txFile) async {
    try {
      if (!await txFile.exists()) return;
      final map = jsonDecode(await txFile.readAsString());
      if (map is Map) {
        final key = map['key']?.toString() ?? '';
        final targetPath = map['targetPath']?.toString() ?? '';
        final backupPath = map['backupPath']?.toString() ?? '';
        final targetSha256 = map['targetSha256']?.toString().toLowerCase() ?? '';
        final hadBackup = map['hadBackup'] == true;
        final tmpFile = File('$targetPath.tmp');
        if (await tmpFile.exists()) await tmpFile.delete();

        // If prefs already committed this exact version and main.js matches,
        // clean up the leftover journal instead of rolling back a committed install.
        if (key.isNotEmpty && targetSha256.isNotEmpty && targetPath.isNotEmpty) {
          final targetFile = File(targetPath);
          if (_installed[key]?.sha256.toLowerCase() == targetSha256 &&
              await targetFile.exists()) {
            try {
              final diskHash = computeSha256Hex(await targetFile.readAsString());
              if (diskHash == targetSha256) {
                final backupFile = File(backupPath);
                if (await backupFile.exists()) await backupFile.delete();
                return;
              }
            } catch (_) {}
          }
        }

        if (targetPath.isNotEmpty) {
          final targetFile = File(targetPath);
          final backupFile = File(backupPath);
          if (hadBackup && await backupFile.exists()) {
            await backupFile.copy(targetFile.path);
            await backupFile.delete();
          } else if (!hadBackup && await targetFile.exists()) {
            await targetFile.delete();
          }
        }
      }
    } catch (_) {}
    try {
      if (await txFile.exists()) await txFile.delete();
    } catch (_) {}
  }

  /// Checks updates across subscribed repos for all origin-pinned installed plugins.
  Future<List<({InstalledPluginRecord current, PluginRepoEntry update, String repoUrl})>>
      checkUpdates() async {
    await ensureInitialized();
    final updates = <({InstalledPluginRecord current, PluginRepoEntry update, String repoUrl})>[];
    for (final repo in List<PluginRepoSubscription>.from(_repos)) {
      try {
        final fresh = await addOrRefreshRepo(repo.normalizedUrl);
        final index = fresh.lastIndex;
        if (index == null) continue;
        for (final entry in index.plugins) {
          final inst = _installed[entry.key];
          if (inst == null || inst.localDevDir != null) continue;
          if (inst.originRepoUrl != repo.normalizedUrl) continue;
          try {
            if (Version.parse(entry.version) > Version.parse(inst.version)) {
              updates.add((current: inst, update: entry, repoUrl: repo.normalizedUrl));
            }
          } catch (_) {}
        }
      } catch (_) {}
    }
    return updates;
  }

  /// Mounts or hot-reloads a local desktop development plugin folder (`main.js`).
  Future<InstalledPluginRecord> mountLocalDevPlugin(String folderPath) async {
    await ensureInitialized();
    final dir = Directory(folderPath.trim());
    final mainFile = File('${dir.path}${Platform.pathSeparator}main.js');
    if (!await mainFile.exists()) {
      throw PluginException(PluginErrorCode.notFound, '目录中未找到 main.js: $folderPath');
    }
    final source = await mainFile.readAsString();
    final manifest = await _runtimePool.probeManifest(source);
    final safeKey = PluginUrlGuard.validatePluginKey(manifest.key);
    final targetFile = await _scriptFileOf(safeKey);
    await targetFile.parent.create(recursive: true);
    await targetFile.writeAsString(source, flush: true);

    final compat = evaluateCompatibility(
      apiVersion: manifest.apiVersion,
      minAppVersion: manifest.minAppVersion,
      maxAppVersion: manifest.maxAppVersion,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final existing = _installed[safeKey];
    final record = InstalledPluginRecord(
      key: safeKey,
      version: manifest.version,
      originRepoUrl: 'local:${dir.path}',
      enabled: existing?.enabled ?? true,
      sha256: computeSha256Hex(source),
      localDevDir: dir.path,
      installedAtMs: existing?.installedAtMs ?? now,
      updatedAtMs: now,
      manifest: manifest,
      compatStatus: compat,
    );
    _installed[safeKey] = record;
    await _saveInstalled();
    await _runtimePool.evict(safeKey);
    return record;
  }

  Future<InstalledPluginRecord> reloadLocalDevPlugin(String key) async {
    final existing = _installed[key];
    if (existing == null || existing.localDevDir == null) {
      throw const PluginException(PluginErrorCode.notFound, '未找到对应的本地调试插件');
    }
    return mountLocalDevPlugin(existing.localDevDir!);
  }

  Future<String> readPluginScript(String key) async {
    final file = await _scriptFileOf(key);
    if (!await file.exists()) {
      throw PluginException(PluginErrorCode.notFound, '插件脚本不存在: $key');
    }
    return file.readAsString();
  }

  Future<void> setPluginEnabled(String key, bool enabled, {int? updatedAtMs}) async {
    await ensureInitialized();
    final existing = _installed[key];
    if (existing == null) return;
    final ts = updatedAtMs ??
        math.max(DateTime.now().millisecondsSinceEpoch, existing.updatedAtMs + 1);
    _installed[key] = existing.copyWith(enabled: enabled, updatedAtMs: ts);
    await _saveInstalled();
    if (!enabled) {
      await _runtimePool.evict(key);
    }
  }

  Future<void> savePluginSettings(String key, Map<String, dynamic> settings) async {
    await ensureInitialized();
    final safeKey = PluginUrlGuard.validatePluginKey(key);
    _pluginSettings[safeKey] = Map<String, dynamic>.from(settings);
    final prefs = await _resolvePrefs();
    await prefs.setString('$_kSettingsPrefix$safeKey', jsonEncode(settings));
  }

  Future<void> uninstallPlugin(String key) async {
    await ensureInitialized();
    final safeKey = PluginUrlGuard.validatePluginKey(key);
    _installed.remove(safeKey);
    _pluginSettings.remove(safeKey);
    await _saveInstalled();
    final prefs = await _resolvePrefs();
    await prefs.remove('$_kSettingsPrefix$safeKey');
    await _runtimePool.removePluginState(safeKey);
    final scriptFile = await _scriptFileOf(safeKey);
    try {
      if (await scriptFile.parent.exists()) {
        await scriptFile.parent.delete(recursive: true);
      }
    } catch (_) {}
  }

  /// Exports strictly desensitized configuration: NO cookies, passwords, tokens,
  /// secret settings, or `localDevDir`.
  Map<String, dynamic> buildDesensitizedExport() {
    final exportedPlugins = <Map<String, dynamic>>[];
    for (final p in _installed.values) {
      if (p.localDevDir != null) continue;
      final secretKeys = p.manifest.settings
          .where((s) => s.secret)
          .map((s) => s.key)
          .toSet();
      final rawSettings = _pluginSettings[p.key] ?? const <String, dynamic>{};
      final safeSettings = <String, dynamic>{};
      rawSettings.forEach((k, v) {
        if (secretKeys.contains(k)) return;
        if (RegExp(r'cookie|password|token|secret|auth', caseSensitive: false).hasMatch(k)) {
          return;
        }
        safeSettings[k] = v;
      });
      exportedPlugins.add({
        'key': p.key,
        'originRepoUrl': p.originRepoUrl,
        'enabled': p.enabled,
        if (safeSettings.isNotEmpty) 'settings': safeSettings,
      });
    }
    return {
      'format': 'jmlis-plugins-v1',
      'repos': _repos.map((r) => r.normalizedUrl).toList(growable: false),
      'plugins': exportedPlugins,
    };
  }

  String exportAsJson() => jsonEncode(buildDesensitizedExport());

  String exportAsShareUri() {
    final b64 = base64UrlEncode(utf8.encode(exportAsJson()));
    return 'jmlis://plugins?data=$b64';
  }

  Future<({int reposAdded, int pluginsRestored})> importDesensitizedConfig(
    String rawJsonOrUri,
  ) async {
    await ensureInitialized();
    var jsonStr = rawJsonOrUri.trim();
    if (jsonStr.startsWith('jmlis://plugins')) {
      final uri = Uri.tryParse(jsonStr);
      final data = uri?.queryParameters['data'];
      if (data == null || data.isEmpty) {
        throw const PluginException(PluginErrorCode.parse, '分享链接缺少数据参数');
      }
      jsonStr = utf8.decode(base64Url.decode(base64Url.normalize(data)));
    }
    final decoded = jsonDecode(jsonStr);
    if (decoded is! Map || decoded['format'] != 'jmlis-plugins-v1') {
      throw const PluginException(PluginErrorCode.parse, '不支持的插件配置格式');
    }

    var reposAdded = 0;
    final repoList = decoded['repos'] as List? ?? const [];
    for (final rawUrl in repoList) {
      try {
        final normalized = normalizeRepoUrl(rawUrl.toString());
        if (_repos.any((r) => r.normalizedUrl == normalized)) continue;
        await addOrRefreshRepo(normalized);
        reposAdded++;
      } catch (_) {}
    }

    var pluginsRestored = 0;
    final pluginList = decoded['plugins'] as List? ?? const [];
    for (final item in pluginList.whereType<Map>()) {
      final key = item['key']?.toString() ?? '';
      final origin = item['originRepoUrl']?.toString() ?? '';
      final enabled = item['enabled'] != false;
      if (!PluginUrlGuard.isValidPluginKey(key)) continue;
      if (!_installed.containsKey(key) && origin.isNotEmpty) {
        final repo = _repos.where((r) => r.normalizedUrl == origin).firstOrNull;
        final entry = repo?.lastIndex?.plugins.where((e) => e.key == key).firstOrNull;
        if (entry != null) {
          try {
            await installFromRepo(normalizedRepoUrl: origin, entry: entry);
            await setPluginEnabled(key, enabled);
            pluginsRestored++;
          } catch (_) {}
        }
      }
      if (item['settings'] is Map && _installed.containsKey(key)) {
        final rawSet = Map<String, dynamic>.from(item['settings'] as Map);
        rawSet.removeWhere((k, _) =>
            RegExp(r'cookie|password|token|secret|auth', caseSensitive: false).hasMatch(k));
        if (rawSet.isNotEmpty) {
          // Merge so locally configured secret settings are preserved.
          final merged = <String, dynamic>{
            ...getPluginSettings(key),
            ...rawSet,
          };
          await savePluginSettings(key, merged);
        }
      }
    }
    return (reposAdded: reposAdded, pluginsRestored: pluginsRestored);
  }
}
