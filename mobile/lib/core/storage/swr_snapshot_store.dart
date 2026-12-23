import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../data/models/comic_models.dart';

/// 移动端 SWR（Stale-While-Revalidate）本地 JSON 快照存储：
/// - 按 `mode + accountUid` 严格隔离，避免切模式/切账号串数据
/// - 持久化前自动调用 `sanitizePersistCoverUrl` 剥离局域网 `token` 参数
/// - 原子临时文件替换写入，容忍损坏文件
class SwrSnapshotStore {
  static const String slotHome = 'home';
  static const String slotCategories = 'categories';
  static const String slotExploreDefault = 'explore_default';
  static const String slotFavoritesDefault = 'favorites_default';

  static final SwrSnapshotStore instance = SwrSnapshotStore();

  final Directory? _customBaseDir;
  Directory? _resolvedRoot;
  Future<Directory>? _rootFuture;
  int _tmpSeq = 0;

  SwrSnapshotStore({Directory? baseDir}) : _customBaseDir = baseDir;

  static String scopeKey(String modeName, String accountUid) {
    final safeMode = modeName.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final cleanUid = accountUid.trim();
    final safeUid = cleanUid.isEmpty ? 'anon' : cleanUid.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return '${safeMode}_$safeUid';
  }

  static String _sanitizeSlot(String slot) => slot.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');

