import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/js_engine.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/plugins/security/plugin_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeJsEngine implements JsEngine {
  final Map<String, dynamic> manifestOverride;
  String? lastEvaluated;

  _FakeJsEngine(this.manifestOverride);

  @override
  Future<void> initialize() async {}

  @override
  void registerAsyncHandler(String name, Future<String> Function(String) handler) {}

  @override
  Future<String> evaluate(String code, {String? sourceUrl}) async {
    lastEvaluated = code;
    if (code.contains('__inspectManifest')) {
      return jsonEncode(manifestOverride);
    }
    return 'null';
  }

  @override
  Future<String> evaluateAsyncResult(
    String expression, {
    Duration timeout = const Duration(seconds: 15),
    Future<void>? cancelFuture,
  }) async {
    return jsonEncode({'ok': true, 'data': null});
  }

  @override
  Future<void> dispose() async {}
}

class _StubHttpAdapter implements HttpClientAdapter {
  final Map<String, ({int status, String body})> routes;

  _StubHttpAdapter(this.routes);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final hit = routes[options.uri.toString()];
    if (hit == null) {
      return ResponseBody.fromString('not found', 404);
    }
    return ResponseBody.fromString(hit.body, hit.status);
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _manifestJson({
  int apiVersion = 1,
  String key = 'demo',
  String version = '1.0.0',
  String minAppVersion = '3.0.0',
  String? maxAppVersion,
  String type = 'novel',
}) =>
    {
      'apiVersion': apiVersion,
      'key': key,
      'name': 'Demo Plugin',
      'version': version,
      'minAppVersion': minAppVersion,
      'maxAppVersion': maxAppVersion,
      'type': type,
      'domains': ['example.com'],
      'network': {'mode': 'native'},
      'settings': [
        {'key': 'theme', 'type': 'text', 'label': 'Theme'},
        {'key': 'apiToken', 'type': 'text', 'label': 'API Token', 'secret': true},
      ],
    };

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jmlis_repo_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('normalizes GitHub shorthand and URLs', () {
    expect(
      PluginRepositoryManager.normalizeRepoUrl('owner/jmlis-plugins'),
      'https://raw.githubusercontent.com/owner/jmlis-plugins/main/index.json',
    );
    expect(
      PluginRepositoryManager.normalizeRepoUrl('owner/jmlis-plugins@dev'),
      'https://raw.githubusercontent.com/owner/jmlis-plugins/dev/index.json',
    );
    expect(
      PluginRepositoryManager.normalizeRepoUrl('https://github.com/owner/jmlis-plugins'),
      'https://raw.githubusercontent.com/owner/jmlis-plugins/main/index.json',
    );
    expect(
      PluginRepositoryManager.normalizeRepoUrl('https://cdn.example.com/plugins/index.json'),
      'https://cdn.example.com/plugins/index.json',
    );
  });

  test('rejects apiVersion > 1 and pauses incompatible installed plugins without deleting data', () async {
    final prefs = await SharedPreferences.getInstance();
    final script = '// demo v1.0.0';
    final hash = PluginRepositoryManager.computeSha256Hex(script);
    final repoUrl = 'https://cdn.example.com/repo/index.json';
    final dio = Dio();
    dio.httpClientAdapter = _StubHttpAdapter({
      repoUrl: (
        status: 200,
        body: jsonEncode({
          'apiVersion': 2,
          'repoId': 'future',
          'name': 'Future Repo',
          'plugins': [],
        }),
      ),
    });

    final pool = PluginRuntimePool(
      engineFactory: () => _FakeJsEngine(_manifestJson(minAppVersion: '4.0.0')),
      secureStorage: InMemoryPluginSecureStorage(),
      runtimeSourceLoader: () async => '',
    );

    // Pre-seed an installed plugin that requires app >= 4.0.0 (incompatible with 3.0.0)
    await prefs.setString(
      'jmlis_plugin_installed_v1',
      jsonEncode([
        {
          'key': 'demo',
          'version': '1.0.0',
          'originRepoUrl': repoUrl,
          'enabled': true,
          'sha256': hash,
          'manifest': _manifestJson(minAppVersion: '4.0.0'),
        },
      ]),
    );
    await prefs.setString('jmlis_plugin_settings_v1_demo', jsonEncode({'theme': 'warm'}));

    final mgr = PluginRepositoryManager(
      baseDir: tempDir,
      prefs: prefs,
      dio: dio,
      runtimePool: pool,
      appVersion: '3.0.0',
    );
    await mgr.ensureInitialized();

    final installed = mgr.getInstalled('demo');
    expect(installed, isNotNull);
    expect(installed!.compatStatus, PluginCompatStatus.incompatibleAppVersion);
    expect(installed.isRunnable, isFalse);
    // Data is preserved, never deleted.
    expect(mgr.getPluginSettings('demo')['theme'], 'warm');

    // Remote apiVersion 2 index is rejected.
    expect(
      () => mgr.addOrRefreshRepo(repoUrl),
      throwsA(isA<PluginException>()),
    );
    expect(mgr.getInstalled('demo'), isNotNull);
  });

