import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/plugin_models.dart';
import '../security/plugin_url_guard.dart';
import 'plugin_lan_sync.dart';

String pluginContentKey(String sourceKey, String workId) {
  final safeSource = PluginUrlGuard.validatePluginKey(sourceKey);
  return '$safeSource::${workId.trim()}';
}

class PluginFavoriteRecord {
  final String sourceKey;
  final String workId;
  final PluginMediaType mediaType;
  final String title;
  final String cover;
  final List<String> authors;
  final String category;
  final int updatedAtMs;
  final bool deleted;

  const PluginFavoriteRecord({
    required this.sourceKey,
    required this.workId,
    required this.mediaType,
    required this.title,
    this.cover = '',
    this.authors = const [],
    this.category = '',
    required this.updatedAtMs,
    this.deleted = false,
  });

  String get contentKey => '$sourceKey::$workId';

  factory PluginFavoriteRecord.fromJson(Map<String, dynamic> json) {
    return PluginFavoriteRecord(
      sourceKey: json['sourceKey']?.toString() ?? '',
      workId: json['workId']?.toString() ?? '',
      mediaType: PluginMediaType.parseConcrete(json['mediaType']?.toString()),
      title: json['title']?.toString() ?? '',
      cover: json['cover']?.toString() ?? '',
      authors: (json['authors'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList(growable: false) ??
          const [],
      category: json['category']?.toString() ?? '',
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      deleted: json['deleted'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'sourceKey': sourceKey,
        'workId': workId,
        'mediaType': mediaType.name,
        'title': title,
        'cover': cover,
        if (authors.isNotEmpty) 'authors': authors,
        if (category.isNotEmpty) 'category': category,
        'updatedAtMs': updatedAtMs,
        if (deleted) 'deleted': true,
      };
}

class PluginProgressRecord {
  final String sourceKey;
  final String workId;
  final PluginMediaType mediaType;
  final String title;
  final String cover;
  final String chapterId;
  final String chapterTitle;
  final int pageIndex;
  final int totalPages;
  final double scrollRatio;
  final int positionSeconds;
  final int durationSeconds;
  final int updatedAtMs;
  final bool deleted;

  const PluginProgressRecord({
    required this.sourceKey,
    required this.workId,
    required this.mediaType,
    required this.title,
    this.cover = '',
    this.chapterId = '',
    this.chapterTitle = '',
    this.pageIndex = 0,
    this.totalPages = 0,
    this.scrollRatio = 0.0,
    this.positionSeconds = 0,
    this.durationSeconds = 0,
    required this.updatedAtMs,
    this.deleted = false,
  });

  String get contentKey => '$sourceKey::$workId';

  factory PluginProgressRecord.fromJson(Map<String, dynamic> json) {
    return PluginProgressRecord(
      sourceKey: json['sourceKey']?.toString() ?? '',
      workId: json['workId']?.toString() ?? '',
      mediaType: PluginMediaType.parseConcrete(json['mediaType']?.toString()),
      title: json['title']?.toString() ?? '',
      cover: json['cover']?.toString() ?? '',
      chapterId: json['chapterId']?.toString() ?? '',
      chapterTitle: json['chapterTitle']?.toString() ?? '',
      pageIndex: (json['pageIndex'] as num?)?.toInt() ?? 0,
      totalPages: (json['totalPages'] as num?)?.toInt() ?? 0,
      scrollRatio: (json['scrollRatio'] as num?)?.toDouble() ?? 0.0,
      positionSeconds: (json['positionSeconds'] as num?)?.toInt() ?? 0,
      durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      deleted: json['deleted'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'sourceKey': sourceKey,
        'workId': workId,
        'mediaType': mediaType.name,
        'title': title,
        'cover': cover,
        'chapterId': chapterId,
        'chapterTitle': chapterTitle,
        'pageIndex': pageIndex,
        'totalPages': totalPages,
        'scrollRatio': scrollRatio,
        'positionSeconds': positionSeconds,
        'durationSeconds': durationSeconds,
        'updatedAtMs': updatedAtMs,
        if (deleted) 'deleted': true,
      };
}

class PluginBookmarkRecord {
  final String bookmarkId;
  final String sourceKey;
  final String workId;
  final PluginMediaType mediaType;
  final String title;
  final String chapterId;
  final String chapterTitle;
  final int pageIndex;
  final int positionSeconds;
  final String note;
  final int updatedAtMs;
  final bool deleted;

  const PluginBookmarkRecord({
    required this.bookmarkId,
    required this.sourceKey,
    required this.workId,
    required this.mediaType,
    required this.title,
    this.chapterId = '',
    this.chapterTitle = '',
    this.pageIndex = 0,
    this.positionSeconds = 0,
    this.note = '',
    required this.updatedAtMs,
    this.deleted = false,
  });

  factory PluginBookmarkRecord.make({
    required String sourceKey,
    required String workId,
    required PluginMediaType mediaType,
    required String title,
    String chapterId = '',
    String chapterTitle = '',
    int pageIndex = 0,
    int positionSeconds = 0,
    String note = '',
    int? updatedAtMs,
    bool deleted = false,
  }) {
    final safeKey = PluginUrlGuard.validatePluginKey(sourceKey);
    final safeMediaType =
        mediaType.isConcrete ? mediaType : PluginMediaType.comic;
    final locSuffix =
        safeMediaType == PluginMediaType.video ? 'v$positionSeconds' : '$pageIndex';
    return PluginBookmarkRecord(
      bookmarkId: '$safeKey::$workId::$chapterId::$locSuffix',
      sourceKey: safeKey,
      workId: workId,
      mediaType: safeMediaType,
      title: title,
      chapterId: chapterId,
      chapterTitle: chapterTitle,
      pageIndex: pageIndex,
      positionSeconds: positionSeconds,
      note: note,
      updatedAtMs: updatedAtMs ?? DateTime.now().millisecondsSinceEpoch,
      deleted: deleted,
    );
  }

  factory PluginBookmarkRecord.fromJson(Map<String, dynamic> json) {
    return PluginBookmarkRecord(
      bookmarkId: json['bookmarkId']?.toString() ?? '',
      sourceKey: json['sourceKey']?.toString() ?? '',
      workId: json['workId']?.toString() ?? '',
      mediaType: PluginMediaType.parseConcrete(json['mediaType']?.toString()),
      title: json['title']?.toString() ?? '',
      chapterId: json['chapterId']?.toString() ?? '',
      chapterTitle: json['chapterTitle']?.toString() ?? '',
      pageIndex: (json['pageIndex'] as num?)?.toInt() ?? 0,
      positionSeconds: (json['positionSeconds'] as num?)?.toInt() ?? 0,
      note: json['note']?.toString() ?? '',
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      deleted: json['deleted'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'bookmarkId': bookmarkId,
        'sourceKey': sourceKey,
        'workId': workId,
        'mediaType': mediaType.name,
        'title': title,
        'chapterId': chapterId,
        'chapterTitle': chapterTitle,
        'pageIndex': pageIndex,
        'positionSeconds': positionSeconds,
        if (note.isNotEmpty) 'note': note,
        'updatedAtMs': updatedAtMs,
        if (deleted) 'deleted': true,
      };
}

/// Isolated multi-source local library store keyed by `sourceKey::workId`
/// with deterministic LWW + tombstone merging for PC <-> Phone LAN sync.
class PluginLibraryStore {
  static final PluginLibraryStore instance = PluginLibraryStore();

  static const _kFavorites = 'jmlis_plugin_lib_favorites_v1';
  static const _kProgress = 'jmlis_plugin_lib_progress_v1';
  static const _kBookmarks = 'jmlis_plugin_lib_bookmarks_v1';

  final SharedPreferences? _customPrefs;
  SharedPreferences? _prefs;
  bool _loaded = false;
  Future<void>? _loadFuture;

  final Map<String, PluginFavoriteRecord> _favorites = {};
  final Map<String, PluginProgressRecord> _progress = {};
  final Map<String, PluginBookmarkRecord> _bookmarks = {};

  PluginLibraryStore({SharedPreferences? prefs}) : _customPrefs = prefs;

  Future<SharedPreferences> _resolvePrefs() async {
    if (_prefs != null) return _prefs!;
    _prefs = _customPrefs ?? await SharedPreferences.getInstance();
    return _prefs!;
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    final pending = _loadFuture;
    if (pending != null) return pending;
    final future = () async {
      final prefs = await _resolvePrefs();
      _loadMap<PluginFavoriteRecord>(
        prefs.getString(_kFavorites),
        PluginFavoriteRecord.fromJson,
        (r) => r.contentKey,
        (r) => PluginUrlGuard.isValidPluginKey(r.sourceKey) && r.workId.isNotEmpty,
        _favorites,
      );
      _loadMap<PluginProgressRecord>(
        prefs.getString(_kProgress),
        PluginProgressRecord.fromJson,
        (r) => r.contentKey,
        (r) => PluginUrlGuard.isValidPluginKey(r.sourceKey) && r.workId.isNotEmpty,
        _progress,
      );
      _loadMap<PluginBookmarkRecord>(
        prefs.getString(_kBookmarks),
        PluginBookmarkRecord.fromJson,
        (r) => r.bookmarkId,
        (r) => PluginUrlGuard.isValidPluginKey(r.sourceKey) && r.bookmarkId.isNotEmpty,
        _bookmarks,
      );
      _loaded = true;
    }();
    _loadFuture = future;
    future.whenComplete(() {
      if (!_loaded && identical(_loadFuture, future)) {
        _loadFuture = null;
      }
    });
    return future;
  }

  void _loadMap<T>(
    String? raw,
    T Function(Map<String, dynamic>) fromJson,
    String Function(T) keyOf,
    bool Function(T) isValid,
    Map<String, T> target,
  ) {
    target.clear();
    if (raw == null || raw.isEmpty) return;
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        for (final item in list.whereType<Map>()) {
          final parsed = fromJson(Map<String, dynamic>.from(item));
          if (isValid(parsed)) {
            target[keyOf(parsed)] = parsed;
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _saveFavorites() async {
    final prefs = await _resolvePrefs();
    await prefs.setString(
      _kFavorites,
      jsonEncode(_favorites.values.map((e) => e.toJson()).toList(growable: false)),
    );
  }

  Future<void> _saveProgress() async {
    final prefs = await _resolvePrefs();
    await prefs.setString(
      _kProgress,
      jsonEncode(_progress.values.map((e) => e.toJson()).toList(growable: false)),
    );
  }

  Future<void> _saveBookmarks() async {
    final prefs = await _resolvePrefs();
    await prefs.setString(
      _kBookmarks,
      jsonEncode(_bookmarks.values.map((e) => e.toJson()).toList(growable: false)),
    );
  }

  List<PluginFavoriteRecord> get activeFavorites {
    final list = _favorites.values.where((r) => !r.deleted).toList();
    list.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return list;
  }

  List<PluginFavoriteRecord> favoritesForPlugin(String sourceKey) {
    final list = _favorites.values
        .where((r) => !r.deleted && r.sourceKey == sourceKey)
        .toList();
    list.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return list;
  }

  List<PluginProgressRecord> get activeProgress {
    final list = _progress.values.where((r) => !r.deleted).toList();
    list.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return list;
  }

  List<PluginProgressRecord> progressForPlugin(String sourceKey) {
    final list = _progress.values
        .where((r) => !r.deleted && r.sourceKey == sourceKey)
        .toList();
    list.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return list;
  }

  ({int favorites, int progress, int bookmarks}) countsForPlugin(String sourceKey) {
    final favs = _favorites.values.where((r) => !r.deleted && r.sourceKey == sourceKey).length;
    final prog = _progress.values.where((r) => !r.deleted && r.sourceKey == sourceKey).length;
    final bm = _bookmarks.values.where((r) => !r.deleted && r.sourceKey == sourceKey).length;
    return (favorites: favs, progress: prog, bookmarks: bm);
  }

  List<PluginBookmarkRecord> get activeBookmarks {
    final list = _bookmarks.values.where((r) => !r.deleted).toList();
    list.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return list;
  }

  List<PluginFavoriteRecord> get rawFavorites => _favorites.values.toList(growable: false);
  List<PluginProgressRecord> get rawProgress => _progress.values.toList(growable: false);
  List<PluginBookmarkRecord> get rawBookmarks => _bookmarks.values.toList(growable: false);

  bool isFavorite(String sourceKey, String workId) {
    final rec = _favorites['$sourceKey::$workId'];
    return rec != null && !rec.deleted;
  }

  PluginProgressRecord? getProgress(String sourceKey, String workId) {
    final rec = _progress['$sourceKey::$workId'];
    return (rec != null && !rec.deleted) ? rec : null;
  }

  Future<bool> toggleFavorite({
    required String sourceKey,
    required String workId,
    required PluginMediaType mediaType,
    required String title,
    String cover = '',
    List<String> authors = const [],
    String category = '',
    int? nowMs,
  }) async {
    await ensureLoaded();
    final safeKey = PluginUrlGuard.validatePluginKey(sourceKey);
    final safeMediaType =
        mediaType.isConcrete ? mediaType : PluginMediaType.comic;
    final key = '$safeKey::$workId';
    final prev = _favorites[key];
    final currentlyFav = isFavorite(safeKey, workId);
    final ts = nowMs ??
        math.max(DateTime.now().millisecondsSinceEpoch, (prev?.updatedAtMs ?? 0) + 1);
    _favorites[key] = PluginFavoriteRecord(
      sourceKey: safeKey,
      workId: workId,
      mediaType: safeMediaType,
      title: title,
      cover: cover,
      authors: authors,
      category: category,
      updatedAtMs: ts,
      deleted: currentlyFav,
    );
    await _saveFavorites();
    return !currentlyFav;
  }

  Future<bool> removeFavorite(
    String sourceKey,
    String workId, {
    int? nowMs,
  }) async {
    await ensureLoaded();
    final safeKey = PluginUrlGuard.validatePluginKey(sourceKey);
    final key = '$safeKey::${workId.trim()}';
    final prev = _favorites[key];
    if (prev == null || prev.deleted) return false;
    final baseTs = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final ts = baseTs >= prev.updatedAtMs ? baseTs : prev.updatedAtMs;
    _favorites[key] = PluginFavoriteRecord(
      sourceKey: prev.sourceKey,
      workId: prev.workId,
      mediaType: prev.mediaType,
      title: prev.title,
      cover: prev.cover,
      authors: prev.authors,
      category: prev.category,
      updatedAtMs: ts,
      deleted: true,
    );
    await _saveFavorites();
    return true;
  }

  /// Marks all active favorites, progress, and bookmarks for [sourceKey] as
  /// tombstones so PC <-> phone LAN sync propagates deletions cleanly.
  Future<int> clearPluginData(
    String sourceKey, {
    int? nowMs,
  }) async {
    await ensureLoaded();
    final safeKey = PluginUrlGuard.validatePluginKey(sourceKey);
    final baseTs = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    var cleared = 0;
    var favChanged = false;
    var progChanged = false;
    var bmChanged = false;

    for (final entry in _favorites.entries.toList(growable: false)) {
      final prev = entry.value;
      if (prev.sourceKey != safeKey || prev.deleted) continue;
      _favorites[entry.key] = PluginFavoriteRecord(
        sourceKey: prev.sourceKey,
        workId: prev.workId,
        mediaType: prev.mediaType,
        title: prev.title,
        cover: prev.cover,
        authors: prev.authors,
        category: prev.category,
        updatedAtMs: baseTs >= prev.updatedAtMs ? baseTs : prev.updatedAtMs,
        deleted: true,
      );
      favChanged = true;
      cleared++;
    }

    for (final entry in _progress.entries.toList(growable: false)) {
      final prev = entry.value;
      if (prev.sourceKey != safeKey || prev.deleted) continue;
      _progress[entry.key] = PluginProgressRecord(
        sourceKey: prev.sourceKey,
        workId: prev.workId,
        mediaType: prev.mediaType,
        title: prev.title,
        cover: prev.cover,
        chapterId: prev.chapterId,
        chapterTitle: prev.chapterTitle,
        pageIndex: prev.pageIndex,
        totalPages: prev.totalPages,
        scrollRatio: prev.scrollRatio,
        positionSeconds: prev.positionSeconds,
        durationSeconds: prev.durationSeconds,
        updatedAtMs: baseTs >= prev.updatedAtMs ? baseTs : prev.updatedAtMs,
        deleted: true,
      );
      progChanged = true;
      cleared++;
    }

    for (final entry in _bookmarks.entries.toList(growable: false)) {
      final prev = entry.value;
      if (prev.sourceKey != safeKey || prev.deleted) continue;
      _bookmarks[entry.key] = PluginBookmarkRecord(
        bookmarkId: prev.bookmarkId,
        sourceKey: prev.sourceKey,
        workId: prev.workId,
        mediaType: prev.mediaType,
        title: prev.title,
        chapterId: prev.chapterId,
        chapterTitle: prev.chapterTitle,
        pageIndex: prev.pageIndex,
        positionSeconds: prev.positionSeconds,
        note: prev.note,
        updatedAtMs: baseTs >= prev.updatedAtMs ? baseTs : prev.updatedAtMs,
        deleted: true,
      );
      bmChanged = true;
      cleared++;
    }

    if (favChanged) await _saveFavorites();
    if (progChanged) await _saveProgress();
    if (bmChanged) await _saveBookmarks();
    return cleared;
  }

  Future<void> recordProgress(PluginProgressRecord record) async {
    await ensureLoaded();
    final safeKey = PluginUrlGuard.validatePluginKey(record.sourceKey);
    final safeRecord = record.mediaType.isConcrete
        ? record
        : PluginProgressRecord(
            sourceKey: record.sourceKey,
            workId: record.workId,
            mediaType: PluginMediaType.comic,
            title: record.title,
            cover: record.cover,
            chapterId: record.chapterId,
            chapterTitle: record.chapterTitle,
            pageIndex: record.pageIndex,
            totalPages: record.totalPages,
            scrollRatio: record.scrollRatio,
            positionSeconds: record.positionSeconds,
            durationSeconds: record.durationSeconds,
            updatedAtMs: record.updatedAtMs,
            deleted: record.deleted,
          );
    _progress['$safeKey::${record.workId}'] = safeRecord;
    await _saveProgress();
  }

  Future<void> deleteProgress(String sourceKey, String workId, {int? nowMs}) async {
    await ensureLoaded();
    final safeKey = PluginUrlGuard.validatePluginKey(sourceKey);
    final key = '$safeKey::$workId';
    final prev = _progress[key];
    final ts = nowMs ??
        math.max(DateTime.now().millisecondsSinceEpoch, (prev?.updatedAtMs ?? 0) + 1);
    _progress[key] = PluginProgressRecord(
      sourceKey: safeKey,
      workId: workId,
      mediaType: prev?.mediaType ?? PluginMediaType.comic,
      title: prev?.title ?? workId,
      updatedAtMs: ts,
      deleted: true,
    );
    await _saveProgress();
  }

  Future<void> upsertBookmark(PluginBookmarkRecord record) async {
    await ensureLoaded();
    PluginUrlGuard.validatePluginKey(record.sourceKey);
    final safeRecord = record.mediaType.isConcrete
        ? record
        : PluginBookmarkRecord(
            bookmarkId: record.bookmarkId,
            sourceKey: record.sourceKey,
            workId: record.workId,
            mediaType: PluginMediaType.comic,
            title: record.title,
            chapterId: record.chapterId,
            chapterTitle: record.chapterTitle,
            pageIndex: record.pageIndex,
            positionSeconds: record.positionSeconds,
            note: record.note,
            updatedAtMs: record.updatedAtMs,
            deleted: record.deleted,
          );
    _bookmarks[record.bookmarkId] = safeRecord;
    await _saveBookmarks();
  }

  Future<void> deleteBookmark(String bookmarkId, {int? nowMs}) async {
    await ensureLoaded();
    final prev = _bookmarks[bookmarkId];
    if (prev == null) return;
    final ts = nowMs ??
        math.max(DateTime.now().millisecondsSinceEpoch, prev.updatedAtMs + 1);
    _bookmarks[bookmarkId] = PluginBookmarkRecord(
      bookmarkId: prev.bookmarkId,
      sourceKey: prev.sourceKey,
      workId: prev.workId,
      mediaType: prev.mediaType,
      title: prev.title,
      chapterId: prev.chapterId,
      chapterTitle: prev.chapterTitle,
      pageIndex: prev.pageIndex,
      positionSeconds: prev.positionSeconds,
      note: prev.note,
      updatedAtMs: ts,
      deleted: true,
    );
    await _saveBookmarks();
  }

  static bool _shouldReplace({
    required int existingTs,
    required bool existingDeleted,
    required int incomingTs,
    required bool incomingDeleted,
  }) {
    if (incomingTs > existingTs) return true;
    if (incomingTs < existingTs) return false;
    // On exact timestamp tie, tombstone wins to prevent resurrection.
    return incomingDeleted && !existingDeleted;
  }

  Future<List<PluginFavoriteRecord>> mergeFavorites(
    List<PluginFavoriteRecord> incoming,
  ) async {
    await ensureLoaded();
    var changed = false;
    for (final rec in incoming) {
      if (!PluginUrlGuard.isValidPluginKey(rec.sourceKey) || rec.workId.isEmpty) continue;
      final existing = _favorites[rec.contentKey];
      if (existing == null ||
          _shouldReplace(
            existingTs: existing.updatedAtMs,
            existingDeleted: existing.deleted,
            incomingTs: rec.updatedAtMs,
            incomingDeleted: rec.deleted,
          )) {
        _favorites[rec.contentKey] = rec;
        changed = true;
      }
    }
    if (changed) await _saveFavorites();
    return rawFavorites;
  }

  Future<List<PluginProgressRecord>> mergeProgress(
    List<PluginProgressRecord> incoming,
  ) async {
    await ensureLoaded();
    var changed = false;
    for (final rec in incoming) {
      if (!PluginUrlGuard.isValidPluginKey(rec.sourceKey) || rec.workId.isEmpty) continue;
      final existing = _progress[rec.contentKey];
      if (existing == null ||
          _shouldReplace(
            existingTs: existing.updatedAtMs,
            existingDeleted: existing.deleted,
            incomingTs: rec.updatedAtMs,
            incomingDeleted: rec.deleted,
          )) {
        _progress[rec.contentKey] = rec;
        changed = true;
      }
    }
    if (changed) await _saveProgress();
    return rawProgress;
  }

  Future<List<PluginBookmarkRecord>> mergeBookmarks(
    List<PluginBookmarkRecord> incoming,
  ) async {
    await ensureLoaded();
    var changed = false;
    for (final rec in incoming) {
      if (!PluginUrlGuard.isValidPluginKey(rec.sourceKey) || rec.bookmarkId.isEmpty) continue;
      final existing = _bookmarks[rec.bookmarkId];
      if (existing == null ||
          _shouldReplace(
            existingTs: existing.updatedAtMs,
            existingDeleted: existing.deleted,
            incomingTs: rec.updatedAtMs,
            incomingDeleted: rec.deleted,
          )) {
        _bookmarks[rec.bookmarkId] = rec;
        changed = true;
      }
    }
    if (changed) await _saveBookmarks();
    return rawBookmarks;
  }

  Map<String, dynamic> buildSyncPayload() => {
        'favorites': rawFavorites.map((e) => e.toJson()).toList(growable: false),
        'progress': rawProgress.map((e) => e.toJson()).toList(growable: false),
        'bookmarks': rawBookmarks.map((e) => e.toJson()).toList(growable: false),
      };

  Future<Map<String, dynamic>> mergeSyncPayload(Map<String, dynamic> incoming) async {
    await ensureLoaded();
    final rawFavs = incoming['favorites'];
    if (rawFavs is List) {
      await mergeFavorites(
        rawFavs
            .whereType<Map>()
            .map((e) => PluginFavoriteRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false),
      );
    }
    final rawProg = incoming['progress'];
    if (rawProg is List) {
      await mergeProgress(
        rawProg
            .whereType<Map>()
            .map((e) => PluginProgressRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false),
      );
    }
    final rawBm = incoming['bookmarks'];
    if (rawBm is List) {
      await mergeBookmarks(
        rawBm
            .whereType<Map>()
            .map((e) => PluginBookmarkRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false),
      );
    }
    return buildSyncPayload();
  }
}

class PluginLibraryState {
  final bool loaded;
  final List<PluginFavoriteRecord> favorites;
  final List<PluginProgressRecord> progress;
  final List<PluginBookmarkRecord> bookmarks;

  const PluginLibraryState({
    this.loaded = false,
    this.favorites = const [],
    this.progress = const [],
    this.bookmarks = const [],
  });

  bool isFavorite(String sourceKey, String workId) =>
      favorites.any((f) => f.sourceKey == sourceKey && f.workId == workId);

  PluginProgressRecord? progressFor(String sourceKey, String workId) =>
      progress.where((p) => p.sourceKey == sourceKey && p.workId == workId).firstOrNull;

  List<PluginFavoriteRecord> favoritesForPlugin(String sourceKey) =>
      favorites.where((f) => f.sourceKey == sourceKey).toList(growable: false);

  ({int favorites, int progress, int bookmarks}) countsForPlugin(String sourceKey) => (
        favorites: favorites.where((f) => f.sourceKey == sourceKey).length,
        progress: progress.where((p) => p.sourceKey == sourceKey).length,
        bookmarks: bookmarks.where((b) => b.sourceKey == sourceKey).length,
      );

  List<String> orphanedSourceKeys(Set<String> installedKeys) {
    final keys = <String>{
      for (final f in favorites)
        if (!installedKeys.contains(f.sourceKey)) f.sourceKey,
      for (final p in progress)
        if (!installedKeys.contains(p.sourceKey)) p.sourceKey,
      for (final b in bookmarks)
        if (!installedKeys.contains(b.sourceKey)) b.sourceKey,
    };
    final sorted = keys.toList()..sort();
    return sorted;
  }
}

class PluginLibraryNotifier extends StateNotifier<PluginLibraryState> {
  final PluginLibraryStore store;

  PluginLibraryNotifier({PluginLibraryStore? store})
      : store = store ?? PluginLibraryStore.instance,
        super(const PluginLibraryState()) {
    PluginLanSyncHub.instance.addListener(refreshFromStore);
  }

  @override
  void dispose() {
    PluginLanSyncHub.instance.removeListener(refreshFromStore);
    super.dispose();
  }

  Future<void> ensureLoaded() async {
    await store.ensureLoaded();
    refreshFromStore();
  }

  void refreshFromStore() {
    if (!mounted) return;
    state = PluginLibraryState(
      loaded: true,
      favorites: store.activeFavorites,
      progress: store.activeProgress,
      bookmarks: store.activeBookmarks,
    );
  }

  Future<bool> toggleFavorite({
    required String sourceKey,
    required String workId,
    required PluginMediaType mediaType,
    required String title,
    String cover = '',
    List<String> authors = const [],
    String category = '',
  }) async {
    final added = await store.toggleFavorite(
      sourceKey: sourceKey,
      workId: workId,
      mediaType: mediaType,
      title: title,
      cover: cover,
      authors: authors,
      category: category,
    );
    refreshFromStore();
    return added;
  }

  Future<bool> removeFavorite(String sourceKey, String workId) async {
    final removed = await store.removeFavorite(sourceKey, workId);
    refreshFromStore();
    return removed;
  }

  Future<int> clearPluginData(String sourceKey) async {
    final cleared = await store.clearPluginData(sourceKey);
    refreshFromStore();
    return cleared;
  }

  Future<void> recordProgress(PluginProgressRecord record) async {
    await store.recordProgress(record);
    refreshFromStore();
  }

  Future<void> deleteProgress(String sourceKey, String workId) async {
    await store.deleteProgress(sourceKey, workId);
    refreshFromStore();
  }

  Future<void> upsertBookmark(PluginBookmarkRecord record) async {
    await store.upsertBookmark(record);
    refreshFromStore();
  }

  Future<void> deleteBookmark(String bookmarkId) async {
    await store.deleteBookmark(bookmarkId);
    refreshFromStore();
  }
}

final pluginLibraryProvider =
    StateNotifierProvider<PluginLibraryNotifier, PluginLibraryState>(
  (ref) => PluginLibraryNotifier(),
);
