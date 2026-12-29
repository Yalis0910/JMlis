import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../models/comic_models.dart';

String _sha256Prefix16(String input) {
  final digest = sha256.convert(utf8.encode(input)).toString();
  return digest.substring(0, 16);
}

final RegExp _numericWorkId = RegExp(r'^[0-9]{1,20}$');

/// Deterministic, cross-platform filesystem-safe album ID for a plugin work.
/// Plain numeric IDs stay human-readable; everything else is hashed to avoid
/// delimiter collisions (`a_b` + `c` vs `a` + `b_c`) and case-insensitive FS clashes.
String pluginOfflineAlbumId(String pluginKey, String workId) {
  final cleanKey = pluginKey.trim().toLowerCase();
  final cleanWork = workId.trim();
  final suffix = _numericWorkId.hasMatch(cleanWork)
      ? cleanWork
      : 'h${_sha256Prefix16('$cleanKey::$cleanWork')}';
  return 'plg_${cleanKey}_$suffix';
}

/// Deterministic, flat directory ID for a plugin comic chapter or video episode.
String pluginOfflineChapterDirId(
  String pluginKey,
  String workId,
  String chapterId,
) {
  final cleanKey = pluginKey.trim().toLowerCase();
  return 'plg_${cleanKey}_${_sha256Prefix16('${workId.trim()}::${chapterId.trim()}')}';
}

/// Deterministic directory ID shared by all chapters of an offline plugin novel.
String pluginOfflineNovelDirId(String pluginKey, String workId) {
  final cleanKey = pluginKey.trim().toLowerCase();
  return 'plg_${cleanKey}_n_${_sha256Prefix16(workId.trim())}';
}

/// Deterministic album / directory ID for a built-in JM light novel.
String jmOfflineNovelAlbumId(String novelId) {
  final clean = novelId.trim();
  final suffix = _numericWorkId.hasMatch(clean) ? clean : 'h${_sha256Prefix16(clean)}';
  return 'jm_novel_$suffix';
}