  test('enforces SHA-256 verification, probe match, origin pinning, and no downgrade', () async {
    const repoA = 'https://cdn.example.com/repo-a/index.json';
    const repoB = 'https://cdn.example.com/repo-b/index.json';
    const scriptV1 = '// v1.0.0';
    const scriptV2 = '// v2.0.0';
    final hashV1 = PluginRepositoryManager.computeSha256Hex(scriptV1);
    final hashV2 = PluginRepositoryManager.computeSha256Hex(scriptV2);

    var currentManifest = _manifestJson(version: '1.0.0');
    final dio = Dio();
    dio.httpClientAdapter = _StubHttpAdapter({
      'https://cdn.example.com/repo-a/plugins/demo/main.js': (status: 200, body: scriptV1),
      'https://cdn.example.com/repo-b/plugins/demo/main.js': (status: 200, body: scriptV2),
    });

    final pool = PluginRuntimePool(
      engineFactory: () => _FakeJsEngine(currentManifest),
      secureStorage: InMemoryPluginSecureStorage(),
      runtimeSourceLoader: () async => '',
    );
    final mgr = PluginRepositoryManager(baseDir: tempDir, dio: dio, runtimePool: pool);

    // 1. Bad SHA-256 aborts install.
    await expectLater(
      mgr.installFromRepo(
        normalizedRepoUrl: repoA,
        entry: const PluginRepoEntry(
          key: 'demo',
          name: 'Demo',
          version: '1.0.0',
          minAppVersion: '3.0.0',
          type: PluginMediaType.novel,
          file: 'plugins/demo/main.js',
          sha256: 'deadbeef',
        ),
      ),
      throwsA(isA<PluginException>()),
    );
    expect(mgr.getInstalled('demo'), isNull);

    // 2. Valid install succeeds.
    await mgr.installFromRepo(
      normalizedRepoUrl: repoA,
      entry: PluginRepoEntry(
        key: 'demo',
        name: 'Demo',
        version: '1.0.0',
        minAppVersion: '3.0.0',
        type: PluginMediaType.novel,
        file: 'plugins/demo/main.js',
        sha256: hashV1,
      ),
    );
    expect(mgr.getInstalled('demo')?.version, '1.0.0');

    // 3. Cross-repo hijack blocked.
    currentManifest = _manifestJson(version: '2.0.0');
    await expectLater(
      mgr.installFromRepo(
        normalizedRepoUrl: repoB,
        entry: PluginRepoEntry(
          key: 'demo',
          name: 'Demo',
          version: '2.0.0',
          minAppVersion: '3.0.0',
          type: PluginMediaType.novel,
          file: 'plugins/demo/main.js',
          sha256: hashV2,
        ),
      ),
      throwsA(isA<PluginException>()),
    );

    // 4. Downgrade blocked.
    currentManifest = _manifestJson(version: '0.9.0');
    await expectLater(
      mgr.installFromRepo(
        normalizedRepoUrl: repoA,
        entry: PluginRepoEntry(
          key: 'demo',
          name: 'Demo',
          version: '0.9.0',
          minAppVersion: '3.0.0',
          type: PluginMediaType.novel,
          file: 'plugins/demo/main.js',
          sha256: hashV1,
        ),
      ),
      throwsA(isA<PluginException>()),
    );

    // 5. Undeclared domain in script manifest is blocked against entry.domains.
    currentManifest = _manifestJson(key: 'evil', version: '1.0.0');
    await expectLater(
      mgr.installFromRepo(
        normalizedRepoUrl: repoA,
        entry: PluginRepoEntry(
          key: 'evil',
          name: 'Evil',
          version: '1.0.0',
          minAppVersion: '3.0.0',
          type: PluginMediaType.novel,
          file: 'plugins/demo/main.js',
          sha256: hashV1,
          domains: const ['other.example.net'],
        ),
      ),
      throwsA(isA<PluginException>()),
    );
  });

