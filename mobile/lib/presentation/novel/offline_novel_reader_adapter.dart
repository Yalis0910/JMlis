import 'dart:async';

import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/repositories/offline_plugin_delegate.dart';
import 'novel_reader_adapter.dart';

/// Reads locally downloaded novels (from JM or any plugin) through the shared
/// `NovelReaderScreen` with zero network dependency.
class OfflineNovelReaderAdapter extends NovelReaderAdapter {
  final HybridController controller;
  final String albumId;
  final String novelDirId;
  final String title;
  final String coverUrl;
  final String author;

  OfflineNovelManifest? _manifestCache;

  OfflineNovelReaderAdapter({
    required this.controller,
    required this.albumId,
    required this.novelDirId,
    required this.title,
    this.coverUrl = '',
    this.author = '',
  });

  Future<OfflineNovelManifest> _ensureManifest() async {
    final cached = _manifestCache;
    if (cached != null) return cached;
    final loaded = await controller.readOfflineNovelManifest(novelDirId);
    if (loaded == null || loaded.chapters.isEmpty) {
      throw Exception('离线小说目录为空或文件已损坏');
    }
    _manifestCache = loaded;
    return loaded;
  }

  @override
  Future<List<NovelChapterMetaModel>> loadChapters() async {
    final manifest = await _ensureManifest();
    return manifest.chapters
        .map(
          (c) => NovelChapterMetaModel(
            ncid: c.chapterId,
            title: c.title,
            sort: '${c.index}',
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<NovelChapterContentModel> loadChapter(String chapterId) async {
    final manifest = await _ensureManifest();
    final entry = manifest.chapters.where((c) => c.chapterId == chapterId).firstOrNull ??
        manifest.chapters.first;
    return controller.readOfflineNovelChapter(
      novelDirId,
      entry.fileName,
      novelId: albumId,
    );
  }

  @override
  void onReadingProgress({
    required String chapterId,
    required int chapterIndex,
    required int totalChapters,
    required double scrollRatio,
  }) {
    unawaited(
      controller.recordReading(
        HistoryRecord(
          albumId: 'novel:$albumId',
          photoId: chapterId,
          source: 'offline_novel',
          title: title,
          coverUrl: coverUrl,
          pageIndex: chapterIndex,
          totalPages: totalChapters,
          scrollRatio: scrollRatio,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
  }
}
