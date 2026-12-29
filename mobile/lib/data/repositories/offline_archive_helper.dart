import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';

const List<String> supportedOfflineImageExtensions = [
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
];

const List<String> supportedImportArchiveExtensions = ['.zip', '.cbz'];

final RegExp _jmPrefixIdPattern = RegExp(r'jm[-_\s]*(\d{4,9})', caseSensitive: false);
final RegExp _invalidFileNameChars = RegExp(r'[\\/:*?"<>|]+');
final RegExp _naturalTokenPattern = RegExp(r'(\d+|\D+)');

String offlineImageExtension(String pathOrName) {
  final clean = pathOrName.trim().toLowerCase();
  for (final ext in supportedOfflineImageExtensions) {
    if (clean.endsWith(ext)) return ext;
  }
  return '';
}

bool isSupportedOfflineImageName(String pathOrName) => offlineImageExtension(pathOrName).isNotEmpty;

String detectOfflineImageExtension(List<int> bytes) {
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return '.gif';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return '.webp';
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return '.png';
  }
  return '.jpg';
}

String importArchiveExtension(String pathOrName) {
  final clean = pathOrName.trim().toLowerCase();
  for (final ext in supportedImportArchiveExtensions) {
    if (clean.endsWith(ext)) return ext;
  }
  return '';
}

bool isSupportedImportArchiveName(String pathOrName) => importArchiveExtension(pathOrName).isNotEmpty;

int? parseOfflinePageIndexFromPath(String filePath) {
  final fileName = filePath.split(Platform.pathSeparator).last.split('/').last;
  final ext = offlineImageExtension(fileName);
  if (ext.isEmpty) return null;
  final stem = fileName.substring(0, fileName.length - ext.length);
  return int.tryParse(stem);
}

String sanitizeArchiveSegment(String raw, {String fallback = 'untitled'}) {
  final trimmed = raw.replaceAll(_invalidFileNameChars, '_').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (trimmed.isEmpty || trimmed == '.' || trimmed == '..') return fallback;
  return trimmed;
}

int compareNaturalStrings(String a, String b) {
  final ta = _naturalTokenPattern.allMatches(a.toLowerCase()).map((m) => m.group(0)!).toList();
  final tb = _naturalTokenPattern.allMatches(b.toLowerCase()).map((m) => m.group(0)!).toList();
  final len = ta.length < tb.length ? ta.length : tb.length;
  for (var i = 0; i < len; i++) {
    final sa = ta[i];
    final sb = tb[i];
    final na = int.tryParse(sa);
    final nb = int.tryParse(sb);
    if (na != null && nb != null) {
      if (na != nb) return na.compareTo(nb);
      if (sa.length != sb.length) return sa.length.compareTo(sb.length);
    } else {
      final cmp = sa.compareTo(sb);
      if (cmp != 0) return cmp;
    }
  }
  return ta.length.compareTo(tb.length);
}

/// Validates and normalizes an archive entry path to protect against ZIP-slip traversal.
List<String>? sanitizeArchivePathSegments(String rawName) {
  final normalized = rawName.replaceAll('\\', '/').trim();
  if (normalized.isEmpty || normalized.endsWith('/')) return null;
  final rawParts = normalized.split('/').where((s) => s.isNotEmpty).toList();
  if (rawParts.isEmpty) return null;
  for (final part in rawParts) {
    if (part == '.' || part == '..' || part.contains('\u0000')) {
      return null;
    }
  }
  if (rawParts.first == '__MACOSX') return null;
  if (rawParts.any((p) => p.startsWith('.'))) return null;
  return rawParts;
}

bool _isJmlisMetaArchivePath(String rawName) {
  final normalized = rawName.replaceAll('\\', '/').trim();
  if (normalized.isEmpty || normalized.endsWith('/')) return false;
  final parts = normalized.split('/').where((s) => s.isNotEmpty).toList();
  if (parts.isEmpty || parts.first == '__MACOSX') return false;
  if (parts.any((p) => p == '.' || p == '..' || p.contains('\u0000'))) return false;
  final last = parts.last.toLowerCase();
  return last == '.jmlis-meta.json' || last.endsWith('.jmlis-meta.json');
}

