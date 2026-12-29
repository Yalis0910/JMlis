import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:path_provider/path_provider.dart';

import '../network/jm_image_decoder.dart';

class MediaCacheStats {
  final int coverFiles;
  final int coverBytes;
  final int pageFiles;
  final int pageBytes;

  const MediaCacheStats({
    this.coverFiles = 0,
    this.coverBytes = 0,
    this.pageFiles = 0,
    this.pageBytes = 0,
  });

  int get totalFiles => coverFiles + pageFiles;
  int get totalBytes => coverBytes + pageBytes;
}

class _BucketEntry {
  final String fileName;
  int sizeBytes;
  int lastTouchMs;

  _BucketEntry({
    required this.fileName,
    required this.sizeBytes,
    required this.lastTouchMs,
  });
}

class _LruBucket {
  final String name;
  final int maxFiles;
  final int maxBytes;
  final LinkedHashMap<String, _BucketEntry> _entries = LinkedHashMap<String, _BucketEntry>();
  Directory? dir;
  int totalBytes = 0;
  bool initialized = false;
  Future<void>? initFuture;

  _LruBucket({
    required this.name,
    required this.maxFiles,
    required this.maxBytes,
  });

  String pathFor(String fileName) => '${dir!.path}${Platform.pathSeparator}$fileName';

  void touch(String fileName, int nowMs) {
    final entry = _entries.remove(fileName);
    if (entry == null) return;
    entry.lastTouchMs = nowMs;
    _entries[fileName] = entry;
  }

  Future<void> ensureInit(Directory rootDir) {
    if (initialized) return Future<void>.value();
    final existing = initFuture;
    if (existing != null) return existing;
    final future = () async {
      final bucketDir = Directory('${rootDir.path}${Platform.pathSeparator}$name');
      await bucketDir.create(recursive: true);
      dir = bucketDir;
      _entries.clear();
      totalBytes = 0;

      final scanned = <(int mtimeMs, String name, int size)>[];
      final binFiles = <(File file, String name)>[];
      final staleTmps = <File>[];
      try {
        await for (final entity in bucketDir.list(followLinks: false)) {
          if (entity is! File) continue;
          final fName = entity.path.split(Platform.pathSeparator).last.split('/').last;
          if (!fName.endsWith('.bin')) {
            if (fName.contains('.tmp.')) {
              staleTmps.add(entity);
            }
            continue;
          }
          binFiles.add((entity, fName));
        }
      } catch (_) {}

      // Clean up interrupted temp files in bounded parallel batches.
      if (staleTmps.isNotEmpty) {
        const batchSize = 32;
        for (var i = 0; i < staleTmps.length; i += batchSize) {
          final end = (i + batchSize < staleTmps.length) ? i + batchSize : staleTmps.length;
          await Future.wait(
            staleTmps.sublist(i, end).map((f) async {
              try {
                await f.delete();
              } catch (_) {}
            }),
          );
        }
      }

      // Batch stat calls (32 concurrent) instead of serial per-file awaits.
      const statBatchSize = 32;
      for (var i = 0; i < binFiles.length; i += statBatchSize) {
        final end = (i + statBatchSize < binFiles.length) ? i + statBatchSize : binFiles.length;
        final results = await Future.wait(
          binFiles.sublist(i, end).map((entry) async {
            try {
              final st = await entry.$1.stat();
              return (st.modified.millisecondsSinceEpoch, entry.$2, st.size);
            } catch (_) {
              return null;
            }
          }),
        );
        for (final r in results) {
          if (r != null) scanned.add(r);
        }
      }

      scanned.sort((a, b) => a.$1.compareTo(b.$1));
      for (final item in scanned) {
        _entries[item.$2] = _BucketEntry(
          fileName: item.$2,
          sizeBytes: item.$3,
          lastTouchMs: item.$1,
        );
        totalBytes += item.$3;
      }
      await evictIfNeeded();
      initialized = true;
    }();
    initFuture = future;
    future.whenComplete(() {
      if (!initialized && identical(initFuture, future)) {
        initFuture = null;
      }
    });
    return future;
  }

  Future<void> evictIfNeeded() async {
    if (dir == null) return;
    while (_entries.isNotEmpty && (_entries.length > maxFiles || totalBytes > maxBytes)) {
      final oldestKey = _entries.keys.first;
      final removed = _entries.remove(oldestKey);
      if (removed != null) {
        totalBytes -= removed.sizeBytes;
        if (totalBytes < 0) totalBytes = 0;
        final f = File(pathFor(removed.fileName));
        try {
          if (await f.exists()) {
            await f.delete();
          }
        } catch (_) {}
      }
    }
  }
}

