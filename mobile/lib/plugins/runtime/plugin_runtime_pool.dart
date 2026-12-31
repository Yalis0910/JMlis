import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import '../models/plugin_models.dart';
import '../security/plugin_secure_storage.dart';
import '../security/plugin_url_guard.dart';
import 'browser_transport.dart';
import 'js_engine.dart';
import 'plugin_host_bridge.dart';
import 'quickjs_engine_impl.dart';

class _LivePluginRuntime {
  final String pluginKey;
  final String scriptHash;
  final JsEngine engine;
  final PluginHostBridge bridge;
  bool initialized = false;
  Future<void>? initFuture;
  int activeInvocations = 0;
  DateTime lastUsedAt = DateTime.now();

  _LivePluginRuntime({
    required this.pluginKey,
    required this.scriptHash,
    required this.engine,
    required this.bridge,
  });
}

/// Manages isolated per-plugin QuickJS runtime instances with an LRU pool
/// (max 5 active), 5-minute idle eviction, 15s invocation timeout, and
/// `invocationId` cancellation.
class PluginRuntimePool {
  static const int maxActiveRuntimes = 5;
  static const Duration idleTimeout = Duration(minutes: 5);
  static const Duration defaultInvokeTimeout = Duration(seconds: 15);
  static const String runtimeAssetPath = 'assets/plugins/jmlis_runtime.js';

  final JsEngineFactory _engineFactory;
  final PluginSecureStorage _secureStorage;
  final Future<Directory> Function() _resolveDataRoot;
  final Future<String> Function()? _runtimeSourceLoader;
  final Dio? _customDio;
  final DnsLookupFn? _customDnsLookup;
  final bool Function()? _isExplicitProxyActive;
  final BrowserHtmlFetchFn? _browserHtmlFetcher;

  final LinkedHashMap<String, _LivePluginRuntime> _pool =
      LinkedHashMap<String, _LivePluginRuntime>();
  final Map<String, PluginHostBridge> _detachedBridges = {};
  final Map<String, Future<_LivePluginRuntime>> _loadingRuntimes = {};
  Timer? _idleTimer;
  String? _cachedRuntimeJs;
  int _invocationSeq = 0;

  PluginRuntimePool({
    JsEngineFactory? engineFactory,
    PluginSecureStorage? secureStorage,
    Future<Directory> Function()? resolveDataRoot,
    Future<String> Function()? runtimeSourceLoader,
    Dio? dio,
    DnsLookupFn? dnsLookup,
    bool Function()? isExplicitProxyActive,
    this._browserHtmlFetcher,
  })  : _engineFactory = engineFactory ?? (() => QuickJsEngineImpl()),
        _secureStorage = secureStorage ?? const FlutterPluginSecureStorage(),
        _resolveDataRoot = resolveDataRoot ?? _defaultDataRoot,
        _runtimeSourceLoader = runtimeSourceLoader,
        _customDio = dio,
        _customDnsLookup = dnsLookup,
        _isExplicitProxyActive = isExplicitProxyActive;

