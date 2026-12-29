import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../core/network/jm_image_decoder.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/offline_archive_helper.dart';
import '../../data/repositories/offline_plugin_delegate.dart';
import '../../presentation/plugins/video_player_screen.dart';
import '../media/plugin_image_provider.dart';
import '../models/plugin_models.dart';
import '../providers/plugin_controller.dart';

/// Executes offline downloads for all three plugin media types (`comic`,
/// `novel`, `video`) through JMlis's sandboxed `PluginHostBridge`.
class PluginOfflineDownloader implements OfflinePluginDownloadDelegate {
  final PluginController _pluginController;

  const PluginOfflineDownloader(this._pluginController);

  @override
  Future<int> downloadPluginComicChapter({
    required OfflineDownloadTask task,
    required Directory chapterDir,
    required CancelToken cancelToken,
    required void Function(int done, int total) onProgress,
  }) async {
    await _pluginController.ensureInitialized();
    final plugin = _pluginController.pluginByKey(task.pluginKey);
    if (plugin == null || !plugin.isRunnable) {
      throw const PluginException(PluginErrorCode.notFound, '对应插件未安装或已禁用');
    }
    final pages = await _pluginController.fetchChapterPages(
      task.pluginKey,
      workId: task.pluginWorkId,
      chapterId: task.pluginChapterId,
      cancelToken: cancelToken,
    );
    if (cancelToken.isCancelled) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: task.photoId),
        reason: 'cancelled',
      );
    }
    if (pages.isEmpty) {
      throw const PluginException(PluginErrorCode.parse, '章节暂无可下载图片');
    }

    await chapterDir.create(recursive: true);
    final bridge = await _pluginController.bridgeFor(task.pluginKey);

    // Map existing complete pages by 1-based index for seamless resume.
    final existingByIdx = <int, File>{};
    await for (final entity in chapterDir.list()) {
      if (entity is! File || !isSupportedOfflineImageName(entity.path)) continue;
      final idx = parseOfflinePageIndexFromPath(entity.path);
      if (idx != null) existingByIdx[idx] = entity;
    }

    final pending = <int>[];
    var doneCount = 0;
    for (var i = 0; i < pages.length; i++) {
      final pageIndex = i + 1;
      final existing = existingByIdx[pageIndex];
      if (existing != null) {
        try {
          if (await existing.length() > 0) {
            doneCount++;
            continue;
          }
        } catch (_) {}
      }
      pending.add(i);
    }
    onProgress(doneCount, pages.length);

    var cursor = 0;
    var lastPushMs = 0;
    Object? workerError;
    final maxConc = isDesktopPlatform ? 4 : 3;
    final workerCount = math.min(maxConc, pending.length);

    Future<void> runWorker() async {
      while (true) {
        if (cancelToken.isCancelled || workerError != null || cursor >= pending.length) return;
        final i = pending[cursor++];
        final pageIndex = i + 1;
        try {
          var meta = pages[i];
          if (meta.url.isEmpty && meta.token.isNotEmpty) {
            meta = await _pluginController.resolveImagePage(
              task.pluginKey,
              workId: task.pluginWorkId,
              chapterId: task.pluginChapterId,
              index: i,
              token: meta.token,
              cancelToken: cancelToken,
            );
          }
          if (cancelToken.isCancelled || workerError != null) return;
          if (meta.url.isEmpty) {
            throw PluginException(PluginErrorCode.parse, '第 $pageIndex 页图片地址为空');
          }
          final normalizedUrl = PluginImageService.normalizeImageUrl(
            meta.url,
            fallbackOrigin: plugin.manifest.homepage,
            upgradeHttpToHttps: false,
          );
          if (normalizedUrl.isEmpty) {
            throw PluginException(PluginErrorCode.parse, '第 $pageIndex 页图片地址无效');
          }
          final mergedHeaders = <String, String>{
            ...plugin.manifest.imageHeaders,
            ...meta.headers,
          };
          final raw = await bridge.fetchBinaryBytes(
            url: normalizedUrl,
            headers: mergedHeaders,
            maxBytes: PluginImageService.maxImageBytes,
            cancelToken: cancelToken,
          );
          if (cancelToken.isCancelled || workerError != null) return;
          final decrypted = PluginImageService.decryptBytesIfNeeded(
            raw,
            meta.decrypt ?? plugin.manifest.imageDecrypt,
          );
          if (!JmImageDecoder.isSupportedImageBytes(decrypted)) {
            throw PluginException(PluginErrorCode.parse, '第 $pageIndex 页图片格式无效');
          }
          Uint8List finalBytes = decrypted;
          final transform = meta.transform;
          if (transform != null &&
              transform.type == 'unscramble-strips' &&
              transform.segments > 0) {
            final segments = transform.segments;
            finalBytes = await Isolate.run(
              () => JmImageDecoder.decodeStripsSync(decrypted, segments),
            );
          }
          if (cancelToken.isCancelled || workerError != null) return;
          final ext = detectOfflineImageExtension(finalBytes);
          final target = File('${chapterDir.path}${Platform.pathSeparator}$pageIndex$ext');
          final part = File('${target.path}.part');
          await part.writeAsBytes(finalBytes, flush: true);
          if (await target.exists()) await target.delete();
          await part.rename(target.path);

          doneCount++;
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (doneCount >= pages.length || doneCount == 1 || (nowMs - lastPushMs) >= 250) {
            lastPushMs = nowMs;
            onProgress(doneCount, pages.length);
          }
        } catch (e) {
          workerError ??= e;
          rethrow;
        }
      }
    }

    if (workerCount > 0) {
      await Future.wait(List.generate(workerCount, (_) => runWorker()));
    }
    if (cancelToken.isCancelled) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: task.photoId),
        reason: 'cancelled',
      );
    }
    return pages.length;
  }

  @override
  Future<({int downloadedChapters, int totalBytes})> downloadPluginNovelWork({
    required OfflineDownloadTask task,
    required Directory novelDir,
    required CancelToken cancelToken,
    required void Function(int done, int total) onProgress,
  }) async {
    await _pluginController.ensureInitialized();
    final plugin = _pluginController.pluginByKey(task.pluginKey);
    if (plugin == null || !plugin.isRunnable) {
      throw const PluginException(PluginErrorCode.notFound, '对应插件未安装或已禁用');
    }
    final specs = task.novelChapters;
    if (specs.isEmpty) {
      throw const PluginException(PluginErrorCode.config, '待下载章节列表为空');
    }

    await novelDir.create(recursive: true);
    final existingManifest = await OfflineNovelStore.readManifest(novelDir);
    final entriesById = <String, OfflineNovelChapterEntry>{
      if (existingManifest != null)
        for (final entry in existingManifest.chapters) entry.chapterId: entry,
    };

    // Reserve existing chapter filenames so prepended/reordered/subset downloads
    // never overwrite an already-downloaded chapter file.
    final usedFiles = <String>{
      for (final entry in entriesById.values) entry.fileName,
    };
    var nextFreeIdx = entriesById.values.fold<int>(
      0,
      (m, e) => math.max(m, e.index),
    );
    String fileNameForIdx(int idx) => 'ch_${idx.toString().padLeft(4, '0')}.json';

    final pending = <({int idx, OfflineNovelChapterSpec spec})>[];
    for (var i = 0; i < specs.length; i++) {
      final spec = specs[i];
      final existing = entriesById[spec.chapterId];
      if (existing != null) {
        final f = File('${novelDir.path}${Platform.pathSeparator}${existing.fileName}');
        if (await f.exists() && await f.length() > 0) continue;
        pending.add((idx: existing.index, spec: spec));
        continue;
      }
      var desiredIdx = i + 1;
      if (usedFiles.contains(fileNameForIdx(desiredIdx))) {
        nextFreeIdx++;
        while (usedFiles.contains(fileNameForIdx(nextFreeIdx))) {
          nextFreeIdx++;
        }
        desiredIdx = nextFreeIdx;
      } else if (desiredIdx > nextFreeIdx) {
        nextFreeIdx = desiredIdx;
      }
      usedFiles.add(fileNameForIdx(desiredIdx));
      pending.add((idx: desiredIdx, spec: spec));
    }

    var doneCount = specs.length - pending.length;
    onProgress(doneCount, specs.length);

    Future<void> persistManifest() async {
      final sorted = entriesById.values.toList()
        ..sort((a, b) => a.index.compareTo(b.index));
      await OfflineNovelStore.writeManifestAtomic(
        novelDir,
        OfflineNovelManifest(
          albumId: task.albumId,
          title: task.albumTitle,
          author: task.author,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
          chapters: sorted,
        ),
      );
    }

    var cursor = 0;
    var writeTail = Future<void>.value();
    Object? workerError;
    Future<void> runWorker() async {
      while (true) {
        if (cancelToken.isCancelled || workerError != null || cursor >= pending.length) return;
        final item = pending[cursor++];
        try {
          final content = await _pluginController.fetchTextChapter(
            task.pluginKey,
            workId: task.pluginWorkId,
            chapterId: item.spec.chapterId,
            cancelToken: cancelToken,
          );
          if (cancelToken.isCancelled || workerError != null) return;
          final title = content.title.trim().isNotEmpty ? content.title.trim() : item.spec.title;
          final entry = await OfflineNovelStore.writeChapterAtomic(
            novelDir,
            index: item.idx,
            chapterId: item.spec.chapterId,
            title: title,
            paragraphs: content.paragraphs,
          );
          entriesById[item.spec.chapterId] = entry;
          doneCount++;
          writeTail = writeTail.then((_) => persistManifest());
          await writeTail;
          onProgress(doneCount, specs.length);
          if (cursor < pending.length && !cancelToken.isCancelled && workerError == null) {
            await Future<void>.delayed(const Duration(milliseconds: 120));
          }
        } catch (e) {
          workerError ??= e;
          rethrow;
        }
      }
    }

    final workerCount = math.min(2, pending.length);
    if (workerCount > 0) {
      await Future.wait(List.generate(workerCount, (_) => runWorker()));
    }
    await writeTail;
    await persistManifest();

    if (cancelToken.isCancelled) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: task.photoId),
        reason: 'cancelled',
      );
    }

    final bytes = await OfflineNovelStore.computeDirectoryBytes(novelDir);
    return (downloadedChapters: entriesById.length, totalBytes: bytes);
  }

  @override
  Future<({String fileName, int fileSizeBytes, String qualityLabel})>
      downloadPluginVideoEpisode({
    required OfflineDownloadTask task,
    required Directory videoDir,
    required CancelToken cancelToken,
    required void Function(int doneBytes, int totalBytes) onProgress,
  }) async {
    await _pluginController.ensureInitialized();
    final plugin = _pluginController.pluginByKey(task.pluginKey);
    if (plugin == null || !plugin.isRunnable) {
      throw const PluginException(PluginErrorCode.notFound, '对应插件未安装或已禁用');
    }
    // Always fetch fresh signed video URLs on start and resume.
    final sources = await _pluginController.fetchVideoSources(
      task.pluginKey,
      workId: task.pluginWorkId,
      episodeId: task.pluginChapterId,
      cancelToken: cancelToken,
    );
    if (cancelToken.isCancelled) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: task.photoId),
        reason: 'cancelled',
      );
    }
    final mp4Sources = sources.where((s) {
      final fmt = s.format.toLowerCase();
      final lowerUrl = s.url.split('?').first.toLowerCase();
      return fmt == 'mp4' && !lowerUrl.endsWith('.m3u8');
    }).toList(growable: false);

    if (mp4Sources.isEmpty) {
      throw const PluginException(
        PluginErrorCode.unsupported,
        '该视频源仅支持流式播放，暂不支持离线下载',
      );
    }

    PluginVideoSource chosen = VideoPlayerScreen.selectInitialSource(mp4Sources);
    if (task.preferredQuality.isNotEmpty) {
      final exact = mp4Sources
          .where((s) => s.quality == task.preferredQuality)
          .firstOrNull;
      if (exact != null) {
        chosen = exact;
      }
    }

    await videoDir.create(recursive: true);
    const fileName = 'video.mp4';
    final targetFile = File('${videoDir.path}${Platform.pathSeparator}$fileName');
    final partFile = File('${targetFile.path}.part');
    final partMetaFile = File('${partFile.path}.meta');

    // Never append bytes across different video qualities/variants.
    if (await partFile.exists()) {
      String? prevQuality;
      if (await partMetaFile.exists()) {
        try {
          final decoded = jsonDecode(await partMetaFile.readAsString());
          if (decoded is Map) prevQuality = decoded['quality']?.toString();
        } catch (_) {}
      }
      if (prevQuality == null || prevQuality != chosen.quality) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
    }
    try {
      await partMetaFile.writeAsString(
        jsonEncode({'quality': chosen.quality}),
        flush: true,
      );
    } catch (_) {}

    final bridge = await _pluginController.bridgeFor(task.pluginKey);

    final res = await bridge.downloadFileStream(
      url: chosen.url,
      partFile: partFile,
      headers: chosen.headers,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );

    if (cancelToken.isCancelled) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: task.photoId),
        reason: 'cancelled',
      );
    }

    if (await targetFile.exists()) {
      await targetFile.delete();
    }
    await partFile.rename(targetFile.path);
    try {
      if (await partMetaFile.exists()) await partMetaFile.delete();
    } catch (_) {}
    final label = chosen.label.trim().isNotEmpty
        ? chosen.label.trim()
        : (chosen.quality.isNotEmpty ? '${chosen.quality}P' : 'MP4');
    return (
      fileName: fileName,
      fileSizeBytes: res.totalBytes,
      qualityLabel: label,
    );
  }

  static int _coverTmpSeq = 0;

  @override
  Future<String> cachePluginCoverToOffline({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
    required Directory offlineRoot,
    required String storageAlbumId,
  }) async {
    final hasAny = coverUrl.trim().isNotEmpty ||
        fallbackUrls.any((u) => u.trim().isNotEmpty);
    if (!hasAny) return '';
    try {
      final cached = await _pluginController.fetchCoverFile(
        pluginKey: pluginKey,
        coverUrl: coverUrl,
        fallbackUrls: fallbackUrls,
      );
      if (cached == null || !await cached.exists()) return '';
      final bytes = await cached.readAsBytes();
      if (bytes.isEmpty || !JmImageDecoder.isSupportedImageBytes(bytes)) return '';
      final ext = detectOfflineImageExtension(bytes);
      final coversDir = Directory('${offlineRoot.path}${Platform.pathSeparator}covers');
      await coversDir.create(recursive: true);
      final target = File('${coversDir.path}${Platform.pathSeparator}$storageAlbumId$ext');
      final stamp = '${DateTime.now().microsecondsSinceEpoch}.${++_coverTmpSeq}';
      final part = File('${target.path}.part.$stamp');
      await part.writeAsBytes(bytes, flush: true);
      try {
        await part.rename(target.path);
      } on FileSystemException {
        final bak = File('${target.path}.bak.$stamp');
        var movedOld = false;
        try {
          if (await target.exists()) {
            await target.rename(bak.path);
            movedOld = true;
          }
          await part.rename(target.path);
          if (movedOld && await bak.exists()) {
            try {
              await bak.delete();
            } catch (_) {}
          }
        } catch (_) {
          if (movedOld && await bak.exists() && !await target.exists()) {
            try {
              await bak.rename(target.path);
            } catch (_) {}
          }
          try {
            if (await part.exists()) await part.delete();
          } catch (_) {}
          rethrow;
        }
      }
      for (final otherExt in supportedOfflineImageExtensions) {
        if (otherExt == ext) continue;
        final stale = File('${coversDir.path}${Platform.pathSeparator}$storageAlbumId$otherExt');
        if (await stale.exists()) {
          try {
            await stale.delete();
          } catch (_) {}
        }
      }
      return target.path;
    } catch (_) {
      return '';
    }
  }
}