String _stripArchiveExt(String fileName) {
  final ext = importArchiveExtension(fileName);
  if (ext.isEmpty) return fileName;
  return fileName.substring(0, fileName.length - ext.length);
}

class ImportArchiveArgs {
  final String archivePath;
  final String originalFileName;
  final String offlineRootPath;
  final String folderId;
  final Set<String> existingAlbumIds;
  final Set<String> existingPhotoIds;
  final int nowMs;

  const ImportArchiveArgs({
    required this.archivePath,
    required this.originalFileName,
    required this.offlineRootPath,
    this.folderId = '',
    this.existingAlbumIds = const {},
    this.existingPhotoIds = const {},
    required this.nowMs,
  });
}

class ImportArchiveResult {
  final Map<String, dynamic> albumMetaJson;
  final List<Map<String, dynamic>> chaptersJson;
  final String albumId;
  final String title;
  final int chapterCount;
  final int totalPages;

  const ImportArchiveResult({
    required this.albumMetaJson,
    required this.chaptersJson,
    required this.albumId,
    required this.title,
    required this.chapterCount,
    required this.totalPages,
  });
}

class _ArchiveImageEntry {
  final ArchiveFile file;
  final List<String> parts;
  final String ext;

  const _ArchiveImageEntry({
    required this.file,
    required this.parts,
    required this.ext,
  });
}

Map<String, dynamic> _tryReadMetaFromArchive(Archive archive) {
  final candidates = <ArchiveFile>[];
  for (final file in archive.files) {
    if (!file.isFile) continue;
    if (_isJmlisMetaArchivePath(file.name)) {
      candidates.add(file);
    }
  }
  if (candidates.isEmpty) return const {};
  candidates.sort((a, b) => a.name.split('/').length.compareTo(b.name.split('/').length));
  for (final file in candidates) {
    if (file.size > 1024 * 1024) continue;
    try {
      final bytes = file.readBytes();
      if (bytes == null || bytes.isEmpty) continue;
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry('$k', v));
      }
    } catch (_) {}
  }
  return const {};
}

