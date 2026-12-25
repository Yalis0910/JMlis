import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../platform/platform_capabilities.dart';

const String kGithubOwner = 'Yalis0910';
const String kGithubRepo = 'JMlis';
const String kGithubRepoUrl = 'https://github.com/$kGithubOwner/$kGithubRepo';
const String kLatestReleaseApiUrl =
    'https://api.github.com/repos/$kGithubOwner/$kGithubRepo/releases/latest';
const String kReleasesPageUrl =
    'https://github.com/$kGithubOwner/$kGithubRepo/releases';

/// 由 CI `--dart-define=APP_VERSION=...` 注入；本地直编时默认与 pubspec.yaml 保持同步。
const String kAppVersion = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '3.0.0',
);
const int kAppBuildNumber = int.fromEnvironment(
  'APP_BUILD',
  defaultValue: 29,
);

class AppSemVer implements Comparable<AppSemVer> {
  final int major;
  final int minor;
  final int patch;
  final List<String> preRelease;
  final int? build;

  const AppSemVer({
    required this.major,
    required this.minor,
    required this.patch,
    this.preRelease = const [],
    this.build,
  });

  static AppSemVer? tryParse(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('v') || s.startsWith('V')) {
      s = s.substring(1).trim();
    }
    if (s.isEmpty) return null;

    int? build;
    final plusIdx = s.indexOf('+');
    if (plusIdx >= 0) {
      final buildStr = s.substring(plusIdx + 1).trim();
      build = int.tryParse(buildStr);
      s = s.substring(0, plusIdx);
    }

    var preParts = const <String>[];
    final dashIdx = s.indexOf('-');
    if (dashIdx >= 0) {
      final preStr = s.substring(dashIdx + 1).trim();
      if (preStr.isNotEmpty) {
        preParts = preStr.split('.').where((e) => e.isNotEmpty).toList();
      }
      s = s.substring(0, dashIdx);
    }

    final core = s.split('.');
    if (core.isEmpty || core.length > 3) return null;
    final major = int.tryParse(core[0]);
    final minor = core.length > 1 ? int.tryParse(core[1]) : 0;
    final patch = core.length > 2 ? int.tryParse(core[2]) : 0;
    if (major == null || minor == null || patch == null) return null;
    if (major < 0 || minor < 0 || patch < 0) return null;

    return AppSemVer(
      major: major,
      minor: minor,
      patch: patch,
      preRelease: preParts,
      build: build,
    );
  }

  /// 比较语义版本（忽略 +build，避免 CI buildNumber 与 GitHub Tag 差异导致误报更新）。
  @override
  int compareTo(AppSemVer other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);

    if (preRelease.isEmpty && other.preRelease.isEmpty) return 0;
    if (preRelease.isEmpty) return 1;
    if (other.preRelease.isEmpty) return -1;

    final len = preRelease.length < other.preRelease.length
        ? preRelease.length
        : other.preRelease.length;
    for (var i = 0; i < len; i++) {
      final a = preRelease[i];
      final b = other.preRelease[i];
      final aNum = int.tryParse(a);
      final bNum = int.tryParse(b);
      if (aNum != null && bNum != null) {
        if (aNum != bNum) return aNum.compareTo(bNum);
      } else if (aNum != null) {
        return -1;
      } else if (bNum != null) {
        return 1;
      } else {
        final cmp = a.compareTo(b);
        if (cmp != 0) return cmp;
      }
    }
    return preRelease.length.compareTo(other.preRelease.length);
  }
}

/// 比较远端版本与本地版本；返回 >0 表示远端更新，0 表示一致，<0 表示远端更旧。
int compareAppVersions(String remoteRaw, String currentRaw) {
  final remote = AppSemVer.tryParse(remoteRaw);
  final current = AppSemVer.tryParse(currentRaw);
  if (remote != null && current != null) {
    return remote.compareTo(current);
  }
  final normRemote = remoteRaw.trim().replaceFirst(RegExp(r'^[vV]'), '');
  final normCurrent = currentRaw.trim().replaceFirst(RegExp(r'^[vV]'), '');
  if (normRemote == normCurrent) return 0;
  return normRemote.compareTo(normCurrent);
}

