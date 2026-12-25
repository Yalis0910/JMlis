import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/network/app_updater.dart';

void main() {
  test('compareAppVersions compares semantic versions numerically and ignores build metadata', () {
    expect(compareAppVersions('v2.1.1', '2.1.0'), greaterThan(0));
    expect(compareAppVersions('v2.10.0', 'v2.2.0'), greaterThan(0));
    expect(compareAppVersions('v2.1.0', '2.1.0+42'), 0);
    expect(compareAppVersions('2.1.0', '2.1.1'), lessThan(0));
    expect(compareAppVersions('v2.2.0-beta.1', '2.2.0'), lessThan(0));
    expect(compareAppVersions('v2.2.0-beta.2', 'v2.2.0-beta.1'), greaterThan(0));
    expect(compareAppVersions('v2.2.0', 'v2.2.0-rc.1'), greaterThan(0));
  });

  test('selectBestApkAsset filters non-apk assets and prefers release JMlis APK', () {
    final selected = selectBestApkAsset([
      {
        'name': 'checksums.txt',
        'browser_download_url': 'https://example.com/checksums.txt',
        'size': 128,
      },
      {
        'name': 'app-x86_64-release.apk',
        'browser_download_url': 'https://example.com/x86_64.apk',
        'size': 20000000,
      },
      {
        'name': 'JMlis-v2.1.1.apk',
        'browser_download_url': 'https://example.com/JMlis-v2.1.1.apk',
        'size': 28500000,
      },
    ]);

    expect(selected, isNotNull);
    expect(selected!.name, 'JMlis-v2.1.1.apk');
    expect(selected.sizeBytes, 28500000);

    expect(
      selectBestApkAsset([
        {
          'name': 'source.tar.gz',
          'browser_download_url': 'https://example.com/source.tar.gz',
          'size': 1024,
        },
      ]),
      isNull,
    );
  });

  test('selectBestApkAsset matches device ABI and falls back to universal APK', () {
    final splitAssets = [
      {
        'name': 'JMlis-v2.4.1-armeabi-v7a.apk',
        'browser_download_url': 'https://example.com/JMlis-v2.4.1-armeabi-v7a.apk',
        'size': 24000000,
      },
      {
        'name': 'JMlis-v2.4.1-arm64-v8a.apk',
        'browser_download_url': 'https://example.com/JMlis-v2.4.1-arm64-v8a.apk',
        'size': 25000000,
      },
      {
        'name': 'JMlis-v2.4.1-x86_64.apk',
        'browser_download_url': 'https://example.com/JMlis-v2.4.1-x86_64.apk',
        'size': 26000000,
      },
      {
        'name': 'JMlis-v2.4.1-universal.apk',
        'browser_download_url': 'https://example.com/JMlis-v2.4.1-universal.apk',
        'size': 62000000,
      },
    ];

    expect(
      selectBestApkAsset(splitAssets, currentAbi: Abi.androidArm64)?.name,
      'JMlis-v2.4.1-arm64-v8a.apk',
    );
    expect(
      selectBestApkAsset(splitAssets, currentAbi: Abi.androidArm)?.name,
      'JMlis-v2.4.1-armeabi-v7a.apk',
    );
    expect(
      selectBestApkAsset(splitAssets, currentAbi: Abi.androidX64)?.name,
      'JMlis-v2.4.1-x86_64.apk',
    );
    expect(
      selectBestApkAsset(splitAssets, currentAbi: Abi.androidIA32)?.name,
      'JMlis-v2.4.1-universal.apk',
    );
    expect(
      selectBestApkAsset(splitAssets)?.name,
      'JMlis-v2.4.1-universal.apk',
    );
  });

  test('AppReleaseInfo.fromGithubReleaseJson parses release payload and detects update', () {
    final info = AppReleaseInfo.fromGithubReleaseJson(
      {
        'tag_name': 'v2.2.0',
        'name': 'JMlis v2.2.0',
        'body': '1. 支持应用内检查更新\n2. 优化双页阅读',
        'html_url': 'https://github.com/Yalis0910/JMlis/releases/tag/v2.2.0',
        'published_at': '2026-11-30T02:00:00Z',
        'assets': [
          {
            'name': 'JMlis-v2.2.0.apk',
            'browser_download_url':
                'https://github.com/Yalis0910/JMlis/releases/download/v2.2.0/JMlis-v2.2.0.apk',
            'size': 30000000,
          },
        ],
      },
      currentVersion: '2.1.0',
    );

    expect(info.tagName, 'v2.2.0');
    expect(info.version, '2.2.0');
    expect(info.hasUpdate, isTrue);
    expect(info.hasApkAsset, isTrue);
    expect(info.apkName, 'JMlis-v2.2.0.apk');
    expect(info.apkSizeBytes, 30000000);
    expect(info.publishedAt, isNotNull);

    final same = AppReleaseInfo.fromGithubReleaseJson(
      {
        'tag_name': 'v2.1.0',
        'name': 'v2.1.0',
        'assets': [],
      },
      currentVersion: '2.1.0',
    );
    expect(same.hasUpdate, isFalse);
    expect(same.hasApkAsset, isFalse);
  });

  test('formatBytes formats byte counts cleanly', () {
    expect(formatBytes(0), '未知大小');
    expect(formatBytes(512), '512 B');
    expect(formatBytes(15 * 1024), '15 KB');
    expect(formatBytes((28.4 * 1024 * 1024).round()), '28.4 MB');
  });

  group('AppUpdater resumable download', () {
    AppReleaseInfo buildRelease(int port, int sizeBytes) {
      return AppReleaseInfo(
        tagName: 'v2.4.0',
        version: '2.4.0',
        title: 'JMlis v2.4.0',
        body: 'Test release',
        htmlUrl: 'https://example.com/release',
        publishedAt: DateTime.utc(2026, 12, 1),
        apkName: 'JMlis-v2.4.0.apk',
        apkDownloadUrl: 'http://127.0.0.1:$port/JMlis-v2.4.0.apk',
        apkSizeBytes: sizeBytes,
        windowsAssetName: 'JMlis-v2.4.0-windows-x64-setup.exe',
        windowsDownloadUrl: 'http://127.0.0.1:$port/JMlis-v2.4.0-windows-x64-setup.exe',
        windowsSizeBytes: sizeBytes,
        hasUpdate: true,
      );
    }

    String expectedPartFileName() => Platform.isWindows
        ? 'JMlis-v2.4.0-windows-x64-setup.exe.part'
        : 'JMlis-v2.4.0.apk.part';

    Future<void> abortResponseMidStream(
      HttpRequest req,
      List<int> partialBytes,
      int totalLength,
    ) async {
      await req.drain<void>();
      final socket = await req.response.detachSocket(writeHeaders: false);
      socket.listen((_) {}, onError: (_) {}, cancelOnError: true);
      socket.add(
        ascii.encode(
          'HTTP/1.1 200 OK\r\n'
          'Content-Type: application/octet-stream\r\n'
          'Content-Length: $totalLength\r\n'
          'Connection: close\r\n'
          '\r\n',
        ),
      );
      socket.add(partialBytes);
      await socket.flush();
      await socket.close();
    }

    test('automatically retries with Range header after mid-stream drop', () async {
      final payload = utf8.encode(List.generate(200, (i) => 'chunk-$i-').join());
      final splitAt = payload.length ~/ 2;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final tempDir = await Directory.systemTemp.createTemp('jmlis_upd_retry_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final seenRanges = <String?>[];
      var requestCount = 0;
      server.listen((req) async {
        requestCount += 1;
        final range = req.headers.value(HttpHeaders.rangeHeader);
        seenRanges.add(range);
        if (requestCount == 1) {
          await abortResponseMidStream(
            req,
            payload.sublist(0, splitAt),
            payload.length,
          );
          return;
        }
        if (range != 'bytes=$splitAt-') {
          req.response.statusCode = HttpStatus.badRequest;
          await req.response.close();
          return;
        }
        final remaining = payload.sublist(splitAt);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $splitAt-${payload.length - 1}/${payload.length}',
        );
        req.response.contentLength = remaining.length;
        req.response.add(remaining);
        await req.response.close();
      });

      final release = buildRelease(server.port, payload.length);
      final progressEvents = <int>[];
      var retryEvents = 0;

      final file = await AppUpdater.instance.downloadApk(
        release,
        baseDir: tempDir,
        retryDelays: const [Duration(milliseconds: 10)],
        onProgress: (received, _) => progressEvents.add(received),
        onRetry: (attempt, maxAttempts, _) {
          retryEvents += 1;
          expect(attempt, 1);
          expect(maxAttempts, 4);
        },
      );

      expect(retryEvents, 1);
      expect(seenRanges, [null, 'bytes=$splitAt-']);
      expect(await file.readAsBytes(), payload);
      expect(progressEvents.last, payload.length);
      expect(
        await AppUpdater.instance.getPartialApkSize(release, baseDir: tempDir),
        0,
      );
    });

    test('preserves partial file on failure and resumes on subsequent call', () async {
      final payload = utf8.encode(List.generate(180, (i) => 'line-$i\n').join());
      final splitAt = 420;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final tempDir = await Directory.systemTemp.createTemp('jmlis_upd_resume_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      var callIndex = 0;
      String? resumedRange;
      server.listen((req) async {
        callIndex += 1;
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (callIndex == 1) {
          await abortResponseMidStream(
            req,
            payload.sublist(0, splitAt),
            payload.length,
          );
          return;
        }
        resumedRange = range;
        if (range != 'bytes=$splitAt-') {
          req.response.statusCode = HttpStatus.badRequest;
          await req.response.close();
          return;
        }
        final remaining = payload.sublist(splitAt);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $splitAt-${payload.length - 1}/${payload.length}',
        );
        req.response.contentLength = remaining.length;
        req.response.add(remaining);
        await req.response.close();
      });

      final release = buildRelease(server.port, payload.length);

      await expectLater(
        AppUpdater.instance.downloadApk(
          release,
          baseDir: tempDir,
          maxRetries: 0,
          onProgress: (_, __) {},
        ),
        throwsA(isA<Exception>()),
      );

      expect(
        await AppUpdater.instance.getPartialApkSize(release, baseDir: tempDir),
        splitAt,
      );

      final resumedProgress = <int>[];
      final file = await AppUpdater.instance.downloadApk(
        release,
        baseDir: tempDir,
        onProgress: (received, _) => resumedProgress.add(received),
      );

      expect(resumedRange, 'bytes=$splitAt-');
      expect(resumedProgress.first, splitAt);
      expect(resumedProgress.last, payload.length);
      expect(await file.readAsBytes(), payload);
    });

    test('overwrites partial file cleanly when server ignores Range with 200 OK', () async {
      final payload = utf8.encode(List.generate(120, (i) => 'full-$i|').join());
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final tempDir = await Directory.systemTemp.createTemp('jmlis_upd_200_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final updatesDir = Directory('${tempDir.path}${Platform.pathSeparator}updates');
      await updatesDir.create(recursive: true);
      final partFile = File('${updatesDir.path}${Platform.pathSeparator}${expectedPartFileName()}');
      await partFile.writeAsBytes(List.filled(150, 0x7A));

      server.listen((req) async {
        expect(req.headers.value(HttpHeaders.rangeHeader), 'bytes=150-');
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = payload.length;
        req.response.add(payload);
        await req.response.close();
      });

      final release = buildRelease(server.port, payload.length);
      final file = await AppUpdater.instance.downloadApk(
        release,
        baseDir: tempDir,
        onProgress: (_, __) {},
      );

      expect(await file.readAsBytes(), payload);
    });

    test('recovers from 416 Range Not Satisfiable by restarting from byte 0', () async {
      final payload = utf8.encode(List.generate(100, (i) => 'data-$i;').join());
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final tempDir = await Directory.systemTemp.createTemp('jmlis_upd_416_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final updatesDir = Directory('${tempDir.path}${Platform.pathSeparator}updates');
      await updatesDir.create(recursive: true);
      final partFile = File('${updatesDir.path}${Platform.pathSeparator}${expectedPartFileName()}');
      await partFile.writeAsBytes(List.filled(200, 0x41));

      var attempt = 0;
      server.listen((req) async {
        attempt += 1;
        if (attempt == 1) {
          req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          await req.response.close();
          return;
        }
        expect(req.headers.value(HttpHeaders.rangeHeader), isNull);
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = payload.length;
        req.response.add(payload);
        await req.response.close();
      });

      final release = buildRelease(server.port, payload.length);
      final file = await AppUpdater.instance.downloadApk(
        release,
        baseDir: tempDir,
        onProgress: (_, __) {},
      );

      expect(attempt, 2);
      expect(await file.readAsBytes(), payload);
    });

    test('cancellation preserves partial file for later resume', () async {
      final payload = utf8.encode(List.generate(300, (i) => 'seg-$i-').join());
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final tempDir = await Directory.systemTemp.createTemp('jmlis_upd_cancel_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      server.listen((req) async {
        await abortResponseMidStream(
          req,
          payload.sublist(0, 256),
          payload.length,
        );
      });

      final release = buildRelease(server.port, payload.length);
      final cancelToken = CancelToken();

      await expectLater(
        AppUpdater.instance.downloadApk(
          release,
          baseDir: tempDir,
          cancelToken: cancelToken,
          retryDelays: const [Duration(seconds: 5)],
          onRetry: (_, __, ___) => cancelToken.cancel(),
          onProgress: (_, __) {},
        ),
        throwsA(
          predicate((e) => e.toString().contains('已取消下载')),
        ),
      );

      expect(
        await AppUpdater.instance.getPartialApkSize(release, baseDir: tempDir),
        256,
      );
    });
  });

  group('Windows desktop release asset selection', () {
    test('selectBestWindowsAsset prefers JMlis windows-x64 zip over apk/debug/other files', () {
      final assets = [
        {
          'name': 'checksums.txt',
          'browser_download_url': 'https://example.com/checksums.txt',
          'size': 256,
        },
        {
          'name': 'JMlis-v2.8.7-universal.apk',
          'browser_download_url': 'https://example.com/JMlis-v2.8.7-universal.apk',
          'size': 62000000,
        },
        {
          'name': 'JMlis-v2.8.7-windows-x64-debug.zip',
          'browser_download_url': 'https://example.com/debug.zip',
          'size': 90000000,
        },
        {
          'name': 'JMlis-v2.8.7-windows-x64.zip',
          'browser_download_url': 'https://example.com/JMlis-v2.8.7-windows-x64.zip',
          'size': 24500000,
        },
      ];

      final win = selectBestWindowsAsset(assets);
      expect(win, isNotNull);
      expect(win!.name, 'JMlis-v2.8.7-windows-x64.zip');
      expect(win.sizeBytes, 24500000);

      expect(
        selectBestReleaseAsset(assets, forWindows: true)?.name,
        'JMlis-v2.8.7-windows-x64.zip',
      );
      expect(
        selectBestReleaseAsset(assets, forWindows: false)?.name,
        'JMlis-v2.8.7-universal.apk',
      );
    });

    test('selectBestWindowsAsset returns null when only APK assets exist', () {
      final onlyApk = [
        {
          'name': 'JMlis-v2.8.7-arm64-v8a.apk',
          'browser_download_url': 'https://example.com/JMlis-v2.8.7-arm64-v8a.apk',
          'size': 25000000,
        },
      ];
      expect(selectBestWindowsAsset(onlyApk), isNull);
    });

    test('selectBestWindowsAsset prefers setup.exe over portable zip when both exist', () {
      final assets = [
        {
          'name': 'JMlis-v2.8.7-windows-x64.zip',
          'browser_download_url': 'https://example.com/JMlis-v2.8.7-windows-x64.zip',
          'size': 24500000,
        },
        {
          'name': 'JMlis-v2.8.7-windows-x64-setup.exe',
          'browser_download_url': 'https://example.com/JMlis-v2.8.7-windows-x64-setup.exe',
          'size': 18500000,
        },
        {
          'name': 'JMlis-v2.8.7-windows-x64-debug-setup.exe',
          'browser_download_url': 'https://example.com/debug-setup.exe',
          'size': 80000000,
        },
      ];
      final selected = selectBestWindowsAsset(assets);
      expect(selected, isNotNull);
      expect(selected!.name, 'JMlis-v2.8.7-windows-x64-setup.exe');
    });

    test('buildWindowsInstallerArgs generates silent relaunch args for installed builds', () {
      expect(
        buildWindowsInstallerArgs(isInstalledBuild: true, currentPid: 4321),
        [
          '/SILENT',
          '/SUPPRESSMSGBOXES',
          '/NORESTART',
          '/CLOSEAPPLICATIONS',
          '/WAITPID=4321',
          '/LAUNCHAFTER=1',
        ],
      );
      expect(
        buildWindowsInstallerArgs(isInstalledBuild: false, currentPid: 9876),
        [
          '/CLOSEAPPLICATIONS',
          '/WAITPID=9876',
        ],
      );
    });

    test('isWindowsInstalledBuild detects unins000.exe beside executable', () async {
      final tempDir = await Directory.systemTemp.createTemp('jmlis_win_inst_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final fakeExe = File('${tempDir.path}${Platform.pathSeparator}jmlis.exe');
      await fakeExe.writeAsBytes(const [0]);
      expect(isWindowsInstalledBuild(executablePath: fakeExe.path), isFalse);

      final unins = File('${tempDir.path}${Platform.pathSeparator}unins000.exe');
      await unins.writeAsBytes(const [0]);
      expect(isWindowsInstalledBuild(executablePath: fakeExe.path), isTrue);
    });
  });
}