  static Future<Directory> _defaultDataRoot() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}${Platform.pathSeparator}plugins${Platform.pathSeparator}data');
    await dir.create(recursive: true);
    return dir;
  }

  static bool _bridgeMatchesManifest(PluginHostBridge bridge, PluginManifest manifest) {
    if (bridge.networkMode != manifest.networkMode) return false;
    if (bridge.allowedDomains.length != manifest.domains.length) return false;
    for (var i = 0; i < bridge.allowedDomains.length; i++) {
      if (bridge.allowedDomains[i] != manifest.domains[i]) return false;
    }
    if (bridge.defaultNetworkHeaders.length != manifest.networkHeaders.length) return false;
    for (final entry in manifest.networkHeaders.entries) {
      if (bridge.defaultNetworkHeaders[entry.key] != entry.value) return false;
    }
    return true;
  }

  Future<PluginHostBridge> _createBridge(InstalledPluginRecord plugin) async {
    final dataRoot = await _resolveDataRoot();
    final storeDir = Directory('${dataRoot.path}${Platform.pathSeparator}${plugin.key}');
    return PluginHostBridge(
      pluginKey: plugin.key,
      allowedDomains: plugin.manifest.domains,
      networkMode: plugin.manifest.networkMode,
      defaultNetworkHeaders: plugin.manifest.networkHeaders,
      storeDir: storeDir,
      secureStorage: _secureStorage,
      dio: _customDio,
      dnsLookup: _customDnsLookup,
      isExplicitProxyActive: _isExplicitProxyActive,
      browserHtmlFetcher: _browserHtmlFetcher ??
          (_customDio == null
              ? BrowserTransport.instance.fetchDocumentInHeadlessWebView
              : null),
    );
  }

  Future<String> _loadRuntimeJs() async {
    final cached = _cachedRuntimeJs;
    if (cached != null) return cached;
    final loader = _runtimeSourceLoader;
    final src = loader != null
        ? await loader()
        : await rootBundle.loadString(runtimeAssetPath);
    _cachedRuntimeJs = src;
    return src;
  }

  void _ensureIdleTimer() {
    _idleTimer ??= Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(evictIdle());
    });
  }

  Future<void> evictIdle() async {
    final now = DateTime.now();
    final expired = <String>[];
    _pool.forEach((k, rt) {
      if (rt.activeInvocations <= 0 && now.difference(rt.lastUsedAt) >= idleTimeout) {
        expired.add(k);
      }
    });
    for (final k in expired) {
      await evict(k);
    }
    if (_pool.isEmpty) {
      _idleTimer?.cancel();
      _idleTimer = null;
    }
  }

  Future<void> evict(String pluginKey) async {
    final rt = _pool.remove(pluginKey);
    final detached = _detachedBridges.remove(pluginKey);
    if (rt != null) {
      rt.bridge.dispose();
      await rt.engine.dispose();
    }
    if (detached != null && !identical(detached, rt?.bridge)) {
      detached.dispose();
    }
  }

  Future<void> disposeAll() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final runtimes = _pool.values.toList(growable: false);
    final detached = _detachedBridges.values.toList(growable: false);
    _pool.clear();
    _detachedBridges.clear();
    _loadingRuntimes.clear();
    final disposedBridges = <PluginHostBridge>{};
    for (final rt in runtimes) {
      disposedBridges.add(rt.bridge);
      rt.bridge.dispose();
      await rt.engine.dispose();
    }
    for (final b in detached) {
      if (!disposedBridges.contains(b)) b.dispose();
    }
  }

  /// Creates or returns a lightweight bridge for non-JS operations (e.g., cover
  /// fetching, manual cookie import, log inspection) without spawning QuickJS.
  Future<PluginHostBridge> bridgeFor(InstalledPluginRecord plugin) async {
    final live = _pool[plugin.key];
    if (live != null && _bridgeMatchesManifest(live.bridge, plugin.manifest)) {
      return live.bridge;
    }
    final existing = _detachedBridges[plugin.key];
    if (existing != null) {
      if (_bridgeMatchesManifest(existing, plugin.manifest)) {
        return existing;
      }
      _detachedBridges.remove(plugin.key);
      existing.dispose();
    }
    final bridge = await _createBridge(plugin);
    _detachedBridges[plugin.key] = bridge;
    return bridge;
  }

  Future<void> removePluginState(String pluginKey) async {
    await evict(pluginKey);
    await _secureStorage.clearPlugin(pluginKey);
    try {
      final dataRoot = await _resolveDataRoot();
      final storeDir = Directory('${dataRoot.path}${Platform.pathSeparator}$pluginKey');
      if (await storeDir.exists()) {
        await storeDir.delete(recursive: true);
      }
    } catch (_) {}
  }

  List<PluginLogEntry> logsFor(String pluginKey) {
    return _pool[pluginKey]?.bridge.logs ?? _detachedBridges[pluginKey]?.logs ?? const [];
  }

  void clearLogsFor(String pluginKey) {
    _pool[pluginKey]?.bridge.clearLogs();
    _detachedBridges[pluginKey]?.clearLogs();
  }

  /// Probes a plugin script inside a fresh blank sandbox WITHOUT calling `init()`
  /// or allowing any network/cookie/store access.
  Future<PluginManifest> probeManifest(String scriptSource) async {
    final runtimeJs = await _loadRuntimeJs();
    final engine = _engineFactory();
    try {
      await engine.initialize();
      engine.registerAsyncHandler('request', (_) async {
        throw const PluginException(PluginErrorCode.unsupported, '预检沙箱禁止网络请求');
      });
      engine.registerAsyncHandler('cookies', (_) async {
        throw const PluginException(PluginErrorCode.unsupported, '预检沙箱禁止访问 Cookie');
      });
      engine.registerAsyncHandler('store', (_) async {
        throw const PluginException(PluginErrorCode.unsupported, '预检沙箱禁止访问存储');
      });
      engine.registerAsyncHandler('crypto', (_) async => 'null');
      engine.registerAsyncHandler('html', (_) async => 'null');
      engine.registerAsyncHandler('log', (_) async => 'null');

      await engine.evaluate(PluginHostBridge.nativeBindingJs, sourceUrl: 'jmlis_native.js');
      await engine.evaluate(runtimeJs, sourceUrl: 'jmlis_runtime.js');
      await engine.evaluate(scriptSource, sourceUrl: 'probe_plugin.js');
      final rawManifest = await engine.evaluate('Jmlis.__inspectManifest()', sourceUrl: 'inspect.js');
      final decoded = jsonDecode(rawManifest);
      if (decoded is! Map) {
        throw const PluginException(PluginErrorCode.parse, '插件 Manifest 格式无效');
      }
      final manifest = PluginManifest.fromJson(Map<String, dynamic>.from(decoded));
      PluginUrlGuard.validatePluginKey(manifest.key);
      if (manifest.apiVersion != 1) {
        throw PluginException(
          PluginErrorCode.config,
          '不支持的插件协议版本: ${manifest.apiVersion}',
        );
      }
      return manifest;
    } finally {
      await engine.dispose();
    }
  }

  Future<void> _ensureInitializedRuntime(
    _LivePluginRuntime rt,
    Map<String, dynamic> settingsSnapshot,
  ) async {
    if (rt.initialized) return;
    final pending = rt.initFuture;
    if (pending != null) {
      await pending;
      return;
    }
    final future = () async {
      try {
        await _callRaw(
          rt,
          method: 'init',
          args: const [],
          settingsSnapshot: settingsSnapshot,
          timeout: defaultInvokeTimeout,
        );
        rt.initialized = true;
      } on PluginException catch (e) {
        if (e.code == PluginErrorCode.unsupported) {
          rt.initialized = true;
        } else {
          rethrow;
        }
      }
    }();
    rt.initFuture = future;
    try {
      await future;
    } finally {
      if (identical(rt.initFuture, future)) {
        rt.initFuture = null;
      }
    }
  }

  Future<_LivePluginRuntime> _ensureRuntime(
    InstalledPluginRecord plugin,
    String scriptSource,
    String scriptHash,
    Map<String, dynamic> settingsSnapshot,
  ) async {
    final existing = _pool.remove(plugin.key);
    if (existing != null) {
      if (existing.scriptHash == scriptHash &&
          _bridgeMatchesManifest(existing.bridge, plugin.manifest)) {
        existing.lastUsedAt = DateTime.now();
        _pool[plugin.key] = existing;
        await _ensureInitializedRuntime(existing, settingsSnapshot);
        return existing;
      }
      existing.bridge.dispose();
      await existing.engine.dispose();
    }

    final inflight = _loadingRuntimes[plugin.key];
    if (inflight != null) {
      final loaded = await inflight;
      if (loaded.scriptHash == scriptHash &&
          _bridgeMatchesManifest(loaded.bridge, plugin.manifest)) {
        await _ensureInitializedRuntime(loaded, settingsSnapshot);
        return loaded;
      }
    }

    final loadFuture = () async {
      while (_pool.length >= maxActiveRuntimes) {
        final evictKey = _pool.entries
            .where((e) => e.value.activeInvocations <= 0)
            .map((e) => e.key)
            .firstOrNull;
        if (evictKey == null) break;
        await evict(evictKey);
      }

      final runtimeJs = await _loadRuntimeJs();
      PluginHostBridge? bridge = _detachedBridges.remove(plugin.key);
      if (bridge != null && !_bridgeMatchesManifest(bridge, plugin.manifest)) {
        bridge.dispose();
        bridge = null;
      }
      bridge ??= await _createBridge(plugin);

      final engine = _engineFactory();
      try {
        await engine.initialize();
        for (final handler in const ['request', 'html', 'crypto', 'cookies', 'store', 'log']) {
          engine.registerAsyncHandler(
            handler,
            (payload) => bridge!.handleNativeCall(handler, payload),
          );
        }

        await engine.evaluate(PluginHostBridge.nativeBindingJs, sourceUrl: 'jmlis_native.js');
        await engine.evaluate(runtimeJs, sourceUrl: 'jmlis_runtime.js');
        await engine.evaluate(scriptSource, sourceUrl: '${plugin.key}/main.js');
      } catch (_) {
        bridge.dispose();
        await engine.dispose();
        rethrow;
      }

      final rt = _LivePluginRuntime(
        pluginKey: plugin.key,
        scriptHash: scriptHash,
        engine: engine,
        bridge: bridge,
      );
      _pool[plugin.key] = rt;
      _ensureIdleTimer();
      return rt;
    }();

    _loadingRuntimes[plugin.key] = loadFuture;
    final _LivePluginRuntime rt;
    try {
      rt = await loadFuture;
    } finally {
      if (identical(_loadingRuntimes[plugin.key], loadFuture)) {
        _loadingRuntimes.remove(plugin.key);
      }
    }

    await _ensureInitializedRuntime(rt, settingsSnapshot);
    return rt;
  }

  Future<dynamic> _callRaw(
    _LivePluginRuntime rt, {
    required String method,
    required List<dynamic> args,
    required Map<String, dynamic> settingsSnapshot,
    required Duration timeout,
    CancelToken? cancelToken,
  }) async {
    final invId = '${rt.pluginKey}_${++_invocationSeq}';
    rt.lastUsedAt = DateTime.now();
    rt.activeInvocations++;

    Future<void>? cancelFuture;
    if (cancelToken != null) {
      cancelFuture = cancelToken.whenCancel.then((_) {
        rt.bridge.cancelInvocation(invId);
      });
    }

    try {
      final expr =
          'Jmlis.__invoke(${jsonEncode(invId)}, ${jsonEncode(method)}, ${jsonEncode(jsonEncode(args))}, ${jsonEncode(jsonEncode(settingsSnapshot))})';
      final raw = await rt.engine.evaluateAsyncResult(
        expr,
        timeout: timeout,
        cancelFuture: cancelFuture,
      );
      final envelope = jsonDecode(raw);
      if (envelope is! Map) {
        throw const PluginException(PluginErrorCode.parse, '插件返回值格式无效');
      }
      if (envelope['ok'] == true) {
        return envelope['data'];
      }
      final errMap = envelope['error'] is Map
          ? Map<String, dynamic>.from(envelope['error'] as Map)
          : const <String, dynamic>{};
      throw PluginException.fromJson(errMap);
    } on PluginException {
      rt.bridge.cancelInvocation(invId);
      rethrow;
    } finally {
      rt.activeInvocations = rt.activeInvocations > 0 ? rt.activeInvocations - 1 : 0;
      rt.bridge.cancelInvocation(invId);
    }
  }

  Future<dynamic> invoke(
    InstalledPluginRecord plugin, {
    required String scriptSource,
    required String scriptHash,
    required String method,
    List<dynamic> args = const [],
    Map<String, dynamic> settingsSnapshot = const {},
    Duration timeout = defaultInvokeTimeout,
    CancelToken? cancelToken,
  }) async {
    if (!plugin.isRunnable) {
      throw PluginException(
        PluginErrorCode.config,
        plugin.compatStatus == PluginCompatStatus.compatible
            ? '插件已停用: ${plugin.manifest.name}'
            : '插件与当前版本不兼容，已暂停运行',
      );
    }
    final rt = await _ensureRuntime(plugin, scriptSource, scriptHash, settingsSnapshot);
    return _callRaw(
      rt,
      method: method,
      args: args,
      settingsSnapshot: settingsSnapshot,
      timeout: timeout,
      cancelToken: cancelToken,
    );
  }
}