class ApkAssetInfo {
  final String name;
  final String downloadUrl;
  final int sizeBytes;

  const ApkAssetInfo({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
  });
}

Abi? _safeCurrentAbi() {
  try {
    return Abi.current();
  } catch (_) {
    return null;
  }
}

Abi? _detectAssetAbi(String lowerName) {
  if (lowerName.contains('arm64-v8a') ||
      lowerName.contains('arm64') ||
      lowerName.contains('aarch64')) {
    return Abi.androidArm64;
  }
  if (lowerName.contains('armeabi-v7a') ||
      lowerName.contains('armeabi') ||
      lowerName.contains('arm32')) {
    return Abi.androidArm;
  }
  if (lowerName.contains('x86_64') || lowerName.contains('x64')) {
    return Abi.androidX64;
  }
  if (RegExp(r'(^|[^a-z0-9])x86([^a-z0-9_]|$)').hasMatch(lowerName)) {
    return Abi.androidIA32;
  }
  return null;
}

ApkAssetInfo? selectBestApkAsset(
  List<dynamic>? rawAssets, {
  Abi? currentAbi,
}) {
  if (rawAssets == null || rawAssets.isEmpty) return null;
  final candidates = <ApkAssetInfo>[];
  for (final item in rawAssets) {
    if (item is! Map) continue;
    final name = '${item['name'] ?? ''}'.trim();
    final url = '${item['browser_download_url'] ?? ''}'.trim();
    if (!name.toLowerCase().endsWith('.apk') || url.isEmpty) continue;
    final rawSize = item['size'];
    final size = rawSize is int ? rawSize : int.tryParse('$rawSize') ?? 0;
    candidates.add(ApkAssetInfo(name: name, downloadUrl: url, sizeBytes: size));
  }
  if (candidates.isEmpty) return null;

  final effectiveAbi =
      currentAbi ?? (Platform.isAndroid ? _safeCurrentAbi() : null);

  int score(ApkAssetInfo asset) {
    final lower = asset.name.toLowerCase();
    final assetAbi = _detectAssetAbi(lower);
    var s = 0;
    if (lower.startsWith('jmlis')) s += 4;
    if (lower.contains('debug')) s -= 100;

    if (effectiveAbi != null) {
      if (assetAbi == effectiveAbi) {
        s += 20;
      } else if (assetAbi == null) {
        s += 10;
      } else {
        s -= 20;
      }
    } else {
      if (assetAbi == null || lower.contains('universal')) s += 5;
      if (assetAbi == Abi.androidArm64) s += 3;
      if (assetAbi == Abi.androidArm) s += 2;
    }
    return s;
  }

  candidates.sort((a, b) => score(b).compareTo(score(a)));
  return candidates.first;
}

/// 选择适合 Windows 桌面端的 Release 资产（优先 `JMlis-*windows*-setup.exe`，其次便携 `.zip`）。
ApkAssetInfo? selectBestWindowsAsset(List<dynamic>? rawAssets) {
  if (rawAssets == null || rawAssets.isEmpty) return null;
  final candidates = <ApkAssetInfo>[];
  for (final item in rawAssets) {
    if (item is! Map) continue;
    final name = '${item['name'] ?? ''}'.trim();
    final lower = name.toLowerCase();
    final url = '${item['browser_download_url'] ?? ''}'.trim();
    final isArchive = lower.endsWith('.zip') || lower.endsWith('.exe');
    if (!isArchive || url.isEmpty) continue;
    if (!lower.contains('windows') && !lower.contains('win64') && !lower.contains('win-x64')) {
      continue;
    }
    final rawSize = item['size'];
    final size = rawSize is int ? rawSize : int.tryParse('$rawSize') ?? 0;
    candidates.add(ApkAssetInfo(name: name, downloadUrl: url, sizeBytes: size));
  }
  if (candidates.isEmpty) return null;

  int score(ApkAssetInfo asset) {
    final lower = asset.name.toLowerCase();
    var s = 0;
    if (lower.startsWith('jmlis')) s += 8;
    if (lower.contains('windows-x64') || lower.contains('win64')) s += 6;
    if (lower.endsWith('.exe') && lower.contains('setup')) {
      s += 10;
    } else if (lower.endsWith('.exe')) {
      s += 7;
    } else if (lower.endsWith('.zip')) {
      s += 4;
    }
    if (lower.contains('debug')) s -= 100;
    return s;
  }

  candidates.sort((a, b) => score(b).compareTo(score(a)));
  return candidates.first;
}