  Future<Directory> _resolveRoot() {
    final cached = _resolvedRoot;
    if (cached != null) return Future<Directory>.value(cached);
    final existing = _rootFuture;
    if (existing != null) return existing;
    final future = () async {
      final root = _customBaseDir ??
          Directory('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}jmlis_swr');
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

  Future<File> _fileFor(String scope, String slot) async {
    final root = await _resolveRoot();
    return File('${root.path}${Platform.pathSeparator}${_sanitizeSlot(scope)}__${_sanitizeSlot(slot)}.json');
  }

  Future<Map<String, dynamic>?> readJson(String scope, String slot) async {
    try {
      final file = await _fileFor(scope, slot);
      if (!await file.exists()) return null;
      final text = await file.readAsString();
      if (text.trim().isEmpty) return null;
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final data = map['data'];
      if (data is Map) {
        return Map<String, dynamic>.from(data);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> writeJson(String scope, String slot, Map<String, dynamic> data) async {
    try {
      final file = await _fileFor(scope, slot);
      await file.parent.create(recursive: true);
      final payload = jsonEncode({
        'saved_at': DateTime.now().millisecondsSinceEpoch,
        'data': data,
      });
      final seq = ++_tmpSeq;
      final tmp = File('${file.path}.tmp.$seq');
      await tmp.writeAsString(payload, flush: true);
      try {
        await tmp.rename(file.path);
      } on FileSystemException {
        try {
          if (await file.exists()) await file.delete();
          await tmp.rename(file.path);
        } catch (_) {
          try {
            if (await tmp.exists()) await tmp.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<void> clearScope(String scope) async {
    try {
      final root = await _resolveRoot();
      if (!await root.exists()) return;
      final prefix = '${_sanitizeSlot(scope)}__';
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.path.split(Platform.pathSeparator).last.split('/').last;
        if (name.startsWith(prefix)) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<void> clearAll() async {
    try {
      final root = await _resolveRoot();
      if (!await root.exists()) return;
      await for (final entity in root.list(followLinks: false)) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  // ---------- 通用模型序列化工具 ----------

  static Map<String, dynamic> comicSummaryToJson(ComicSummary item) => {
        'album_id': item.albumId,
        'title': item.title,
        'author': item.author,
        'category': item.category,
        'tags': item.tags,
        'cover_url': sanitizePersistCoverUrl(item.coverUrl),
        'cover_fallbacks': item.coverFallbacks.map(sanitizePersistCoverUrl).toList(),
      };

  static ComicSummary comicSummaryFromJson(
    Map<String, dynamic> json, {
    String Function(String url)? resolveCoverUrl,
    Map<String, String> coverHeaders = const {},
  }) {
    final rawCover = '${json['cover_url'] ?? ''}';
    final resolvedCover = resolveCoverUrl != null ? resolveCoverUrl(rawCover) : rawCover;
    final rawFallbacks = (json['cover_fallbacks'] as List?) ?? const [];
    final fallbacks = rawFallbacks
        .map((e) => '$e')
        .where((e) => e.isNotEmpty)
        .map((e) => resolveCoverUrl != null ? resolveCoverUrl(e) : e)
        .toList();
    return ComicSummary(
      albumId: '${json['album_id'] ?? ''}',
      title: '${json['title'] ?? ''}',
      author: '${json['author'] ?? ''}',
      category: '${json['category'] ?? ''}',
      tags: ((json['tags'] as List?) ?? const []).map((e) => '$e').toList(),
      coverUrl: resolvedCover,
      coverFallbacks: fallbacks,
      coverHeaders: coverHeaders,
    );
  }

  static Map<String, dynamic> promoteSectionToJson(PromoteSection sec) => {
        'id': sec.id,
        'title': sec.title,
        'slug': sec.slug,
        'type': sec.type,
        'filter_val': sec.filterVal,
        'albums': sec.albums.map(comicSummaryToJson).toList(),
      };

  static PromoteSection promoteSectionFromJson(
    Map<String, dynamic> json, {
    String Function(String url)? resolveCoverUrl,
    Map<String, String> coverHeaders = const {},
  }) {
    final list = (json['albums'] as List?) ?? const [];
    return PromoteSection(
      id: '${json['id'] ?? ''}',
      title: '${json['title'] ?? ''}',
      slug: '${json['slug'] ?? ''}',
      type: '${json['type'] ?? ''}',
      filterVal: '${json['filter_val'] ?? ''}',
      albums: list
          .whereType<Map>()
          .map((e) => comicSummaryFromJson(
                Map<String, dynamic>.from(e),
                resolveCoverUrl: resolveCoverUrl,
                coverHeaders: coverHeaders,
              ))
          .toList(),
    );
  }

  static Map<String, dynamic> categoryMetaToJson(CategoryMetaResult meta) => {
        'categories': meta.categories
            .map((c) => {
                  'value': c.value,
                  'label': c.label,
                  'total_albums': c.totalAlbums,
                })
            .toList(),
        'hot_tags': meta.hotTags,
        'sub_categories': meta.subCategories.map(
          (k, list) => MapEntry(
            k,
            list
                .map((s) => {
                      'cid': s.cid,
                      'slug': s.slug,
                      'name': s.name,
                    })
                .toList(),
          ),
        ),
        'blocks': meta.blocks
            .map((b) => {
                  'title': b.title,
                  'tags': b.tags,
                })
            .toList(),
      };

  static CategoryMetaResult categoryMetaFromJson(Map<String, dynamic> json) {
    final cats = ((json['categories'] as List?) ?? const [])
        .whereType<Map>()
        .map((c) => CategoryOptionItem(
              value: '${c['value'] ?? ''}',
              label: '${c['label'] ?? ''}',
              totalAlbums: '${c['total_albums'] ?? ''}',
            ))
        .where((c) => c.value.isNotEmpty && c.label.isNotEmpty)
        .toList();
    final hotTags = ((json['hot_tags'] as List?) ?? const []).map((e) => '$e').where((e) => e.isNotEmpty).toList();
    final subMap = <String, List<SubCategoryOptionItem>>{};
    final rawSubs = json['sub_categories'];
    if (rawSubs is Map) {
      rawSubs.forEach((k, v) {
        if (v is List) {
          final parsed = v
              .whereType<Map>()
              .map((s) => SubCategoryOptionItem(
                    cid: '${s['cid'] ?? ''}',
                    slug: '${s['slug'] ?? ''}',
                    name: '${s['name'] ?? ''}',
                  ))
              .where((s) => s.slug.isNotEmpty)
              .toList();
          if (parsed.isNotEmpty) subMap['$k'] = parsed;
        }
      });
    }
    final blocks = ((json['blocks'] as List?) ?? const [])
        .whereType<Map>()
        .map((b) => CategoryBlockItem(
              title: '${b['title'] ?? ''}',
              tags: ((b['tags'] as List?) ?? const []).map((e) => '$e').where((e) => e.isNotEmpty).toList(),
            ))
        .where((b) => b.tags.isNotEmpty)
        .toList();
    return CategoryMetaResult(
      categories: cats,
      hotTags: hotTags,
      subCategories: subMap,
      blocks: blocks,
    );
  }

  static Map<String, dynamic> favoriteFolderToJson(FavoriteFolder f) => {
        'folder_id': f.folderId,
        'name': f.name,
      };

  static FavoriteFolder favoriteFolderFromJson(Map<String, dynamic> json) => FavoriteFolder(
        folderId: '${json['folder_id'] ?? ''}',
        name: '${json['name'] ?? ''}',
      );

  static Map<String, dynamic> favoritePageToJson(FavoritePageResult res) => {
        'albums': res.albums.map(comicSummaryToJson).toList(),
        'folders': res.folders.map(favoriteFolderToJson).toList(),
        'total': res.total,
        'page_count': res.pageCount,
      };

  static FavoritePageResult favoritePageFromJson(
    Map<String, dynamic> json, {
    String Function(String url)? resolveCoverUrl,
    Map<String, String> coverHeaders = const {},
  }) =>
      FavoritePageResult(
        albums: ((json['albums'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => comicSummaryFromJson(
                  Map<String, dynamic>.from(e),
                  resolveCoverUrl: resolveCoverUrl,
                  coverHeaders: coverHeaders,
                ))
            .toList(),
        folders: ((json['folders'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => favoriteFolderFromJson(Map<String, dynamic>.from(e)))
            .toList(),
        total: (json['total'] is num) ? (json['total'] as num).toInt() : int.tryParse('${json['total'] ?? 0}') ?? 0,
        pageCount: (json['page_count'] is num)
            ? (json['page_count'] as num).toInt()
            : int.tryParse('${json['page_count'] ?? 1}') ?? 1,
      );
}
