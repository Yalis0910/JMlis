import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../../core/utils/html_cleaner.dart';
import '../models/comic_models.dart';
import 'comic_data_source.dart';

class LanServerSource implements ComicDataSource {
  final Dio _dio;
  final String baseUrl;
  final String panelToken;

  LanServerSource({
    required this.baseUrl,
    this.panelToken = '',
  }) : _dio = Dio(
          BaseOptions(
            baseUrl: baseUrl.replaceAll(RegExp(r'/$'), ''),
            connectTimeout: const Duration(seconds: 4),
            receiveTimeout: const Duration(seconds: 20),
            headers: panelToken.isNotEmpty ? {'X-Panel-Token': panelToken} : null,
          ),
        ) {
    _dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.idleTimeout = const Duration(seconds: 30);
        client.maxConnectionsPerHost = 12;
        client.autoUncompress = true;
        return client;
      },
    );
  }

  @override
  ActiveMode get mode => ActiveMode.lanServer;

  @override
  bool get supportsPostingComments => true;

  @override
  bool get supportsWebOnlyFilters => true;

  @override
  bool get supportsServerDownload => true;

  Map<String, String> get _authHeaders =>
      panelToken.isNotEmpty ? {'X-Panel-Token': panelToken} : const {};

  String _absUrl(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return '';
    final cleanBase = baseUrl.replaceAll(RegExp(r'/$'), '');
    final normalized = sanitizePersistCoverUrl(trimmed);
    if (normalized.startsWith('/api/v2/media/') || normalized.startsWith('/api/v2/library/')) {
      final full = '$cleanBase$normalized';
      if (panelToken.isEmpty) return full;
      final sep = full.contains('?') ? '&' : '?';
      return '$full${sep}token=${Uri.encodeQueryComponent(panelToken)}';
    }
    return trimmed.startsWith('http') ? trimmed : '$cleanBase$trimmed';
  }

  String resolveMediaUrl(String path) => _absUrl(path);

  ComicSummary _parseSummary(Map<String, dynamic> m) {
    return ComicSummary(
      albumId: '${m['album_id'] ?? ''}',
      title: '${m['title'] ?? ''}',
      author: '${m['author'] ?? ''}',
      category: '${m['category'] ?? ''}',
      tags: (m['tags'] as List?)?.map((e) => '$e').toList() ?? const [],
      coverUrl: _absUrl('${m['cover_url'] ?? '/api/v2/media/cover/${m['album_id']}'}'),
      coverHeaders: _authHeaders,
    );
  }

  PagedComicsResult _parsePagedComics(Map<String, dynamic> d) {
    final list = (d['albums'] as List?) ?? const [];
    return PagedComicsResult(
      albums: list.map((a) => _parseSummary(Map<String, dynamic>.from(a))).toList(),
      total: parseJsonInt(d['total'], list.length),
      pageCount: max(1, parseJsonInt(d['page_count'], 1)),
      pageSize: max(1, parseJsonInt(d['page_size'], 80)),
    );
  }

  CommentItemModel _parseCommentItem(Map<String, dynamic> c) {
    final rawReplies = (c['replies'] as List?) ?? const [];
    return CommentItemModel(
      cid: '${c['cid'] ?? ''}',
      albumId: '${c['album_id'] ?? ''}',
      username: '${c['username'] ?? ''}',
      levelName: '${c['level_name'] ?? ''}',
      content: cleanCommentHtml('${c['content'] ?? ''}'),
      likes: '${c['likes'] ?? '0'}',
      addtime: '${c['addtime'] ?? ''}',
      spoiler: c['spoiler'] == true,
      replies: rawReplies
          .map((r) {
            final rep = Map<String, dynamic>.from(r);
            return CommentReplyModel(
              cid: '${rep['cid'] ?? ''}',
              username: '${rep['username'] ?? ''}',
              content: cleanCommentHtml('${rep['content'] ?? ''}'),
              addtime: '${rep['addtime'] ?? ''}',
            );
          })
          .toList(),
    );
  }

  @override
  Future<List<PromoteSection>> getPromoteSections() async {
    final resp = await _dio.get('/api/v2/discovery/promote');
    final sections = (resp.data['data']['sections'] as List?) ?? const [];
    return sections.whereType<Map>().map((raw) {
      final s = Map<String, dynamic>.from(raw);
      final albums = ((s['albums'] as List?) ?? const [])
          .map((a) => _parseSummary(Map<String, dynamic>.from(a)))
          .toList();
      return PromoteSection(
        id: '${s['id'] ?? ''}'.trim(),
        title: '${s['title'] ?? '推荐'}',
        slug: '${s['slug'] ?? ''}'.trim(),
        type: '${s['type'] ?? ''}'.trim(),
        filterVal: '${s['filter_val'] ?? ''}'.trim(),
        albums: albums,
      );
    }).toList();
  }

  @override
  Future<PagedComicsResult> getPromoteList(String promoteId, {int page = 1}) async {
    final resp = await _dio.get(
      '/api/v2/discovery/promote/${Uri.encodeComponent(promoteId)}',
      queryParameters: {'page': page},
    );
    return _parsePagedComics(Map<String, dynamic>.from(resp.data['data'] ?? const {}));
  }

  @override
  Future<List<ComicSummary>> getLatest({int page = 1}) async {
    final resp = await _dio.get('/api/v2/discovery/latest', queryParameters: {'page': page});
    final list = (resp.data['data']['albums'] as List?) ?? const [];
    return list.map((a) => _parseSummary(Map<String, dynamic>.from(a))).toList();
  }

  @override
  Future<CategoryMetaResult> getCategoriesMeta() async {
    final resp = await _dio.get('/api/v2/discovery/categories');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final catMap = <String, CategoryOptionItem>{
      for (final c in CategoryMetaResult.fallbackCategories) c.value: c,
    };
    final seenLabels = <String>{
      for (final c in CategoryMetaResult.fallbackCategories) c.label.toLowerCase(),
    };
    for (final raw in (d['categories'] as List?) ?? const []) {
      if (raw is! Map) continue;
      final m = Map<String, dynamic>.from(raw);
      final slug = '${m['slug'] ?? ''}'.trim();
      if ('${m['type'] ?? ''}' == 'search' && !CategoryMetaResult.allowedSearchCategorySlugs.contains(slug)) continue;
      final val = slug.isNotEmpty ? slug : '${m['id'] ?? ''}'.trim();
      final label = '${m['name'] ?? m['title'] ?? ''}'.trim();
      final totalRaw = '${m['total_albums'] ?? ''}'.trim();
      final totalAlbums = (totalRaw.isNotEmpty && totalRaw != '0') ? totalRaw : '';
      if (val.isNotEmpty && label.isNotEmpty) {
        final existing = catMap[val];
        if (existing != null) {
          if (totalAlbums.isNotEmpty && existing.totalAlbums.isEmpty) {
            catMap[val] = CategoryOptionItem(value: existing.value, label: existing.label, totalAlbums: totalAlbums);
          }
        } else if (seenLabels.add(label.toLowerCase())) {
          catMap[val] = CategoryOptionItem(value: val, label: label, totalAlbums: totalAlbums);
        }
      }
    }
    final hotTags = <String>[];
    final seenTags = <String>{};
    final blocks = <CategoryBlockItem>[];
    for (final b in (d['blocks'] as List?) ?? const []) {
      if (b is! Map) continue;
      final blockTitle = '${b['title'] ?? ''}'.trim();
      final blockTags = <String>[];
      final seenBlock = <String>{};
      final rawEntries = (b['tags'] as List?) ?? (b['content'] as List?) ?? const [];
      for (final entry in rawEntries) {
        final t = entry is Map ? '${entry['name'] ?? entry['title'] ?? ''}'.trim() : '$entry'.trim();
        if (t.isNotEmpty) {
          if (seenBlock.add(t)) blockTags.add(t);
          if (seenTags.add(t)) hotTags.add(t);
        }
      }
      if (blockTags.isNotEmpty) {
        blocks.add(CategoryBlockItem(title: blockTitle, tags: blockTags));
      }
    }
    final subMap = <String, List<SubCategoryOptionItem>>{...CategoryMetaResult.fallbackSubCategories};
    final rawSub = d['sub_categories'];
    if (rawSub is Map) {
      rawSub.forEach((k, v) {
        if (v is List) {
          subMap['$k'] = v
              .whereType<Map>()
              .map((sc) => SubCategoryOptionItem(
                    cid: '${sc['cid'] ?? sc['CID'] ?? ''}'.trim(),
                    slug: '${sc['slug'] ?? ''}'.trim(),
                    name: '${sc['name'] ?? ''}'.trim(),
                  ))
              .where((sc) => sc.slug.isNotEmpty)
              .toList();
        }
      });
    }
    return CategoryMetaResult(
      categories: catMap.values.toList(),
      hotTags: hotTags,
      subCategories: subMap,
      blocks: blocks,
    );
  }

  @override
  Future<List<String>> getHotTags() async {
    final resp = await _dio.get('/api/v2/discovery/hot-tags');
    final raw = (resp.data['data']?['tags'] as List?) ?? const [];
    return raw.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList();
  }

  @override
  Future<WeekMetaResult> getWeekMeta() async {
    final resp = await _dio.get('/api/v2/discovery/week');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final cats = ((d['categories'] as List?) ?? const [])
        .whereType<Map>()
        .map((c) => WeekCategoryOption(
              id: '${c['id'] ?? ''}',
              title: '${c['title'] ?? c['time'] ?? ''}',
              time: '${c['time'] ?? ''}',
            ))
        .where((c) => c.id.isNotEmpty)
        .toList();
    final types = ((d['types'] as List?) ?? const [])
        .whereType<Map>()
        .map((t) => WeekTypeOption(id: '${t['id'] ?? ''}', title: '${t['title'] ?? ''}'))
        .where((t) => t.id.isNotEmpty)
        .toList();
    return WeekMetaResult(categories: cats, types: types);
  }

  @override
  Future<List<ComicSummary>> getWeekFilter(String categoryId, {String typeId = 'manga'}) async {
    final resp = await _dio.get(
      '/api/v2/discovery/week/filter',
      queryParameters: {'category_id': categoryId, 'type_id': typeId},
    );
    final list = (resp.data['data']['albums'] as List?) ?? const [];
    return list.map((a) => _parseSummary(Map<String, dynamic>.from(a))).toList();
  }

  @override
  Future<PagedComicsResult> getRanking(String type, {int page = 1, String category = '0'}) async {
    final resp = await _dio.get(
      '/api/v2/discovery/ranking/$type',
      queryParameters: {'page': page, 'category': category},
    );
    return _parsePagedComics(Map<String, dynamic>.from(resp.data['data'] ?? const {}));
  }

  @override
  Future<PagedComicsResult> getCategoryFilter({
    int page = 1,
    String time = 'a',
    String orderBy = 'mv',
    String category = '0',
    String? subCategory,
  }) async {
    final resp = await _dio.get(
      '/api/v2/discovery/filter',
      queryParameters: {
        'page': page,
        'time': time,
        'order_by': orderBy,
        'category': category,
        if (subCategory != null && subCategory.isNotEmpty) 'sub_category': subCategory,
      },
    );
    return _parsePagedComics(Map<String, dynamic>.from(resp.data['data'] ?? const {}));
  }

  @override
  Future<PagedComicsResult> search(
    String query, {
    String type = 'all',
    int page = 1,
    String orderBy = 'mr',
    String time = 'a',
    String category = '0',
    String? subCategory,
  }) async {
    final resp = await _dio.get(
      '/api/v2/search',
      queryParameters: {
        'q': query,
        'type': type,
        'page': page,
        'order_by': orderBy,
        'time': time,
        'category': category,
        if (subCategory != null && subCategory.isNotEmpty) 'sub_category': subCategory,
      },
    );
    return _parsePagedComics(Map<String, dynamic>.from(resp.data['data'] ?? const {}));
  }

  @override
  Future<List<CommentItemModel>> getForumComments({int page = 1}) async {
    final resp = await _dio.get('/api/v2/discovery/forum', queryParameters: {'page': page});
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = (d['comments'] as List?) ?? const [];
    return list.map((raw) => _parseCommentItem(Map<String, dynamic>.from(raw))).toList();
  }

  @override
  Future<ComicDetail> getAlbumDetail(String albumId) async {
    final Response<dynamic> resp;
    try {
      resp = await _dio.get('/api/v2/album/$albumId');
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        throw AlbumNotFoundException(albumId);
      }
      rethrow;
    }
    final d = Map<String, dynamic>.from(resp.data['data']);
    return ComicDetail(
      albumId: '${d['album_id']}',
      title: '${d['title'] ?? ''}',
      authors: (d['authors'] as List?)?.map((e) => '$e').toList() ?? const [],
      works: (d['works'] as List?)?.map((e) => '$e').toList() ?? const [],
      actors: (d['actors'] as List?)?.map((e) => '$e').toList() ?? const [],
      tags: (d['tags'] as List?)?.map((e) => '$e').toList() ?? const [],
      description: cleanCommentHtml('${d['description'] ?? ''}'),
      views: '${d['views'] ?? '0'}',
      likes: '${d['likes'] ?? '0'}',
      commentCount: parseJsonInt(d['comment_count']),
      pageCount: parseJsonInt(d['page_count']),
      pubDate: '${d['pub_date'] ?? ''}',
      updateDate: '${d['update_date'] ?? ''}',
      coverUrl: _absUrl('${d['cover_url']}'),
      episodes: ((d['episodes'] as List?) ?? const [])
          .map(
            (e) => ComicEpisode(
              photoId: '${e['photo_id']}',
              index: parseJsonInt(e['index'], 1),
              name: '${e['name'] ?? ''}',
            ),
          )
          .toList(),
      related: ((d['related'] as List?) ?? const [])
          .map((r) => _parseSummary(Map<String, dynamic>.from(r)))
          .toList(),
      isFavorite: d['is_favorite'] == true,
      liked: d['liked'] == true,
    );
  }

  @override
  Future<List<ChapterImageItem>> getChapterImages(String photoId) async {
    final resp = await _dio.get('/api/v2/photo/$photoId');
    final imgs = (resp.data['data']['images'] as List?) ?? const [];
    return imgs
        .map(
          (i) => ChapterImageItem(
            index: parseJsonInt(i['index'], 1),
            url: _absUrl('${i['proxy_url']}'),
            scrambleId: 0,
          ),
        )
        .toList();
  }

  @override
  Future<List<CommentItemModel>> getComments(String albumId, {int page = 1}) async {
    final resp = await _dio.get('/api/v2/album/$albumId/comments', queryParameters: {'page': page});
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = (d['comments'] as List?) ?? const [];
    return list.map((raw) => _parseCommentItem(Map<String, dynamic>.from(raw))).toList();
  }

  @override
  Future<Uint8List> fetchChapterImageBytes(
    ChapterImageItem item, {
    CancelToken? cancelToken,
    bool fastDecode = false,
  }) async {
    final resp = await _dio.get<List<int>>(
      item.url,
      cancelToken: cancelToken,
      options: Options(responseType: ResponseType.bytes),
    );
    final data = resp.data;
    if (data == null || data.isEmpty) return Uint8List(0);
    return data is Uint8List ? data : Uint8List.fromList(data);
  }

  @override
  Future<({Uint8List bytes, int scrambleNum})> fetchChapterImageRaw(
    ChapterImageItem item, {
    CancelToken? cancelToken,
    bool foreground = false,
  }) async {
    final bytes = await fetchChapterImageBytes(item, cancelToken: cancelToken);
    // 局域网服务端已提前反混淆完成，直接零混淆透传
    return (bytes: bytes, scrambleNum: 0);
  }

  Future<List<HistoryRecord>> mergeHistory(List<HistoryRecord> localItems) async {
    final resp = await _dio.post(
      '/api/v2/sync/history/merge',
      data: {
        'since_ms': 0,
        'items': localItems.map((e) => e.toJson()).toList(),
      },
    );
    final items = (resp.data['data']['items'] as List?) ?? const [];
    return items.map((e) {
      final m = Map<String, dynamic>.from(e);
      final rawCover = '${m['cover_url'] ?? ''}';
      if (rawCover.isNotEmpty) {
        m['cover_url'] = _absUrl(rawCover);
      }
      return HistoryRecord.fromJson(m);
    }).toList();
  }

  UserAccountStatus _parseUserStatus(Map<String, dynamic> d) {
    final loggedIn = d['is_logged_in'] == true;
    if (!loggedIn) return UserAccountStatus.empty;
    final profile = d['profile'] is Map ? Map<String, dynamic>.from(d['profile']) : const {};
    return UserAccountStatus(
      isLoggedIn: true,
      uid: '${profile['uid'] ?? ''}',
      username: '${d['username'] ?? profile['username'] ?? ''}',
      levelName: '${profile['level_name'] ?? ''}',
      level: parseJsonInt(profile['level'], 1),
      coin: parseJsonInt(profile['coin']),
      exp: '${profile['exp'] ?? '0'}',
      expPercent: parseJsonDouble(profile['exp_percent'] ?? profile['expPercent']),
      favoritesCount: parseJsonInt(profile['album_favorites']),
      favoritesMax: parseJsonInt(profile['album_favorites_max']),
    );
  }

  @override
  Future<UserAccountStatus> login(String username, String password) async {
    final resp = await _dio.post(
      '/api/v2/user/login',
      data: {'username': username, 'password': password, 'impl': 'api'},
    );
    return _parseUserStatus(Map<String, dynamic>.from(resp.data['data']));
  }

  @override
  Future<void> logout() async {
    await _dio.post('/api/v2/user/logout');
  }

  @override
  Future<UserAccountStatus> getUserStatus() async {
    final resp = await _dio.get('/api/v2/user/status');
    return _parseUserStatus(Map<String, dynamic>.from(resp.data['data']));
  }

  @override
  Future<FavoritePageResult> getFavorites({
    int page = 1,
    String folderId = '0',
    String orderBy = 'mr',
  }) async {
    final resp = await _dio.get(
      '/api/v2/user/favorites',
      queryParameters: {'page': page, 'folder_id': folderId, 'order_by': orderBy},
    );
    final d = Map<String, dynamic>.from(resp.data['data']);
    final albums = ((d['albums'] as List?) ?? const [])
        .map((a) => _parseSummary(Map<String, dynamic>.from(a)))
        .toList();
    final folders = ((d['folders'] as List?) ?? const [])
        .map((f) {
          final fm = Map<String, dynamic>.from(f);
          return FavoriteFolder(folderId: '${fm['folder_id'] ?? ''}', name: '${fm['name'] ?? ''}');
        })
        .toList();
    return FavoritePageResult(
      albums: albums,
      folders: folders,
      total: parseJsonInt(d['total'], albums.length),
      pageCount: max(1, parseJsonInt(d['page_count'], 1)),
    );
  }

  @override
  Future<void> addFavorite(String albumId, {String folderId = '0'}) async {
    await _dio.post('/api/v2/user/favorites/$albumId', data: {'folder_id': folderId});
  }

  @override
  Future<void> removeFavorite(String albumId) async {
    await _dio.delete('/api/v2/user/favorites/$albumId');
  }

  @override
  Future<void> manageFavoriteFolder({
    required String type,
    String? folderId,
    String? folderName,
    String? albumId,
  }) async {
    await _dio.post(
      '/api/v2/user/favorites/folder',
      data: {
        'type': type,
        if (folderId != null && folderId.isNotEmpty) 'folder_id': folderId,
        if (folderName != null && folderName.isNotEmpty) 'folder_name': folderName,
        if (albumId != null && albumId.isNotEmpty) 'album_id': albumId,
      },
    );
  }

  @override
  Future<List<FavoriteTagItem>> getFavoriteTags() async {
    final resp = await _dio.get('/api/v2/user/favorite-tags');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = (d['tags'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => FavoriteTagItem.fromJson(Map<String, dynamic>.from(e)))
        .where((it) => it.tag.isNotEmpty)
        .toList();
  }

  @override
  Future<List<FavoriteTagItem>> addFavoriteTags(List<String> tags) async {
    final resp = await _dio.post(
      '/api/v2/user/favorite-tags',
      data: {'tags': tags},
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = (d['tags'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => FavoriteTagItem.fromJson(Map<String, dynamic>.from(e)))
        .where((it) => it.tag.isNotEmpty)
        .toList();
  }

  @override
  Future<List<FavoriteTagItem>> removeFavoriteTags(List<String> tags) async {
    final resp = await _dio.delete(
      '/api/v2/user/favorite-tags',
      data: {'tags': tags},
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = (d['tags'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => FavoriteTagItem.fromJson(Map<String, dynamic>.from(e)))
        .where((it) => it.tag.isNotEmpty)
        .toList();
  }

  @override
  Future<DailyCheckinInfo> getDailyInfo() async {
    final resp = await _dio.get('/api/v2/user/daily');
    return DailyCheckinInfo.fromJson(Map<String, dynamic>.from(resp.data['data'] ?? const {}));
  }

  @override
  Future<CheckinResult> dailyCheckin() async {
    final resp = await _dio.post('/api/v2/user/checkin');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    return CheckinResult(
      alreadyCheckedIn: d['already_checked_in'] == true,
      message: '${d['msg'] ?? resp.data['message'] ?? '签到完成'}',
    );
  }

  @override
  Future<void> postComment(String albumId, String comment, {String? commentId, bool spoiler = false}) async {
    await _dio.post(
      '/api/v2/album/$albumId/comments',
      data: {'comment': comment, 'comment_id': commentId, 'spoiler': spoiler},
    );
  }

  Future<void> deleteHistoryItem(String albumId) async {
    await _dio.delete('/api/v2/sync/history/${Uri.encodeComponent(albumId)}');
  }

  Future<void> clearHistory() async {
    await _dio.delete('/api/v2/sync/history');
  }

  Future<List<BookmarkRecord>> mergeBookmarks(List<BookmarkRecord> localItems) async {
    final resp = await _dio.post(
      '/api/v2/sync/bookmarks/merge',
      data: {
        'since_ms': 0,
        'items': localItems.map((e) => e.toJson()).toList(),
      },
    );
    final items = (resp.data['data']['items'] as List?) ?? const [];
    return items.map((e) {
      final m = Map<String, dynamic>.from(e);
      final rawCover = '${m['cover_url'] ?? ''}';
      if (rawCover.isNotEmpty) {
        m['cover_url'] = _absUrl(rawCover);
      }
      return BookmarkRecord.fromJson(m);
    }).toList();
  }

  Future<void> deleteBookmark(String bookmarkId) async {
    await _dio.delete('/api/v2/sync/bookmarks/${Uri.encodeComponent(bookmarkId)}');
  }

  Future<List<LocalShelfModel>> listShelves() async {
    final resp = await _dio.get('/api/v2/sync/shelves');
    final list = (resp.data['data'] as List?) ?? const [];
    return list.map((e) => LocalShelfModel.fromJson(Map<String, dynamic>.from(e))).toList();
  }

  Future<LocalShelfModel> saveShelf(String name, {String? shelfId}) async {
    final resp = await _dio.post(
      '/api/v2/sync/shelves',
      data: {'name': name, if (shelfId != null) 'shelf_id': shelfId},
    );
    return LocalShelfModel.fromJson(Map<String, dynamic>.from(resp.data['data']));
  }

  Future<void> deleteShelf(String shelfId) async {
    await _dio.delete('/api/v2/sync/shelves/${Uri.encodeComponent(shelfId)}');
  }

  Future<List<String>> listAlbumShelves(String albumId) async {
    final resp = await _dio.get('/api/v2/sync/shelves/by-album/${Uri.encodeComponent(albumId)}');
    final list = (resp.data['data'] as List?) ?? const [];
    return list.map((e) => '$e').toList();
  }

  Future<List<LocalShelfItemModel>> listShelfItems(String shelfId) async {
    final resp = await _dio.get('/api/v2/sync/shelves/${Uri.encodeComponent(shelfId)}/items');
    final list = (resp.data['data'] as List?) ?? const [];
    return list.map((e) {
      final m = Map<String, dynamic>.from(e);
      final aid = '${m['album_id'] ?? ''}';
      final rawCover = '${m['cover_url'] ?? ''}';
      m['cover_url'] = rawCover.isNotEmpty
          ? _absUrl(rawCover)
          : (aid.startsWith('novel:') ? '' : _absUrl('/api/v2/media/cover/$aid'));
      return LocalShelfItemModel.fromJson(m);
    }).toList();
  }

  Future<void> addShelfItem(
    String shelfId, {
    required String albumId,
    required String title,
    String author = '',
    String coverUrl = '',
    List<String> tags = const [],
  }) async {
    await _dio.post(
      '/api/v2/sync/shelves/${Uri.encodeComponent(shelfId)}/items',
      data: {
        'album_id': albumId,
        'title': title,
        'author': author,
        'cover_url': sanitizePersistCoverUrl(coverUrl),
        'tags': tags,
      },
    );
  }

  Future<void> removeShelfItem(String shelfId, String albumId) async {
    await _dio.delete('/api/v2/sync/shelves/${Uri.encodeComponent(shelfId)}/items/${Uri.encodeComponent(albumId)}');
  }

  Future<List<LocalLibraryItem>> listLocalLibrary() async {
    final resp = await _dio.get('/api/v2/library');
    final list = (resp.data['data'] as List?) ?? const [];
    return list.map((raw) {
      final m = Map<String, dynamic>.from(raw);
      final aid = '${m['album_id'] ?? ''}';
      return LocalLibraryItem(
        albumId: aid,
        title: '${m['title'] ?? ''}',
        author: '${m['author'] ?? ''}',
        tags: (m['tags'] as List?)?.map((e) => '$e').toList() ?? const [],
        format: '${m['format'] ?? 'folder'}',
        chapterCount: parseJsonInt(m['chapter_count'], 1),
        pageCount: parseJsonInt(m['page_count']),
        sizeBytes: parseJsonInt(m['size_bytes']),
        coverUrl: _absUrl('/api/v2/library/$aid/cover'),
        fromJmlis: m['from_jmlis'] == true,
      );
    }).toList();
  }

  Future<List<LocalLibraryItem>> scanLocalLibrary() async {
    await _dio.post('/api/v2/library/scan');
    return listLocalLibrary();
  }

  Future<List<ComicEpisode>> getLocalEpisodes(String albumId) async {
    final resp = await _dio.get('/api/v2/library/${Uri.encodeComponent(albumId)}');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final chapters = (d['chapters'] as List?) ?? const [];
    return chapters.map((c) {
      final m = Map<String, dynamic>.from(c);
      return ComicEpisode(
        photoId: '${m['chapter_id'] ?? '1'}',
        index: parseJsonInt(m['index'], 1),
        name: '${m['name'] ?? ''}',
      );
    }).toList();
  }

  Future<List<ChapterImageItem>> getLocalChapterImages(String albumId, String chapterId) async {
    final resp = await _dio.get(
      '/api/v2/library/${Uri.encodeComponent(albumId)}/chapters/${Uri.encodeComponent(chapterId)}',
    );
    final pages = (resp.data['data']['pages'] as List?) ?? const [];
    return pages.map((p) {
      final m = Map<String, dynamic>.from(p);
      return ChapterImageItem(
        index: parseJsonInt(m['index'], 1),
        url: _absUrl('${m['url'] ?? ''}'),
        scrambleId: 0,
      );
    }).toList();
  }

  Future<List<ServerDownloadTask>> listServerDownloads() async {
    final resp = await _dio.get('/api/v2/download/tasks');
    final list = (resp.data['data'] as List?) ?? const [];
    return list.map((e) => ServerDownloadTask.fromJson(Map<String, dynamic>.from(e))).toList();
  }

  Future<void> cancelServerDownload(String taskId) async {
    await _dio.post('/api/v2/download/tasks/${Uri.encodeComponent(taskId)}/cancel');
  }

  Future<void> retryServerDownload(String taskId) async {
    await _dio.post('/api/v2/download/tasks/${Uri.encodeComponent(taskId)}/retry');
  }

  Future<void> deleteServerDownload(String taskId) async {
    await _dio.delete('/api/v2/download/tasks/${Uri.encodeComponent(taskId)}');
  }

  @override
  Future<String> createServerDownload(
    String albumId, {
    String downloadType = 'folder',
    String? photoId,
    String packageMode = 'album',
  }) async {
    final resp = await _dio.post(
      '/api/v2/download/tasks',
      data: {
        'album_id': albumId,
        'download_type': downloadType,
        'package_mode': packageMode,
        if (photoId != null && photoId.isNotEmpty) 'photo_id': photoId,
      },
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    return '${d['task_id'] ?? ''}';
  }

  @override
  Future<CloudTrackingPageResult> getCloudTrackingList({int page = 1}) async {
    final resp = await _dio.get('/api/v2/user/tracking', queryParameters: {'page': page});
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = ((d['items'] as List?) ?? const []).whereType<Map>().map((raw) {
      final m = Map<String, dynamic>.from(raw);
      final aid = '${m['album_id'] ?? ''}'.trim();
      return CloudTrackingItemModel(
        albumId: aid,
        title: '${m['title'] ?? ''}',
        coverUrl: _absUrl('${m['cover_url'] ?? '/api/v2/media/cover/$aid'}'),
        updateAt: '${m['update_at'] ?? ''}',
        coverHeaders: _authHeaders,
      );
    }).where((e) => e.albumId.isNotEmpty).toList();
    return CloudTrackingPageResult(
      total: parseJsonInt(d['total'], list.length),
      page: parseJsonInt(d['page'], page),
      items: list,
    );
  }

  @override
  Future<bool> getCloudTrackingStatus(String albumId) async {
    final resp = await _dio.get('/api/v2/user/tracking/${Uri.encodeComponent(albumId)}');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    return d['is_tracking'] == true;
  }

  @override
  Future<bool> toggleCloudTracking(String albumId) async {
    final resp = await _dio.post('/api/v2/user/tracking/${Uri.encodeComponent(albumId)}');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    return d['is_tracking'] == true;
  }

  Future<({int imported, int totalCloud, List<TrackedComicRecord> items})> importCloudTracked() async {
    final resp = await _dio.post('/api/v2/sync/tracked/import-cloud');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = ((d['items'] as List?) ?? const []).map((e) {
      final m = Map<String, dynamic>.from(e);
      m['cover_url'] = _absUrl('${m['cover_url'] ?? '/api/v2/media/cover/${m['album_id']}'}');
      return TrackedComicRecord.fromJson(m);
    }).toList();
    return (
      imported: parseJsonInt(d['imported'], 0),
      totalCloud: parseJsonInt(d['total_cloud'], 0),
      items: list,
    );
  }

  NovelSummaryModel _parseNovelSummary(Map<String, dynamic> m) {
    final cover = '${m['cover_url'] ?? ''}'.trim();
    return NovelSummaryModel(
      id: '${m['id'] ?? ''}'.trim(),
      name: '${m['name'] ?? ''}',
      author: '${m['author'] ?? ''}',
      coverUrl: cover.isNotEmpty ? _absUrl(cover) : '',
      coverHeaders: _authHeaders,
      liked: m['liked'] == true,
      isFavorite: m['is_favorite'] is bool ? m['is_favorite'] as bool : null,
      updateAt: '${m['update_at'] ?? ''}',
      likes: '${m['likes'] ?? '0'}',
      lastChapterIndex: '${m['last_chapter_index'] ?? ''}',
      lastChapterTitle: '${m['last_chapter_title'] ?? ''}',
    );
  }

  @override
  Future<({List<NovelSummaryModel> novels, int total, int page})> getNovelList({
    String order = 'mr',
    int page = 1,
  }) async {
    final resp = await _dio.get('/api/v2/novel/list', queryParameters: {'order': order, 'page': page});
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = ((d['novels'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseNovelSummary(Map<String, dynamic>.from(e)))
        .where((e) => e.id.isNotEmpty)
        .toList();
    return (novels: list, total: parseJsonInt(d['total'], list.length), page: parseJsonInt(d['page'], page));
  }

  @override
  Future<({List<NovelSummaryModel> novels, int total, int page})> searchNovels(
    String query, {
    int page = 1,
  }) async {
    final resp = await _dio.get('/api/v2/novel/search', queryParameters: {'q': query, 'page': page});
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = ((d['novels'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseNovelSummary(Map<String, dynamic>.from(e)))
        .where((e) => e.id.isNotEmpty)
        .toList();
    return (novels: list, total: parseJsonInt(d['total'], list.length), page: parseJsonInt(d['page'], page));
  }

  @override
  Future<NovelDetailModel> getNovelDetail(String novelId) async {
    final resp = await _dio.get('/api/v2/novel/${Uri.encodeComponent(novelId)}');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final cover = '${d['cover_url'] ?? ''}'.trim();
    final chapters = ((d['chapters'] as List?) ?? const []).whereType<Map>().map((raw) {
      final m = Map<String, dynamic>.from(raw);
      return NovelChapterMetaModel(
        ncid: '${m['ncid'] ?? ''}',
        title: '${m['title'] ?? ''}',
        sort: '${m['sort'] ?? ''}',
        createdAt: '${m['created_at'] ?? ''}',
        isNeedBuyNc: m['is_need_buy_nc'] == true,
        isNeedLogin: m['is_need_login'] == true,
        isNew: m['is_new'] == true,
        purchased: m['purchased'] == true,
      );
    }).toList();
    final related = ((d['related'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseNovelSummary(Map<String, dynamic>.from(e)))
        .toList();
    final comments = ((d['comments'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseCommentItem(Map<String, dynamic>.from(e)))
        .toList();
    return NovelDetailModel(
      id: '${d['id'] ?? novelId}',
      name: '${d['name'] ?? ''}',
      coverUrl: cover.isNotEmpty ? _absUrl(cover) : '',
      coverHeaders: _authHeaders,
      description: '${d['description'] ?? ''}',
      totalViews: '${d['total_views'] ?? '0'}',
      likes: '${d['likes'] ?? '0'}',
      isEnd: d['is_end'] == true,
      serialStatus: '${d['serial_status'] ?? ''}',
      author: '${d['author'] ?? ''}',
      tags: (d['tags'] as List?)?.map((e) => '$e').toList() ?? const [],
      liked: d['liked'] == true,
      isFavorite: d['is_favorite'] is bool ? d['is_favorite'] as bool : null,
      chapters: chapters,
      related: related,
      comments: comments,
    );
  }

  @override
  Future<NovelChapterContentModel> getNovelChapter(String chapterId, {String lang = '0'}) async {
    final resp = await _dio.get(
      '/api/v2/novel/chapter/${Uri.encodeComponent(chapterId)}',
      queryParameters: {'lang': lang},
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    return NovelChapterContentModel(
      ncid: '${d['ncid'] ?? chapterId}',
      nid: '${d['nid'] ?? ''}',
      name: '${d['name'] ?? ''}',
      title: '${d['title'] ?? ''}',
      contentText: '${d['content_text'] ?? ''}',
      paragraphs: (d['paragraphs'] as List?)?.map((e) => '$e').toList() ?? const [],
      adddt: '${d['adddt'] ?? ''}',
    );
  }

  @override
  Future<void> toggleNovelLike(String novelId) async {
    await _dio.post('/api/v2/novel/${Uri.encodeComponent(novelId)}/like');
  }

  @override
  Future<void> toggleNovelFavorite(String novelId, {String? folderId}) async {
    await _dio.post(
      '/api/v2/novel/${Uri.encodeComponent(novelId)}/favorite',
      data: folderId != null ? {'folder_id': folderId} : null,
    );
  }

  @override
  Future<NovelFavoritesPageResult> getNovelFavorites({
    int page = 1,
    String folderId = '',
    String order = 'mr',
  }) async {
    final resp = await _dio.get(
      '/api/v2/novel/favorites',
      queryParameters: {
        'page': page,
        'order': order,
        if (folderId.isNotEmpty) 'folder_id': folderId,
      },
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final novels = ((d['novels'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseNovelSummary(Map<String, dynamic>.from(e)))
        .toList();
    final folders = ((d['folders'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => FavoriteFolder(folderId: '${e['folder_id'] ?? ''}', name: '${e['name'] ?? ''}'))
        .where((f) => f.folderId.isNotEmpty)
        .toList();
    return NovelFavoritesPageResult(
      novels: novels,
      folders: folders,
      total: parseJsonInt(d['total'], novels.length),
      page: parseJsonInt(d['page'], page),
    );
  }

  @override
  Future<void> manageNovelFavoriteFolder({
    required String type,
    String? folderId,
    String? folderName,
    String? novelId,
  }) async {
    await _dio.post(
      '/api/v2/novel/favorites/folder',
      data: {
        'type': type,
        if (folderId != null && folderId.isNotEmpty) 'folder_id': folderId,
        if (folderName != null && folderName.isNotEmpty) 'folder_name': folderName,
        if (novelId != null && novelId.isNotEmpty) 'novel_id': novelId,
      },
    );
  }

  @override
  Future<({List<CommentItemModel> comments, int total, int page})> getNovelComments(
    String novelId, {
    String? chapterId,
    int page = 1,
  }) async {
    final resp = await _dio.get(
      '/api/v2/novel/${Uri.encodeComponent(novelId)}/comments',
      queryParameters: {
        'page': page,
        if (chapterId != null && chapterId.isNotEmpty) 'chapter_id': chapterId,
      },
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = ((d['comments'] as List?) ?? const [])
        .map((c) => _parseCommentItem(Map<String, dynamic>.from(c)))
        .toList();
    return (
      comments: list,
      total: max(parseJsonInt(d['total'], list.length), list.length),
      page: parseJsonInt(d['page'], page),
    );
  }

  @override
  Future<void> postNovelComment(String novelId, String comment, {String? commentId, String? chapterId}) async {
    await _dio.post(
      '/api/v2/novel/${Uri.encodeComponent(novelId)}/comments',
      data: {
        'comment': comment,
        if (commentId != null && commentId.isNotEmpty) 'comment_id': commentId,
        if (chapterId != null && chapterId.isNotEmpty) 'chapter_id': chapterId,
      },
    );
  }

  CreatorWorkMetaModel _parseCreatorWork(Map<String, dynamic> m) {
    final cover = '${m['cover_url'] ?? ''}'.trim();
    return CreatorWorkMetaModel(
      id: '${m['id'] ?? ''}',
      name: '${m['name'] ?? ''}',
      coverUrl: cover.isNotEmpty ? _absUrl(cover) : '',
      headers: _authHeaders,
      platformName: '${m['platform_name'] ?? ''}',
      workDate: '${m['work_date'] ?? ''}',
      authorName: '${m['author_name'] ?? ''}',
      authorId: '${m['author_id'] ?? ''}',
    );
  }

  @override
  Future<({List<CreatorAuthorMetaModel> authors, int total, int page})> getCreatorAuthors({
    int page = 1,
    String query = '',
  }) async {
    final resp = await _dio.get(
      '/api/v2/creator/authors',
      queryParameters: {
        'page': page,
        if (query.isNotEmpty) 'q': query,
      },
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final authors = ((d['authors'] as List?) ?? const []).whereType<Map>().map((raw) {
      final m = Map<String, dynamic>.from(raw);
      final av = '${m['avatar_url'] ?? ''}'.trim();
      final bg = '${m['background_url'] ?? ''}'.trim();
      return CreatorAuthorMetaModel(
        id: '${m['id'] ?? ''}',
        name: '${m['name'] ?? ''}',
        avatarUrl: av.isNotEmpty ? _absUrl(av) : '',
        backgroundUrl: bg.isNotEmpty ? _absUrl(bg) : '',
        headers: _authHeaders,
        updateDate: '${m['update_date'] ?? ''}',
      );
    }).where((e) => e.id.isNotEmpty).toList();
    return (authors: authors, total: parseJsonInt(d['total'], authors.length), page: parseJsonInt(d['page'], page));
  }

  @override
  Future<({List<CreatorWorkMetaModel> works, int total, int page, Map<String, dynamic> filters})> getCreatorWorks({
    int page = 1,
    String query = '',
    String lang = '',
    String source = '',
  }) async {
    final resp = await _dio.get(
      '/api/v2/creator/works',
      queryParameters: {
        'page': page,
        if (query.isNotEmpty) 'q': query,
        if (lang.isNotEmpty) 'lang': lang,
        if (source.isNotEmpty) 'source': source,
      },
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final works = ((d['works'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseCreatorWork(Map<String, dynamic>.from(e)))
        .where((e) => e.id.isNotEmpty)
        .toList();
    final filters = d['filters'] is Map ? Map<String, dynamic>.from(d['filters']) : const <String, dynamic>{};
    return (
      works: works,
      total: parseJsonInt(d['total'], works.length),
      page: parseJsonInt(d['page'], page),
      filters: filters,
    );
  }

  @override
  Future<CreatorAuthorWorksPageResult> getCreatorAuthorWorks(
    String creatorId, {
    int page = 1,
    String lang = '',
    String source = '',
  }) async {
    final resp = await _dio.get(
      '/api/v2/creator/author/${Uri.encodeComponent(creatorId)}',
      queryParameters: {
        'page': page,
        if (lang.isNotEmpty) 'lang': lang,
        if (source.isNotEmpty) 'source': source,
      },
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final av = '${d['avatar_url'] ?? ''}'.trim();
    final bg = '${d['background_url'] ?? ''}'.trim();
    final sponsors = ((d['sponsors'] as List?) ?? const [])
        .whereType<Map>()
        .map((sp) => CreatorSponsorModel(
              platformUrl: '${sp['platform_url'] ?? ''}',
              platformName: '${sp['platform_name'] ?? ''}',
            ))
        .where((s) => s.platformUrl.isNotEmpty)
        .toList();
    final works = ((d['works'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseCreatorWork(Map<String, dynamic>.from(e)))
        .toList();
    final filters = d['filters'] is Map ? Map<String, dynamic>.from(d['filters']) : const <String, dynamic>{};
    return CreatorAuthorWorksPageResult(
      creatorId: '${d['creator_id'] ?? creatorId}',
      workTitle: '${d['work_title'] ?? ''}',
      authorName: '${d['author_name'] ?? ''}',
      workDate: '${d['work_date'] ?? ''}',
      avatarUrl: av.isNotEmpty ? _absUrl(av) : '',
      backgroundUrl: bg.isNotEmpty ? _absUrl(bg) : '',
      headers: _authHeaders,
      sponsors: sponsors,
      works: works,
      filters: filters,
      error: '${d['error'] ?? ''}',
    );
  }

  @override
  Future<CreatorWorkInfoModel> getCreatorWorkInfo(String workId) async {
    final resp = await _dio.get('/api/v2/creator/work/${Uri.encodeComponent(workId)}/info');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final related = ((d['related_works'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => _parseCreatorWork(Map<String, dynamic>.from(e)))
        .toList();
    return CreatorWorkInfoModel(
      workId: '${d['work_id'] ?? workId}',
      workDate: '${d['work_date'] ?? ''}',
      authorName: '${d['author_name'] ?? ''}',
      workTitle: '${d['work_title'] ?? ''}',
      relatedWorks: related,
    );
  }

  @override
  Future<CreatorWorkDetailModel> getCreatorWorkDetail(String workId) async {
    final resp = await _dio.get('/api/v2/creator/work/${Uri.encodeComponent(workId)}');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final images = ((d['images'] as List?) ?? const []).whereType<Map>().map((raw) {
      final m = Map<String, dynamic>.from(raw);
      final u = '${m['proxy_url'] ?? m['raw_url'] ?? ''}'.trim();
      return CreatorWorkImageItem(
        page: parseJsonInt(m['page'], 1),
        url: u.isNotEmpty ? _absUrl(u) : '',
        headers: _authHeaders,
      );
    }).where((e) => e.url.isNotEmpty).toList();
    return CreatorWorkDetailModel(
      id: '${d['id'] ?? workId}',
      name: '${d['name'] ?? ''}',
      totalPage: parseJsonInt(d['total_page'], images.length),
      images: images,
      content: '${d['content'] ?? ''}',
      adddt: '${d['adddt'] ?? ''}',
    );
  }

  @override
  Future<Map<String, List<String>>> fetchAlbumTagsBatch(
    List<String> albumIds, {
    Map<String, dynamic>? htmlHint,
  }) async {
    final cleanIds = albumIds.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet().toList();
    if (cleanIds.isEmpty) return const {};
    final resp = await _dio.post(
      '/api/v2/albums/tags',
      data: {
        'album_ids': cleanIds.take(80).toList(),
        'fetch_missing': true,
        if (htmlHint != null) 'html_hint': htmlHint,
      },
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final rawMap = d['tags_map'];
    if (rawMap is! Map) return const {};
    final out = <String, List<String>>{};
    rawMap.forEach((k, v) {
      if (v is List) {
        out['$k'] = v.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList();
      }
    });
    return out;
  }

  Future<SyncPreferencesResult> getSyncPreferences() async {
    final resp = await _dio.get('/api/v2/sync/preferences');
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    return SyncPreferencesResult(
      blockedTags: (d['blocked_tags'] as List?)?.map((e) => '$e').toList() ?? const [],
      blockedTagsUpdatedAt: parseJsonInt(d['blocked_tags_updated_at'] ?? d['updated_at']),
      localFavoriteTags: (d['local_favorite_tags'] as List?)?.map((e) => '$e').toList() ?? const [],
      localFavoriteTagsUpdatedAt: parseJsonInt(d['local_favorite_tags_updated_at']),
    );
  }

  Future<List<String>> getBlockedTags() async {
    final prefs = await getSyncPreferences();
    return prefs.blockedTags;
  }

  Future<List<String>> updateBlockedTags(List<String> tags, {bool merge = false, int? updatedAt}) async {
    final res = await updateBlockedTagsWithMeta(tags, merge: merge, updatedAt: updatedAt);
    return res.tags;
  }

  Future<({List<String> tags, int updatedAt})> updateBlockedTagsWithMeta(
    List<String> tags, {
    bool merge = false,
    int? updatedAt,
  }) async {
    final resp = await _dio.put(
      '/api/v2/sync/preferences',
      data: {
        'blocked_tags': tags,
        'merge': merge,
        if (updatedAt != null) 'blocked_tags_updated_at': updatedAt,
        if (updatedAt != null) 'updated_at': updatedAt,
      },
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    return (
      tags: (d['blocked_tags'] as List?)?.map((e) => '$e').toList() ?? const [],
      updatedAt: parseJsonInt(d['blocked_tags_updated_at'] ?? d['updated_at']),
    );
  }

  Future<({List<String> tags, int updatedAt})> updateLocalFavoriteTags(
    List<String> tags, {
    bool merge = false,
    int? updatedAt,
  }) async {
    final resp = await _dio.put(
      '/api/v2/sync/preferences',
      data: {
        'local_favorite_tags': tags,
        'merge': merge,
        if (updatedAt != null) 'local_favorite_tags_updated_at': updatedAt,
      },
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    return (
      tags: (d['local_favorite_tags'] as List?)?.map((e) => '$e').toList() ?? const <String>[],
      updatedAt: parseJsonInt(d['local_favorite_tags_updated_at']),
    );
  }

  Future<List<TrackedComicRecord>> listTracked() async {
    final resp = await _dio.get('/api/v2/sync/tracked');
    final list = (resp.data['data'] as List?) ?? const [];
    return list.map((e) {
      final m = Map<String, dynamic>.from(e);
      m['cover_url'] = _absUrl('${m['cover_url'] ?? '/api/v2/media/cover/${m['album_id']}'}');
      return TrackedComicRecord.fromJson(m);
    }).toList();
  }

  Future<TrackedComicRecord> trackComic(TrackedComicRecord item) async {
    final resp = await _dio.post(
      '/api/v2/sync/tracked',
      data: {
        'album_id': item.albumId,
        'title': item.title,
        'cover_url': sanitizePersistCoverUrl(item.coverUrl),
        'known_chapter_count': item.knownChapterCount,
        'latest_photo_id': item.latestPhotoId,
      },
    );
    final m = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    m['cover_url'] = _absUrl('${m['cover_url'] ?? '/api/v2/media/cover/${m['album_id']}'}');
    return TrackedComicRecord.fromJson(m);
  }

  Future<void> untrackComic(String albumId) async {
    await _dio.delete('/api/v2/sync/tracked/${Uri.encodeComponent(albumId)}');
  }

  Future<({int checked, int updates, List<TrackedComicRecord> items})> checkTrackedUpdates({String? albumId}) async {
    final resp = await _dio.post(
      '/api/v2/sync/tracked/check',
      queryParameters: albumId != null ? {'album_id': albumId} : null,
    );
    final d = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    final list = ((d['items'] as List?) ?? const []).map((e) {
      final m = Map<String, dynamic>.from(e);
      m['cover_url'] = _absUrl('${m['cover_url'] ?? '/api/v2/media/cover/${m['album_id']}'}');
      return TrackedComicRecord.fromJson(m);
    }).toList();
    return (
      checked: parseJsonInt(d['checked']),
      updates: parseJsonInt(d['updates']),
      items: list,
    );
  }

  Future<TrackedComicRecord> ackTrackedUpdate(
    String albumId, {
    int? knownChapterCount,
    String? latestPhotoId,
  }) async {
    final resp = await _dio.post(
      '/api/v2/sync/tracked/${Uri.encodeComponent(albumId)}/ack',
      queryParameters: {
        if (knownChapterCount != null) 'known_chapter_count': knownChapterCount,
        if (latestPhotoId != null && latestPhotoId.isNotEmpty) 'latest_photo_id': latestPhotoId,
      },
    );
    final m = Map<String, dynamic>.from(resp.data['data'] ?? const {});
    m['cover_url'] = _absUrl('${m['cover_url'] ?? '/api/v2/media/cover/${m['album_id']}'}');
    return TrackedComicRecord.fromJson(m);
  }

  Future<List<TrackedComicRecord>> mergeTracked(List<TrackedComicRecord> items) async {
    final resp = await _dio.post(
      '/api/v2/sync/tracked/merge',
      data: {
        'items': items
            .map((e) => {
                  'album_id': e.albumId,
                  'title': e.title,
                  'cover_url': e.coverUrl,
                  'known_chapter_count': e.knownChapterCount,
                  'latest_photo_id': e.latestPhotoId,
                  'has_update': e.hasUpdate,
                  'last_checked_at': e.lastCheckedAt,
                  'updated_at': e.updatedAt,
                  'deleted': e.deleted,
                })
            .toList(),
      },
    );
    final list = (resp.data['data']['items'] as List?) ?? const [];
    return list.map((e) {
      final m = Map<String, dynamic>.from(e);
      m['cover_url'] = _absUrl('${m['cover_url'] ?? '/api/v2/media/cover/${m['album_id']}'}');
      return TrackedComicRecord.fromJson(m);
    }).toList();
  }

  Future<List<({LocalShelfModel shelf, List<LocalShelfItemModel> items})>> mergeShelves({
    required List<LocalShelfModel> shelves,
    required List<LocalShelfItemModel> items,
  }) async {
    final resp = await _dio.post(
      '/api/v2/sync/shelves/merge',
      data: {
        'shelves': shelves.map((s) => s.toJson()).toList(),
        'items': items.map((it) => it.toJson()).toList(),
      },
    );
    final list = (resp.data['data']['snapshot'] as List?) ?? const [];
    return list.map((raw) {
      final m = Map<String, dynamic>.from(raw);
      final shelf = LocalShelfModel.fromJson(m);
      final shelfItems = ((m['items'] as List?) ?? const []).map((it) {
        final im = Map<String, dynamic>.from(it);
        final aid = '${im['album_id'] ?? ''}';
        final rawCover = '${im['cover_url'] ?? ''}';
        im['cover_url'] = rawCover.isNotEmpty
            ? _absUrl(rawCover)
            : (aid.startsWith('novel:') ? '' : _absUrl('/api/v2/media/cover/$aid'));
        return LocalShelfItemModel.fromJson(im);
      }).toList();
      return (shelf: shelf, items: shelfItems);
    }).toList();
  }

  Future<List<({LocalShelfModel shelf, List<LocalShelfItemModel> items})>> getShelvesSnapshot() async {
    final resp = await _dio.get('/api/v2/sync/shelves/snapshot');
    final list = (resp.data['data'] as List?) ?? const [];
    return list.map((raw) {
      final m = Map<String, dynamic>.from(raw);
      final shelf = LocalShelfModel.fromJson(m);
      final items = ((m['items'] as List?) ?? const []).map((it) {
        final im = Map<String, dynamic>.from(it);
        final aid = '${im['album_id'] ?? ''}';
        final rawCover = '${im['cover_url'] ?? ''}';
        im['cover_url'] = rawCover.isNotEmpty
            ? _absUrl(rawCover)
            : (aid.startsWith('novel:') ? '' : _absUrl('/api/v2/media/cover/$aid'));
        return LocalShelfItemModel.fromJson(im);
      }).toList();
      return (shelf: shelf, items: items);
    }).toList();
  }

  Future<LanNetworkInfo> getNetworkInfo() async {
    final resp = await _dio.get('/api/v2/system/network-info');
    final data = resp.data is Map && resp.data['data'] is Map
        ? Map<String, dynamic>.from(resp.data['data'] as Map)
        : const <String, dynamic>{};
    final urls = ((data['urls'] as List?) ?? const [])
        .map((e) => '$e'.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return LanNetworkInfo(
      port: parseJsonInt(data['port'], 8800),
      urls: urls,
      pinEnabled: data['pin_enabled'] == true,
      pairingUri: '${data['pairing_uri'] ?? ''}'.trim(),
    );
  }
}

class LanNetworkInfo {
  final int port;
  final List<String> urls;
  final bool pinEnabled;
  final String pairingUri;

  const LanNetworkInfo({
    this.port = 8800,
    this.urls = const [],
    this.pinEnabled = false,
    this.pairingUri = '',
  });
}