/// 移动端双命名空间磁盘 LRU 媒体缓存（covers + pages）：
/// - 内置 O(1) LinkedHashMap LRU 淘汰（同时受文件数与容量上限约束）
/// - 内置 Singleflight 并发去重（同一 URL 不重复下载）
/// - 原子临时文件替换写入，避免半截坏图
/// - 支持 `peekFileSync` 供 UI 帧内 0ms 命中 `FileImage`
class MediaDiskCache {
  static const String bucketCovers = 'covers';
  static const String bucketPages = 'pages';
  static const String bucketPluginsPrefix = 'plugins/';

  static String pluginBucketName(String pluginKey) {
    final safe = pluginKey.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9][a-z0-9_-]{1,31}$').hasMatch(safe)) {
      throw ArgumentError('Invalid plugin bucket key: $pluginKey');
    }
    return '$bucketPluginsPrefix$safe';
  }

  static final MediaDiskCache instance = MediaDiskCache();

  final Directory? _customBaseDir;
  final bool _ownsDio;
  final Dio _dio;
  final Map<String, _LruBucket> _buckets;
  final Map<String, Future<File?>> _inFlight = {};
  final LinkedHashMap<String, String> _hashCache = LinkedHashMap<String, String>();
  static const int _maxHashCacheEntries = 4096;
  Directory? _resolvedRoot;
  Future<Directory>? _rootFuture;
  int _tmpSeq = 0;
  int _generation = 0;
  final Map<String, int> _pluginGenerations = {};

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

  MediaDiskCache({
    Directory? baseDir,
    Dio? dio,
    int maxCoverFiles = 3000,
    int maxCoverBytes = 128 * 1024 * 1024,
    int maxPageFiles = 3000,
    int maxPageBytes = 384 * 1024 * 1024,
  })  : _customBaseDir = baseDir,
        _ownsDio = dio == null,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 7),
                receiveTimeout: const Duration(seconds: 15),
                followRedirects: true,
                maxRedirects: 3,
              ),
            ),
        _buckets = {
          bucketCovers: _LruBucket(
            name: bucketCovers,
            maxFiles: maxCoverFiles,
            maxBytes: maxCoverBytes,
          ),
          bucketPages: _LruBucket(
            name: bucketPages,
            maxFiles: maxPageFiles,
            maxBytes: maxPageBytes,
          ),
        } {
    if (_ownsDio) {
      _dio.httpClientAdapter = _buildOptimalAdapter();
    }
  }

  /// 代理开关或地址变更后重建连接池，使新路由立即生效。
  void resetHttpClient() {
    if (!_ownsDio) return;
    _dio.httpClientAdapter.close(force: true);
    _dio.httpClientAdapter = _buildOptimalAdapter();
  }

  String _hashFileName(String key) {
    final cached = _hashCache[key];
    if (cached != null) return cached;
    final digest = sha256.convert(utf8.encode(key)).toString();
    final name = '$digest.bin';
    if (_hashCache.length >= _maxHashCacheEntries) {
      _hashCache.remove(_hashCache.keys.first);
    }
    _hashCache[key] = name;
    return name;
  }

  _LruBucket _bucketOf(String name) {
    final existing = _buckets[name];
    if (existing != null) return existing;
    if (name.startsWith(bucketPluginsPrefix)) {
      final created = _LruBucket(
        name: name.replaceAll('/', Platform.pathSeparator),
        maxFiles: 1000,
        maxBytes: 128 * 1024 * 1024,
      );
      _buckets[name] = created;
      return created;
    }
    return _buckets[bucketCovers]!;
  }

  Future<Directory> _resolveRoot() {
    final cached = _resolvedRoot;
    if (cached != null) return Future<Directory>.value(cached);
    final existing = _rootFuture;
    if (existing != null) return existing;
    final future = () async {
      final root = _customBaseDir ??
          Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}jmlis_media_cache');
      await root.create(recursive: true);
      _resolvedRoot = root;
      return root;
    }();
    _rootFuture = future;
    future.whenComplete(() {
      if (_resolvedRoot == null && identical(_rootFuture, future)) {
        _rootFuture = null;
      }
    });
    return future;
  }

  Future<void> ensureInitialized() async {
    final root = await _resolveRoot();
    await Future.wait(_buckets.values.map((b) => b.ensureInit(root)));
  }

  /// 同步从内存 LRU 索引探测已缓存文件；未初始化时安全返回 null，不阻塞 UI。
  File? peekFileSync(String bucketName, String key) {
    if (key.isEmpty) return null;
    final bucket = _bucketOf(bucketName);
    if (!bucket.initialized || bucket.dir == null) return null;
    final fileName = _hashFileName(key);
    if (!bucket._entries.containsKey(fileName)) return null;
    bucket.touch(fileName, DateTime.now().millisecondsSinceEpoch);
    return File(bucket.pathFor(fileName));
  }

  Future<File?> getFile(String bucketName, String key) async {
    if (key.isEmpty) return null;
    final root = await _resolveRoot();
    final bucket = _bucketOf(bucketName);
    await bucket.ensureInit(root);
    final fileName = _hashFileName(key);
    final entry = bucket._entries[fileName];
    if (entry == null) return null;
    final file = File(bucket.pathFor(fileName));
    if (!await file.exists()) {
      bucket._entries.remove(fileName);
      bucket.totalBytes -= entry.sizeBytes;
      if (bucket.totalBytes < 0) bucket.totalBytes = 0;
      return null;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - entry.lastTouchMs > 60000) {
      try {
        await file.setLastModified(DateTime.fromMillisecondsSinceEpoch(nowMs));
      } catch (_) {}
    }
    bucket.touch(fileName, nowMs);
    return file;
  }

  Future<File> putBytes(String bucketName, String key, Uint8List bytes) async {
    if (key.isEmpty) {
      throw ArgumentError.value(key, 'key', 'Cache key must not be empty');
    }
    final root = await _resolveRoot();
    final bucket = _bucketOf(bucketName);
    await bucket.ensureInit(root);
    final fileName = _hashFileName(key);
    final target = File(bucket.pathFor(fileName));
    final seq = ++_tmpSeq;
    final tmp = File('${target.path}.tmp.$seq');
    // Atomic rename already guarantees readers never see half-written files;
    // avoid per-image fsync() stalls during high-throughput grid/reader scrolling.
    await tmp.writeAsBytes(bytes, flush: false);
    try {
      await tmp.rename(target.path);
    } on FileSystemException {
      try {
        if (await target.exists()) {
          await target.delete();
        }
        await tmp.rename(target.path);
      } catch (_) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
        rethrow;
      }
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final prev = bucket._entries.remove(fileName);
    if (prev != null) {
      bucket.totalBytes -= prev.sizeBytes;
      if (bucket.totalBytes < 0) bucket.totalBytes = 0;
    }
    bucket._entries[fileName] = _BucketEntry(
      fileName: fileName,
      sizeBytes: bytes.lengthInBytes,
      lastTouchMs: nowMs,
    );
    bucket.totalBytes += bytes.lengthInBytes;
    await bucket.evictIfNeeded();
    return target;
  }

  Future<void> invalidate(String bucketName, String key) async {
    if (key.isEmpty) return;
    final fileName = _hashFileName(key);
    final memBucket = _bucketOf(bucketName);
    if (memBucket.initialized) {
      final removedSync = memBucket._entries.remove(fileName);
      if (removedSync != null) {
        memBucket.totalBytes -= removedSync.sizeBytes;
        if (memBucket.totalBytes < 0) memBucket.totalBytes = 0;
      }
    }
    final root = await _resolveRoot();
    final bucket = _bucketOf(bucketName);
    await bucket.ensureInit(root);
    final removed = bucket._entries.remove(fileName);
    if (removed != null) {
      bucket.totalBytes -= removed.sizeBytes;
      if (bucket.totalBytes < 0) bucket.totalBytes = 0;
    }
    final file = File(bucket.pathFor(fileName));
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// 按候选 URL 顺序拉取并写入磁盘缓存，同一 `(bucket, key)` 并发合并为单次网络请求。
  /// 单个调用方的 `cancelToken` 取消仅让该调用方返回 null，不会中断其他共享请求。
  Future<File?> fetchAndCache({
    required String bucketName,
    required String key,
    required List<String> urls,
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
    Dio? dio,
  }) {
    if (key.isEmpty || urls.isEmpty || (cancelToken?.isCancelled ?? false)) {
      return Future<File?>.value(null);
    }
    final flightKey = '$bucketName|$key';
    final existing = _inFlight[flightKey];
    final Future<File?> sharedFuture;
    if (existing != null) {
      sharedFuture = existing;
    } else {
      final startGen = _generation;
      final startBucketGen = _pluginGenerations[bucketName] ?? 0;
      final future = () async {
        final hit = await getFile(bucketName, key);
        if (hit != null) return hit;

        final client = dio ?? _dio;
        for (final rawUrl in urls) {
          if (startGen != _generation || startBucketGen != (_pluginGenerations[bucketName] ?? 0)) {
            return null;
          }
          final url = rawUrl.trim();
          if (!url.startsWith('http://') && !url.startsWith('https://')) continue;
          try {
            final resp = await client.get<List<int>>(
              url,
              options: Options(
                responseType: ResponseType.bytes,
                headers: headers.isEmpty ? null : headers,
              ),
            );
            final data = resp.data;
            if (data == null || data.isEmpty) continue;
            final bytes = data is Uint8List ? data : Uint8List.fromList(data);
            final contentType = resp.headers.value(Headers.contentTypeHeader);
            if (!JmImageDecoder.isSupportedImageBytes(bytes, contentType: contentType)) {
              continue;
            }
            if (startGen != _generation || startBucketGen != (_pluginGenerations[bucketName] ?? 0)) {
              return null;
            }
            return await putBytes(bucketName, key, bytes);
          } catch (_) {
            continue;
          }
        }
        return null;
      }();

      _inFlight[flightKey] = future;
      future.whenComplete(() {
        if (identical(_inFlight[flightKey], future)) {
          _inFlight.remove(flightKey);
        }
      });
      sharedFuture = future;
    }

    if (cancelToken == null) return sharedFuture;

    final completer = Completer<File?>();
    cancelToken.whenCancel.then((_) {
      if (!completer.isCompleted) completer.complete(null);
    }, onError: (_) {});
    sharedFuture.then(
      (file) {
        if (!completer.isCompleted) completer.complete(file);
      },
      onError: (Object error, StackTrace stack) {
        if (!completer.isCompleted) completer.completeError(error, stack);
      },
    );
    return completer.future;
  }

  Future<MediaCacheStats> getStats() async {
    await ensureInitialized();
    final covers = _buckets[bucketCovers]!;
    final pages = _buckets[bucketPages]!;
    return MediaCacheStats(
      coverFiles: covers._entries.length,
      coverBytes: covers.totalBytes,
      pageFiles: pages._entries.length,
      pageBytes: pages.totalBytes,
    );
  }

  Future<int> getPluginBucketBytes(String pluginKey) async {
    final name = pluginBucketName(pluginKey);
    final root = await _resolveRoot();
    final bucket = _bucketOf(name);
    await bucket.ensureInit(root);
    return bucket.totalBytes;
  }

  Future<void> clearPluginBucket(String pluginKey) async {
    final name = pluginBucketName(pluginKey);
    _pluginGenerations[name] = (_pluginGenerations[name] ?? 0) + 1;
    final root = await _resolveRoot();
    final bucket = _buckets.remove(name);
    final prefix = '$name|';
    _inFlight.removeWhere((k, _) => k.startsWith(prefix));
    final dirPath = bucket?.dir?.path ??
        '${root.path}${Platform.pathSeparator}${name.replaceAll('/', Platform.pathSeparator)}';
    bucket?._entries.clear();
    if (bucket != null) bucket.totalBytes = 0;
    final dir = Directory(dirPath);
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }

  Future<void> clearAll() async {
    _generation++;
    await ensureInitialized();
    _inFlight.clear();
    _hashCache.clear();
    _pluginGenerations.clear();
    for (final bucket in _buckets.values) {
      bucket._entries.clear();
      bucket.totalBytes = 0;
      final dir = bucket.dir;
      if (dir == null) continue;
      try {
        if (await dir.exists()) {
          await for (final entity in dir.list(followLinks: false)) {
            try {
              await entity.delete(recursive: true);
            } catch (_) {}
          }
        }
      } catch (_) {}
    }
    _buckets.removeWhere((k, _) => k.startsWith(bucketPluginsPrefix));
    // Also remove lazily-unopened plugin cache directories left from prior sessions.
    final root = await _resolveRoot();
    final pluginsRoot = Directory('${root.path}${Platform.pathSeparator}plugins');
    try {
      if (await pluginsRoot.exists()) {
        await pluginsRoot.delete(recursive: true);
      }
    } catch (_) {}
  }
}
