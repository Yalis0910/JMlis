import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../data/models/comic_models.dart';

/// Lightweight adapter decoupling `ReaderScreen` from JM-only sources so
/// external `comic` plugins reuse the exact same Skia reader, gestures,
/// double-page spread, zoom, and desktop shortcuts.
abstract class ComicReaderAdapter {
  bool get supportsLocalShelf => false;
  bool get supportsBookmark => false;

  Future<List<ComicEpisode>> loadEpisodes();

  Future<List<ChapterImageItem>> loadChapterImages(String chapterId);

  String diskCacheBucketName();

  String diskCacheKey(String chapterId, ChapterImageItem item);

  int expectedScrambleNum(ChapterImageItem item);

  int expectedScrambleNumForChapter(String chapterId, ChapterImageItem item) =>
      expectedScrambleNum(item);

  Future<({Uint8List bytes, int scrambleNum})> fetchImageRaw(
    String chapterId,
    ChapterImageItem item, {
    CancelToken? cancelToken,
    bool foreground = true,
  });

  void onReadingProgress({
    required String chapterId,
    required int pageIndex,
    required int totalPages,
  });
}