/// Extracts a `.zip` or `.cbz` comic archive into `<offlineRootPath>/<photoId>/<page>.<ext>`
/// with lossless page preservation and crash-safe cleanup on failure.
ImportArchiveResult importZipOrCbzSync(ImportArchiveArgs args) {
  final archiveName = args.originalFileName.trim().isNotEmpty
      ? args.originalFileName.trim()
      : args.archivePath.split(Platform.pathSeparator).last.split('/').last;
  if (!isSupportedImportArchiveName(archiveName) && !isSupportedImportArchiveName(args.archivePath)) {
    throw const FormatException('仅支持导入 .zip / .cbz 格式压缩包，暂不支持 .rar / .7z / .pdf');
  }

  final sourceFile = File(args.archivePath);
  if (!sourceFile.existsSync()) {
    throw const FileSystemException('选择的压缩包文件不存在或已失效');
  }

  final fallbackStem = _stripArchiveExt(archiveName).trim();
  final createdDirs = <Directory>[];
  File? createdCover;

  final input = InputFileStream(args.archivePath);
  try {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeStream(input);
    } catch (e) {
      throw FormatException('压缩包解析失败，请确认文件为有效的 ZIP/CBZ 归档: $e');
    }

    final meta = _tryReadMetaFromArchive(archive);
    final rawImages = <_ArchiveImageEntry>[];
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final parts = sanitizeArchivePathSegments(file.name);
      if (parts == null) continue;
      final ext = offlineImageExtension(parts.last);
      if (ext.isEmpty) continue;
      rawImages.add(_ArchiveImageEntry(file: file, parts: parts, ext: ext));
    }

    if (rawImages.isEmpty) {
      throw const FormatException('压缩包内未找到支持的图片文件 (.jpg/.jpeg/.png/.webp/.gif)');
    }

    // Strip a single shared top-level wrapper folder when chapters sit underneath it.
    String? wrapperTitle;
    var workingImages = rawImages;
    final topFolders = rawImages
        .where((e) => e.parts.length >= 2)
        .map((e) => e.parts.first)
        .toSet();
    final allHaveFolder = rawImages.every((e) => e.parts.length >= 2);
    if (allHaveFolder && topFolders.length == 1) {
      wrapperTitle = topFolders.first;
      final hasNestedSubdirs = rawImages.any((e) => e.parts.length >= 3);
      if (hasNestedSubdirs) {
        workingImages = rawImages
            .map((e) => _ArchiveImageEntry(file: e.file, parts: e.parts.sublist(1), ext: e.ext))
            .toList();
      }
    }

    final hasChapterDirs = workingImages.any((e) => e.parts.length >= 2);
    final grouped = <String, List<_ArchiveImageEntry>>{};
    if (hasChapterDirs) {
      for (final item in workingImages) {
        final key = item.parts.length >= 2 ? item.parts.first : '第 1 话';
        grouped.putIfAbsent(key, () => []).add(item);
      }
    } else {
      grouped['第 1 话'] = List<_ArchiveImageEntry>.from(workingImages);
    }

    final sortedGroupNames = grouped.keys.toList()..sort(compareNaturalStrings);
    final metaTitle = '${meta['title'] ?? ''}'.trim();
    final resolvedTitle = metaTitle.isNotEmpty
        ? metaTitle
        : (fallbackStem.isNotEmpty ? fallbackStem : (wrapperTitle ?? '本地导入漫画'));
    final resolvedAuthor = '${meta['author'] ?? ''}'.trim();

    // Resolve unique albumId without clobbering existing online or imported entries.
    final metaAlbumId = sanitizeArchiveSegment('${meta['album_id'] ?? ''}'.trim(), fallback: '');
    String candidateAlbumId = '';
    if (metaAlbumId.isNotEmpty && metaAlbumId != 'untitled' && !args.existingAlbumIds.contains(metaAlbumId)) {
      candidateAlbumId = metaAlbumId;
    } else {
      final jmMatch = _jmPrefixIdPattern.firstMatch(fallbackStem);
      if (jmMatch != null) {
        final jmId = jmMatch.group(1)!;
        if (!args.existingAlbumIds.contains(jmId)) {
          candidateAlbumId = jmId;
        }
      }
    }
    if (candidateAlbumId.isEmpty) {
      final digest = sha1
          .convert(utf8.encode('$resolvedTitle|${args.nowMs}|${rawImages.length}'))
          .toString()
          .substring(0, 10);
      candidateAlbumId = 'imp_$digest';
      var suffix = 1;
      while (args.existingAlbumIds.contains(candidateAlbumId)) {
        candidateAlbumId = 'imp_${digest}_$suffix';
        suffix++;
      }
    }

    final metaChapters = <int, String>{};
    final rawMetaChapters = meta['chapters'];
    if (rawMetaChapters is List) {
      for (var i = 0; i < rawMetaChapters.length; i++) {
        final entry = rawMetaChapters[i];
        if (entry is Map) {
          final cIdx = int.tryParse('${entry['chapter_index'] ?? ''}') ?? (i + 1);
          final cTitle = '${entry['chapter_title'] ?? ''}'.trim();
          if (cTitle.isNotEmpty) {
            metaChapters[cIdx] = cTitle;
          }
        }
      }
    }

    final usedPhotoIds = Set<String>.from(args.existingPhotoIds);
    final importedChapters = <Map<String, dynamic>>[];
    String localCoverPath = '';
    var totalExtractedPages = 0;

    for (var chIdx = 0; chIdx < sortedGroupNames.length; chIdx++) {
      final rawChapterKey = sortedGroupNames[chIdx];
      final chapterNumber = chIdx + 1;
      final chapterEntries = List<_ArchiveImageEntry>.from(grouped[rawChapterKey]!)
        ..sort((a, b) => compareNaturalStrings(a.parts.join('/'), b.parts.join('/')));

      var photoId = '${candidateAlbumId}_c$chapterNumber';
      var photoSuffix = 1;
      while (usedPhotoIds.contains(photoId) || Directory('${args.offlineRootPath}/$photoId').existsSync()) {
        photoId = '${candidateAlbumId}_c${chapterNumber}_$photoSuffix';
        photoSuffix++;
      }
      usedPhotoIds.add(photoId);

      final chapterDir = Directory('${args.offlineRootPath}/$photoId');
      chapterDir.createSync(recursive: true);
      createdDirs.add(chapterDir);

      var pageNum = 0;
      for (final img in chapterEntries) {
        final nextPage = pageNum + 1;
        final destFile = File('${chapterDir.path}/$nextPage${img.ext}');
        final outStream = OutputFileStream(destFile.path);
        try {
          img.file.writeContent(outStream);
        } finally {
          outStream.closeSync();
        }
        if (!destFile.existsSync() || destFile.lengthSync() <= 0) {
          if (destFile.existsSync()) destFile.deleteSync();
          continue;
        }
        pageNum = nextPage;
        if (localCoverPath.isEmpty) {
          final coverDest = File('${args.offlineRootPath}/covers/$candidateAlbumId${img.ext}');
          coverDest.parent.createSync(recursive: true);
          destFile.copySync(coverDest.path);
          createdCover = coverDest;
          localCoverPath = coverDest.path;
        }
      }

      if (pageNum == 0) {
        chapterDir.deleteSync(recursive: true);
        createdDirs.remove(chapterDir);
        continue;
      }

      totalExtractedPages += pageNum;
      final defaultChapterTitle = sortedGroupNames.length > 1
          ? rawChapterKey
          : (metaChapters[chapterNumber] ?? '第 1 话');
      final chapterTitle = metaChapters[chapterNumber] ?? defaultChapterTitle;

      importedChapters.add({
        'album_id': candidateAlbumId,
        'album_title': resolvedTitle,
        'photo_id': photoId,
        'chapter_title': chapterTitle,
        'chapter_index': chapterNumber,
        'author': resolvedAuthor,
        'cover_url': localCoverPath.isNotEmpty ? 'file://$localCoverPath' : '',
        'local_cover_path': localCoverPath,
        'folder_id': args.folderId,
        'page_count': pageNum,
        'cached_at': args.nowMs + chapterNumber,
      });
    }

    if (importedChapters.isEmpty || totalExtractedPages == 0) {
      throw const FormatException('压缩包内未解出有效图片数据');
    }

    final bool fromJmlis;
    if (meta['from_jmlis'] is bool) {
      fromJmlis = meta['from_jmlis'] as bool;
    } else {
      final metaAid = '${meta['album_id'] ?? ''}'.trim();
      fromJmlis = meta.isNotEmpty &&
          RegExp(r'^\d+$').hasMatch(candidateAlbumId) &&
          metaAid == candidateAlbumId;
    }

    final albumMetaJson = {
      'album_id': candidateAlbumId,
      'title': resolvedTitle,
      'author': resolvedAuthor,
      'cover_url': localCoverPath.isNotEmpty ? 'file://$localCoverPath' : '',
      'local_cover_path': localCoverPath,
      'folder_id': args.folderId,
      'from_jmlis': fromJmlis,
      'updated_at': args.nowMs,
    };

    return ImportArchiveResult(
      albumMetaJson: albumMetaJson,
      chaptersJson: importedChapters,
      albumId: candidateAlbumId,
      title: resolvedTitle,
      chapterCount: importedChapters.length,
      totalPages: totalExtractedPages,
    );
  } catch (e) {
    for (final d in createdDirs) {
      if (d.existsSync()) {
        try {
          d.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
    if (createdCover != null && createdCover.existsSync()) {
      try {
        createdCover.deleteSync();
      } catch (_) {}
    }
    rethrow;
  } finally {
    input.closeSync();
  }
}

class ExportChapterInput {
  final String photoId;
  final String chapterTitle;
  final int chapterIndex;
  final String chapterDirPath;

  const ExportChapterInput({
    required this.photoId,
    required this.chapterTitle,
    required this.chapterIndex,
    required this.chapterDirPath,
  });
}

class ExportArchiveArgs {
  final String albumId;
  final String title;
  final String author;
  final String format; // 'cbz' | 'zip'
  final String outputFilePath;
  final List<ExportChapterInput> chapters;
  final int exportedAtMs;

  const ExportArchiveArgs({
    required this.albumId,
    required this.title,
    this.author = '',
    required this.format,
    required this.outputFilePath,
    required this.chapters,
    required this.exportedAtMs,
  });
}

/// Packs offline chapter image directories into an uncompressed (`ZIP_STORED`) `.cbz` or `.zip`
/// archive along with `.jmlis-meta.json` so both third-party comic readers and JMlis recognise it.
String exportAlbumArchiveSync(ExportArchiveArgs args) {
  final fmt = args.format.toLowerCase() == 'zip' ? 'zip' : 'cbz';
  if (fmt != 'cbz' && fmt != 'zip') {
    throw const FormatException('仅支持导出 .cbz 或 .zip 格式');
  }
  final outFile = File(args.outputFilePath);
  outFile.parent.createSync(recursive: true);
  if (outFile.existsSync()) {
    outFile.deleteSync();
  }

  final metaFile = File('${outFile.parent.path}/.tmp_${args.exportedAtMs}_${args.albumId}.jmlis-meta.json');
  final encoder = ZipFileEncoder();
  var encoderOpen = false;
  var imageCount = 0;

  try {
    final metaPayload = <String, dynamic>{
      'album_id': args.albumId,
      'title': args.title,
      'author': args.author,
      'chapters': [
        for (var i = 0; i < args.chapters.length; i++)
          {
            'chapter_index': args.chapters[i].chapterIndex > 0 ? args.chapters[i].chapterIndex : i + 1,
            'photo_id': args.chapters[i].photoId,
            'chapter_title': args.chapters[i].chapterTitle,
          },
      ],
      'exported_at': args.exportedAtMs,
    };
    metaFile.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(metaPayload));

    // Level 0 = ZIP_STORED (uncompressed), fast and lossless for JPEG/PNG/WebP comic pages.
    encoder.create(outFile.path, level: 0);
    encoderOpen = true;
    encoder.addFileSync(metaFile, '.jmlis-meta.json', 0);

    final multiChapter = args.chapters.length > 1;
    for (var i = 0; i < args.chapters.length; i++) {
      final ch = args.chapters[i];
      final chDir = Directory(ch.chapterDirPath);
      if (!chDir.existsSync()) continue;

      final files = chDir
          .listSync()
          .whereType<File>()
          .where((f) => isSupportedOfflineImageName(f.path) && f.lengthSync() > 0)
          .toList();
      if (files.isEmpty) continue;

      files.sort((a, b) {
        final ia = parseOfflinePageIndexFromPath(a.path);
        final ib = parseOfflinePageIndexFromPath(b.path);
        if (ia != null && ib != null && ia != ib) return ia.compareTo(ib);
        return compareNaturalStrings(a.path, b.path);
      });

      final chPrefix = multiChapter
          ? '${(i + 1).toString().padLeft(2, '0')} - ${sanitizeArchiveSegment(ch.chapterTitle, fallback: '第${i + 1}话')}/'
          : '';
      for (var pIdx = 0; pIdx < files.length; pIdx++) {
        final imgFile = files[pIdx];
        final ext = offlineImageExtension(imgFile.path);
        final pageName = '${(pIdx + 1).toString().padLeft(4, '0')}$ext';
        encoder.addFileSync(imgFile, '$chPrefix$pageName', 0);
        imageCount++;
      }
    }

    encoder.closeSync();
    encoderOpen = false;

    if (imageCount == 0 || !outFile.existsSync() || outFile.lengthSync() <= 0) {
      throw StateError('未找到可导出的离线漫画图片');
    }
    return outFile.path;
  } catch (_) {
    if (encoderOpen) {
      try {
        encoder.closeSync();
      } catch (_) {}
    }
    if (outFile.existsSync()) {
      try {
        outFile.deleteSync();
      } catch (_) {}
    }
    rethrow;
  } finally {
    if (metaFile.existsSync()) {
      try {
        metaFile.deleteSync();
      } catch (_) {}
    }
  }
}
