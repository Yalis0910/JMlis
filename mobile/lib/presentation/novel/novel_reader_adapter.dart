import '../../data/models/comic_models.dart';

/// Lightweight adapter decoupling `NovelReaderScreen` from JM-only sources so
/// external `novel` plugins reuse the exact same warm-paper theme, OpenCC
/// script conversion, font sizing, TOC modal, and keyboard shortcuts.
abstract class NovelReaderAdapter {
  bool get supportsCloudFavorite => false;
  bool get supportsLocalShelf => false;

  Future<List<NovelChapterMetaModel>> loadChapters();

  Future<NovelChapterContentModel> loadChapter(String chapterId);

  void onReadingProgress({
    required String chapterId,
    required int chapterIndex,
    required int totalChapters,
    required double scrollRatio,
  });
}