/// 判断当前 Windows 客户端是否由 Inno Setup 安装（目录下存在 `unins000.exe`）。
bool isWindowsInstalledBuild({String? executablePath}) {
  try {
    final exe = executablePath ?? Platform.resolvedExecutable;
    if (exe.isEmpty) return false;
    final dir = File(exe).parent;
    final uninstaller = File('${dir.path}${Platform.pathSeparator}unins000.exe');
    return uninstaller.existsSync();
  } catch (_) {
    return false;
  }
}

/// 构造 Windows Inno Setup 更新器的启动参数。
List<String> buildWindowsInstallerArgs({
  required bool isInstalledBuild,
  required int currentPid,
}) {
  if (isInstalledBuild) {
    return [
      '/SILENT',
      '/SUPPRESSMSGBOXES',
      '/NORESTART',
      '/CLOSEAPPLICATIONS',
      '/WAITPID=$currentPid',
      '/LAUNCHAFTER=1',
    ];
  }
  return [
    '/CLOSEAPPLICATIONS',
    '/WAITPID=$currentPid',
  ];
}

/// 跨平台 Release 资产选择入口。
ApkAssetInfo? selectBestReleaseAsset(
  List<dynamic>? rawAssets, {
  Abi? currentAbi,
  bool? forWindows,
}) {
  final pickWindows = forWindows ?? isWindowsPlatform;
  if (pickWindows) {
    return selectBestWindowsAsset(rawAssets);
  }
  return selectBestApkAsset(rawAssets, currentAbi: currentAbi);
}

class AppReleaseInfo {
  final String tagName;
  final String version;
  final String title;
  final String body;
  final String htmlUrl;
  final DateTime? publishedAt;
  final String apkName;
  final String apkDownloadUrl;
  final int apkSizeBytes;
  final String windowsAssetName;
  final String windowsDownloadUrl;
  final int windowsSizeBytes;
  final bool hasUpdate;

  const AppReleaseInfo({
    required this.tagName,
    required this.version,
    required this.title,
    required this.body,
    required this.htmlUrl,
    required this.publishedAt,
    required this.apkName,
    required this.apkDownloadUrl,
    required this.apkSizeBytes,
    this.windowsAssetName = '',
    this.windowsDownloadUrl = '',
    this.windowsSizeBytes = 0,
    required this.hasUpdate,
  });

  bool get hasApkAsset => apkDownloadUrl.isNotEmpty;

  String get activeAssetName => isWindowsPlatform ? windowsAssetName : apkName;
  String get activeDownloadUrl => isWindowsPlatform ? windowsDownloadUrl : apkDownloadUrl;
  int get activeAssetSizeBytes => isWindowsPlatform ? windowsSizeBytes : apkSizeBytes;
  bool get hasDownloadableAsset => activeDownloadUrl.isNotEmpty;