  test('rolls back incomplete install transaction journal on startup', () async {
    final scriptFile = File('${tempDir.path}/scripts/demo/main.js');
    await scriptFile.parent.create(recursive: true);
    await scriptFile.writeAsString('CORRUPTED_NEW_CONTENT');

    final backupFile = File('${scriptFile.path}.bak');
    await backupFile.writeAsString('GOOD_OLD_CONTENT');

    final txFile = File('${tempDir.path}/tx/plugin_install_demo.json');
    await txFile.parent.create(recursive: true);
    await txFile.writeAsString(jsonEncode({
      'key': 'demo',
      'status': 'pending',
      'hadBackup': true,
      'targetPath': scriptFile.path,
      'backupPath': backupFile.path,
    }));

    final pool = PluginRuntimePool(
      engineFactory: () => _FakeJsEngine(_manifestJson()),
      secureStorage: InMemoryPluginSecureStorage(),
      runtimeSourceLoader: () async => '',
    );
    final mgr = PluginRepositoryManager(baseDir: tempDir, runtimePool: pool);
    await mgr.ensureInitialized();

    expect(await scriptFile.readAsString(), 'GOOD_OLD_CONTENT');
    expect(await txFile.exists(), isFalse);
    expect(await backupFile.exists(), isFalse);
  });

  test('export strips secrets, cookies, tokens, and localDevDir', () async {
    const repoUrl = 'https://cdn.example.com/repo/index.json';
    const script = '// demo';
    final hash = PluginRepositoryManager.computeSha256Hex(script);
    final dio = Dio();
    dio.httpClientAdapter = _StubHttpAdapter({
      'https://cdn.example.com/repo/plugins/demo/main.js': (status: 200, body: script),
    });
    final pool = PluginRuntimePool(
      engineFactory: () => _FakeJsEngine(_manifestJson()),
      secureStorage: InMemoryPluginSecureStorage(),
      runtimeSourceLoader: () async => '',
    );
    final mgr = PluginRepositoryManager(baseDir: tempDir, dio: dio, runtimePool: pool);
    await mgr.installFromRepo(
      normalizedRepoUrl: repoUrl,
      entry: PluginRepoEntry(
        key: 'demo',
        name: 'Demo',
        version: '1.0.0',
        minAppVersion: '3.0.0',
        type: PluginMediaType.novel,
        file: 'plugins/demo/main.js',
        sha256: hash,
      ),
    );
    await mgr.savePluginSettings('demo', {
      'theme': 'paper',
      'apiToken': 'super-secret-token',
      'cookie': 'sid=123',
      'password': 'pw',
    });

    final exported = mgr.buildDesensitizedExport();
    expect(exported.containsKey('mirrorPrefix'), isFalse);
    final encoded = jsonEncode(exported);
    expect(encoded, contains('paper'));
    expect(encoded, isNot(contains('super-secret-token')));
    expect(encoded, isNot(contains('sid=123')));
    expect(encoded, isNot(contains('password')));
    expect(mgr.exportAsShareUri(), startsWith('jmlis://plugins?data='));
  });

  test('concurrent ensureInitialized preserves repos, setPluginEnabled bumps updatedAtMs, and import merges settings', () async {
    const repoUrl = 'https://cdn.example.com/repo/index.json';
    const script = '// demo';
    final hash = PluginRepositoryManager.computeSha256Hex(script);
    final dio = Dio();
    dio.httpClientAdapter = _StubHttpAdapter({
      repoUrl: (
        status: 200,
        body: jsonEncode({
          'apiVersion': 1,
          'name': 'Repo',
          'plugins': [
            {
              'key': 'demo',
              'name': 'Demo',
              'version': '1.0.0',
              'minAppVersion': '3.0.0',
              'type': 'novel',
              'file': 'plugins/demo/main.js',
              'sha256': hash,
            },
          ],
        }),
      ),
      'https://cdn.example.com/repo/plugins/demo/main.js': (status: 200, body: script),
    });
    final pool = PluginRuntimePool(
      engineFactory: () => _FakeJsEngine(_manifestJson()),
      secureStorage: InMemoryPluginSecureStorage(),
      runtimeSourceLoader: () async => '',
    );
    final mgr1 = PluginRepositoryManager(baseDir: tempDir, dio: dio, runtimePool: pool);
    await mgr1.addOrRefreshRepo(repoUrl);
    await mgr1.installFromRepo(
      normalizedRepoUrl: repoUrl,
      entry: PluginRepoEntry(
        key: 'demo',
        name: 'Demo',
        version: '1.0.0',
        minAppVersion: '3.0.0',
        type: PluginMediaType.novel,
        file: 'plugins/demo/main.js',
        sha256: hash,
      ),
    );
    final beforeTs = mgr1.getInstalled('demo')!.updatedAtMs;
    await mgr1.setPluginEnabled('demo', false);
    final afterTs = mgr1.getInstalled('demo')!.updatedAtMs;
    expect(afterTs, greaterThan(beforeTs));

    await mgr1.savePluginSettings('demo', {'theme': 'dark', 'apiToken': 'keep-me'});
    await mgr1.importDesensitizedConfig(jsonEncode({
      'format': 'jmlis-plugins-v1',
      'mirrorPrefix': 'https://ghfast.top/',
      'repos': [''],
      'plugins': [
        {
          'key': 'demo',
          'originRepoUrl': repoUrl,
          'enabled': false,
          'settings': {'theme': 'paper'},
        },
      ],
    }));
    final merged = mgr1.getPluginSettings('demo');
    expect(merged['theme'], 'paper');
    expect(merged['apiToken'], 'keep-me');

    // Absolute URL in entry.file must be rejected
    await expectLater(
      () => mgr1.installFromRepo(
        normalizedRepoUrl: repoUrl,
        entry: PluginRepoEntry(
          key: 'demo',
          name: 'Demo',
          version: '1.0.1',
          minAppVersion: '3.0.0',
          type: PluginMediaType.novel,
          file: 'https://evil.example.org/main.js',
          sha256: hash,
        ),
      ),
      throwsA(isA<PluginException>()),
    );

    // Concurrent ensureInitialized on a fresh instance preserves saved state
    final mgr2 = PluginRepositoryManager(baseDir: tempDir, dio: dio, runtimePool: pool);
    await Future.wait([mgr2.ensureInitialized(), mgr2.ensureInitialized()]);
    expect(mgr2.repos.length, 1);
    expect(mgr2.getInstalled('demo'), isNotNull);
  });

