import 'dart:convert';
import 'dart:io';

import '../../data/repositories/offline_archive_helper.dart';

const List<String> kOfflineMetadataFileNames = [
  'index.json',
  'albums.json',
  'folders.json',
  'tasks.json',
];

final RegExp _windowsDriveRootPattern = RegExp(r'^[A-Za-z]:\\$');
final RegExp _windowsDrivePrefixPattern = RegExp(r'^[A-Za-z]:$');

class OfflineDirChangeException implements Exception {
  final String code;
  final String message;

  const OfflineDirChangeException(this.code, this.message);

  @override
  String toString() => message;
}

class OfflineMigrationArgs {
  final String sourceRoot;
  final String targetRoot;
  final bool? caseInsensitive;

  const OfflineMigrationArgs({
    required this.sourceRoot,
    required this.targetRoot,
    this.caseInsensitive,
  });
}

class OfflineMigrationResult {
  final int movedFiles;
  final int movedBytes;
  final String targetPath;
  final List<String> cleanupWarnings;

  const OfflineMigrationResult({
    required this.movedFiles,
    required this.movedBytes,
    required this.targetPath,
    this.cleanupWarnings = const [],
  });
}

String normalizeOfflineStoragePath(String rawPath, {String? separator}) {
  final sep = separator ?? Platform.pathSeparator;
  var value = rawPath.trim();
  if (value.isEmpty) return '';

  value = value.replaceAll('/', sep).replaceAll(r'\', sep);

  var prefix = '';
  if (sep == r'\' && value.startsWith(r'\\')) {
    prefix = r'\\';
    value = value.substring(2);
  } else if (sep == '/' && value.startsWith('/')) {
    prefix = '/';
    value = value.substring(1);
  }

  final escapedSep = RegExp.escape(sep);
  value = value.replaceAll(RegExp('$escapedSep+'), sep);

  var combined = '$prefix$value';

  // Preserve Windows drive root (e.g. D:\) and POSIX root (/)
  if (sep == r'\' && _windowsDrivePrefixPattern.hasMatch(combined)) {
    return '$combined\\';
  }
  while (combined.length > 1 && combined.endsWith(sep)) {
    if (sep == r'\' && _windowsDriveRootPattern.hasMatch(combined)) {
      break;
    }
    if (sep == '/' && combined == '/') {
      break;
    }
    combined = combined.substring(0, combined.length - sep.length);
  }
  return combined;
}

bool isSameStoragePath(String a, String b, {bool? caseInsensitive}) {
  final ci = caseInsensitive ?? Platform.isWindows;
  final normA = normalizeOfflineStoragePath(a);
  final normB = normalizeOfflineStoragePath(b);
  if (ci) {
    return normA.toLowerCase() == normB.toLowerCase();
  }
  return normA == normB;
}

bool isNestedStoragePath(String parent, String child, {bool? caseInsensitive}) {
  final ci = caseInsensitive ?? Platform.isWindows;
  var p = normalizeOfflineStoragePath(parent);
  var c = normalizeOfflineStoragePath(child);
  if (p.isEmpty || c.isEmpty) return false;
  if (ci) {
    p = p.toLowerCase();
    c = c.toLowerCase();
  }
  if (p == c) return false;
  final sep = Platform.pathSeparator;
  final pWithSep = p.endsWith(sep) ? p : '$p$sep';
  return c.startsWith(pWithSep);
}

String rewriteMigratedOfflinePath(
  String rawPath,
  String oldRoot,
  String newRoot, {
  bool? caseInsensitive,
}) {
  if (rawPath.isEmpty) return '';
  final lower = rawPath.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('offline://')) {
    return rawPath;
  }

  var hasFilePrefix = false;
  var body = rawPath;
  if (lower.startsWith('file://')) {
    hasFilePrefix = true;
    body = rawPath.substring('file://'.length);
  }

  final normBody = body.replaceAll(r'\', '/');
  final normOld = _stripTrailingSlashKeepRoot(oldRoot.replaceAll(r'\', '/'));
  final normNew = _stripTrailingSlashKeepRoot(newRoot.replaceAll(r'\', '/'));
  if (normOld.isEmpty || normNew.isEmpty) return rawPath;

  final ci = caseInsensitive ?? Platform.isWindows;
  final cmpBody = ci ? normBody.toLowerCase() : normBody;
  final cmpOld = ci ? normOld.toLowerCase() : normOld;

  final exactMatch = cmpBody == cmpOld;
  final prefixWithSlash = cmpOld.endsWith('/') ? cmpOld : '$cmpOld/';
  final childMatch = cmpBody.startsWith(prefixWithSlash);
  if (!exactMatch && !childMatch) {
    return rawPath;
  }

  final targetSep = newRoot.contains(r'\')
      ? r'\'
      : (newRoot.contains('/') ? '/' : Platform.pathSeparator);
  final suffix = exactMatch
      ? ''
      : normBody.substring(normOld.endsWith('/') ? normOld.length - 1 : normOld.length);
  final replaced = '$normNew$suffix'.replaceAll('/', targetSep);
  return hasFilePrefix ? 'file://$replaced' : replaced;
}

String _stripTrailingSlashKeepRoot(String path) {
  var value = path.trim().replaceAll(RegExp(r'/+'), '/');
  while (value.length > 1 && value.endsWith('/')) {
    if (RegExp(r'^[A-Za-z]:/$').hasMatch(value)) break;
    value = value.substring(0, value.length - 1);
  }
  return value;
}

String formatOfflineStorageBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var val = bytes.toDouble();
  var idx = 0;
  while (val >= 1024 && idx < units.length - 1) {
    val /= 1024;
    idx++;
  }
  if (idx == 0) return '$bytes B';
  if (val >= 100) return '${val.toStringAsFixed(0)} ${units[idx]}';
  if (val >= 10) return '${val.toStringAsFixed(1)} ${units[idx]}';
  return '${val.toStringAsFixed(2)} ${units[idx]}';
}

bool isSupportedOfflineContentFileName(String pathOrName) {
  if (isSupportedOfflineImageName(pathOrName)) return true;
  final lower = pathOrName.trim().toLowerCase();
  return lower.endsWith('manifest.json') ||
      lower.endsWith('chapter.json') ||
      lower.endsWith('.mp4') ||
      lower.endsWith('.mp4.part') ||
      lower.endsWith('.m3u8') ||
      lower.endsWith('.ts') ||
      lower.endsWith('.m4s');
}

Future<bool> hasOfflineStorageContent(Directory dir) async {
  if (!await dir.exists()) return false;
  for (final metaName in kOfflineMetadataFileNames) {
    final file = File('${dir.path}${Platform.pathSeparator}$metaName');
    if (await file.exists()) {
      try {
        if (await file.length() > 0) return true;
      } catch (_) {}
    }
  }
  final coversDir = Directory('${dir.path}${Platform.pathSeparator}covers');
  if (await coversDir.exists()) {
    try {
      await for (final entity in coversDir.list()) {
        if (entity is File) return true;
      }
    } catch (_) {}
  }
  try {
    await for (final entity in dir.list()) {
      if (entity is! Directory) continue;
      final name = _baseName(entity.path);
      if (name == 'covers' || name.startsWith('.')) continue;
      if (await _dirHasOfflineContent(entity)) return true;
    }
  } catch (_) {}
  return false;
}

Future<int> computeOfflineStorageBytes(Directory dir) async {
  if (!await dir.exists()) return 0;
  var total = 0;
  for (final metaName in kOfflineMetadataFileNames) {
    final f = File('${dir.path}${Platform.pathSeparator}$metaName');
    if (await f.exists()) {
      try {
        total += await f.length();
      } catch (_) {}
    }
  }
  final coversDir = Directory('${dir.path}${Platform.pathSeparator}covers');
  if (await coversDir.exists()) {
    try {
      await for (final entity in coversDir.list(recursive: true)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
  try {
    await for (final entity in dir.list()) {
      if (entity is! Directory) continue;
      final name = _baseName(entity.path);
      if (name == 'covers' || name.startsWith('.')) continue;
      if (!await _dirHasOfflineContent(entity)) continue;
      try {
        await for (final child in entity.list(recursive: true)) {
          if (child is File) {
            try {
              total += await child.length();
            } catch (_) {}
          }
        }
      } catch (_) {}
    }
  } catch (_) {}
  return total;
}

Future<bool> _dirHasOfflineContent(Directory dir) async {
  try {
    await for (final entity in dir.list()) {
      if (entity is File && isSupportedOfflineContentFileName(entity.path)) {
        return true;
      }
      if (entity is Directory && _baseName(entity.path) == 'hls') {
        final m3u8 = File('${entity.path}${Platform.pathSeparator}index.m3u8');
        if (await m3u8.exists()) return true;
      }
    }
  } catch (_) {}
  return false;
}

bool _dirHasOfflineContentSync(Directory dir) {
  try {
    for (final entity in dir.listSync()) {
      if (entity is File && isSupportedOfflineContentFileName(entity.path)) {
        return true;
      }
      if (entity is Directory && _baseName(entity.path) == 'hls') {
        final m3u8 = File('${entity.path}${Platform.pathSeparator}index.m3u8');
        if (m3u8.existsSync()) return true;
      }
    }
  } catch (_) {}
  return false;
}

Future<void> validateOfflineStorageTarget(String targetPath) async {
  final normalized = normalizeOfflineStoragePath(targetPath);
  if (normalized.isEmpty) {
    throw const FormatException('Offline storage path cannot be empty');
  }
  final dir = Directory(normalized);
  await dir.create(recursive: true);
  final probe = File(
    '${dir.path}${Platform.pathSeparator}.jmlis_write_probe_${DateTime.now().microsecondsSinceEpoch}',
  );
  await probe.writeAsString('ok', flush: true);
  try {
    await probe.delete();
  } catch (_) {}
}

String _baseName(String path) {
  final normalized = path.replaceAll('/', Platform.pathSeparator).replaceAll(r'\', Platform.pathSeparator);
  final parts = normalized.split(Platform.pathSeparator).where((p) => p.isNotEmpty).toList();
  return parts.isEmpty ? '' : parts.last;
}

String _joinPath(String root, String child) {
  final sep = Platform.pathSeparator;
  final trimmed = root.endsWith(sep) ? root.substring(0, root.length - sep.length) : root;
  return '$trimmed$sep$child';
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

Map<String, dynamic>? _readJsonMapSync(File file) {
  if (!file.existsSync()) return null;
  try {
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
  } catch (_) {}
  return null;
}

List<dynamic>? _readJsonListSync(File file) {
  if (!file.existsSync()) return null;
  try {
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is List) return decoded;
  } catch (_) {}
  return null;
}

Map<String, dynamic> _rewriteEntryPaths(
  Map<String, dynamic> entry,
  String oldRoot,
  String newRoot, {
  bool? caseInsensitive,
}) {
  final out = Map<String, dynamic>.from(entry);
  final localCover = out['local_cover_path'];
  if (localCover is String && localCover.isNotEmpty) {
    out['local_cover_path'] = rewriteMigratedOfflinePath(
      localCover,
      oldRoot,
      newRoot,
      caseInsensitive: caseInsensitive,
    );
  }
  final coverUrl = out['cover_url'];
  if (coverUrl is String && coverUrl.isNotEmpty) {
    out['cover_url'] = rewriteMigratedOfflinePath(
      coverUrl,
      oldRoot,
      newRoot,
      caseInsensitive: caseInsensitive,
    );
  }
  return out;
}

OfflineMigrationResult migrateOfflineStorageSync(OfflineMigrationArgs args) {
  final sourceRoot = normalizeOfflineStoragePath(args.sourceRoot);
  final targetRoot = normalizeOfflineStoragePath(args.targetRoot);
  final ci = args.caseInsensitive ?? Platform.isWindows;

  if (sourceRoot.isEmpty || targetRoot.isEmpty) {
    throw ArgumentError('Source and target paths must be non-empty');
  }
  if (isSameStoragePath(sourceRoot, targetRoot, caseInsensitive: ci)) {
    throw ArgumentError('Source and target paths must differ');
  }
  if (isNestedStoragePath(sourceRoot, targetRoot, caseInsensitive: ci) ||
      isNestedStoragePath(targetRoot, sourceRoot, caseInsensitive: ci)) {
    throw ArgumentError('Source and target paths cannot be nested inside each other');
  }

  final sourceDir = Directory(sourceRoot);
  final targetDir = Directory(targetRoot);
  targetDir.createSync(recursive: true);

  if (!sourceDir.existsSync()) {
    return OfflineMigrationResult(
      movedFiles: 0,
      movedBytes: 0,
      targetPath: targetRoot,
    );
  }

  final sourceIndexMap = _readJsonMapSync(File(_joinPath(sourceRoot, 'index.json')));
  final sourceTasksList = _readJsonListSync(File(_joinPath(sourceRoot, 'tasks.json')));

  final chapterDirNames = <String>{};
  if (sourceIndexMap != null) {
    for (final key in sourceIndexMap.keys) {
      if (key.isNotEmpty && key != 'covers' && !key.startsWith('.')) {
        chapterDirNames.add(key);
      }
    }
  }
  if (sourceTasksList != null) {
    for (final item in sourceTasksList) {
      if (item is Map) {
        final photoId = '${item['photo_id'] ?? ''}'.trim();
        if (photoId.isNotEmpty && photoId != 'covers' && !photoId.startsWith('.')) {
          chapterDirNames.add(photoId);
        }
      }
    }
  }
  for (final entity in sourceDir.listSync()) {
    if (entity is! Directory) continue;
    final name = _baseName(entity.path);
    if (name.isEmpty || name == 'covers' || name.startsWith('.')) continue;
    if (_dirHasOfflineContentSync(entity)) {
      chapterDirNames.add(name);
    }
  }

  var movedFiles = 0;
  var movedBytes = 0;
  final copiedSourceFiles = <File>[];
  final copiedSourceChapterDirs = <Directory>[];

  void copyDirectoryContentsSync(Directory srcSub, Directory dstSub) {
    if (!srcSub.existsSync()) return;
    dstSub.createSync(recursive: true);
    for (final entity in srcSub.listSync(recursive: true)) {
      if (entity is! File) continue;
      final rel = entity.path.substring(srcSub.path.length).replaceFirst(RegExp(r'^[\\/]+'), '');
      final dstFile = File(_joinPath(dstSub.path, rel));
      dstFile.parent.createSync(recursive: true);
      final srcLen = entity.lengthSync();
      entity.copySync(dstFile.path);
      final dstLen = dstFile.lengthSync();
      if (dstLen != srcLen) {
        throw FileSystemException(
          'Copied file size mismatch ($dstLen != $srcLen)',
          dstFile.path,
        );
      }
      copiedSourceFiles.add(entity);
      movedFiles++;
      movedBytes += srcLen;
    }
  }

  // 1. Copy covers/
  final srcCoversDir = Directory(_joinPath(sourceRoot, 'covers'));
  if (srcCoversDir.existsSync()) {
    copyDirectoryContentsSync(srcCoversDir, Directory(_joinPath(targetRoot, 'covers')));
  }

  // 2. Copy identified chapter directories
  for (final chapterName in chapterDirNames) {
    final srcChDir = Directory(_joinPath(sourceRoot, chapterName));
    if (!srcChDir.existsSync()) continue;
    copyDirectoryContentsSync(srcChDir, Directory(_joinPath(targetRoot, chapterName)));
    copiedSourceChapterDirs.add(srcChDir);
  }

  // 3. Copy, rewrite & merge metadata files
  final copiedMetaFiles = <File>[];

  // albums.json (Map<albumId, meta>)
  final srcAlbumsFile = File(_joinPath(sourceRoot, 'albums.json'));
  final dstAlbumsFile = File(_joinPath(targetRoot, 'albums.json'));
  final srcAlbums = _readJsonMapSync(srcAlbumsFile);
  if (srcAlbums != null) {
    final merged = <String, dynamic>{};
    for (final entry in srcAlbums.entries) {
      if (entry.value is Map) {
        merged[entry.key] = _rewriteEntryPaths(
          Map<String, dynamic>.from(entry.value as Map),
          sourceRoot,
          targetRoot,
          caseInsensitive: ci,
        );
      } else {
        merged[entry.key] = entry.value;
      }
    }
    final dstAlbums = _readJsonMapSync(dstAlbumsFile);
    if (dstAlbums != null) {
      // Preserve existing target entries on key conflict.
      for (final entry in dstAlbums.entries) {
        merged[entry.key] = entry.value;
      }
    }
    _atomicWriteTextSync(dstAlbumsFile, jsonEncode(merged));
    copiedMetaFiles.add(srcAlbumsFile);
    movedFiles++;
    movedBytes += srcAlbumsFile.lengthSync();
  } else if (srcAlbumsFile.existsSync()) {
    srcAlbumsFile.copySync(dstAlbumsFile.path);
    copiedMetaFiles.add(srcAlbumsFile);
    movedFiles++;
    movedBytes += srcAlbumsFile.lengthSync();
  }

  // index.json (Map<photoId, meta>)
  final srcIndexFile = File(_joinPath(sourceRoot, 'index.json'));
  final dstIndexFile = File(_joinPath(targetRoot, 'index.json'));
  if (sourceIndexMap != null) {
    final merged = <String, dynamic>{};
    for (final entry in sourceIndexMap.entries) {
      if (entry.value is Map) {
        merged[entry.key] = _rewriteEntryPaths(
          Map<String, dynamic>.from(entry.value as Map),
          sourceRoot,
          targetRoot,
          caseInsensitive: ci,
        );
      } else {
        merged[entry.key] = entry.value;
      }
    }
    final dstIndex = _readJsonMapSync(dstIndexFile);
    if (dstIndex != null) {
      for (final entry in dstIndex.entries) {
        merged[entry.key] = entry.value;
      }
    }
    _atomicWriteTextSync(dstIndexFile, jsonEncode(merged));
    copiedMetaFiles.add(srcIndexFile);
    movedFiles++;
    movedBytes += srcIndexFile.lengthSync();
  } else if (srcIndexFile.existsSync()) {
    srcIndexFile.copySync(dstIndexFile.path);
    copiedMetaFiles.add(srcIndexFile);
    movedFiles++;
    movedBytes += srcIndexFile.lengthSync();
  }

  // folders.json (List with folder_id)
  final srcFoldersFile = File(_joinPath(sourceRoot, 'folders.json'));
  final dstFoldersFile = File(_joinPath(targetRoot, 'folders.json'));
  final srcFolders = _readJsonListSync(srcFoldersFile);
  if (srcFolders != null) {
    final mergedById = <String, dynamic>{};
    final anon = <dynamic>[];
    void addAllFolders(List<dynamic> list) {
      for (final item in list) {
        if (item is Map) {
          final id = '${item['folder_id'] ?? ''}'.trim();
          if (id.isNotEmpty) {
            mergedById[id] = item;
          } else {
            anon.add(item);
          }
        }
      }
    }

    addAllFolders(srcFolders);
    final dstFolders = _readJsonListSync(dstFoldersFile);
    if (dstFolders != null) {
      addAllFolders(dstFolders);
    }
    _atomicWriteTextSync(dstFoldersFile, jsonEncode([...mergedById.values, ...anon]));
    copiedMetaFiles.add(srcFoldersFile);
    movedFiles++;
    movedBytes += srcFoldersFile.lengthSync();
  } else if (srcFoldersFile.existsSync()) {
    srcFoldersFile.copySync(dstFoldersFile.path);
    copiedMetaFiles.add(srcFoldersFile);
    movedFiles++;
    movedBytes += srcFoldersFile.lengthSync();
  }

  // tasks.json (List with task_id)
  final srcTasksFile = File(_joinPath(sourceRoot, 'tasks.json'));
  final dstTasksFile = File(_joinPath(targetRoot, 'tasks.json'));
  if (sourceTasksList != null) {
    final mergedById = <String, dynamic>{};
    final anon = <dynamic>[];
    void addAllTasks(List<dynamic> list) {
      for (final item in list) {
        if (item is Map) {
          final id = '${item['task_id'] ?? ''}'.trim();
          if (id.isNotEmpty) {
            mergedById[id] = item;
          } else {
            anon.add(item);
          }
        }
      }
    }

    addAllTasks(sourceTasksList);
    final dstTasks = _readJsonListSync(dstTasksFile);
    if (dstTasks != null) {
      addAllTasks(dstTasks);
    }
    _atomicWriteTextSync(dstTasksFile, jsonEncode([...mergedById.values, ...anon]));
    copiedMetaFiles.add(srcTasksFile);
    movedFiles++;
    movedBytes += srcTasksFile.lengthSync();
  } else if (srcTasksFile.existsSync()) {
    srcTasksFile.copySync(dstTasksFile.path);
    copiedMetaFiles.add(srcTasksFile);
    movedFiles++;
    movedBytes += srcTasksFile.lengthSync();
  }

  // 4. Clean up ONLY migrated items from sourceRoot
  final warnings = <String>[];
  for (final f in copiedMetaFiles) {
    try {
      if (f.existsSync()) f.deleteSync();
    } catch (e) {
      warnings.add('${f.path}: $e');
    }
  }
  for (final f in copiedSourceFiles) {
    try {
      if (f.existsSync()) f.deleteSync();
    } catch (e) {
      warnings.add('${f.path}: $e');
    }
  }
  for (final d in copiedSourceChapterDirs) {
    try {
      if (d.existsSync() && d.listSync().isEmpty) {
        d.deleteSync();
      }
    } catch (e) {
      warnings.add('${d.path}: $e');
    }
  }
  if (srcCoversDir.existsSync()) {
    try {
      if (srcCoversDir.listSync().isEmpty) {
        srcCoversDir.deleteSync();
      }
    } catch (e) {
      warnings.add('${srcCoversDir.path}: $e');
    }
  }
  try {
    if (sourceDir.existsSync() && sourceDir.listSync().isEmpty) {
      sourceDir.deleteSync();
    }
  } catch (e) {
    warnings.add('${sourceDir.path}: $e');
  }

  return OfflineMigrationResult(
    movedFiles: movedFiles,
    movedBytes: movedBytes,
    targetPath: targetRoot,
    cleanupWarnings: warnings,
  );
}