  factory AppReleaseInfo.fromGithubReleaseJson(
    Map<String, dynamic> json, {
    String currentVersion = kAppVersion,
    Abi? currentAbi,
  }) {
    final tagName = '${json['tag_name'] ?? ''}'.trim();
    final normalizedVer = tagName.replaceFirst(RegExp(r'^[vV]'), '');
    final name = '${json['name'] ?? ''}'.trim();
    final body = '${json['body'] ?? ''}'.trim();
    final htmlUrl = '${json['html_url'] ?? kReleasesPageUrl}'.trim();
    final publishedRaw = '${json['published_at'] ?? ''}'.trim();
    final publishedAt =
        publishedRaw.isNotEmpty ? DateTime.tryParse(publishedRaw) : null;
    final rawAssets = json['assets'] as List<dynamic>?;
    final apk = selectBestApkAsset(
      rawAssets,
      currentAbi: currentAbi,
    );
    final winAsset = selectBestWindowsAsset(rawAssets);

    return AppReleaseInfo(
      tagName: tagName.isNotEmpty ? tagName : 'v$normalizedVer',
      version: normalizedVer.isNotEmpty ? normalizedVer : tagName,
      title: name.isNotEmpty ? name : tagName,
      body: body,
      htmlUrl: htmlUrl.isNotEmpty ? htmlUrl : kReleasesPageUrl,
      publishedAt: publishedAt,
      apkName: apk?.name ?? '',
      apkDownloadUrl: apk?.downloadUrl ?? '',
      apkSizeBytes: apk?.sizeBytes ?? 0,
      windowsAssetName: winAsset?.name ?? '',
      windowsDownloadUrl: winAsset?.downloadUrl ?? '',
      windowsSizeBytes: winAsset?.sizeBytes ?? 0,
      hasUpdate: tagName.isNotEmpty &&
          compareAppVersions(tagName, currentVersion) > 0,
    );
  }
}

class ApkInstallResult {
  final bool opened;
  final bool needsPermission;
  final String message;

  const ApkInstallResult({
    required this.opened,
    this.needsPermission = false,
    required this.message,
  });
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '未知大小';
  const kb = 1024.0;
  const mb = kb * 1024.0;
  if (bytes >= mb) {
    return '${(bytes / mb).toStringAsFixed(1)} MB';
  }
  if (bytes >= kb) {
    return '${(bytes / kb).toStringAsFixed(0)} KB';
  }
  return '$bytes B';
}

class _ContentRangeInfo {
  final int start;
  final int end;
  final int? total;

  const _ContentRangeInfo({
    required this.start,
    required this.end,
    required this.total,
  });

  static _ContentRangeInfo? tryParse(String? raw) {
    if (raw == null) return null;
    final match = RegExp(
      r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
      caseSensitive: false,
    ).firstMatch(raw.trim());
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    final totalRaw = match.group(3)!;
    final total = totalRaw == '*' ? null : int.tryParse(totalRaw);
    if (start == null || end == null || end < start) return null;
    if (totalRaw != '*' && (total == null || total <= 0)) return null;
    return _ContentRangeInfo(start: start, end: end, total: total);
  }
}

class _RestartDownloadException implements Exception {
  const _RestartDownloadException();
}

class _TruncatedDownloadException implements Exception {
  final int downloadedBytes;
  final int expectedBytes;

  const _TruncatedDownloadException(this.downloadedBytes, this.expectedBytes);
}

class _RetryableDownloadException implements Exception {
  final String message;

  const _RetryableDownloadException(this.message);
}

class AppUpdater {
  AppUpdater._();

  static final AppUpdater instance = AppUpdater._();