  test('auto-refreshes stale repo index on SHA-256 mismatch and still blocks real tampering', () async {
    const repoUrl = 'https://cdn.example.com/repo-stale/index.json';
    const scriptV1 = '// demo v1.0.0';
    const scriptV11 = '// demo v1.1.0';
    final hashV1 = PluginRepositoryManager.computeSha256Hex(scriptV1);
    final hashV11 = PluginRepositoryManager.computeSha256Hex(scriptV11);

    final routes = <String, ({int status, String body})>{
      repoUrl: (
        status: 200,
        body: jsonEncode({
          'apiVersion': 1,
          'repoId': 'stale-test',
          'name': 'Stale Test Repo',
          'plugins': [
            {
              'key': 'demo',
              'name': 'Demo',
              'version': '1.0.0',
              'minAppVersion': '3.0.0',
              'type': 'novel',
              'file': 'plugins/demo/main.js',
              'sha256': hashV1,
              'domains': ['example.com'],
            },
          ],
        }),
      ),
      'https://cdn.example.com/repo-stale/plugins/demo/main.js': (
        status: 200,
        body: scriptV11,
      ),
    };
    final dio = Dio();
    dio.httpClientAdapter = _StubHttpAdapter(routes);

    var currentManifest = _manifestJson(version: '1.1.0');
    final pool = PluginRuntimePool(
      engineFactory: () => _FakeJsEngine(currentManifest),
      secureStorage: InMemoryPluginSecureStorage(),
      runtimeSourceLoader: () async => '',
    );

    final mgr = PluginRepositoryManager(baseDir: tempDir, dio: dio, runtimePool: pool);
    await mgr.addOrRefreshRepo(repoUrl);
    final staleEntry = mgr.repos.first.lastIndex!.plugins.first;

    // Remote index advances to v1.1.0 matching scriptV11, while caller holds staleEntry (v1.0.0).
    routes[repoUrl] = (
      status: 200,
      body: jsonEncode({
        'apiVersion': 1,
        'repoId': 'stale-test',
        'name': 'Stale Test Repo',
        'plugins': [
          {
            'key': 'demo',
            'name': 'Demo',
            'version': '1.1.0',
            'minAppVersion': '3.0.0',
            'type': 'novel',
            'file': 'plugins/demo/main.js',
            'sha256': hashV11,
            'domains': ['example.com'],
          },
        ],
      }),
    );

    final installed = await mgr.installFromRepo(
      normalizedRepoUrl: repoUrl,
      entry: staleEntry,
    );
    expect(installed.version, '1.1.0');
    expect(installed.sha256, hashV11);
    expect(mgr.repos.first.lastIndex!.plugins.first.version, '1.1.0');
    expect(mgr.repos.first.lastIndex!.plugins.first.sha256, hashV11);

    // If the remote script does NOT match the refreshed index hash, install must still fail as blocked.
    await mgr.uninstallPlugin('demo');
    routes['https://cdn.example.com/repo-stale/plugins/demo/main.js'] = (
      status: 200,
      body: '// tampered script',
    );
    await expectLater(
      mgr.installFromRepo(
        normalizedRepoUrl: repoUrl,
        entry: mgr.repos.first.lastIndex!.plugins.first,
      ),
      throwsA(
        isA<PluginException>().having((e) => e.code, 'code', PluginErrorCode.blocked),
      ),
    );
    expect(mgr.getInstalled('demo'), isNull);
  });
}