void _atomicWriteTextSync(File file, String content) {
  file.parent.createSync(recursive: true);
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final tmp = File('${file.path}.tmp.$stamp');
  tmp.writeAsStringSync(content, flush: true);
  try {
    tmp.renameSync(file.path);
  } on FileSystemException {
    final bak = File('${file.path}.bak.$stamp');
    var movedOld = false;
    try {
      if (file.existsSync()) {
        file.renameSync(bak.path);
        movedOld = true;
      }
      tmp.renameSync(file.path);
      if (movedOld && bak.existsSync()) {
        try {
          bak.deleteSync();
        } catch (_) {}
      }
    } catch (_) {
      if (movedOld && bak.existsSync() && !file.existsSync()) {
        try {
          bak.renameSync(file.path);
        } catch (_) {}
      }
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }
}

Future<void> _atomicWriteText(File file, String content) async {
  _atomicWriteTextSync(file, content);
}

class OfflineNovelChapterEntry {
  final String chapterId;
  final String title;
  final int index;
  final String fileName;
  final int charCount;

  const OfflineNovelChapterEntry({
    required this.chapterId,
    required this.title,
    required this.index,
    required this.fileName,
    this.charCount = 0,
  });

  Map<String, dynamic> toJson() => {
        'id': chapterId,
        'title': title,
        'index': index,
        'file': fileName,
        'char_count': charCount,
      };

  factory OfflineNovelChapterEntry.fromJson(Map<String, dynamic> json) =>
      OfflineNovelChapterEntry(
        chapterId: '${json['id'] ?? json['chapter_id'] ?? ''}',
        title: '${json['title'] ?? ''}',
        index: parseJsonInt(json['index']),
        fileName: '${json['file'] ?? json['file_name'] ?? ''}',
        charCount: parseJsonInt(json['char_count']),
      );
}

class OfflineNovelManifest {
  final String albumId;
  final String title;
  final String author;
  final int updatedAt;
  final List<OfflineNovelChapterEntry> chapters;

  const OfflineNovelManifest({
    required this.albumId,
    required this.title,
    this.author = '',
    this.updatedAt = 0,
    this.chapters = const [],
  });

  Map<String, dynamic> toJson() => {
        'album_id': albumId,
        'title': title,
        'author': author,
        'updated_at': updatedAt,
        'chapters': chapters.map((c) => c.toJson()).toList(),
      };

  factory OfflineNovelManifest.fromJson(Map<String, dynamic> json) {
    final raw = json['chapters'];
    final list = raw is List
        ? raw
            .whereType<Map>()
            .map((e) => OfflineNovelChapterEntry.fromJson(Map<String, dynamic>.from(e)))
            .where((c) => c.chapterId.isNotEmpty && c.fileName.isNotEmpty)
            .toList()
        : <OfflineNovelChapterEntry>[];
    list.sort((a, b) => a.index.compareTo(b.index));
    return OfflineNovelManifest(
      albumId: '${json['album_id'] ?? ''}',
      title: '${json['title'] ?? ''}',
      author: '${json['author'] ?? ''}',
      updatedAt: parseJsonInt(json['updated_at']),
      chapters: list,
    );
  }
}

/// Self-contained UTF-8 JSON novel storage under `<offlineRoot>/<novelDir>/`.
class OfflineNovelStore {
  const OfflineNovelStore._();

  static File manifestFile(Directory dir) =>
      File('${dir.path}${Platform.pathSeparator}manifest.json');

  static String chapterFileNameForIndex(int index) =>
      'ch_${index.toString().padLeft(4, '0')}.json';

  static Future<OfflineNovelManifest?> readManifest(Directory dir) async {
    final file = manifestFile(dir);
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      return OfflineNovelManifest.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  static OfflineNovelManifest? readManifestSync(Directory dir) {
    final file = manifestFile(dir);
    if (!file.existsSync()) return null;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return null;
      return OfflineNovelManifest.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  static Future<void> writeManifestAtomic(
    Directory dir,
    OfflineNovelManifest manifest,
  ) =>
      _atomicWriteText(manifestFile(dir), jsonEncode(manifest.toJson()));

  static Future<OfflineNovelChapterEntry> writeChapterAtomic(
    Directory dir, {
    required int index,
    required String chapterId,
    required String title,
    required List<String> paragraphs,
  }) async {
    await dir.create(recursive: true);
    final fileName = chapterFileNameForIndex(index);
    final cleanParagraphs =
        paragraphs.map((p) => p.trim()).where((p) => p.isNotEmpty).toList(growable: false);
    final charCount = cleanParagraphs.fold<int>(0, (sum, p) => sum + p.length);
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    await _atomicWriteText(
      file,
      jsonEncode({
        'chapter_id': chapterId,
        'title': title,
        'index': index,
        'paragraphs': cleanParagraphs,
        'char_count': charCount,
      }),
    );
    return OfflineNovelChapterEntry(
      chapterId: chapterId,
      title: title,
      index: index,
      fileName: fileName,
      charCount: charCount,
    );
  }

  static Future<NovelChapterContentModel> readChapter(
    Directory dir,
    String fileName, {
    String novelId = '',
  }) async {
    final safeName = fileName.replaceAll(r'\', '/').split('/').last;
    if (safeName.isEmpty || safeName == '.' || safeName == '..') {
      throw const FormatException('Invalid offline chapter filename');
    }
    final file = File('${dir.path}${Platform.pathSeparator}$safeName');
    if (!await file.exists()) {
      throw const FileSystemException('离线章节文件不存在或已损坏');
    }
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) {
      throw const FormatException('离线章节数据格式无效');
    }
    final map = Map<String, dynamic>.from(decoded);
    final rawParas = map['paragraphs'];
    final paragraphs = rawParas is List
        ? rawParas.map((e) => '$e').where((p) => p.trim().isNotEmpty).toList(growable: false)
        : const <String>[];
    final title = '${map['title'] ?? ''}'.trim();
    final cid = '${map['chapter_id'] ?? ''}'.trim();
    return NovelChapterContentModel(
      ncid: cid.isNotEmpty ? cid : safeName,
      nid: novelId,
      title: title,
      name: title,
      contentText: paragraphs.join('\n\n'),
      paragraphs: paragraphs,
    );
  }

  static Future<int> computeDirectoryBytes(Directory dir) async {
    if (!await dir.exists()) return 0;
    var total = 0;
    try {
      await for (final entity in dir.list(recursive: true)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  /// Exports a downloaded offline novel directory into a single UTF-8 `.txt` file.
  static String exportToTxtSync(String novelDirPath, String outputFilePath) {
    final dir = Directory(novelDirPath);
    final manifest = readManifestSync(dir);
    if (manifest == null || manifest.chapters.isEmpty) {
      throw const FormatException('暂无可导出的已下载章节');
    }
    final buf = StringBuffer();
    if (manifest.title.isNotEmpty) {
      buf.writeln(manifest.title);
    }
    if (manifest.author.isNotEmpty) {
      buf.writeln('作者：${manifest.author}');
    }
    buf.writeln();

    for (final entry in manifest.chapters) {
      final safeName = entry.fileName.replaceAll(r'\', '/').split('/').last;
      final file = File('${dir.path}${Platform.pathSeparator}$safeName');
      if (!file.existsSync()) continue;
      try {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is! Map) continue;
        final rawTitle = '${decoded['title'] ?? entry.title}'.trim();
        final heading = rawTitle.isNotEmpty ? rawTitle : '第 ${entry.index} 章';
        buf.writeln(heading);
        buf.writeln();
        final paras = decoded['paragraphs'];
        if (paras is List) {
          for (final p in paras) {
            final line = '$p'.trim();
            if (line.isNotEmpty) {
              buf.writeln(line);
              buf.writeln();
            }
          }
        }
        buf.writeln('---');
        buf.writeln();
      } catch (_) {}
    }

    final outFile = File(outputFilePath);
    outFile.parent.createSync(recursive: true);
    outFile.writeAsStringSync(buf.toString(), encoding: utf8, flush: true);
    return outFile.path;
  }
}

/// Decouples `HybridController` from `PluginController` so plugin offline
/// downloads run through the unified queue without circular imports.
abstract class OfflinePluginDownloadDelegate {
  Future<int> downloadPluginComicChapter({
    required OfflineDownloadTask task,
    required Directory chapterDir,
    required CancelToken cancelToken,
    required void Function(int done, int total) onProgress,
  });

  Future<({int downloadedChapters, int totalBytes})> downloadPluginNovelWork({
    required OfflineDownloadTask task,
    required Directory novelDir,
    required CancelToken cancelToken,
    required void Function(int done, int total) onProgress,
  });

  Future<({String fileName, int fileSizeBytes, String qualityLabel})>
      downloadPluginVideoEpisode({
    required OfflineDownloadTask task,
    required Directory videoDir,
    required CancelToken cancelToken,
    required void Function(int doneBytes, int totalBytes) onProgress,
  });

  Future<String> cachePluginCoverToOffline({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
    required Directory offlineRoot,
    required String storageAlbumId,
  });
}