  static const List<Duration> _defaultRetryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 6),
  ];

  Dio _createDio({Duration receiveTimeout = const Duration(seconds: 20)}) {
    return Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: receiveTimeout,
        headers: {
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
          'User-Agent': 'JMlis-App/$kAppVersion',
        },
      ),
    );
  }

  Future<AppReleaseInfo> fetchLatestRelease({
    String currentVersion = kAppVersion,
    Dio? dio,
  }) async {
    final client = dio ?? _createDio();
    final ownsClient = dio == null;
    try {
      final resp = await client.get<dynamic>(kLatestReleaseApiUrl);
      final data = resp.data;
      if (data is! Map) {
        throw Exception('GitHub 返回数据格式异常');
      }
      return AppReleaseInfo.fromGithubReleaseJson(
        Map<String, dynamic>.from(data),
        currentVersion: currentVersion,
      );
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 404) {
        throw Exception('GitHub 仓库暂未发布任何 Release 版本');
      }
      if (status == 403 || status == 429) {
        throw Exception('GitHub API 访问频率受限，请稍后再试或开启代理');
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError) {
        throw Exception('无法连接 GitHub，请检查网络或在设置中开启 App 代理');
      }
      throw Exception('检查更新失败（${status ?? e.message ?? "网络异常"}）');
    } finally {
      if (ownsClient) {
        client.close(force: true);
      }
    }
  }

  Future<Directory> _updatesDirectory({Directory? baseDir}) async {
    final root = baseDir ?? await getTemporaryDirectory();
    final dir = Directory('${root.path}${Platform.pathSeparator}updates');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  String _safeApkFileName(AppReleaseInfo release) {
    final raw = release.apkName.isNotEmpty
        ? release.apkName
        : 'JMlis-v${release.version}.apk';
    final sanitized = raw.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return sanitized.toLowerCase().endsWith('.apk')
        ? sanitized
        : '$sanitized.apk';
  }

  String _safeActiveFileName(AppReleaseInfo release) {
    if (!isWindowsPlatform) return _safeApkFileName(release);
    final raw = release.windowsAssetName.isNotEmpty
        ? release.windowsAssetName
        : 'JMlis-v${release.version}-windows-x64.zip';
    final sanitized = raw.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final lower = sanitized.toLowerCase();
    if (lower.endsWith('.zip') || lower.endsWith('.exe')) {
      return sanitized;
    }
    return '$sanitized.zip';
  }

  /// 查询本地是否已存在完整缓存的安装包。
  Future<File?> findCachedApk(
    AppReleaseInfo release, {
    Directory? baseDir,
  }) async {
    final dir = await _updatesDirectory(baseDir: baseDir);
    final file = File('${dir.path}${Platform.pathSeparator}${_safeActiveFileName(release)}');
    if (!await file.exists()) return null;
    final len = await file.length();
    if (len <= 0) return null;
    final expectedSize = release.activeAssetSizeBytes;
    if (expectedSize > 0 && len != expectedSize) {
      return null;
    }
    return file;
  }

  /// 查询当前版本本地已保存的未完成分片大小（用于展示断点续传进度）。
  Future<int> getPartialApkSize(
    AppReleaseInfo release, {
    Directory? baseDir,
  }) async {
    final dir = await _updatesDirectory(baseDir: baseDir);
    final partFile = File(
      '${dir.path}${Platform.pathSeparator}${_safeActiveFileName(release)}.part',
    );
    if (!await partFile.exists()) return 0;
    final len = await partFile.length();
    if (len <= 0) return 0;
    final expectedSize = release.activeAssetSizeBytes;
    if (expectedSize > 0 && len > expectedSize) {
      return 0;
    }
    return len;
  }

  bool _isRetryableDownloadError(Object error) {
    if (error is _TruncatedDownloadException ||
        error is _RetryableDownloadException ||
        error is SocketException ||
        error is HttpException ||
        error is HandshakeException ||
        error is TimeoutException) {
      return true;
    }
    if (error is DioException) {
      if (CancelToken.isCancel(error)) return false;
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.connectionError:
        case DioExceptionType.unknown:
          return true;
        case DioExceptionType.badResponse:
          final status = error.response?.statusCode ?? 0;
          return status == 408 ||
              status == 429 ||
              (status >= 500 && status < 600);
        default:
          return false;
      }
    }
    return false;
  }

  Future<void> _sleepWithCancel(
    Duration duration,
    CancelToken? cancelToken,
  ) async {
    if (cancelToken == null) {
      await Future<void>.delayed(duration);
      return;
    }
    if (cancelToken.isCancelled) {
      throw DioException(
        requestOptions: RequestOptions(path: ''),
        type: DioExceptionType.cancel,
      );
    }
    final completer = Completer<void>();
    final timer = Timer(duration, () {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    cancelToken.whenCancel.then((err) {
      timer.cancel();
      if (!completer.isCompleted) {
        completer.completeError(err);
      }
    });
    return completer.future;
  }

  Future<void> _closeResponseBody(ResponseBody? body) async {
    if (body == null) return;
    try {
      final sub = body.stream.listen((_) {});
      await sub.cancel();
    } catch (_) {}
  }

  Future<void> _downloadAttempt({
    required Dio client,
    required AppReleaseInfo release,
    required File partFile,
    required void Function(int received, int total) onProgress,
    CancelToken? cancelToken,
  }) async {
    var offset = 0;
    if (await partFile.exists()) {
      final existing = await partFile.length();
      if (existing > 0) {
        offset = existing;
      }
    }

    final headers = <String, dynamic>{
      'Accept': 'application/octet-stream',
      if (offset > 0) 'Range': 'bytes=$offset-',
    };

    final resp = await client.get<ResponseBody>(
      release.activeDownloadUrl,
      cancelToken: cancelToken,
      options: Options(
        headers: headers,
        responseType: ResponseType.stream,
        followRedirects: true,
        validateStatus: (status) =>
            status != null && ((status >= 200 && status < 300) || status == 416),
      ),
    );

    final statusCode = resp.statusCode ?? 0;
    final body = resp.data;

    if (statusCode == 416) {
      await _closeResponseBody(body);
      if (await partFile.exists()) {
        await partFile.delete();
      }
      throw const _RestartDownloadException();
    }

    if (body == null) {
      throw const _RetryableDownloadException('服务器未返回下载数据流');
    }

    final isPartial = offset > 0 && statusCode == 206;
    final contentLength =
        int.tryParse(resp.headers.value(HttpHeaders.contentLengthHeader) ?? '') ??
            0;
    var effectiveTotal = release.activeAssetSizeBytes;
    var downloaded = 0;

    if (isPartial) {
      final rangeHeader = resp.headers.value(HttpHeaders.contentRangeHeader);
      if (rangeHeader != null && rangeHeader.trim().isNotEmpty) {
        final parsed = _ContentRangeInfo.tryParse(rangeHeader);
        if (parsed == null || parsed.start != offset) {
          await _closeResponseBody(body);
          if (await partFile.exists()) {
            await partFile.delete();
          }
          throw const _RestartDownloadException();
        }
        if (parsed.total != null && parsed.total! > 0) {
          effectiveTotal = parsed.total!;
        }
      }
      if (effectiveTotal <= 0 && contentLength > 0) {
        effectiveTotal = offset + contentLength;
      }
      downloaded = offset;
    } else {
      if (contentLength > 0) {
        effectiveTotal = contentLength;
      }
      downloaded = 0;
    }

    final sink = partFile.openWrite(
      mode: isPartial ? FileMode.append : FileMode.write,
    );
    var lastProgressTime = DateTime.now();
    var lastProgressBytes = downloaded;
    onProgress(downloaded, effectiveTotal);

    try {
      await for (final chunk in body.stream) {
        if (cancelToken?.isCancelled ?? false) {
          throw DioException(
            requestOptions: resp.requestOptions,
            type: DioExceptionType.cancel,
          );
        }
        if (chunk.isEmpty) continue;
        sink.add(chunk);
        downloaded += chunk.length;
        final now = DateTime.now();
        if (downloaded - lastProgressBytes >= 65536 ||
            now.difference(lastProgressTime).inMilliseconds >= 80) {
          lastProgressTime = now;
          lastProgressBytes = downloaded;
          onProgress(downloaded, effectiveTotal);
        }
      }
      await sink.flush();
      if (downloaded != lastProgressBytes) {
        onProgress(downloaded, effectiveTotal);
      }
    } finally {
      await sink.close();
    }

    if (effectiveTotal > 0 && downloaded < effectiveTotal) {
      throw _TruncatedDownloadException(downloaded, effectiveTotal);
    }
  }

  String _formatDownloadFailure(Object error, int savedBytes) {
    final savedHint = savedBytes > 0 ? '（已保留 ${formatBytes(savedBytes)} 进度）' : '';
    if (error is _TruncatedDownloadException) {
      return '安装包下载中断$savedHint，请重试继续下载';
    }
    if (error is _RetryableDownloadException) {
      return '${error.message}$savedHint';
    }
    if (error is DioException) {
      if (CancelToken.isCancel(error)) {
        return '已取消下载';
      }
      final status = error.response?.statusCode;
      if (status != null) {
        return '下载失败（HTTP $status）$savedHint';
      }
      return '下载中断$savedHint：${error.message ?? "网络连接异常"}';
    }
    return '下载中断$savedHint：$error';
  }

  Future<File> downloadApk(
    AppReleaseInfo release, {
    required void Function(int received, int total) onProgress,
    void Function(int attempt, int maxAttempts, Duration retryDelay)? onRetry,
    CancelToken? cancelToken,
    Dio? dio,
    Directory? baseDir,
    int maxRetries = 4,
    List<Duration>? retryDelays,
  }) async {
    if (release.activeDownloadUrl.isEmpty) {
      throw Exception(
        isWindowsPlatform
            ? '当前 Release 未附带 Windows 更新包，请前往 GitHub 页面手动下载'
            : '当前 Release 未附带 APK 安装包，请前往 GitHub 页面手动下载',
      );
    }
    if (cancelToken?.isCancelled ?? false) {
      throw Exception('已取消下载');
    }

    final dir = await _updatesDirectory(baseDir: baseDir);
    final fileName = _safeActiveFileName(release);
    final targetFile = File('${dir.path}${Platform.pathSeparator}$fileName');
    final partFile = File('${targetFile.path}.part');
    final expectedSize = release.activeAssetSizeBytes;

    if (await targetFile.exists()) {
      final len = await targetFile.length();
      if (len > 0 &&
          (expectedSize <= 0 || len == expectedSize)) {
        onProgress(len, len);
        return targetFile;
      }
      await targetFile.delete();
    }

    // 清理旧版本残留安装包，但保留当前版本目标文件与未完成分片以支持断点续传。
    await for (final entity in dir.list()) {
      if (entity is File &&
          entity.path != targetFile.path &&
          entity.path != partFile.path) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }

    if (await partFile.exists()) {
      final partLen = await partFile.length();
      if (expectedSize > 0 && partLen == expectedSize) {
        onProgress(partLen, partLen);
        return await partFile.rename(targetFile.path);
      }
      if (expectedSize > 0 && partLen > expectedSize) {
        await partFile.delete();
      }
    }

    final client = dio ?? _createDio(receiveTimeout: const Duration(seconds: 30));
    final ownsClient = dio == null;
    final delays = retryDelays ?? _defaultRetryDelays;
    var retryCount = 0;
    var restartCount = 0;

    try {
      while (true) {
        try {
          await _downloadAttempt(
            client: client,
            release: release,
            partFile: partFile,
            onProgress: onProgress,
            cancelToken: cancelToken,
          );
          break;
        } on _RestartDownloadException {
          restartCount += 1;
          if (restartCount > 1) {
            throw Exception('服务器 Range 校验异常，请稍后重试');
          }
          onProgress(0, expectedSize);
          continue;
        } catch (e) {
          if (e is DioException && CancelToken.isCancel(e) ||
              (cancelToken?.isCancelled ?? false)) {
            throw Exception('已取消下载');
          }
          if (!_isRetryableDownloadError(e) || retryCount >= maxRetries) {
            final saved = await partFile.exists() ? await partFile.length() : 0;
            throw Exception(_formatDownloadFailure(e, saved));
          }
          retryCount += 1;
          final delay = delays.isEmpty
              ? const Duration(seconds: 2)
              : delays[(retryCount - 1).clamp(0, delays.length - 1)];
          onRetry?.call(retryCount, maxRetries, delay);
          try {
            await _sleepWithCancel(delay, cancelToken);
          } on DioException catch (cancelErr) {
            if (CancelToken.isCancel(cancelErr)) {
              throw Exception('已取消下载');
            }
            rethrow;
          }
        }
      }

      if (!await partFile.exists()) {
        throw Exception('安装包下载失败，未生成本地文件');
      }
      final downloadedSize = await partFile.length();
      if (downloadedSize <= 0) {
        await partFile.delete();
        throw Exception('下载的安装包为空文件，请重试');
      }
      if (expectedSize > 0 && downloadedSize != expectedSize) {
        if (downloadedSize > expectedSize) {
          await partFile.delete();
          throw Exception(
            '安装包校验异常（期望 ${formatBytes(expectedSize)}，实际 ${formatBytes(downloadedSize)}），已清理损坏分片，请重试',
          );
        }
        throw Exception(
          '安装包下载中断（已保存 ${formatBytes(downloadedSize)} / ${formatBytes(expectedSize)}），请重试继续下载',
        );
      }
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      return await partFile.rename(targetFile.path);
    } finally {
      if (ownsClient) {
        client.close(force: true);
      }
    }
  }

  Future<ApkInstallResult> installApk(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      return const ApkInstallResult(
        opened: false,
        message: '找不到已下载的 APK 文件，请重新下载',
      );
    }
    final res = await OpenFilex.open(
      filePath,
      type: 'application/vnd.android.package-archive',
    );
    return switch (res.type) {
      ResultType.done => const ApkInstallResult(
          opened: true,
          message: '已拉起系统安装器，请按提示完成更新',
        ),
      ResultType.permissionDenied => const ApkInstallResult(
          opened: false,
          needsPermission: true,
          message: '请在系统设置中允许 JMlis「安装未知应用」权限后再次点击安装',
        ),
      ResultType.noAppToOpen => const ApkInstallResult(
          opened: false,
          message: '当前设备不支持直接拉起 APK 安装器，请尝试使用浏览器下载安装',
        ),
      ResultType.fileNotFound => const ApkInstallResult(
          opened: false,
          message: '安装包文件不存在，请重新下载',
        ),
      ResultType.error => ApkInstallResult(
          opened: false,
          message: res.message.isNotEmpty
              ? '无法打开安装包：${res.message}'
              : '无法打开安装包，请尝试使用浏览器下载',
        ),
    };
  }

  /// 跨平台打开或定位已下载的更新包。
  Future<ApkInstallResult> installOrRevealUpdate(
    String filePath, {
    Future<void> Function()? onBeforeWindowsInstallerExit,
  }) async {
    if (!isDesktopPlatform) {
      return installApk(filePath);
    }
    final file = File(filePath);
    if (!await file.exists()) {
      return const ApkInstallResult(
        opened: false,
        message: '找不到已下载的更新包文件，请重新下载',
      );
    }
    try {
      if (isWindowsPlatform) {
        if (filePath.toLowerCase().endsWith('.exe')) {
          final installed = isWindowsInstalledBuild();
          final args = buildWindowsInstallerArgs(
            isInstalledBuild: installed,
            currentPid: pid,
          );
          await Process.start(filePath, args, mode: ProcessStartMode.detached);
          if (onBeforeWindowsInstallerExit != null) {
            unawaited(
              Future<void>.delayed(
                const Duration(milliseconds: 250),
                () => onBeforeWindowsInstallerExit(),
              ),
            );
          }
          return ApkInstallResult(
            opened: true,
            message: installed
                ? '已启动静默更新，应用即将退出并自动重启至新版本'
                : '已启动安装程序，应用即将退出，请按提示完成安装',
          );
        }
        await Process.run('explorer', ['/select,', filePath]);
        return const ApkInstallResult(
          opened: true,
          message: '已在资源管理器中定位更新包，解压覆盖即可完成更新',
        );
      }
      final uri = Uri.directory(file.parent.path);
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      return ApkInstallResult(
        opened: ok,
        message: ok ? '已打开更新包所在目录' : '无法打开更新包所在目录，请手动查看：$filePath',
      );
    } catch (e) {
      return ApkInstallResult(
        opened: false,
        message: '打开更新包失败：$e',
      );
    }
  }

  Future<bool> openInBrowser(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}
