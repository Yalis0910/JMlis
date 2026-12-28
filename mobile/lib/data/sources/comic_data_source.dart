import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/comic_models.dart';

enum ConnectionPreference { auto, lanOnly, directOnly }

enum ActiveMode { lanServer, directJm }

enum MobileReaderMode { vertical, singleLtr, singleRtl, doublePage }

enum ReaderBackdropMode { obsidian, black, paper }

enum AppThemeMode { system, light, dark }

enum CoverPrivacyMode { show, blur, hide }

enum AppLanguage { zhHans, zhHant, en }

enum RemoteConversionMode { auto, always, off }

class AlbumNotFoundException implements Exception {
  final String albumId;
  final String message;

  const AlbumNotFoundException(this.albumId, [String? message])
      : message = message ?? '未找到车号 JM$albumId 对应的漫画';

  @override
  String toString() => message;
}

class SessionExpiredException implements Exception {
  final String message;

  const SessionExpiredException([String? message])
      : message = message ?? '登录状态已过期，请重新登录 JM 账号后重试';

  @override
  String toString() => message;
}

/// 判断异常是否为 JM 账号登录态缺失/过期（排除局域网 PIN 锁触发的 401）。
bool isSessionExpiredError(Object error) {
  if (error is SessionExpiredException) return true;
  if (error is DioException) {
    final sc = error.response?.statusCode;
    if (sc == 401) {
      final pinRequired = error.response?.headers.value('x-pin-required');
      if (pinRequired == '1') return false;
      return true;
    }
  }
  return false;
}

abstract class ComicDataSource {
  ActiveMode get mode;
  bool get supportsPostingComments;
  bool get supportsWebOnlyFilters;
  bool get supportsServerDownload;

  Future<List<PromoteSection>> getPromoteSections();
  Future<PagedComicsResult> getPromoteList(String promoteId, {int page = 1});
  Future<List<ComicSummary>> getLatest({int page = 1});
  Future<CategoryMetaResult> getCategoriesMeta();
  Future<List<String>> getHotTags();
  Future<WeekMetaResult> getWeekMeta();
  Future<List<ComicSummary>> getWeekFilter(String categoryId, {String typeId = 'manga'});
  Future<PagedComicsResult> getRanking(String type, {int page = 1, String category = '0'});
  Future<PagedComicsResult> getCategoryFilter({
    int page = 1,
    String time = 'a',
    String orderBy = 'mv',
    String category = '0',
    String? subCategory,
  });
  Future<PagedComicsResult> search(
    String query, {
    String type = 'all',
    int page = 1,
    String orderBy = 'mr',
    String time = 'a',
    String category = '0',
    String? subCategory,
  });
  Future<List<CommentItemModel>> getForumComments({int page = 1});
  Future<ComicDetail> getAlbumDetail(String albumId);
  Future<Map<String, List<String>>> fetchAlbumTagsBatch(
    List<String> albumIds, {
    Map<String, dynamic>? htmlHint,
  });
  Future<List<ChapterImageItem>> getChapterImages(String photoId);
  Future<List<CommentItemModel>> getComments(String albumId, {int page = 1});
  Future<Uint8List> fetchChapterImageBytes(
    ChapterImageItem item, {
    CancelToken? cancelToken,
    bool fastDecode = false,
  });
  /// 拉取原始压缩图片字节与条带混淆数（供 Skia 原生管线零重编码渲染）。
  Future<({Uint8List bytes, int scrambleNum})> fetchChapterImageRaw(
    ChapterImageItem item, {
    CancelToken? cancelToken,
    bool foreground = false,
  });

  Future<UserAccountStatus> login(String username, String password);
  Future<void> logout();
  Future<UserAccountStatus> getUserStatus();
  Future<FavoritePageResult> getFavorites({int page = 1, String folderId = '0', String orderBy = 'mr'});
  Future<void> addFavorite(String albumId, {String folderId = '0'});
  Future<void> removeFavorite(String albumId);
  Future<void> manageFavoriteFolder({
    required String type,
    String? folderId,
    String? folderName,
    String? albumId,
  });
  Future<List<FavoriteTagItem>> getFavoriteTags();
  Future<List<FavoriteTagItem>> addFavoriteTags(List<String> tags);
  Future<List<FavoriteTagItem>> removeFavoriteTags(List<String> tags);
  Future<DailyCheckinInfo> getDailyInfo();
  Future<CheckinResult> dailyCheckin();
  Future<CloudTrackingPageResult> getCloudTrackingList({int page = 1});
  Future<bool> getCloudTrackingStatus(String albumId);
  Future<bool> toggleCloudTracking(String albumId);
  Future<({List<NovelSummaryModel> novels, int total, int page})> getNovelList({
    String order = 'mr',
    int page = 1,
  });
  Future<({List<NovelSummaryModel> novels, int total, int page})> searchNovels(
    String query, {
    int page = 1,
  });
  Future<NovelDetailModel> getNovelDetail(String novelId);
  Future<NovelChapterContentModel> getNovelChapter(String chapterId, {String lang = '0'});
  Future<void> toggleNovelLike(String novelId);
  Future<void> toggleNovelFavorite(String novelId, {String? folderId});
  Future<NovelFavoritesPageResult> getNovelFavorites({
    int page = 1,
    String folderId = '',
    String order = 'mr',
  });
  Future<void> manageNovelFavoriteFolder({
    required String type,
    String? folderId,
    String? folderName,
    String? novelId,
  });
  Future<({List<CommentItemModel> comments, int total, int page})> getNovelComments(
    String novelId, {
    String? chapterId,
    int page = 1,
  });
  Future<void> postNovelComment(String novelId, String comment, {String? commentId, String? chapterId});
  Future<({List<CreatorAuthorMetaModel> authors, int total, int page})> getCreatorAuthors({
    int page = 1,
    String query = '',
  });
  Future<({List<CreatorWorkMetaModel> works, int total, int page, Map<String, dynamic> filters})> getCreatorWorks({
    int page = 1,
    String query = '',
    String lang = '',
    String source = '',
  });
  Future<CreatorAuthorWorksPageResult> getCreatorAuthorWorks(
    String creatorId, {
    int page = 1,
    String lang = '',
    String source = '',
  });
  Future<CreatorWorkInfoModel> getCreatorWorkInfo(String workId);
  Future<CreatorWorkDetailModel> getCreatorWorkDetail(String workId);
  Future<void> postComment(String albumId, String comment, {String? commentId, bool spoiler = false});
  Future<String> createServerDownload(
    String albumId, {
    String downloadType = 'folder',
    String? photoId,
    String packageMode = 'album',
  });
}
